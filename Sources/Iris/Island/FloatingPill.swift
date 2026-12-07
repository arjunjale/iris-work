import AppKit

// Displays without a camera housing (external monitors, clamshell) get a pill Iris draws
// itself (DECISIONS I-90). Everything here is pure (value types, no NSScreen access in the
// decisions) so tests can feed fake screens; `FloatingPillDisplays.swift` applies it.

/// Where the island lives (Settings › General › "Island on"). `IslandPrefs.displayMode`.
enum IslandDisplayMode: String, CaseIterable, Sendable {
    /// Only the built-in display's camera housing. With the lid closed there is no island at
    /// all (no pill, no click catcher); ⌥Space still opens it on the display with the pointer.
    case builtInOnly
    /// The display the pointer is on (default): the hardware pill there, else Iris's own pill.
    case pointer
    /// Every display shows a pill; the live island follows the pointer.
    case all

    var title: String {
        switch self {
        case .builtInOnly: "Built-in display only"
        case .pointer: "Display with the pointer"
        case .all: "All displays"
        }
    }
}

/// A display as Iris sees it: a value copy of `NSScreen` (tests build fakes).
/// Frames are in AppKit screen coordinates (bottom-left origin, points).
struct DisplayInfo: Equatable, Sendable {
    var id: UInt32
    var frame: CGRect
    var visibleFrame: CGRect
    /// The camera housing's rect (between the two auxiliary top areas); nil = no hardware island.
    var housing: CGRect?
    var isBuiltIn: Bool

    /// The menu bar's height on this display; a hidden menu bar counts as the nominal 24 pt.
    var menuBarHeight: CGFloat {
        let bar = frame.maxY - visibleFrame.maxY
        return bar >= 12 ? bar : FloatingPillGeometry.nominalBar
    }

    func contains(_ p: CGPoint) -> Bool {
        // maxY counts (the pointer pushed to the top reports y == maxY; RESEARCH).
        p.x >= frame.minX && p.x < frame.maxX && p.y >= frame.minY && p.y <= frame.maxY
    }
}

extension DisplayInfo {
    @MainActor init(_ screen: NSScreen) {
        let id = screen.displayID
        var housing: CGRect?
        if let l = screen.auxiliaryTopLeftArea, let r = screen.auxiliaryTopRightArea {
            housing = CGRect(x: l.maxX, y: l.minY, width: r.minX - l.maxX, height: screen.frame.maxY - l.minY)
        }
        self.init(id: id, frame: screen.frame, visibleFrame: screen.visibleFrame, housing: housing,
                  isBuiltIn: CGDisplayIsBuiltin(id) != 0)
    }
}

extension NSScreen {
    var displayID: UInt32 {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
    }
}

/// What carries the island on a display.
enum IslandHost: Equatable, Sendable {
    /// macOS's own pill over the camera housing (measured geometry, I-5 / I-19).
    case hardware(housing: CGRect)
    /// Iris's own black pill (screen coordinates), drawn by the ink at rest.
    case floating(pill: CGRect)

    var isFloating: Bool { if case .floating = self { true } else { false } }
    /// The resting pill / housing rect in screen coordinates.
    var rect: CGRect {
        switch self {
        case .hardware(let h): h
        case .floating(let p): p
        }
    }
}

struct IslandPlacement: Equatable, Sendable {
    var display: DisplayInfo
    var host: IslandHost
}

enum IslandDisplays {
    /// How a display carries the island: its housing, else a floating pill.
    /// `fakeNotchless` (`iris-ctl island-fake-notchless on`) treats every display as notchless.
    static func host(for d: DisplayInfo, fakeNotchless: Bool = false) -> IslandHost {
        if let h = d.housing, !fakeNotchless { return .hardware(housing: h) }
        return .floating(pill: FloatingPillGeometry.pill(on: d))
    }

    /// The display the hardware island is on (a housing, else the built-in flag).
    static func builtIn(_ displays: [DisplayInfo]) -> DisplayInfo? {
        displays.first { $0.housing != nil } ?? displays.first { $0.isBuiltIn }
    }

