import AppKit
import Observation
import SwiftUI

/// First-run welcome (WP-B; DECISIONS I-82): a compact black card hanging under the island,
/// four steps — how to open Iris (the real shortcuts), drag anything, permissions with live
/// status, and privacy (local only; clipboard history opt-in) — then never again. Skip, Esc or Done
/// all count as done. Settings › General › "Show welcome" brings it back (`IrisRouter.showWelcome`).
///
/// Testing without touching the owner's state: `-irisOnboardingPreview` at launch, or
/// `iris-ctl onboarding-preview [1-4]` on the running app — a preview never records "done"
/// and its buttons are inert (no prompt, no toggle).
enum OnboardingState {
    static let key = "onboarding.completedVersion"
    /// Bump to show a new welcome to everyone once.
    static let version = 1

    static func shouldShow(defaults: UserDefaults = .standard) -> Bool {
        defaults.integer(forKey: key) < version
    }

    static func markDone(defaults: UserDefaults = .standard) {
        defaults.set(version, forKey: key)
        // The login item is now offered here (a toggle), never turned on silently.
        defaults.set(true, forKey: IrisSettings.Key.didOfferLoginItem)
    }
}

@MainActor
@Observable
final class OnboardingModel {
    enum Step: Int, CaseIterable { case open, drag, permissions, privacy }

    var step: Step = .open
    let preview: Bool
    @ObservationIgnored var onFinish: @MainActor () -> Void = {}
    @ObservationIgnored var onStepChange: @MainActor () -> Void = {}

    init(preview: Bool, step: Step = .open) {
        self.preview = preview
        self.step = step
    }

    var isLast: Bool { step == Step.allCases.last }

    func next() {
        guard let n = Step(rawValue: step.rawValue + 1) else { finish(); return }
        step = n
        onStepChange()
    }

    func back() {
        guard let p = Step(rawValue: step.rawValue - 1) else { return }
        step = p
        onStepChange()
    }

    func finish() { onFinish() }
}

/// The card's panel: borderless, non-activating, under the island; takes the keyboard for
/// Esc / Return without activating Iris.
@MainActor
final class OnboardingController {
    static let shared = OnboardingController()

    private var panel: OverlayPanel?
    private var model: OnboardingModel?
    private var keyMonitor: Any?
    var defaults: UserDefaults = .standard

    var isShown: Bool { panel?.isVisible == true }
    var windowNumber: Int? { panel?.windowNumber }

    /// At launch: shows the welcome when it hasn't been done (or `-irisOnboardingPreview`).
    func showIfNeeded(arguments: [String] = CommandLine.arguments) {
        if arguments.contains("-irisOnboardingPreview") { show(preview: true); return }
        guard OnboardingState.shouldShow(defaults: defaults) else { return }
        // Unprompted: take the keyboard (Esc / Return) only if nobody is typing right now;
        // otherwise a click on the card gives it the keyboard.
        show(preview: false, takeKey: Self.idleSeconds() > 2)
    }

    /// `takeKey`: Esc / Return work at once (Settings › Show welcome: yes; previews: never,
    /// so a capture can't steal the owner's typing).
    func show(preview: Bool, step: OnboardingModel.Step = .open, takeKey: Bool = true) {
        close(markDone: false)
        let m = OnboardingModel(preview: preview, step: step)
        m.onFinish = { [weak self] in self?.close(markDone: !preview) }
        m.onStepChange = { [weak self] in
            self?.fit(animated: true)
            DispatchQueue.main.async { self?.fit(animated: true) } // after SwiftUI has laid out the new step
        }
        model = m
        let p = OverlayPanel(level: .statusBar)
        p.appearance = NSAppearance(named: .darkAqua)
        let hosting = NSHostingView(rootView: OnboardingCard(model: m))
        // The card's own height (fittingSize is zero with no sizing options: B-100).
        hosting.sizingOptions = [.intrinsicContentSize]
        p.contentView = hosting
        panel = p
        fit(animated: false)
        p.orderFrontRegardless()
        if takeKey && !preview { p.makeKey() }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            guard let self, e.window === self.panel, let m = self.model else { return e }
            switch Int(e.keyCode) {
            case 53: m.finish(); return nil                       // esc: skip (counts as done)
            case 36, 76: m.next(); return nil                     // return: next / done
            default: return e
            }
        }
        DebugLog.write("onboarding: shown (\(preview ? "preview" : "first run"), step \(step.rawValue + 1))")
        Permissions.shared.beginWatching()
    }

    /// Seconds since the last keyboard or mouse input (IOHIDSystem's HIDIdleTime).
    static func idleSeconds() -> TimeInterval {
        CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
    }

    func setStep(_ step: OnboardingModel.Step) {
        guard let m = model else { return }
        m.step = step
        fit(animated: false)
    }

    func close(markDone: Bool) {
        guard let p = panel else { return }
        if markDone { OnboardingState.markDone(defaults: defaults) }
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        p.orderOut(nil)
        p.contentView = nil
        panel = nil
        model = nil
        Permissions.shared.endWatching()
        DebugLog.write("onboarding: closed\(markDone ? " (done)" : "")")
    }

    /// Sizes the panel to the card and hangs it under the island (or the top centre).
    private func fit(animated: Bool) {
        guard let p = panel, let hosting = p.contentView as? NSHostingView<OnboardingCard> else { return }
        hosting.invalidateIntrinsicContentSize()
        hosting.layoutSubtreeIfNeeded()
        var size = hosting.intrinsicContentSize
        if size.width <= 0 || size.height <= 0 { size = hosting.fittingSize }
        if size.width <= 0 || size.height <= 0 { size = CGSize(width: OnboardingCard.width, height: 420) }
        guard let screen = NSScreen.islandScreen ?? NSScreen.main else { return }
        let island = screen.islandRect
        let midX = island?.midX ?? screen.frame.midX
        let top = (island?.minY ?? screen.visibleFrame.maxY) - 14
        let frame = NSRect(x: (midX - size.width / 2).rounded(), y: (top - size.height).rounded(),
                           width: size.width, height: size.height)
        p.setFrame(frame, display: true, animate: animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    }
}

