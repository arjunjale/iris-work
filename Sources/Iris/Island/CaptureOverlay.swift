import AppKit
import CoreGraphics

/// The selection overlay (I-111): one borderless panel per display, showing that display
/// FROZEN (captured the moment the shortcut was pressed, Iris left out), dimmed outside the
/// selection. Flat: solid dim, 1 pt white edge, a black size readout, a square loupe with a
/// crisp border and the centre pixel outlined in gold. No blur, no glow.
///
///   area / scrolling: drag a rectangle (live size in pixels), or click to take the window under
///                     the pointer; ⇧ keeps the shape, Space (held) moves it, Esc cancels.
///   window:           hover lights the window, click takes it (Iris's own windows included).
@MainActor
final class CaptureOverlay {
    enum Pick: Equatable {
        /// A rectangle (display-local points, top-left) on the display with this id.
        case rect(CGDirectDisplayID, CGRect)
        case window(CGWindowID)
        case cancelled
    }

    struct Frozen {
        let displayID: CGDirectDisplayID
        let screen: NSScreen
        /// The display without Iris, at its native pixels.
        let image: CGImage
    }

    private var panels: [OverlayPanel] = []
    private var continuation: CheckedContinuation<Pick, Never>?
    private var keyMonitor: Any?
    static private(set) var current: CaptureOverlay?

    /// Shows the overlay on every frozen display; returns what was picked.
    static func pick(mode: CaptureMode, frozen: [Frozen]) async -> Pick {
        let o = CaptureOverlay()
        current = o
        defer { current = nil }
        return await withCheckedContinuation { c in
            o.continuation = c
            o.show(mode: mode, frozen: frozen)
        }
    }

    /// Esc from a test hook (or a second press of the shortcut).
    static func cancelCurrent() { current?.finish(.cancelled) }

    var windowNumbers: [Int] { panels.map(\.windowNumber) }

    private func show(mode: CaptureMode, frozen: [Frozen]) {
        let mine = Set(panels.map { CGWindowID($0.windowNumber) })
        let all = CaptureEngine.windows(includeIris: mode == .window, excluding: mine)
        let pointer = NSEvent.mouseLocation
        for f in frozen {
            let p = OverlayPanel(level: .screenSaver)
            p.acceptsMouseMovedEvents = true
            p.ignoresMouseEvents = false
            p.sharingType = .none // never in anyone's recording either
            p.setFrame(f.screen.frame, display: false)
            let origin = f.screen.cgFrame.origin
            let windows = all.filter { mode == .window || !$0.isIris }
                .map { CaptureEngine.WindowRef(id: $0.id, frame: CaptureGeometry.local($0.frame, displayOrigin: origin), pid: $0.pid, isIris: $0.isIris) }
                .filter { $0.frame.intersects(CGRect(origin: .zero, size: f.screen.frame.size)) }
            let view = CaptureOverlayView(frame: NSRect(origin: .zero, size: f.screen.frame.size), image: f.image, mode: mode,
                                          windows: windows)
            view.onPick = { [weak self] pick in
                switch pick {
                case .rect(let r): self?.finish(.rect(f.displayID, r))
                case .window(let id): self?.finish(.window(id))
                case .cancel: self?.finish(.cancelled)
                }
            }
            p.contentView = view
            panels.append(p)
            p.orderFrontRegardless()
            if NSMouseInRect(pointer, f.screen.frame, false) {
                p.makeKey()
                p.makeFirstResponder(view)
                view.pointerMoved(to: view.convert(p.mouseLocationOutsideOfEventStream, from: nil))
            }
        }
        NSCursor.crosshair.push()
        // Esc reaches whichever panel is key; this catches it if none took the keyboard yet.
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            if e.keyCode == 53 { self?.finish(.cancelled); return nil }
            return e
        }
        DebugLog.write("capture: overlay \(mode.rawValue) on \(frozen.count) display(s), windows \(panels.map(\.windowNumber))")
    }

    private func finish(_ pick: Pick) {
        guard let c = continuation else { return }
        continuation = nil
        NSCursor.pop()
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        for p in panels {
            if p.isKeyWindow { p.resignKey() }
            p.orderOut(nil)
        }
        panels = []
        c.resume(returning: pick)
    }
}

/// One display's overlay. Flipped (top-left origin, like `CaptureSelection`).
final class CaptureOverlayView: NSView {
    enum ViewPick { case rect(CGRect), window(CGWindowID), cancel }

    let image: CGImage
    let mode: CaptureMode
    /// Display-local frames, front to back.
    let windows: [CaptureEngine.WindowRef]
    var onPick: (ViewPick) -> Void = { _ in }

    private lazy var nsImage = NSImage(cgImage: image, size: bounds.size)
    /// Pixels per point of the frozen image.
    var scale: CGFloat { bounds.width > 0 ? CGFloat(image.width) / bounds.width : 2 }

