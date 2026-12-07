import AppKit
import Carbon.HIToolbox
import ScreenCaptureKit
import SwiftUI

/// Scrolling capture (I-113, beta). The picked area is captured again and again while it
/// scrolls; `ScrollStitcher` keeps the new rows. How Iris scrolls it (Accessibility needed;
/// without it the owner scrolls and Iris stitches):
///   1. Accessibility: the scroll area under the centre gets its scroll bar's value raised by
///      55 % of the area per step (native apps; no pointer, nothing else scrolls);
///   2. otherwise (or when that doesn't move anything, e.g. web content): pixel scroll events
///      through the HID tap, which scroll what's under the pointer, so the pointer is moved to
///      the area's centre first (only in the real flow, never from a test hook).
/// Stops on Esc (held as a hot key while it runs), Done, a click anywhere, the end of the page
/// (three frames without movement), the height cap, or 300 frames.
@MainActor
final class ScrollSession {
    struct Result {
        let image: CGImage?
        let frames: Int
        let reason: String
    }

    let display: SCDisplay
    let screen: NSScreen
    /// Display-local points, top-left.
    let rect: CGRect
    let content: SCShareableContent
    let maxPixels: Int
    let autoScroll: Bool
    /// The real flow may move the pointer into the area for scroll events; test hooks never do.
    var mayMovePointer = true
    private var axScroller: AXScroller?
    private var useEvents = false
    private(set) var method = "manual"

    private var stopped = false
    private var stopReason = "done"
    private var frame: OverlayPanel?
    private var control: OverlayPanel?
    private let status = ScrollStatus()
    private var escID: UInt32?
    private var clickMonitor: Any?

    static private(set) var current: ScrollSession?

    init(display: SCDisplay, screen: NSScreen, rect: CGRect, content: SCShareableContent, maxPixels: Int, autoScroll: Bool) {
        self.display = display
        self.screen = screen
        self.rect = rect
        self.content = content
        self.maxPixels = maxPixels
        self.autoScroll = autoScroll
    }

    func stop(_ why: String = "stopped") {
        guard !stopped else { return }
        stopReason = why
        stopped = true
    }

    /// The area in global CoreGraphics points.
    var globalRect: CGRect { rect.offsetBy(dx: screen.cgFrame.minX, dy: screen.cgFrame.minY) }
    /// The area in AppKit screen coordinates.
    var appKitRect: NSRect {
        NSRect(x: screen.frame.minX + rect.minX, y: screen.frame.maxY - rect.maxY, width: rect.width, height: rect.height)
    }

    func run() async -> Result {
        Self.current = self
        defer { Self.current = nil; teardown() }
        // Find the scroll area before Iris's frame covers it (hit tests would find the frame).
        if autoScroll {
            axScroller = AXScroller.find(at: CGPoint(x: globalRect.midX, y: globalRect.midY), step: rect.height * 0.55)
            useEvents = axScroller == nil
            method = useEvents ? "events" : "ax"
        }
        showChrome()
        var stitcher: ScrollStitcher?
        var frames = 0, still = 0, misses = 0
        let step = max(40, rect.height * 0.55)
        while !stopped, frames < 300 {
            do {
                let img = try await CaptureEngine.capture(display, rect: rect, content: content, cursor: false)
                if stitcher == nil {
                    let scale = CGFloat(img.width) / max(1, rect.width)
                    stitcher = ScrollStitcher(maxHeight: maxPixels, ignoreRight: Int(18 * scale))
                }
                frames += 1
                switch stitcher!.add(img) {
                case .first: still = 0; misses = 0
                case .appended(let dy):
                    still = 0; misses = 0
                    if !useEvents { axScroller?.adjust(wanted: step, moved: CGFloat(dy) * rect.width / CGFloat(img.width)) }
                case .unchanged: still += 1
                case .noMatch: misses += 1
                case .capped: stop("height cap")
                }
                status.height = stitcher!.height
                status.frames = frames
            } catch {
                DebugLog.write("capture: scroll frame failed: \(error.localizedDescription)")
                stop("capture failed")
                break
            }
            if autoScroll {
                // Accessibility moved nothing on the first try (web content…): scroll events instead.
                if !useEvents, still >= 1, stitcher?.appendedFrames == 0 { useEvents = true; method = "ax→events"; still = 0 }
                if still >= 3 { stop("end of page"); break }
                if misses >= 6 { stop("lost the page"); break }
                scroll(by: step)
                try? await Task.sleep(for: .milliseconds(280))
            } else {
                try? await Task.sleep(for: .milliseconds(160))
            }
        }
        DebugLog.write("capture: scroll ended (\(stopReason)) via \(method) frames=\(frames) height=\(stitcher?.height ?? 0)")
        return Result(image: stitcher?.image(), frames: frames, reason: stopReason)
    }

    // MARK: Scrolling

