import AppKit
import SwiftUI

/// The Settings window's look: flat near-black, hairlines, white type, gold only for state
/// (switches on, granted, registered, active). No gradients, glows or glass (owner, I-23/I-24).
enum SettingsStyle {
    static let window = Color(white: 0.035)
    static let sidebar = Color(white: 0.065)
    static let card = Color.white.opacity(0.045)
    static let cardEdge = Color.white.opacity(0.075)
    static let divider = Color.white.opacity(0.07)
    static let selected = Color.white.opacity(0.10)
    static let hover = Color.white.opacity(0.05)
    static let field = Color.white.opacity(0.075)
    static let gold = Theme.gold
    static let problem = Theme.overdue
    static let rowPadH: CGFloat = 14
    static let rowPadV: CGFloat = 9
    static let radius: CGFloat = 10
}

// MARK: - Page, section, row

/// A pane: title, one line under it, an optional Reset, then its sections.
struct SettingsPage<Content: View>: View {
    let pane: SettingsPane
    var resettable = true
    @ViewBuilder var content: () -> Content
    @State private var confirmReset = false

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(pane.title).font(.system(size: 22, weight: .semibold))
                    Text(pane.subtitle).font(.system(size: 12)).foregroundStyle(Theme.secondary)
                }
                Spacer(minLength: 12)
                if resettable {
                    Button("Reset Pane…") { confirmReset = true }
                        .buttonStyle(.borderless).font(.system(size: 12)).foregroundStyle(Theme.secondary)
                        .help("Put this pane's settings back to their defaults")
                        .confirmationDialog("Reset \(pane.title) to the defaults?", isPresented: $confirmReset) {
                            Button("Reset \(pane.title)", role: .destructive) { SettingsActions.reset(pane) }
                        } message: {
                            Text("Only this pane's settings change. Your Shelf, history and rules' files are untouched.")
                        }
                }
            }
            content()
        }
    }
}

/// A group of rows on one card, hairlines between them.
struct SettingsSection<Content: View>: View {
    var title: String?
    var footer: String?
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            if let title {
                Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.secondary)
                    .padding(.leading, 4)
            }
            VStack(spacing: 0) {
                Group(subviews: content()) { subs in
                    ForEach(subs) { sub in
                        if sub.id != subs.first?.id {
                            Rectangle().fill(SettingsStyle.divider).frame(height: 1).padding(.leading, SettingsStyle.rowPadH)
                        }
                        // The row's own id survives here (Group(subviews:) re-identifies its children),
                        // so the search can scroll to it.
                        if let rowID = sub.containerValues.settingsRowID { sub.id(rowID) } else { sub }
                    }
                }
            }
            .background(RoundedRectangle(cornerRadius: SettingsStyle.radius).fill(SettingsStyle.card))
            .overlay(RoundedRectangle(cornerRadius: SettingsStyle.radius).strokeBorder(SettingsStyle.cardEdge, lineWidth: 1))
            if let footer {
                Text(footer).font(.system(size: 11)).foregroundStyle(Theme.tertiary)
                    .fixedSize(horizontal: false, vertical: true).padding(.horizontal, 4)
            }
        }
    }
}

/// One setting: label (+ help) on the left, its control on the right. `id` is what the search
/// jumps to (a registry key, or `action.…`).
struct SettingsRow<Control: View>: View {
    let id: String
    let label: String
    var help: String?
    var stacked = false
    @ViewBuilder var control: () -> Control
    @Environment(SettingsNav.self) private var nav

    init(_ id: String, label: String? = nil, help: String? = nil, stacked: Bool = false, @ViewBuilder control: @escaping () -> Control) {
        let e = IrisPrefs.entry(for: id)
        self.id = id
        self.label = label ?? e?.label ?? id
        let h = help ?? e?.help
        self.help = (h?.isEmpty ?? true) ? nil : h
        self.stacked = stacked
        self.control = control
    }