    private(set) var selection: CaptureSelection?
    private(set) var pointer: CGPoint?
    private(set) var hovered: CaptureEngine.WindowRef?
    private var spaceDown = false
    private var lastDrag: CGPoint?

    static let loupeSize: CGFloat = 132
    static let loupePixels = 15

    init(frame: NSRect, image: CGImage, mode: CaptureMode, windows: [CaptureEngine.WindowRef]) {
        self.image = image
        self.mode = mode
        self.windows = windows
        super.init(frame: frame)
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .cursorUpdate, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    override func cursorUpdate(with event: NSEvent) { NSCursor.crosshair.set() }
    override func mouseEntered(with event: NSEvent) { window?.makeKey(); NSCursor.crosshair.set() }
    override func mouseExited(with event: NSEvent) { pointer = nil; hovered = nil; needsDisplay = true }

    /// Test hooks and the renderer: put the pointer / a selection somewhere without events.
    func pointerMoved(to p: CGPoint) {
        pointer = p
        if selection == nil { hovered = CaptureGeometry.window(at: p, in: windows.map(\.frame)).flatMap { r in windows.first { $0.frame == r } } }
        needsDisplay = true
    }

    func setSelection(_ s: CaptureSelection?) { selection = s; needsDisplay = true }

    private func point(_ e: NSEvent) -> CGPoint { convert(e.locationInWindow, from: nil) }

    override func mouseMoved(with event: NSEvent) {
        NSCursor.crosshair.set()
        pointerMoved(to: point(event))
    }

    override func mouseDown(with event: NSEvent) {
        let p = point(event)
        pointer = p
        if mode != .window {
            var s = CaptureSelection(at: p)
            if event.modifierFlags.contains(.shift) { s.aspect = 1 }
            selection = s
        }
        lastDrag = p
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        let p = point(event)
        pointer = p
        guard var s = selection else { return }
        if spaceDown, let last = lastDrag {
            s.move(by: CGVector(dx: p.x - last.x, dy: p.y - last.y), within: bounds)
        } else {
            s.current = CGPoint(x: min(max(p.x, 0), bounds.width), y: min(max(p.y, 0), bounds.height))
        }
        selection = s
        lastDrag = p
        hovered = nil
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        let p = point(event)
        if mode == .window {
            if let w = windows.first(where: { $0.frame.contains(p) }) { onPick(.window(w.id)) }
            return
        }
        guard let s = selection else { return }
        if s.isClick {
            // A click takes the window under the pointer (as an area: what's on screen there).
            if let w = CaptureGeometry.window(at: p, in: windows.map(\.frame)), let r = w.intersection(bounds).nilIfEmpty {
                onPick(.rect(r)); return
            }
            selection = nil
            needsDisplay = true
            return
        }
        if let r = s.finalRect(in: bounds) { onPick(.rect(r)) } else { selection = nil; needsDisplay = true }
    }

    override func rightMouseDown(with event: NSEvent) { onPick(.cancel) }

    override func keyDown(with event: NSEvent) {
        switch Int(event.keyCode) {
        case 53: onPick(.cancel)                                       // Esc
        case 49: if !event.isARepeat { spaceDown = true }              // Space: move
        case 36, 76: if let r = selection?.finalRect(in: bounds) { onPick(.rect(r)) } // Return
        default: super.keyDown(with: event)
        }
    }

    override func keyUp(with event: NSEvent) {
        if event.keyCode == 49 { spaceDown = false }
    }

    override func flagsChanged(with event: NSEvent) {
        guard var s = selection else { return }
        if event.modifierFlags.contains(.shift) { if s.aspect == nil { s.lockAspect() } } else { s.unlockAspect() }
        selection = s
        needsDisplay = true
    }

    // MARK: Drawing

    static let dim = NSColor.black.withAlphaComponent(0.42)
    static let gold = NSColor(srgbRed: 0.96, green: 0.74, blue: 0.38, alpha: 1)

    override func draw(_ dirtyRect: NSRect) {
        nsImage.draw(in: bounds, from: .zero, operation: .copy, fraction: 1, respectFlipped: true, hints: [.interpolation: NSNumber(value: NSImageInterpolation.none.rawValue)])
        let sel = selection.map(\.rect)
        let hole: CGRect? = sel.flatMap { $0.width >= 1 || $0.height >= 1 ? $0 : nil } ?? hovered?.frame
        // Dim everything but the hole.
        let dim = NSBezierPath(rect: bounds)
        if let hole { dim.append(NSBezierPath(rect: hole)); dim.windingRule = .evenOdd }
        Self.dim.setFill()
        dim.fill()

        if let r = sel, r.width >= 1 || r.height >= 1 {
            NSColor.white.setStroke()
            let edge = NSBezierPath(rect: r.insetBy(dx: -0.5, dy: -0.5))
            edge.lineWidth = 1
            edge.stroke()
            drawReadout(for: r)
        } else if let w = hovered {
            Self.gold.setStroke()
            let edge = NSBezierPath(rect: w.frame.insetBy(dx: 1, dy: 1))
            edge.lineWidth = 2
            edge.stroke()
            drawReadout(for: w.frame)
        }
        if let p = pointer, mode != .window {
            if selection == nil { drawCrosshair(p) }
            drawLoupe(at: p)
        }
        drawHint()
    }

    private func drawCrosshair(_ p: CGPoint) {
        NSColor.white.withAlphaComponent(0.55).setFill()
        NSRect(x: 0, y: p.y.rounded(.down), width: bounds.width, height: 1).fill()
        NSRect(x: p.x.rounded(.down), y: 0, width: 1, height: bounds.height).fill()
    }

    private func pill(_ text: String, at origin: CGPoint? = nil, centeredX: CGFloat? = nil, y: CGFloat = 0, size: CGFloat = 12) -> CGRect {
        let a = NSAttributedString(string: text, attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: size, weight: .semibold), .foregroundColor: NSColor.white,
        ])
        let ts = a.size()
        let box = CGSize(width: ts.width + 16, height: ts.height + 8)
        let o = origin ?? CGPoint(x: (centeredX ?? 0) - box.width / 2, y: y)
        let r = CGRect(origin: o, size: box)
        NSColor.black.setFill()
        NSBezierPath(roundedRect: r, xRadius: 6, yRadius: 6).fill()
        NSColor.white.withAlphaComponent(0.18).setStroke()
        let edge = NSBezierPath(roundedRect: r.insetBy(dx: 0.5, dy: 0.5), xRadius: 6, yRadius: 6)
        edge.lineWidth = 1
        edge.stroke()
        a.draw(at: CGPoint(x: r.minX + 8, y: r.minY + 4))
        return r
    }

    private func drawReadout(for r: CGRect) {
        let text = CaptureGeometry.readout(r, scale: scale)
        let a = NSAttributedString(string: text, attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold)])
        let size = CGSize(width: a.size().width + 16, height: a.size().height + 8)
        _ = pill(text, at: CaptureGeometry.readoutOrigin(for: r, size: size, bounds: bounds))
    }

    private func drawLoupe(at p: CGPoint) {
        let n = Self.loupePixels
        let src = CaptureGeometry.loupeSource(at: p, scale: scale, pixels: n, imageSize: CGSize(width: image.width, height: image.height))
        guard let crop = image.cropping(to: src) else { return }
        let frame = CaptureGeometry.loupeFrame(at: p, size: Self.loupeSize, bounds: bounds)
        let path = NSBezierPath(roundedRect: frame, xRadius: 10, yRadius: 10)
        NSGraphicsContext.saveGraphicsState()
        path.addClip()
        NSColor.black.setFill()
        frame.fill()
        let ctx = NSGraphicsContext.current
        ctx?.imageInterpolation = .none
        NSImage(cgImage: crop, size: frame.size).draw(in: frame, from: .zero, operation: .copy, fraction: 1, respectFlipped: true,
                                                    hints: [.interpolation: NSNumber(value: NSImageInterpolation.none.rawValue)])
        // The pixel under the pointer, outlined in gold.
        let cell = frame.width / CGFloat(n)
        let cx = (p.x * scale).rounded(.down) - src.minX, cy = (p.y * scale).rounded(.down) - src.minY
        Self.gold.setStroke()
        let c = NSBezierPath(rect: CGRect(x: frame.minX + cx * cell, y: frame.minY + cy * cell, width: cell, height: cell))
        c.lineWidth = 1.5
        c.stroke()
        // Coordinates in pixels, on a black bar.
        let label = NSAttributedString(string: "\(Int((p.x * scale).rounded(.down))), \(Int((p.y * scale).rounded(.down)))", attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .medium), .foregroundColor: NSColor.white,
        ])
        let bar = CGRect(x: frame.minX, y: frame.maxY - 18, width: frame.width, height: 18)
        NSColor.black.setFill()
        bar.fill()
        label.draw(at: CGPoint(x: bar.midX - label.size().width / 2, y: bar.minY + 2))
        NSGraphicsContext.restoreGraphicsState()
        NSColor.white.withAlphaComponent(0.9).setStroke()
        let edge = NSBezierPath(roundedRect: frame.insetBy(dx: 0.5, dy: 0.5), xRadius: 10, yRadius: 10)
        edge.lineWidth = 1
        edge.stroke()
    }

    private func drawHint() {
        let text: String = switch mode {
        case .window: "Click a window  ·  Esc cancels"
        case .scrolling: "Drag the area to scroll and stitch (beta)  ·  Esc cancels"
        default: "Drag, or click a window  ·  ⇧ keeps the shape  ·  Space moves  ·  Esc cancels"
        }
        // Under the menu bar band, centred.
        let top = max(NSStatusBar.system.thickness + 14, (window?.screen?.safeAreaInsets.top ?? 0) + 14)
        _ = pill(text, centeredX: bounds.midX, y: top)
    }
}

extension CGRect {
    var nilIfEmpty: CGRect? { isNull || isEmpty ? nil : self }
}
