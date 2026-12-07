import AppKit

/// Watches the pointer (global mouse-moved events need no permission):
/// - right edge of a display, held for a beat → sidebar (unpinned);
///   leave it by a margin → it slides back;
/// - over the camera island → the island's glance; off it → collapses.
@MainActor
final class HotEdges {
    private let sidebar: SidebarController
    private let island: IslandController
    private var monitors: [Any] = []
    private var edgeArmed = false
    private var islandArmed = false
    /// Rest on the pill this long before it opens (passing over it doesn't). Settings › Island.
    private var hoverDwell: TimeInterval { LivePrefs.pillDwell }
    /// Hold at the edge this long before the sidebar comes (scrollbars, overshoot). Settings › Island.
    private var dwell: TimeInterval { LivePrefs.edgeDwell }
    /// Leave the card by this much and an unpinned sidebar goes away. Settings › Island.
    private var leaveMargin: CGFloat { LivePrefs.leaveMargin }

    init(sidebar: SidebarController, island: IslandController) {
        self.sidebar = sidebar
        self.island = island
    }

    func start() {
        let mask: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged]
        if let m = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.track() }
        }) { monitors.append(m) }
        if let m = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { [weak self] e in
            MainActor.assumeIsolated { self?.track() }
            return e
        }) { monitors.append(m) }
        // A click anywhere else closes whatever is open.
        if let m = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown], handler: { [weak self] event in
            MainActor.assumeIsolated {
                guard let self else { return }
                // A click on the camera island opens it. The system's menu bar
                // window sits over the island and takes the click, so it's seen
                // here (a global monitor) rather than by a window of ours.
                // (Iris's own floating pill takes its clicks in its ClickCatcher, I-90.)
                if self.island.phase == .collapsed, !self.island.islandOff, !self.island.isFloating,
                   self.island.islandScreenRect.insetBy(dx: -4, dy: 0).contains(NSEvent.mouseLocation) {
                    // Right-click / ⌃-click, or any click while paused: the pill menu (I-93).
                    if event.type == .rightMouseDown || event.modifierFlags.contains(.control) || IrisPause.shared.isPaused {
                        DebugLog.write("pill menu: \(event.type == .rightMouseDown ? "right-click" : "click") on the pill")
                        PillMenu.show(for: self.island)
                        return
                    }
                    // While a live activity shows, the pill is macOS's: its
                    // click expands that activity. Iris opens with ⌥Space then.
                    let live = self.island.liveActivityShowing
                    DebugLog.write("open click on the pill; live activity: \(live)")
                    if !live, LivePrefs.pillClickOpens { self.island.open() }
                    return
                }
                if self.sidebar.isShown { self.sidebar.hide() }
                ShelfQuickLook.shared.close()
                // Deferred a beat: if this press becomes a drag, the island melts instead.
                if self.island.phase != .collapsed { self.island.outsideClick(" (another app)") }
            }
        }) { monitors.append(m) }
    }

    private func track() {
        // The open island's panel lets the pointer through outside its box (I-41).
        island.updatePassThrough()
        let p = NSEvent.mouseLocation
        let buttonsDown = NSEvent.pressedMouseButtons != 0
        // A collapsed island follows the pointer to its display (I-90; not "built-in only").
        if !buttonsDown, island.phase == .collapsed { island.followPointerDisplay(p) }
        // Paused (I-93): no strip, no right edge (hot keys and the pill menu still work).
        let paused = IrisPause.shared.isPaused

        // The island opens when the pointer is pushed up into the strip above
        // the pill (not while a live activity owns it), and a hover-opened island
        // closes when the pointer leaves the box, unless it was clicked into.
        switch island.phase {
        case .collapsed:
            if island.model.wings != nil || island.drawsRestingPill { island.followHover() }
            let inZone = { (q: NSPoint) in self.island.topEdgeZone.contains(q) }
            if !buttonsDown, !paused, IrisSettings.shared.topEdgeStripEnabled, inZone(p) {
                if !islandArmed {
                    islandArmed = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + hoverDwell) { [weak self] in
                        guard let self, self.islandArmed, NSEvent.pressedMouseButtons == 0,
                              inZone(NSEvent.mouseLocation) else { return }
                        self.islandArmed = false
                        self.island.openByHover()
                    }
                }
            } else {
                islandArmed = false
            }
        case .open:
            islandArmed = false
            // Not during a drag: the drag logic decides (it may be heading for a tile).
            if island.openedByHover, !island.isKey, !buttonsDown,
               !island.shapeScreenRect.insetBy(dx: -16, dy: -16).contains(p) {
                island.collapse()
            }
        default:
            islandArmed = false
        }

        // Right edge.
        if sidebar.isShown {
            if !sidebar.pinned, p.x < sidebar.cardFrame.minX - leaveMargin { sidebar.hide() }
            return
        }
        guard !buttonsDown, !paused, IrisSettings.shared.hotEdgeEnabled, let screen = atRightEdge(p) else { edgeArmed = false; return }
        guard !edgeArmed else { return }
        edgeArmed = true
        DispatchQueue.main.asyncAfter(deadline: .now() + dwell) { [weak self] in
            guard let self, self.edgeArmed, !self.sidebar.isShown,
                  NSEvent.pressedMouseButtons == 0, self.atRightEdge(NSEvent.mouseLocation) === screen else { return }
            self.edgeArmed = false
            self.sidebar.show(on: screen, pinned: false)
        }
    }

    /// The display whose right edge the pointer is pressed against, if that edge
    /// is a wall (no other display continues to the right there). The top and
    /// bottom corners are left alone (menu bar, hot corners, Dock).
    private func atRightEdge(_ p: NSPoint) -> NSScreen? {
        guard let screen = NSScreen.screens.first(where: {
            p.x >= $0.frame.maxX - 2 && p.x <= $0.frame.maxX && p.y >= $0.frame.minY && p.y <= $0.frame.maxY
        }) else { return nil }
        let f = screen.frame
        guard p.y > f.minY + 40, p.y < f.maxY - 60 else { return nil }
        let continues = NSScreen.screens.contains { other in
            other !== screen && abs(other.frame.minX - f.maxX) < 2 && p.y >= other.frame.minY && p.y <= other.frame.maxY
        }
        return continues ? nil : screen
    }
}
