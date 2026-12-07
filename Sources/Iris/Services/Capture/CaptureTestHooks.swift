import AppKit
import ScreenCaptureKit

/// `iris-ctl capture-…` (TESTING.md; all privileged: IrisControl.accept checks the token, S-A1).
/// None of these ever asks for Screen Recording. Screen hooks capture only the rectangle /
/// window they're given: point them at a synthetic test window, never the owner's content.
///
///   capture-state                          one `capture:` line (permission, card, windows, latest)
///   capture-test on [dir] | off            test mode: no general clipboard, no auto save/Shelf; Save → dir
///   capture-demo <iris-test-*.png> [mode]  a file as if it were a capture (no screen): the card
///   capture-rect <x> <y> <w> <h>           a live capture of that global rect (points, top-left), Iris excluded
///   capture-window <window id>             a live capture of one window
///   capture-scroll <x> <y> <w> <h> [auto|manual]   scrolling capture of that rect (Esc / Done stop it)
///   capture-card <copy|save|shelf|markup|text|qr|airdrop-cancel|undo|close>
///   capture-markup-add <tool> <x0> <y0> <x1> <y1> [color] [text…]   (image pixels)
///   capture-markup-undo | -redo | -save | -close
///   capture-snapshot card|markup <new.png> the window's own pixels (no Screen Recording needed)
///   capture-overlay-render <in.png> <new.png> [area|window]  the overlay drawn offscreen over a picture
@MainActor
enum CaptureTestHooks {
    private static var installed = false
    static let prefix = "iris-test-"

    static func install() {
        guard !installed else { return }
        installed = true
        DistributedNotificationCenter.default().addObserver(forName: IrisControl.name, object: nil, queue: .main) { note in
            MainActor.assumeIsolated {
                guard let cmd = note.object as? String, cmd.hasPrefix("capture-"),
                      let (command, args) = IrisControl.accept(note) else { return }
                handle(command, args)
            }
        }
    }

    private static func handle(_ command: String, _ args: [String]) {
        let c = CaptureCenter.shared
        switch command {
        case "capture-state": DebugLog.write(c.stateLine())
        case "capture-test":
            c.testMode = args.first == "on"
            c.testSaveFolder = c.testMode ? args.dropFirst().first.map { URL(fileURLWithPath: $0, isDirectory: true) } : nil
            DebugLog.write("capture: test mode \(c.testMode)")
        case "capture-demo":
            guard c.testMode, let path = args.first, isTestFile(path), let img = CaptureFiles.load(URL(fileURLWithPath: path)) else {
                DebugLog.write("capture: demo refused (test mode on + an iris-test-* image)"); return
            }
            let mode = args.dropFirst().first.flatMap(CaptureMode.init(rawValue:)) ?? .area
            var s = c.settings()
            s.cardSeconds = 0
            Task { await c.finish(img, mode: mode, settings: s, scale: 2) }
        case "capture-rect", "capture-scroll":
            guard c.testMode, args.count >= 4, let n = Optional(args.prefix(4).compactMap(Double.init)), n.count == 4 else {
                DebugLog.write("capture: \(command) refused (test mode + x y w h)"); return
            }
            let rect = CGRect(x: n[0], y: n[1], width: n[2], height: n[3])
            Task { await live(rect: rect, scroll: command == "capture-scroll", auto: args.dropFirst(4).first != "manual") }
        case "capture-window":
            guard c.testMode, let id = args.first.flatMap(UInt32.init) else { DebugLog.write("capture: window refused"); return }
            Task { await window(CGWindowID(id)) }
        case "capture-card":
            guard c.testMode else { DebugLog.write("capture: card refused (test mode off)"); return }
            if args.first == "airdrop-cancel" { AirDrop.shared.cancel(); return }
            guard let a = args.first.flatMap(CaptureCardController.Action.init(rawValue:)),
                  a != .airdrop else {
                DebugLog.write("capture: card action refused"); return
            }
            c.card.perform(a)
        case "capture-markup-add":
            guard let m = CaptureMarkupController.current, args.count >= 5,
                  let tool = MarkupTool(rawValue: args[0]) else { DebugLog.write("capture: markup-add refused"); return }
            let n = args[1...4].compactMap(Double.init)
            guard n.count == 4 else { return }
            let a = CGPoint(x: n[0], y: n[1]), b = CGPoint(x: n[2], y: n[3])
            let color = args.count > 5 ? MarkupColor(rawValue: args[5]) ?? .red : .red
            let text = args.count > 6 ? args[6...].joined(separator: " ") : "Text"
            let r = CaptureSelection.rect(from: a, to: b, aspect: nil)
            let shape: MarkupItem.Shape? = switch tool {
            case .arrow: .arrow(a, b)
            case .line: .line(a, b)
            case .rect: .rect(r)
            case .ellipse: .ellipse(r)
            case .highlight: .highlight([a, b])
            case .step: .step(a, m.model.nextStep)
            case .pixelate: .pixelate(r)
            case .text: .text(a, text, max(18, m.model.strokeWidth * 5))
            case .crop: nil
            }
            if let shape {
                m.model.add(MarkupItem(shape: shape, color: color, width: m.model.strokeWidth))
            } else {
                m.model.setCrop(r)
            }
            m.refreshBase()
        case "capture-markup-undo": CaptureMarkupController.current?.model.undo(); CaptureMarkupController.current?.refreshBase()
        case "capture-markup-redo": CaptureMarkupController.current?.model.redo(); CaptureMarkupController.current?.refreshBase()
        case "capture-markup-save": CaptureMarkupController.current?.save()
        case "capture-markup-close": CaptureMarkupController.current?.close()
        case "capture-snapshot":
            guard args.count >= 2 else { return }
            let view: NSView? = switch args[0] {
            case "card": c.card.panelForTests.contentView
            case "markup": CaptureMarkupController.current?.nsWindow.contentView
            default: nil
            }
            guard let view else { DebugLog.write("capture: snapshot: no \(args[0])"); return }
            write(view, to: args[1])
        case "capture-overlay-render":
            guard args.count >= 2, isTestFile(args[0]), let img = CaptureFiles.load(URL(fileURLWithPath: args[0])) else {
                DebugLog.write("capture: overlay-render refused"); return
            }
            let mode = args.count > 2 ? CaptureMode(rawValue: args[2]) ?? .area : .area
            let size = CGSize(width: CGFloat(img.width) / 2, height: CGFloat(img.height) / 2)
            let windows = [CaptureEngine.WindowRef(id: 1, frame: CGRect(x: size.width * 0.55, y: size.height * 0.3, width: size.width * 0.35, height: size.height * 0.45), pid: 0, isIris: false)]
            let v = CaptureOverlayView(frame: NSRect(origin: .zero, size: size), image: img, mode: mode, windows: windows)
            if mode == .window {
                v.pointerMoved(to: CGPoint(x: size.width * 0.7, y: size.height * 0.5))
            } else {
                var s = CaptureSelection(at: CGPoint(x: size.width * 0.12, y: size.height * 0.25))
                s.current = CGPoint(x: size.width * 0.45, y: size.height * 0.62)
                v.setSelection(s)
                v.pointerMoved(to: s.current)
            }
            write(v, to: args[1])
        case "capture-close":
            c.card.close(animated: false)
            CaptureMarkupController.current?.close()
            CaptureOverlay.cancelCurrent()
            ScrollSession.current?.stop("hook")
        default: break
        }
    }