    /// Where the live island goes. nil = nowhere (built-in only, lid closed): no pill, no catcher.
    /// `pointer` nil (no pointer known) = the first display (AppKit's primary).
    static func place(_ displays: [DisplayInfo], mode: IslandDisplayMode, pointer: CGPoint?,
                      fakeNotchless: Bool = false) -> IslandPlacement? {
        guard !displays.isEmpty else { return nil }
        let d: DisplayInfo?
        switch mode {
        case .builtInOnly:
            d = builtIn(displays)
        case .pointer, .all:
            d = pointer.flatMap { p in displays.first { $0.contains(p) } } ?? displays.first
        }
        guard let d else { return nil }
        return IslandPlacement(display: d, host: host(for: d, fakeNotchless: fakeNotchless))
    }

    /// Where an explicit open (⌥Space, the pill menu) goes when `place` says nowhere: the
    /// display with the pointer, as a floating island that folds away completely on close.
    static func transient(_ displays: [DisplayInfo], pointer: CGPoint?) -> IslandPlacement? {
        place(displays, mode: .pointer, pointer: pointer, fakeNotchless: true)
    }

    /// "All displays": the other notchless displays get a static pill each (the live island
    /// draws the active one; hardware displays have macOS's own).
    static func extraPills(_ displays: [DisplayInfo], mode: IslandDisplayMode, activeID: UInt32?,
                           hiddenIDs: Set<UInt32> = [], fakeNotchless: Bool = false) -> [UInt32: CGRect] {
        guard mode == .all else { return [:] }
        var out: [UInt32: CGRect] = [:]
        for d in displays where d.id != activeID && !hiddenIDs.contains(d.id) {
            if case .floating(let pill) = host(for: d, fakeNotchless: fakeNotchless) { out[d.id] = pill }
        }
        return out
    }

    /// Should the collapsed island move to the pointer's display now? Only between gestures:
    /// collapsed, not animating, nothing held on screen.
    static func shouldFollow(mode: IslandDisplayMode, currentID: UInt32?, pointerDisplayID: UInt32?, idle: Bool) -> Bool {
        guard mode != .builtInOnly, idle, let target = pointerDisplayID else { return false }
        return target != currentID
    }
}

/// Iris's own pill (I-90). It lives INSIDE the menu bar band, vertically centred: it never
/// covers a window's title bar (centred titles are where a hanging pill would land) and
/// reads like the hardware pill on the reference Mac (37.5 tall in a 54 pt bar, ~8 pt gaps). Proportions
/// are the measured resting pill's (69 × 37.5), with a minimum width so a short bar still
/// gives a capsule (≈ the iPhone island's 3.4 : 1) rather than a bean.
enum FloatingPillGeometry {
    static let restingSize = CGSize(width: 69, height: 37.5)
    static let nominalBar: CGFloat = 24
    static let minWidth: CGFloat = 56
    static let minHeight: CGFloat = 16

    /// Pill size and its top (pt below the screen's top edge) for a menu bar this tall.
    static func size(menuBar bar: CGFloat) -> (size: CGSize, top: CGFloat) {
        let inset = max(3, bar * 0.15)
        let h = min(restingSize.height, max(minHeight, (bar - 2 * inset).rounded(.toNearestOrEven)))
        let w = max(minWidth, (h * restingSize.width / restingSize.height).rounded())
        let top = max(0, ((bar - h) / 2).rounded(.down))
        return (CGSize(width: w, height: h), top)
    }

    /// The resting pill on a display, screen coordinates, centred horizontally.
    static func pill(on d: DisplayInfo) -> CGRect {
        let (s, top) = size(menuBar: d.menuBarHeight)
        return CGRect(x: (d.frame.midX - s.width / 2).rounded(), y: d.frame.maxY - top - s.height,
                      width: s.width, height: s.height)
    }

    /// The pointer in the menu bar: it swells a little (macOS's own pill does the same, I-27),
    /// still inside the bar.
    static func hover(_ pill: CGRect, menuBar bar: CGFloat, screenTop: CGFloat) -> CGRect {
        let up = min(1.5, max(0, screenTop - pill.maxY))                // never past the top edge
        let down = min(2, max(0, pill.minY - (screenTop - bar)))         // never below the bar
        return CGRect(x: pill.midX - (pill.width + 8) / 2, y: pill.minY - down,
                      width: pill.width + 8, height: pill.height + up + down)
    }
}
