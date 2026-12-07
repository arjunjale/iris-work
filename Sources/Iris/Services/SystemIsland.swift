import AppKit
import ApplicationServices

/// What macOS's own island is doing, read through Accessibility (2026-12-06,
/// from Iris's AX probe on the reference Mac): MenuBarAgent has a full-screen window
/// `ax-center-hud-window`, and while a live activity shows, its child
/// AXMenuBarItem is that activity's pill (130 x 40 pt at the top for Screen
/// Recording). With no activity there's no child: the plain pill (measured
/// 69 x 37.5 pt, 9.5 pt down) is drawn without an element.
@MainActor
enum SystemIsland {
    /// The live activity's pill once it has held still for ~1.2 s, else nil.
    /// A click on the pill gives it a transient pressed frame (bigger, off
    /// center) that would otherwise read as an activity (recorded 2026-12-06).
    private(set) static var steadyLiveRect: NSRect?
    private static var lastSeen: NSRect?
    private static var sameCount = 0
    private static var timer: Timer?

    static func startWatching() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: true) { _ in
            MainActor.assumeIsolated { sample() }
        }
    }

    /// While the display sleeps or the screen is locked (Lifecycle): no AX sampling at all.
    static func pause() {
        timer?.invalidate()
        timer = nil
    }

    /// Back: sample again; the pill must hold still afresh before it counts as steady.
    static func resume() {
        sameCount = 0
        lastSeen = nil
        startWatching()
    }

    static var isWatching: Bool { timer != nil }

    private static func sample() {
        guard NSEvent.pressedMouseButtons == 0 else { sameCount = 0; return }
        let now = liveActivityRect()
        if let a = now, let b = lastSeen, abs(a.minX - b.minX) < 1, abs(a.width - b.width) < 1, abs(a.height - b.height) < 1 {
            sameCount += 1
        } else if now == nil && lastSeen == nil {
            sameCount += 1
        } else {
            sameCount = 0
        }
        lastSeen = now
        if sameCount >= 3 { steadyLiveRect = now }
    }

    private static var cachedPID: pid_t = 0
    private static var cachedApp: AXUIElement?

    /// The live activity's pill in screen coordinates (bottom-left origin),
    /// or nil when there's none, or Iris isn't allowed to ask.
    static func liveActivityRect() -> NSRect? {
        guard AXIsProcessTrusted(),
              let agent = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.MenuBarAgent").first
        else { return nil }
        if agent.processIdentifier != cachedPID || cachedApp == nil {
            cachedPID = agent.processIdentifier
            let app = AXUIElementCreateApplication(cachedPID)
            AXUIElementSetMessagingTimeout(app, 0.05)
            cachedApp = app
        }
        guard let app = cachedApp,
              let windows: [AXUIElement] = value(app, kAXWindowsAttribute),
              let hud = windows.first(where: { (value($0, "AXIdentifier") as String?) == "ax-center-hud-window" }),
              let children: [AXUIElement] = value(hud, kAXChildrenAttribute),
              let pill = children.first(where: { (value($0, kAXRoleAttribute) as String?) == "AXMenuBarItem" }),
              let frame = frame(of: pill), frame.width > 1, frame.height > 1
        else { return nil }
        // AX is top-left based on the primary display.
        guard let primary = NSScreen.screens.first else { return nil }
        return NSRect(x: frame.minX, y: primary.frame.maxY - frame.maxY, width: frame.width, height: frame.height)
    }

    private static func value<T>(_ el: AXUIElement, _ attr: String) -> T? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, attr as CFString, &v) == .success else { return nil }
        return v as? T
    }

    private static func frame(of el: AXUIElement) -> CGRect? {
        var p: CFTypeRef?, s: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXPositionAttribute as CFString, &p) == .success,
              AXUIElementCopyAttributeValue(el, kAXSizeAttribute as CFString, &s) == .success
        else { return nil }
        var point = CGPoint.zero, size = CGSize.zero
        AXValueGetValue(p as! AXValue, .cgPoint, &point)
        AXValueGetValue(s as! AXValue, .cgSize, &size)
        return CGRect(origin: point, size: size)
    }
}