    private static func isTestFile(_ path: String) -> Bool {
        let real = URL(fileURLWithPath: path).resolvingSymlinksInPath()
        return real.lastPathComponent.hasPrefix(prefix)
    }

    private static func write(_ view: NSView, to path: String) {
        guard !FileManager.default.fileExists(atPath: path),
              let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
            DebugLog.write("capture: snapshot refused (exists or no view)"); return
        }
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
        DebugLog.write("capture: snapshot \((path as NSString).lastPathComponent) \(Int(view.bounds.width))×\(Int(view.bounds.height))")
    }

    /// A live capture of a global rect (test windows only), through the same finish as the overlay.
    private static func live(rect: CGRect, scroll: Bool, auto: Bool) async {
        let c = CaptureCenter.shared
        guard CaptureEngine.hasPermission else { DebugLog.write("capture: no permission (hooks never ask)"); return }
        do {
            let content = try await CaptureEngine.content()
            guard let d = CaptureEngine.displays(content).first(where: { $0.frame.contains(CGPoint(x: rect.midX, y: rect.midY)) }),
                  let screen = d.screen else { DebugLog.write("capture: rect is on no display"); return }
            let local = rect.offsetBy(dx: -d.frame.minX, dy: -d.frame.minY)
            var s = c.settings()
            s.cardSeconds = 0
            let img: CGImage?
            if scroll {
                img = await c.scroll(d.sc, screen: screen, rect: local, content: content, settings: s, auto: auto && AXIsProcessTrusted(), mayMovePointer: false)
            } else {
                img = try await CaptureEngine.capture(d.sc, rect: local, content: content, cursor: false)
            }
            guard let img else { DebugLog.write("capture: nothing captured"); return }
            await c.finish(img, mode: scroll ? .scrolling : .area, settings: s, scale: screen.backingScaleFactor)
        } catch {
            DebugLog.write("capture: live failed: \(error.localizedDescription)")
        }
    }

    private static func window(_ id: CGWindowID) async {
        let c = CaptureCenter.shared
        guard CaptureEngine.hasPermission else { DebugLog.write("capture: no permission (hooks never ask)"); return }
        do {
            let content = try await CaptureEngine.content()
            var s = c.settings()
            s.cardSeconds = 0
            let img = try await CaptureEngine.capture(window: id, content: content, shadow: s.windowShadow)
            await c.finish(img, mode: .window, settings: s)
        } catch {
            DebugLog.write("capture: window failed: \(error.localizedDescription)")
        }
    }
}
