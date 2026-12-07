import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The result card (I-112): a compact black card under the island, not a window. Thumbnail
/// (drag it out; click for Markup) and one row of actions. Leaves after
/// `capture.cardSeconds` untouched (the pointer over it holds it). It never takes the keyboard
/// by itself; once clicked: ⌘C copy, ⌘S save, ⌘Z undo (deletes the capture), Esc close.
@MainActor
final class CaptureCardController {
    enum Content { case result(CaptureResult), permission, error(String) }

    @MainActor @Observable
    final class Model {
        var content: Content?
        var hovering = false
        var showText = true
    }

    let model = Model()
    private lazy var panel: OverlayPanel = makePanel()
    private var timer: Timer?
    private var keyMonitor: Any?
    private var seconds: Double = 8

    static let width: CGFloat = 680
    static let topInset: CGFloat = 56

    var result: CaptureResult? { if case .result(let r) = model.content { r } else { nil } }
    var isShown: Bool { panel.isVisible }
    var windowNumber: Int? { panel.isVisible ? panel.windowNumber : nil }
    var panelForTests: NSPanel { panel }

    private func makePanel() -> OverlayPanel {
        let p = OverlayPanel(level: .popUpMenu)
        p.appearance = NSAppearance(named: .darkAqua)
        p.host(CaptureCardView(card: self, model: model))
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            guard let self, e.window === self.panel else { return e }
            return self.handleKey(e) ? nil : e
        }
        return p
    }

    func show(_ r: CaptureResult, settings s: CaptureSettings) {
        model.showText = s.showText
        seconds = s.cardSeconds
        present(.result(r))
        DebugLog.write("capture: card for \(r.mode.rawValue) \(r.pixelSize)")
    }

    func showPermission() { seconds = 0; present(.permission) }
    func showError(_ m: String) { seconds = 6; present(.error(m)) }

    private func present(_ c: Content) {
        model.content = c
        guard let screen = NSScreen.islandScreen else { return }
        layout(on: screen)
        if !panel.isVisible {
            panel.alphaValue = 0
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { ctx in ctx.duration = 0.14; panel.animator().alphaValue = 1 }
        }
        restartTimer()
    }

    /// Height follows what's on the card (text and codes add rows).
    func layout(on target: NSScreen? = nil) {
        guard let screen = target ?? NSScreen.islandScreen else { return }
        var h: CGFloat = 128
        switch model.content {
        case .result(let r):
            if model.showText, r.text != nil { h += 146 }
            if let c = r.codes, !c.isEmpty { h += CGFloat(min(c.count, 3)) * 34 + 6 }
        case .permission: h = 132
        case .error: h = 92
        case nil: break
        }
        let midX = screen.islandRect?.midX ?? screen.frame.midX
        let f = NSRect(x: (midX - Self.width / 2).rounded(), y: screen.frame.maxY - Self.topInset - h, width: Self.width, height: h)
        if panel.frame != f { panel.setFrame(f, display: true) }
    }

    func close(animated: Bool = true) {
        timer?.invalidate(); timer = nil
        guard panel.isVisible else { model.content = nil; return }
        if panel.isKeyWindow { panel.resignKey() }
        if animated {
            NSAnimationContext.runAnimationGroup({ c in c.duration = 0.12; panel.animator().alphaValue = 0 }) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.panel.alphaValue < 0.01 else { return }
                    self.panel.orderOut(nil)
                    self.model.content = nil
                }
            }
        } else {
            panel.orderOut(nil)
            model.content = nil
        }
    }

    // MARK: Timer (held while hovered or busy)

    func restartTimer() {
        timer?.invalidate(); timer = nil
        guard seconds > 0 else { return }
        let t = Timer(timeInterval: seconds, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.model.hovering || self.result?.busy != nil || self.panel.isKeyWindow || AirDrop.shared.isPresenting {
                    self.restartTimer()
                } else {
                    self.close()
                }
            }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    // MARK: Actions

    enum Action: String, CaseIterable {
        case copy, save, shelf, markup, text, qr, airdrop, undo, close

        var title: String {
            switch self {
            case .copy: "Copy"
            case .save: "Save"
            case .shelf: "Shelf"
            case .markup: "Markup"
            case .text: "Text"
            case .qr: "QR"
            case .airdrop: "AirDrop"
            case .undo: "Undo"
            case .close: "Close"
            }
        }

        var symbol: String {
            switch self {
            case .copy: "doc.on.doc"
            case .save: "square.and.arrow.down"
            case .shelf: "tray.and.arrow.down"
            case .markup: "pencil.tip.crop.circle"
            case .text: "text.viewfinder"
            case .qr: "qrcode.viewfinder"
            case .airdrop: "wave.3.up.circle"
            case .undo: "arrow.uturn.backward"
            case .close: "xmark"
            }
        }

        var help: String {
            switch self {
            case .copy: "Copy the picture (⌘C)"
            case .save: "Save to the capture folder (⌘S)"
            case .shelf: "Put it on the Shelf"
            case .markup: "Arrows, boxes, text, steps, pixelate, crop"
            case .text: "Read the text in it (on this Mac) and copy it"
            case .qr: "Read QR codes and barcodes"
            case .airdrop: "AirDrop it"
            case .undo: "Delete this capture (⌘Z)"
            case .close: "Close (Esc)"
            }
        }

        static let row: [Action] = [.copy, .save, .shelf, .markup, .text, .qr, .airdrop]
    }

    func perform(_ a: Action) {
        let center = CaptureCenter.shared
        guard let r = result else { if a == .close { close() }; return }
        switch a {
        case .copy: center.copy(r)
        case .save: center.save(r)
        case .shelf: center.shelve(r)
        case .markup: CaptureMarkupController.open(r)
        case .text: Task { await center.readText(r, show: model.showText); layout() }
        case .qr: Task { await center.readCodes(r); layout() }
        case .airdrop:
            AirDrop.shared.anchor = panel
            AirDrop.shared.onEnd = { [weak r] o in if case .failed(let why) = o { r?.message = why } }
            if !AirDrop.shared.send(AirDrop.items(files: [r.savedURL ?? r.file])) { r.message = "AirDrop isn't available" }
        case .undo: center.undo(r)
        case .close: close()
        }
        DebugLog.write("capture: card \(a.rawValue)")
        restartTimer()
    }

    private func handleKey(_ e: NSEvent) -> Bool {
        let cmd = e.modifierFlags.contains(.command)
        switch (cmd, e.charactersIgnoringModifiers?.lowercased()) {
        case (true, "c"): perform(.copy); return true
        case (true, "s"): perform(.save); return true
        case (true, "z"): perform(.undo); return true
        default: break
        }
        if e.keyCode == 53 { close(); return true }
        return false
    }

    func openSettings() { Permissions.shared.openSettings(.screenRecording); close() }
}