    var body: some View {
        let lit = nav.highlight == id
        Group {
            if stacked {
                VStack(alignment: .leading, spacing: 8) {
                    labels
                    control()
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                HStack(alignment: .center, spacing: 16) {
                    labels
                    Spacer(minLength: 8)
                    control()
                }
            }
        }
        .padding(.horizontal, SettingsStyle.rowPadH)
        .padding(.vertical, SettingsStyle.rowPadV)
        .frame(minHeight: 40)
        .background(lit ? SettingsStyle.gold.opacity(0.08) : .clear)
        .overlay(alignment: .leading) {
            if lit { Rectangle().fill(SettingsStyle.gold).frame(width: 2.5) }
        }
        .animation(.easeOut(duration: 0.25), value: lit)
        .containerValue(\.settingsRowID, id)
        .id(id)
    }

    private var labels: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.system(size: 13))
            if let help {
                Text(help).font(.system(size: 11)).foregroundStyle(Theme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(minWidth: 140, maxWidth: 360, alignment: .leading)
        .layoutPriority(1)
    }
}

// MARK: - Controls

/// A flat switch: gold track when on (whether or not the window is key), dim when off.
struct GoldSwitch: ToggleStyle {
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        let on = configuration.isOn
        return Button { configuration.isOn.toggle() } label: {
            Capsule().fill(on ? SettingsStyle.gold : Color.white.opacity(0.16))
                .frame(width: 32, height: 19)
                .overlay(alignment: on ? .trailing : .leading) {
                    Circle().fill(on ? Color.black.opacity(0.85) : Color.white.opacity(0.9)).frame(width: 15, height: 15).padding(2)
                }
                .animation(.easeOut(duration: 0.15), value: on)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .opacity(enabled ? 1 : 0.4)
        .accessibilityRepresentation { Toggle(isOn: configuration.$isOn) { configuration.label } }
    }
}

/// A switch row bound to anything.
struct SettingsToggle: View {
    let id: String
    var label: String?
    var help: String?
    @Binding var isOn: Bool

    var body: some View {
        SettingsRow(id, label: label, help: help) {
            Toggle("", isOn: $isOn).labelsHidden().toggleStyle(GoldSwitch())
        }
    }
}

/// A number with − / + and its unit ("200 clips", "3 at once").
struct SettingsStepper: View {
    let id: String
    var label: String?
    var help: String?
    @Binding var value: Int
    let range: ClosedRange<Int>
    var step = 1
    var format: (Int) -> String = { "\($0)" }

    var body: some View {
        SettingsRow(id, label: label, help: help) {
            HStack(spacing: 8) {
                Text(format(value)).font(.system(size: 12, weight: .medium)).monospacedDigit()
                    .foregroundStyle(Theme.primary.opacity(0.9)).lineLimit(1).fixedSize()
                Stepper("", value: $value, in: range, step: step).labelsHidden().controlSize(.small)
            }
        }
    }
}

/// Seconds (or points) on a slider with its value beside it.
struct SettingsSlider: View {
    let id: String
    var label: String?
    var help: String?
    @Binding var value: Double
    let range: ClosedRange<Double>
    var step: Double = 0.5
    var format: (Double) -> String = { String(format: "%.1f s", $0) }
    var width: CGFloat = 150

    var body: some View {
        SettingsRow(id, label: label, help: help) {
            HStack(spacing: 10) {
                Slider(value: $value, in: range, step: step).controlSize(.small).frame(width: width).tint(SettingsStyle.gold)
                Text(format(value)).font(.system(size: 12, weight: .medium)).monospacedDigit()
                    .frame(width: 54, alignment: .trailing).foregroundStyle(Theme.primary.opacity(0.9))
            }
        }
    }
}

/// A menu of choices.
struct SettingsMenu<V: Hashable>: View {
    let id: String
    var label: String?
    var help: String?
    @Binding var selection: V
    let options: [(V, String)]
    /// nil = the menu's natural width, right-aligned like every other control.
    var width: CGFloat? = nil

    var body: some View {
        SettingsRow(id, label: label, help: help) {
            Picker("", selection: $selection) {
                ForEach(options, id: \.0) { Text($0.1).tag($0.0) }
            }
            .labelsHidden().pickerStyle(.menu).controlSize(.small)
            .frame(width: width)
            .fixedSize(horizontal: width == nil, vertical: false)
        }
    }
}

/// A short state word with a dot: gold = good / on, red = needs you, gray = off / unknown.
struct StatusBadge: View {
    enum Tone { case good, problem, neutral, busy }
    let text: String
    let tone: Tone

    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(text).font(.system(size: 12)).foregroundStyle(tone == .neutral ? Theme.secondary : Theme.primary.opacity(0.9))
        }
    }

    private var color: Color {
        switch tone {
        case .good: SettingsStyle.gold
        case .problem: SettingsStyle.problem
        case .neutral: Theme.tertiary
        case .busy: Theme.secondary
        }
    }
}

