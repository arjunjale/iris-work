import AppKit

/// Clicks outside the open island (owner bug, 2026-12-07: "Sometimes when I click outside Iris,
/// it does not close"; I-41, RESEARCH "Outside clicks").
///
/// Root cause: the island's panel is far bigger than the box it shows (1000 pt wide, 470 pt or
/// more tall, grown for tall pages; the Metal ink covers all of it). While open the whole panel
/// took mouse events, so a click on its transparent part (beside or below the box, or on the
/// menu bar band it covers) was a click in Iris's own window: no global monitor sees it (they
/// only see other apps' events), the panel stays key (no resign), and the app underneath never
/// got the click either. The island stayed open and the click was swallowed.
///
/// Fix: (1) the panel takes the pointer only over the box (+6 pt): elsewhere it ignores mouse
/// events, so the click goes to the app below and the global monitor closes the island as
/// before; updated on every pointer move (HotEdges) and phase change; never mid-drag. (2) As a
/// net, a local monitor closes the island on any mouse-down in its panel outside the box.
enum OutsideClick {
    static let margin: CGFloat = 6

    /// Whether the island's panel lets the pointer through to what's below. Pure: tested.
    static func passesThrough(phase: IslandModel.Phase, pointer: CGPoint, box: CGRect,
                              dragging: Bool, draggingOut: Bool) -> Bool {
        switch phase {
        case .collapsed: return true
        case .droplet:
            // Mid-drag the whole panel is the drop target. Once dropped (busy, done, error) only
            // the droplet takes the pointer: the panel no longer swallows clicks on the menu bar
            // and title bars around it (B-152).
            if dragging { return false }
            return !box.insetBy(dx: -margin, dy: -margin).contains(pointer)
        default: break
        }
        // A drag decides with the drop targets (I-37, I-22); Iris's own drag out keeps its window.
        if dragging || draggingOut { return false }
        return !box.insetBy(dx: -margin, dy: -margin).contains(pointer)
    }

    enum Decision: Equatable { case close, keep(String) }

    /// A mouse-down that reached one of Iris's own windows (a local monitor). Pure: tested.
    static func local(phase: IslandModel.Phase, pointer: CGPoint, box: CGRect, inIslandPanel: Bool,
                      quickLook: Bool, airDrop: Bool) -> Decision {
        guard phase != .collapsed, phase != .droplet else { return .keep("not open") }
        guard inIslandPanel else { return .keep("another Iris window") }
        if box.insetBy(dx: -margin, dy: -margin).contains(pointer) { return .keep("inside the box") }
        if quickLook || airDrop { return .keep(quickLook ? "Quick Look is up" : "AirDrop is up") }
        return .close
    }
}

extension IslandController {
    /// Called on every pointer move (HotEdges) and after each phase change.
    func updatePassThrough() {
        let through = OutsideClick.passesThrough(phase: model.phase, pointer: NSEvent.mouseLocation, box: shapeScreenRect,
                                                 dragging: IrisServices.shared.drag.isDragging || model.dragActive,
                                                 draggingOut: features.draggingOut)
        guard panel.ignoresMouseEvents != through else { return }
        panel.ignoresMouseEvents = through
    }

    func installOutsideClickWatch() {
        features.watches.append(NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] e in
            MainActor.assumeIsolated {
                guard let self else { return }
                let d = OutsideClick.local(phase: self.model.phase, pointer: NSEvent.mouseLocation, box: self.shapeScreenRect,
                                           inIslandPanel: e.window === self.panel, quickLook: ShelfQuickLook.isVisible,
                                           airDrop: AirDrop.shared.isPresenting)
                if d == .close { self.outsideClick(" (on the island's transparent panel)") }
            }
            return e
        } as AnyObject)
    }
}