// MARK: - View

struct CaptureCardView: View {
    let card: CaptureCardController
    @Bindable var model: CaptureCardController.Model

    var body: some View {
        Group {
            switch model.content {
            case .result(let r): ResultBody(card: card, r: r, showText: model.showText)
            case .permission: permission
            case .error(let m): message(m)
            case nil: Color.clear
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Color.black))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 1))
        .onHover { model.hovering = $0 }
        .environment(\.colorScheme, .dark)
    }

    private var permission: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "rectangle.dashed.badge.record").font(.system(size: 20, weight: .semibold))
                .foregroundStyle(Theme.gold).frame(width: 30)
            VStack(alignment: .leading, spacing: 6) {
                Text("Iris needs Screen Recording to capture").font(.system(size: 14, weight: .semibold)).foregroundStyle(.white)
                Text("System Settings › Privacy & Security › Screen & System Audio Recording: turn Iris on, then capture again. Iris won't ask again.")
                    .font(.system(size: 12)).foregroundStyle(Theme.secondary).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    Button("Open Settings") { card.openSettings() }.buttonStyle(FlatCapsuleButton(prominent: true))
                    Button("Not now") { card.close() }.buttonStyle(FlatCapsuleButton())
                }
            }
            Spacer(minLength: 0)
        }
    }

    private func message(_ m: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 16, weight: .semibold)).foregroundStyle(Theme.overdue)
            Text(m).font(.system(size: 12.5)).foregroundStyle(.white).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            CardIconButton(symbol: "xmark", help: "Close") { card.close() }
        }
    }
}