// MARK: - The card

struct OnboardingCard: View {
    @Bindable var model: OnboardingModel

    static let width: CGFloat = 440

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                ForEach(OnboardingModel.Step.allCases, id: \.self) { s in
                    Capsule().fill(s == model.step ? Theme.gold : Color.white.opacity(s.rawValue < model.step.rawValue ? 0.45 : 0.16))
                        .frame(width: s == model.step ? 18 : 6, height: 6)
                }
                Spacer()
                Button("Skip") { model.finish() }
                    .buttonStyle(.plain).font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.tertiary)
                    .help("Skip (esc)")
            }
            .padding(.bottom, 14)

            Text(title).font(.system(size: 19, weight: .bold)).foregroundStyle(Theme.primary)
            Text(subtitle).font(.system(size: 13)).foregroundStyle(Theme.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 3).padding(.bottom, 14)

            Group {
                switch model.step {
                case .open: OpenStep()
                case .drag: DragStep()
                case .permissions: PermissionsList().allowsHitTesting(!model.preview)
                case .privacy: PrivacyStep(preview: model.preview)
                }
            }
            .transition(.opacity)

            HStack {
                if model.step != .open {
                    Button("Back") { model.back() }.buttonStyle(FlatCapsuleButton())
                }
                Spacer()
                Button(model.isLast ? "Done" : "Next") { model.next() }
                    .buttonStyle(FlatCapsuleButton(prominent: true))
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.top, 16)
        }
        .padding(20)
        .frame(width: Self.width, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .background(RoundedRectangle(cornerRadius: 22, style: .continuous).fill(Color.black))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(Color.white.opacity(0.12), lineWidth: 0.5))
        .environment(\.colorScheme, .dark)
        .animation(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? nil : Theme.quick, value: model.step)
    }

    private var title: String {
        switch model.step {
        case .open: "Iris lives at the top"
        case .drag: "Drag anything up"
        case .permissions: "A few permissions"
        case .privacy: "Everything stays on this Mac"
        }
    }

    private var subtitle: String {
        switch model.step {
        case .open: "Open it any of these ways. Esc closes it."
        case .drag: "Any drag turns the island into a droplet. Drop on it."
        case .permissions: "Each one is optional. Iris works without them, just less."
        case .privacy: "No account, no server, no network. Clipboard history is off until you turn it on."
        }
    }
}

private struct OpenStep: View {
    var settings: IrisSettings = .shared
    var hotKeys: HotKeyHealth = .shared

    var body: some View {
        VStack(spacing: 6) {
            OnboardingRow(symbol: "capsule.portrait", text: settings.topEdgeStripEnabled
                          ? "Click the pill, or push the pointer up into it" : "Click the pill", chip: nil)
            shortcutRow("island", fallback: "⌥Space", text: "Island, with the keyboard")
            if settings.hotEdgeEnabled {
                OnboardingRow(symbol: "sidebar.right", text: "Push into the right edge for the sidebar", chip: nil)
            }
            shortcutRow("sidebar", fallback: "⌃⌥Space", text: "Sidebar, pinned")
        }
    }

    @ViewBuilder private func shortcutRow(_ id: String, fallback: String, text: String) -> some View {
        let e = hotKeys.entry(id)
        if let e, !e.ok {
            OnboardingRow(symbol: "keyboard", text: "\(e.display) is used by another app — change it in Settings",
                          chip: e.display, warn: true)
        } else {
            OnboardingRow(symbol: "keyboard", text: text, chip: e?.display ?? fallback)
        }
    }
}

