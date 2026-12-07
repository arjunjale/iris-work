import AppKit
import SwiftUI

/// The markup editor (I-115): a small dark window, flat. Arrow, rectangle, ellipse, line, text,
/// highlighter, numbered steps, pixelate (true blocks), crop; a flat palette; undo / redo;
/// ⌘S saves over the capture (it's Iris's own file, and its saved copy follows), ⌘C copies.
/// Keys: A R O L T H N P C pick tools, ⌘Z / ⌘⇧Z, Esc closes (asks first if there are changes).
@MainActor
final class CaptureMarkupController: NSObject, NSWindowDelegate {
    static private(set) var current: CaptureMarkupController?

    let result: CaptureResult
    let base: CGImage
    let model: MarkupModel
    let ui = MarkupUI()
    private var window: NSWindow!
    private var keyMonitor: Any?

    var windowNumber: Int { window.windowNumber }
    var nsWindow: NSWindow { window }

    static func open(_ r: CaptureResult) {
        if let c = current, c.result === r { c.window.makeKeyAndOrderFront(nil); NSApp.activate(); return }
        current?.window.close()
        let c = CaptureMarkupController(r)
        current = c
        c.show()
    }

    private init(_ r: CaptureResult) {
        result = r
        base = r.image
        model = MarkupModel(imageSize: CGSize(width: r.image.width, height: r.image.height))
        super.init()
        ui.baseLayer = base
    }

    private func show() {
        let screen = NSScreen.islandScreen ?? NSScreen.main
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        // The picture at up to 1:1 points (pixels ÷ the display's scale), inside 80 % of the screen.
        let scale = screen?.backingScaleFactor ?? 2
        let natural = CGSize(width: CGFloat(base.width) / scale, height: CGFloat(base.height) / scale + MarkupEditorView.chrome)
        let maxSize = CGSize(width: visible.width * 0.8, height: visible.height * 0.8)
        let w = min(max(natural.width + 32, 720), maxSize.width), h = min(max(natural.height + 32, 460), maxSize.height)
        window = NSWindow(contentRect: NSRect(x: visible.midX - w / 2, y: visible.midY - h / 2, width: w, height: h),
                          styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView],
                          backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.titlebarAppearsTransparent = true
        window.title = "Markup — \(result.file.deletingPathExtension().lastPathComponent)"
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = .black
        window.minSize = NSSize(width: 640, height: 400)
        window.delegate = self
        window.contentView = NSHostingView(rootView: MarkupEditorView(controller: self, model: model, ui: ui))
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            guard let self, e.window === self.window else { return e }
            return self.handleKey(e) ? nil : e
        }
        if CaptureCenter.shared.testMode {
            window.orderFrontRegardless() // tests never take the owner's focus
        } else {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate()
        }
        DebugLog.write("capture: markup open \(result.pixelSize)")
    }

    // MARK: Actions

    func rendered() -> CGImage? { MarkupRenderer.render(base: base, state: model.state) }

    func save() {
        guard let img = rendered() else { NSSound.beep(); return }
        do {
            let data = try CaptureFiles.encode(img, as: CaptureFormat(ext: result.file.pathExtension))
            try CaptureFiles.overwrite(result.file, with: data)
            CaptureCenter.shared.replaced(result, with: img, data: data)
            model.markSaved()
            ui.status = "Saved"
            DebugLog.write("capture: markup saved (\(model.items.count) items, crop \(model.crop != nil))")
        } catch {
            ui.status = PlainError.describe(error)
        }
    }

    func copyImage() {
        guard let img = rendered() else { return }
        if CaptureCenter.shared.testMode {
            let pb = NSPasteboard(name: .init("com.example.iris.work.test.capture"))
            pb.clearContents()
            pb.writeObjects([NSImage(cgImage: img, size: .zero)])
        } else {
            CaptureFiles.copyToPasteboard(image: img, file: nil)
        }
        ui.status = "Copied"
    }

    func refreshBase() { ui.baseLayer = MarkupRenderer.baseLayer(base, items: model.items) }

    private func handleKey(_ e: NSEvent) -> Bool {
        if ui.editingText != nil { return false } // the text field has it
        let cmd = e.modifierFlags.contains(.command), shift = e.modifierFlags.contains(.shift)
        let ch = e.charactersIgnoringModifiers?.lowercased() ?? ""
        if cmd {
            switch ch {
            case "z": shift ? model.redo() : model.undo(); refreshBase(); return true
            case "s": save(); return true
            case "c": copyImage(); return true
            case "w": window.performClose(nil); return true
            default: return false
            }
        }
        if e.keyCode == 53 { window.performClose(nil); return true }
        if e.keyCode == 51, !e.isARepeat { // ⌫: the last annotation
            if let last = model.items.last { model.remove(last.id); refreshBase() }
            return true
        }
        if let c = ch.first, let t = MarkupTool.allCases.first(where: { $0.key == c }), e.modifierFlags.intersection([.control, .option]).isEmpty {
            model.tool = t
            return true
        }
        return false
    }

    func close() { window.close() }

    // MARK: NSWindowDelegate

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard model.isDirty, !CaptureCenter.shared.testMode else { return true }
        let a = NSAlert()
        a.messageText = "Save the markup over the capture?"
        a.informativeText = "Don't Save keeps the capture as it was."
        a.addButton(withTitle: "Save")
        a.addButton(withTitle: "Don't Save")
        a.addButton(withTitle: "Cancel")
        switch a.runModal() {
        case .alertFirstButtonReturn: save(); return true
        case .alertSecondButtonReturn: return true
        default: return false
        }
    }

    func windowWillClose(_ notification: Notification) {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        if Self.current === self { Self.current = nil }
        DebugLog.write("capture: markup closed")
    }
}

