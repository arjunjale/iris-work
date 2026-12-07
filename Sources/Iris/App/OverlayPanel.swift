import AppKit
import SwiftUI

/// A borderless panel that floats above every app, on every Space and over
/// full-screen apps, and can take keyboard focus WITHOUT activating Iris (the
/// app you were in stays active, like Spotlight).
class OverlayPanel: NSPanel {
    private let takesKey: Bool

    init(level: NSWindow.Level, takesKey: Bool = true) {
        self.takesKey = takesKey
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        // isFloatingPanel resets the level to .floating (below the menu bar):
        // set it FIRST, then the real level.
        isFloatingPanel = true
        self.level = level
        hidesOnDeactivate = false
        backgroundColor = .clear
        isOpaque = false
        hasShadow = false
        isMovable = false
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        // Settings › Hide Iris from screen recordings (I-92; best effort, see QuietPrefs).
        MainActor.assumeIsolated { if QuietPrefs.shared.hideFromRecordings { sharingType = .none } }
    }

    override var canBecomeKey: Bool { takesKey }
    override var canBecomeMain: Bool { false }
    // The island sits in the menu bar band: don't let AppKit push it down.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    func host<V: View>(_ view: V) {
        let hosting = NSHostingView(rootView: view)
        hosting.sizingOptions = []
        contentView = hosting
    }
}

extension NSScreen {
    /// The display the island lives on right now (IslandController's placement, I-90); before
    /// it has placed itself: the built-in display (the one with the camera island), else main.
    @MainActor static var islandScreen: NSScreen? {
        if let id = IslandDisplayState.activeID, let s = screens.first(where: { $0.displayID == id }) { return s }
        return screens.first { $0.auxiliaryTopLeftArea != nil } ?? main
    }

    static func containing(_ point: NSPoint) -> NSScreen? {
        screens.first { NSMouseInRect(point, $0.frame, false) }
    }

    /// The camera island's rect in screen coordinates: the gap between the two
    /// auxiliary top areas. Nil on displays without one.
    var islandRect: NSRect? {
        guard let left = auxiliaryTopLeftArea, let right = auxiliaryTopRightArea else { return nil }
        return NSRect(x: left.maxX, y: left.minY, width: right.minX - left.maxX, height: frame.maxY - left.minY)
    }
}

/// A click target over the camera island. Nearly transparent (a fully clear
/// window lets clicks through to the menu bar), invisible against the black island.
/// On the hardware pill macOS takes the clicks first (HotEdges sees them); over Iris's own
/// floating pill (I-90) the clicks land here.
final class ClickCatcher: NSView {
    var onClick: () -> Void = {}
    /// Right-click or ⌃-click: the pill menu (I-93).
    var onMenu: () -> Void = {}
    var onEnter: () -> Void = {}
    /// Moves and exits inside the catcher (global monitors don't see them).
    var onMove: () -> Void = {}

    // The pointer over this window never reaches the global monitors (it's an
    // Iris window), so hovering the pill is seen here.
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }
    override func mouseEntered(with event: NSEvent) { onEnter(); onMove() }
    override func mouseMoved(with event: NSEvent) { onMove() }
    override func mouseExited(with event: NSEvent) { onMove() }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.withAlphaComponent(0.02).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: bounds.height / 2, yRadius: bounds.height / 2).fill()
    }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) { onMenu() } else { onClick() }
    }
    override func rightMouseDown(with event: NSEvent) { onMenu() }
}