/// Bindings to the registry store (keys without an object of their own).
@MainActor
extension PrefStore {
    func boolBinding(_ key: String) -> Binding<Bool> { Binding(get: { self.bool(key) }, set: { self.set($0, key) }) }
    func doubleBinding(_ key: String) -> Binding<Double> { Binding(get: { self.double(key) }, set: { self.set($0, key) }) }
    func intBinding(_ key: String) -> Binding<Int> { Binding(get: { self.int(key) }, set: { self.set($0, key) }) }
    func stringBinding(_ key: String) -> Binding<String> { Binding(get: { self.string(key) }, set: { self.set($0, key) }) }
}

// MARK: - Shortcut recorder

/// Click, then type a shortcut. Esc cancels, ⌫ clears (when allowed). A conflict keeps the old
/// shortcut and says why (taken by another app, a macOS shortcut, another Iris key, unsafe).
struct ShortcutRecorder: View {
    let current: Shortcut?
    var status: HotKeyCenter.Status?
    var allowsClear = true
    /// Tries the new shortcut (nil = clear); returns the conflict when refused.
    let commit: (Shortcut?) -> ShortcutConflict?

    @State private var recording = false
    @State private var message: String?
    @State private var monitor: Any?

    var body: some View {
        VStack(alignment: .trailing, spacing: 5) {
            HStack(spacing: 8) {
                Color.clear.frame(width: 8, height: 8).overlay(alignment: .trailing) {
                    if let status, !recording { statusDot(status).fixedSize() }
                }
                Button(action: toggle) {
                    Text(recording ? "Type a shortcut" : current?.display ?? "None")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(recording ? SettingsStyle.gold : current == nil ? Theme.tertiary : Theme.primary)
                        .frame(minWidth: 118)
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .background(RoundedRectangle(cornerRadius: 6).fill(recording ? SettingsStyle.gold.opacity(0.12) : SettingsStyle.field))
                        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(recording ? SettingsStyle.gold : SettingsStyle.cardEdge, lineWidth: 1))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(recording ? "Esc cancels · ⌫ clears" : "Click, then type the new shortcut")
                Color.clear.frame(width: 16, height: 16).overlay {
                    if allowsClear, current != nil, !recording {
                        Button { message = commit(nil)?.message } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.tertiary)
                        }
                        .buttonStyle(.plain).help("No shortcut")
                    }
                }
            }
            if let message {
                Text(message).font(.system(size: 11)).foregroundStyle(SettingsStyle.problem)
                    .multilineTextAlignment(.trailing).frame(maxWidth: 300, alignment: .trailing)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .onDisappear { stop() }
    }

    @ViewBuilder private func statusDot(_ s: HotKeyCenter.Status) -> some View {
        switch s {
        case .registered: Circle().fill(SettingsStyle.gold).frame(width: 6, height: 6).help("Registered")
        case .taken: Text("Taken").font(.system(size: 11)).foregroundStyle(SettingsStyle.problem)
            .help("Another app holds this shortcut. Pick another.")
        case .off: EmptyView()
        }
    }

    private func toggle() { recording ? stop() : start() }

    private func start() {
        message = nil
        recording = true
        HotKeyCenter.shared.suspend()
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { e in
            let mods = e.modifierFlags.intersection([.command, .option, .control, .shift])
            if e.keyCode == 53, mods.isEmpty { stop(); return nil }                       // Esc
            if (e.keyCode == 51 || e.keyCode == 117), mods.isEmpty {                      // ⌫ / ⌦
                if allowsClear { message = commit(nil)?.message }
                stop(); return nil
            }
            let s = Shortcut(event: e)
            stop()
            message = commit(s)?.message
            return nil
        }
    }

    private func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        if recording { HotKeyCenter.shared.resume() }
        recording = false
    }
}

/// A small capsule button for row actions.
struct RowButton: View {
    let title: String
    var role: ButtonRole?
    let action: () -> Void

    init(_ title: String, role: ButtonRole? = nil, action: @escaping () -> Void) {
        self.title = title
        self.role = role
        self.action = action
    }

    var body: some View {
        Button(title, role: role, action: action).buttonStyle(.bordered).controlSize(.small)
    }
}

extension ContainerValues {
    /// A Settings row's id (search target), read back by `SettingsSection`.
    @Entry var settingsRowID: String? = nil
}