/// The editor's view state (not part of the document).
@MainActor @Observable
final class MarkupUI {
    var baseLayer: CGImage?
    var draft: MarkupItem?
    var cropDraft: CGRect?
    /// Where a text annotation is being typed (image pixels) and what.
    var editingText: CGPoint?
    var text = ""
    var status: String?
}

struct MarkupEditorView: View {
    let controller: CaptureMarkupController
    @Bindable var model: MarkupModel
    @Bindable var ui: MarkupUI
    @FocusState private var textFocused: Bool

    /// The toolbar's height plus the title bar.
    static let chrome: CGFloat = 92

    var body: some View {
        VStack(spacing: 0) {
            toolbar
                .padding(.horizontal, 14)
                .padding(.top, 30) // the title bar
                .frame(height: 74)
            Rectangle().fill(Theme.hairline).frame(height: 1)
            GeometryReader { geo in canvas(in: geo.size) }
                .padding(16)
            footer
        }
        .background(Color.black)
        .environment(\.colorScheme, .dark)
        .onChange(of: model.items.filter(\.isPixelate)) { controller.refreshBase() }
    }

    // MARK: Toolbar

    private var toolbar: some View {
        HStack(spacing: 4) {
            ForEach(MarkupTool.allCases) { t in
                Button { model.tool = t } label: {
                    Image(systemName: t.symbol).font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(model.tool == t ? Color.black : .white)
                        .frame(width: 30, height: 28)
                        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(model.tool == t ? Theme.gold : Theme.raised))
                }
                .buttonStyle(.plain)
                .help("\(t.title) (\(String(t.key).uppercased()))")
                .accessibilityLabel(t.title)
            }
            Rectangle().fill(Theme.hairline).frame(width: 1, height: 20).padding(.horizontal, 6)
            ForEach(MarkupColor.allCases) { c in
                Button { model.color = c } label: {
                    Circle().fill(c.color).frame(width: 16, height: 16)
                        .overlay(Circle().strokeBorder(Color.white.opacity(c == .black ? 0.4 : 0), lineWidth: 1))
                        .padding(3)
                        .overlay(Circle().strokeBorder(model.color == c ? Color.white : .clear, lineWidth: 1.5))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(c.rawValue)
            }
            Rectangle().fill(Theme.hairline).frame(width: 1, height: 20).padding(.horizontal, 6)
            ForEach(1...3, id: \.self) { w in
                Button { model.weight = w } label: {
                    Capsule().fill(model.weight == w ? Theme.gold : Color.white.opacity(0.7))
                        .frame(width: 16, height: CGFloat(w) * 2 + 1)
                        .frame(width: 26, height: 28)
                        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(model.weight == w ? Theme.raised : .clear))
                }
                .buttonStyle(.plain)
                .help(["Thin", "Medium", "Thick"][w - 1])
            }
            Spacer(minLength: 8)
            iconButton("arrow.uturn.backward", "Undo (⌘Z)", enabled: model.canUndo) { model.undo(); controller.refreshBase() }
            iconButton("arrow.uturn.forward", "Redo (⌘⇧Z)", enabled: model.canRedo) { model.redo(); controller.refreshBase() }
        }
    }

    private func iconButton(_ symbol: String, _ help: String, enabled: Bool, _ run: @escaping () -> Void) -> some View {
        Button(action: run) {
            Image(systemName: symbol).font(.system(size: 13, weight: .semibold)).foregroundStyle(enabled ? .white : Theme.tertiary)
                .frame(width: 30, height: 28)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Theme.raised))
        }
        .buttonStyle(.plain).disabled(!enabled).help(help)
    }

    private var footer: some View {
        HStack(spacing: 10) {
            Text(ui.status ?? hint).font(.system(size: 11.5, weight: .medium)).foregroundStyle(Theme.secondary).lineLimit(1)
            Spacer()
            if model.crop != nil { Button("Reset Crop") { model.setCrop(nil) }.buttonStyle(FlatCapsuleButton()) }
            Button("Copy") { controller.copyImage() }.buttonStyle(FlatCapsuleButton())
            Button("Save") { controller.save() }.buttonStyle(FlatCapsuleButton(prominent: true)).keyboardShortcut("s", modifiers: .command)
        }
        .padding(.horizontal, 16)
        .frame(height: 46)
    }

    private var hint: String {
        switch model.tool {
        case .text: "Click where the text goes, type, Return."
        case .step: "Click to place 1, 2, 3…"
        case .pixelate: "Drag over what nobody should read."
        case .crop: "Drag the part to keep."
        case .highlight: "Paint over it."
        default: "Drag to draw. ⌫ removes the last one."
        }
    }

    // MARK: Canvas

    private func canvas(in box: CGSize) -> some View {
        let size = model.imageSize
        let fitted = fitUp(size, box)
        let s = fitted.width / max(size.width, 1)
        return ZStack(alignment: .topLeading) {
            if let img = ui.baseLayer {
                Image(decorative: img, scale: 1).resizable().interpolation(s < 1 ? .high : .none)
                    .frame(width: fitted.width, height: fitted.height)
            }
            Canvas { ctx, _ in
                ctx.withCGContext { cg in
                    cg.scaleBy(x: s, y: s)
                    MarkupRenderer.draw(model.items.filter { !$0.isPixelate }, in: cg)
                    if let d = ui.draft {
                        if case .pixelate(let r) = d.shape {
                            cg.setStrokeColor(CGColor(gray: 1, alpha: 0.9)); cg.setLineWidth(1.5 / s)
                            cg.setLineDash(phase: 0, lengths: [6 / s, 4 / s]); cg.stroke(r)
                        } else {
                            MarkupRenderer.draw(d, in: cg)
                        }
                    }
                }
                // Crop: dim what goes.
                if let c = ui.cropDraft ?? model.crop {
                    let r = CGRect(x: c.minX * s, y: c.minY * s, width: c.width * s, height: c.height * s)
                    var p = Path(CGRect(origin: .zero, size: fitted))
                    p.addRect(r)
                    ctx.fill(p, with: .color(.black.opacity(0.6)), style: FillStyle(eoFill: true))
                    ctx.stroke(Path(r), with: .color(.white), lineWidth: 1)
                }
            }
            .frame(width: fitted.width, height: fitted.height)
            .allowsHitTesting(false)
            if let p = ui.editingText {
                TextField("Text", text: $ui.text)
                    .textFieldStyle(.plain)
                    .font(.system(size: max(12, textSize * s), weight: .bold))
                    .foregroundStyle(model.color.color)
                    .focused($textFocused)
                    .frame(width: max(160, fitted.width - p.x * s - 8), alignment: .leading)
                    .offset(x: p.x * s, y: p.y * s)
                    .onSubmit { commitText() }
                    .onAppear { textFocused = true }
                    .onExitCommand { ui.editingText = nil; ui.text = "" }
            }
        }
        .frame(width: fitted.width, height: fitted.height)
        .contentShape(Rectangle())
        .gesture(drag(scale: s))
        .overlay(Rectangle().strokeBorder(Theme.hairline, lineWidth: 1))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// Fits the image inside the box (never larger than its pixels).
    private func fitUp(_ size: CGSize, _ box: CGSize) -> CGSize {
        let k = min(box.width / max(size.width, 1), box.height / max(size.height, 1), 1)
        return CGSize(width: (size.width * k).rounded(.down), height: (size.height * k).rounded(.down))
    }

    private var textSize: CGFloat { max(18, model.strokeWidth * 5) }

    private func drag(scale s: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { g in
                let a = CGPoint(x: g.startLocation.x / s, y: g.startLocation.y / s)
                let b = CGPoint(x: g.location.x / s, y: g.location.y / s)
                update(from: a, to: b)
            }
            .onEnded { g in
                let a = CGPoint(x: g.startLocation.x / s, y: g.startLocation.y / s)
                let b = CGPoint(x: g.location.x / s, y: g.location.y / s)
                end(from: a, to: b)
            }
    }

    private func item(_ shape: MarkupItem.Shape) -> MarkupItem {
        MarkupItem(shape: shape, color: model.color, width: model.strokeWidth)
    }

    private func update(from a: CGPoint, to b: CGPoint) {
        if ui.editingText != nil { commitText() }
        ui.status = nil
        let r = CaptureSelection.rect(from: a, to: b, aspect: nil)
        switch model.tool {
        case .arrow: ui.draft = item(.arrow(a, b))
        case .line: ui.draft = item(.line(a, b))
        case .rect: ui.draft = item(.rect(r))
        case .ellipse: ui.draft = item(.ellipse(r))
        case .pixelate: ui.draft = item(.pixelate(r))
        case .highlight:
            if case .highlight(var pts) = ui.draft?.shape {
                if let last = pts.last, hypot(last.x - b.x, last.y - b.y) > 2 { pts.append(b) }
                ui.draft = item(.highlight(pts))
            } else {
                ui.draft = item(.highlight([a, b]))
            }
        case .crop: ui.cropDraft = r
        case .text, .step: break
        }
    }

    private func end(from a: CGPoint, to b: CGPoint) {
        defer { ui.draft = nil; ui.cropDraft = nil }
        let moved = hypot(b.x - a.x, b.y - a.y) >= 3
        switch model.tool {
        case .step: model.add(item(.step(b, model.nextStep)))
        case .text:
            ui.text = ""
            ui.editingText = b
        case .crop: if moved { model.setCrop(CaptureSelection.rect(from: a, to: b, aspect: nil)) }
        default:
            if moved || model.tool == .highlight, var d = ui.draft {
                d.id = UUID()
                model.add(d)
            }
        }
    }

    private func commitText() {
        defer { ui.editingText = nil; ui.text = "" }
        guard let p = ui.editingText, !ui.text.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        model.add(item(.text(p, ui.text, textSize)))
    }
}