    /// One step down: the scroll bar through Accessibility, else a pixel scroll event at the
    /// pointer (moved into the area first when it isn't there and that's allowed).
    private func scroll(by points: CGFloat) {
        if !useEvents, let ax = axScroller { _ = ax.scroll(); return }
        let inside = NSMouseInRect(NSEvent.mouseLocation, appKitRect.insetBy(dx: 4, dy: 4), false)
        if !inside {
            guard mayMovePointer else { return }
            CGWarpMouseCursorPosition(CGPoint(x: globalRect.midX, y: globalRect.midY))
        }
        guard let e = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: Int32(-points.rounded()), wheel2: 0, wheel3: 0) else { return }
        e.post(tap: .cghidEventTap)
    }

    // MARK: Chrome (Iris windows: never in the frames)

    private func showChrome() {
        let f = OverlayPanel(level: .screenSaver, takesKey: false)
        f.ignoresMouseEvents = true
        f.sharingType = .none
        let edge: CGFloat = 3
        f.setFrame(appKitRect.insetBy(dx: -edge, dy: -edge), display: false)
        f.host(ScrollFrameView(edge: edge))
        f.orderFrontRegardless()
        frame = f

        let c = OverlayPanel(level: .screenSaver, takesKey: false)
        c.sharingType = .none
        let size = CGSize(width: 380, height: 40)
        var y = appKitRect.minY - size.height - 10
        if y < screen.visibleFrame.minY { y = appKitRect.minY + 10 }
        c.setFrame(NSRect(x: (appKitRect.midX - size.width / 2).rounded(), y: y, width: size.width, height: size.height), display: false)
        c.host(ScrollControlView(status: status, auto: autoScroll) { [weak self] in self?.stop("done") })
        c.orderFrontRegardless()
        control = c

        // Esc is held while scrolling (the front app never sees it), released after.
        escID = HotKeyCenter.shared.keys?.register(keyCode: kVK_Escape, modifiers: 0) { [weak self] in self?.stop("esc") }
        // A click anywhere else stops it too.
        clickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated { self?.stop("click") }
        }
    }

    private func teardown() {
        if let escID { HotKeyCenter.shared.keys?.unregister(escID) }
        escID = nil
        if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }
        clickMonitor = nil
        frame?.orderOut(nil); frame = nil
        control?.orderOut(nil); control = nil
    }

    var windowNumbers: [Int] { [frame?.windowNumber, control?.windowNumber].compactMap { $0 } }
}

@MainActor @Observable
final class ScrollStatus {
    var height = 0
    var frames = 0
}

private struct ScrollFrameView: View {
    let edge: CGFloat
    var body: some View {
        Rectangle().strokeBorder(Theme.gold, lineWidth: edge)
    }
}

private struct ScrollControlView: View {
    let status: ScrollStatus
    let auto: Bool
    let done: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: CaptureMode.scrolling.symbol).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.gold)
            Text(auto ? "Scrolling" : "Scroll the page").font(.system(size: 12.5, weight: .semibold)).foregroundStyle(.white)
            Text("\(status.height.formatted()) px").font(.system(size: 12, weight: .medium)).monospacedDigit()
                .foregroundStyle(Theme.secondary)
            Spacer(minLength: 4)
            Text("Esc").font(.system(size: 11, weight: .medium)).foregroundStyle(Theme.tertiary)
            Button("Done", action: done).buttonStyle(FlatCapsuleButton(prominent: true))
        }
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Capsule().fill(Color.black))
        .overlay(Capsule().strokeBorder(Theme.hairline, lineWidth: 1))
        .environment(\.colorScheme, .dark)
    }
}


/// A scroll area found through Accessibility: its vertical scroll bar, and how much of the
/// bar's 0…1 value one step is (step ÷ (content height − visible height)).
@MainActor
struct AXScroller {
    let bar: AXUIElement
    /// Bar value per step. Measured content gives it at once; otherwise it starts small and is
    /// corrected from how far each step really moved (`adjust`).
    var fraction: Double

    static func find(at p: CGPoint, step: CGFloat) -> AXScroller? {
        guard AXIsProcessTrusted() else { return nil }
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(p.x), Float(p.y), &hit) == .success,
              var el = hit else { return nil }
        for _ in 0..<14 {
            if string(el, kAXRoleAttribute) == (kAXScrollAreaRole as String) {
                guard let bar = element(el, kAXVerticalScrollBarAttribute),
                      let visible = size(el)?.height else { return nil }
                let kids = (attribute(el, kAXChildrenAttribute) as? [AXUIElement]) ?? []
                let content = kids.filter { string($0, kAXRoleAttribute) != (kAXScrollBarRole as String) }
                    .compactMap { size($0)?.height }.max() ?? 0
                guard (attribute(bar, kAXValueAttribute) as? NSNumber) != nil else { return nil }
                return AXScroller(bar: bar, fraction: content > visible + 1 ? Double(step / (content - visible)) : 0.04)
            }
            guard let parent = element(el, kAXParentAttribute) else { return nil }
            el = parent
        }
        return nil
    }

    /// A step meant to move `wanted` points moved `moved`: scale the next ones.
    mutating func adjust(wanted: CGFloat, moved: CGFloat) {
        guard moved > 2 else { return }
        fraction *= Double(min(4, max(0.25, wanted / moved)))
    }

    /// Raises the bar's value by one step. False at the end (or when it can't be set).
    func scroll() -> Bool {
        guard let v = (AXScroller.attribute(bar, kAXValueAttribute) as? NSNumber)?.doubleValue, v < 0.9999 else { return false }
        return AXUIElementSetAttributeValue(bar, kAXValueAttribute as CFString, NSNumber(value: min(1, v + fraction))) == .success
    }

    static func attribute(_ e: AXUIElement, _ name: String) -> AnyObject? {
        var v: AnyObject?
        return AXUIElementCopyAttributeValue(e, name as CFString, &v) == .success ? v : nil
    }

    static func string(_ e: AXUIElement, _ name: String) -> String? { attribute(e, name) as? String }

    static func element(_ e: AXUIElement, _ name: String) -> AXUIElement? {
        guard let v = attribute(e, name), CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
        return (v as! AXUIElement)
    }

    static func size(_ e: AXUIElement) -> CGSize? {
        guard let v = attribute(e, kAXSizeAttribute), CFGetTypeID(v) == AXValueGetTypeID() else { return nil }
        var s = CGSize.zero
        return AXValueGetValue(v as! AXValue, .cgSize, &s) ? s : nil
    }
}