private struct ResultBody: View {
    let card: CaptureCardController
    let r: CaptureResult
    let showText: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 14) {
                thumbnail
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Image(systemName: r.mode.symbol).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.gold)
                        Text(r.mode.title).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(.white)
                        Text(r.pixelSize).font(.system(size: 12, weight: .medium)).monospacedDigit().foregroundStyle(Theme.tertiary)
                        if r.mode.isBeta { Text("BETA").font(.system(size: 9.5, weight: .bold)).foregroundStyle(Theme.gold) }
                        Spacer(minLength: 0)
                        CardIconButton(symbol: "arrow.uturn.backward", help: CaptureCardController.Action.undo.help) { card.perform(.undo) }
                        CardIconButton(symbol: "xmark", help: "Close (Esc)") { card.perform(.close) }
                    }
                    Text(r.busy ?? r.message ?? "Drag the picture anywhere. Click it for Markup.")
                        .font(.system(size: 11.5, weight: .medium)).foregroundStyle(r.busy != nil ? Theme.gold : Theme.secondary)
                        .lineLimit(1)
                    actions
                }
            }
            if showText, let t = r.text { textBox(t) }
            if let codes = r.codes, !codes.isEmpty { codeRows(codes) }
        }
    }

    private var thumbnail: some View {
        let box = CGSize(width: 150, height: 100)
        let fit = CaptureGeometry.fit(CGSize(width: r.image.width, height: r.image.height), in: box)
        // A tall scrolling capture shows its top, full width (fitting it whole leaves a sliver).
        let tall = r.image.height > r.image.width * 2
        return ZStack(alignment: .top) {
            RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.white.opacity(0.06))
            if tall {
                Image(decorative: r.image, scale: 1).resizable().interpolation(.high).aspectRatio(contentMode: .fill)
                    .frame(width: box.width - 8, height: box.height - 8, alignment: .top)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .padding(.top, 4)
            } else {
                Image(decorative: r.image, scale: 1).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
                    .frame(width: max(fit.width, 8), height: max(fit.height, 8))
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .frame(maxHeight: .infinity)
            }
        }
        .frame(width: box.width, height: box.height)
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 1))
        .contentShape(Rectangle())
        .onTapGesture { card.perform(.markup) }
        .onDrag { NSItemProvider(contentsOf: r.savedURL ?? r.file) ?? NSItemProvider() }
        .help("Drag it into any app · click for Markup")
        .accessibilityLabel("Capture, \(r.pixelSize). Drag to share, or open Markup.")
    }

    private var actions: some View {
        HStack(spacing: 5) {
            ForEach(CaptureCardController.Action.row, id: \.self) { a in
                CardActionButton(action: a, done: done(a)) { card.perform(a) }
            }
        }
    }

    private func done(_ a: CaptureCardController.Action) -> Bool {
        switch a {
        case .copy: r.copied
        case .save: r.savedURL != nil
        case .shelf: r.shelfItemId != nil
        case .text: r.text != nil
        case .qr: r.codes != nil
        default: false
        }
    }

    private func textBox(_ t: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Text").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.tertiary)
                Spacer()
                Button("Copy") { IrisPasteboard.copy(t); r.message = "Text copied" }.buttonStyle(FlatCapsuleButton())
            }
            ScrollView {
                Text(t).font(.system(size: 12)).foregroundStyle(.white).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: 88)
            .padding(8)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.white.opacity(0.06)))
        }
    }

    private func codeRows(_ codes: [String]) -> some View {
        VStack(spacing: 6) {
            ForEach(Array(codes.prefix(3).enumerated()), id: \.offset) { _, c in
                HStack(spacing: 8) {
                    Image(systemName: "qrcode").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.gold)
                    Text(c).font(.system(size: 12)).foregroundStyle(.white).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 4)
                    if let u = CaptureVision.openableURL(c) {
                        Button("Open") { NSWorkspace.shared.open(u) }.buttonStyle(FlatCapsuleButton(prominent: true))
                    }
                    Button("Copy") { IrisPasteboard.copy(c); r.message = "Copied" }.buttonStyle(FlatCapsuleButton())
                }
                .frame(height: 28)
            }
        }
    }
}

private struct CardActionButton: View {
    let action: CaptureCardController.Action
    let done: Bool
    let run: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: run) {
            VStack(spacing: 3) {
                Image(systemName: done ? "checkmark" : action.symbol).font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(done ? Theme.gold : .white).frame(height: 16)
                Text(action.title).font(.system(size: 10, weight: .medium)).foregroundStyle(Theme.secondary).lineLimit(1)
            }
            .frame(width: 44, height: 40)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(hover ? Theme.hover : Theme.raised))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .help(action.help)
        .accessibilityLabel(action.help)
    }
}

private struct CardIconButton: View {
    let symbol: String
    let help: String
    let run: () -> Void

    var body: some View {
        Button(action: run) {
            Image(systemName: symbol).font(.system(size: 11, weight: .bold)).foregroundStyle(Theme.secondary)
                .frame(width: 22, height: 22)
                .background(Circle().fill(Theme.raised))
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
    }
}