private struct DragStep: View {
    var prefs: ActionPrefs = .shared

    var body: some View {
        HStack(alignment: .center, spacing: 18) {
            DropletGlyph().frame(width: 76, height: 92)
            VStack(alignment: .leading, spacing: 7) {
                line("tray.and.arrow.down", "Files, links and text land on the Shelf")
                line("arrow.down.circle", "Magnets and .torrents start downloading")
                if prefs.instantEnabled {
                    line("command", "Hold a key while dropping:")
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(ActionModifier.allCases) { m in
                            let spec = prefs.action(for: m)
                            if spec.kind != .none {
                                HStack(spacing: 6) {
                                    KeyChip(text: m.symbol)
                                    Text(spec.title).font(.system(size: 12)).foregroundStyle(Theme.secondary).lineLimit(1)
                                }
                            }
                        }
                    }
                    .padding(.leading, 24)
                }
            }
        }
    }

    private func line(_ symbol: String, _ text: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.gold).frame(width: 16)
            Text(text).font(.system(size: 13)).foregroundStyle(Theme.primary)
        }
    }
}

/// The pill with the droplet hanging from it: flat shapes, one gold dot (I-24).
private struct DropletGlyph: View {
    var body: some View {
        Canvas { ctx, size in
            let w = size.width
            let ink = Color(white: 0.16)
            let pill = CGRect(x: w * 0.18, y: 2, width: w * 0.64, height: 20)
            ctx.fill(Path(roundedRect: pill, cornerRadius: 10), with: .color(ink))
            let r = w * 0.32
            let c = CGPoint(x: w / 2, y: size.height - r - 2)
            // One tapered neck from the pill to the body.
            var neck = Path()
            neck.move(to: CGPoint(x: w / 2 - 9, y: pill.maxY - 2))
            neck.addQuadCurve(to: CGPoint(x: c.x - r * 0.62, y: c.y - r * 0.72), control: CGPoint(x: w / 2 - 3, y: (pill.maxY + c.y - r) / 2))
            neck.addLine(to: CGPoint(x: c.x + r * 0.62, y: c.y - r * 0.72))
            neck.addQuadCurve(to: CGPoint(x: w / 2 + 9, y: pill.maxY - 2), control: CGPoint(x: w / 2 + 3, y: (pill.maxY + c.y - r) / 2))
            neck.closeSubpath()
            ctx.fill(neck, with: .color(ink))
            ctx.fill(Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r)), with: .color(ink))
            ctx.fill(Path(ellipseIn: CGRect(x: c.x - 7, y: c.y - 7, width: 14, height: 14)), with: .color(Theme.gold))
        }
        .accessibilityHidden(true)
    }
}

private struct PrivacyStep: View {
    let preview: Bool
    private let store = PrefStore.shared

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 10) {
                PermissionGlyph(symbol: "lock.laptopcomputer", granted: true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Local only").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.primary)
                    Text("The Shelf, Tools and history live in this Mac's Application Support. Tools never overwrite an original.")
                        .font(.system(size: 11.5)).foregroundStyle(Theme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 6)
            }
            .modifier(PermissionRowSurface())

            HStack(spacing: 10) {
                PermissionGlyph(symbol: "list.clipboard", granted: false)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Clipboard history").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.primary)
                    Text("Check your workplace's policy first. Password managers are always skipped.")
                        .font(.system(size: 11.5)).foregroundStyle(Theme.secondary)
                }
                Spacer(minLength: 6)
                Toggle("", isOn: Binding(get: { store.bool(IrisPrefs.Key.clipEnabled) },
                                         set: { if !preview { store.set($0, IrisPrefs.Key.clipEnabled) } }))
                    .toggleStyle(.switch).controlSize(.small).labelsHidden().tint(Theme.gold)
            }
            .modifier(PermissionRowSurface())
        }
    }
}

private struct OnboardingRow: View {
    let symbol: String
    let text: String
    let chip: String?
    var warn = false

    var body: some View {
        HStack(spacing: 10) {
            PermissionGlyph(symbol: symbol, granted: false, warn: warn)
            Text(text).font(.system(size: 13)).foregroundStyle(warn ? Theme.overdue : Theme.primary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 6)
            if let chip { KeyChip(text: chip, warn: warn) }
        }
        .modifier(PermissionRowSurface())
    }
}

private struct KeyChip: View {
    let text: String
    var warn = false
    var body: some View {
        Text(text).font(.system(size: 12, weight: .semibold, design: .rounded))
            .foregroundStyle(warn ? Theme.overdue : Theme.primary)
            .padding(.horizontal, 7).frame(minWidth: 22, minHeight: 22)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.white.opacity(0.1)))
            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(warn ? Theme.overdue.opacity(0.6) : Color.white.opacity(0.14), lineWidth: 0.5))
    }
}
