import AppKit
import SwiftUI

// The island on any display (DECISIONS I-90, I-91): IslandController's placement, the floating
// pill's geometry, the extra static pills of "All displays", and the `iris-ctl` hooks for
// displays, Pause and quiet modes. The decisions themselves are pure (FloatingPill.swift).

/// The controller's display bookkeeping.
struct IslandDisplayState {
    /// The display the live island is on, and how (nil = nowhere: built-in only, lid closed).
    var placement: IslandPlacement?
    /// Placed for an explicit open while the mode says "nowhere": folds away entirely on close.
    var transient = false
    var displays: [DisplayInfo] = []
    var extraPills: [UInt32: FloatingPillWindow] = [:]
    var observers: [NSObjectProtocol] = []
    var controlObserver: NSObjectProtocol?
    var lastMoveAt = Date.distantPast

    /// Read by `NSScreen.islandScreen` (QuickCapture, ShelfStore and the island's own geometry).
    @MainActor static var activeID: UInt32?
}

/// A resting pill: its size and its top (pt below the screen's top edge).
struct PillShape: Equatable { var size: CGSize; var top: CGFloat }

extension IslandController {
    private var prefs: QuietPrefs { .shared }

    var host: IslandHost? { displays.placement?.host }
    var isFloating: Bool { host?.isFloating == true }
    /// The island has no home right now (built-in only with the lid closed): no pill, no catcher.
    var islandOff: Bool { displays.placement == nil }

    /// Iris draws the resting pill itself (floating host), unless the frontmost app is full
    /// screen on that display (the pill would sit over the video / slides).
    var drawsRestingPill: Bool {
        guard isFloating, !displays.transient, let id = displays.placement?.display.id else { return false }
        return QuietCenter.shared.lastSignals.fullScreenDisplay != id
    }

    /// A click target over the pill: never where the island is off or its pill is hidden (B-8).
    var catcherWanted: Bool { !islandOff && (!isFloating || drawsRestingPill) }

    // MARK: Geometry per host

    /// The pill the island grows out of and folds into at rest.
    var restingPill: PillShape {
        if case .floating(let p)? = host, let d = displays.placement?.display {
            return PillShape(size: p.size, top: d.frame.maxY - p.maxY)
        }
        return PillShape(size: CGSize(width: islandScreenRect.width - 1, height: model.cameraRow), top: IslandModel.topGap)
    }

    /// The pill while the pointer is in the menu bar (macOS's hover pill on hardware, I-27).
    var hoverPill: PillShape {
        if case .floating(let p)? = host, let d = displays.placement?.display {
            let h = FloatingPillGeometry.hover(p, menuBar: d.menuBarHeight, screenTop: d.frame.maxY)
            return PillShape(size: h.size, top: d.frame.maxY - h.maxY)
        }
        return PillShape(size: CGSize(width: 79.5, height: IslandModel.hoverPillHeight), top: IslandModel.hoverPillTop)
    }

    /// Iris's wings at rest / hovered: on hardware the live-activity fit (I-19); floating, the
    /// pill's own band (the wings extend the drawn pill sideways).
    var wingRest: PillShape {
        let w = restingPill.size.width + 2 * Wings.width(model.wings)
        if isFloating { return PillShape(size: CGSize(width: w, height: restingPill.size.height), top: restingPill.top) }
        return PillShape(size: CGSize(width: islandScreenRect.width - 1 + 2 * Wings.width(model.wings), height: IslandModel.wingHeight),
                         top: IslandModel.wingTop)
    }
    var wingHover: PillShape {
        if isFloating {
            let h = hoverPill
            return PillShape(size: CGSize(width: restingPill.size.width + 2 * Wings.width(model.wings), height: h.size.height), top: h.top)
        }
        return PillShape(size: CGSize(width: wingRest.size.width, height: IslandModel.wingHoverHeight), top: IslandModel.wingHoverTop)
    }

    // MARK: Placement

    func readDisplays() -> [DisplayInfo] { NSScreen.screens.map(DisplayInfo.init) }

    /// Where the island goes now. Keeps the current display while it still exists and the
    /// mode allows it (a screen change must not throw an open island across).
    func resolvePlacement(pointer: CGPoint? = NSEvent.mouseLocation) -> IslandPlacement? {
        let ds = displays.displays
        let mode = prefs.displayMode
        if mode != .builtInOnly, let current = displays.placement?.display.id, model.phase != .collapsed,
           let d = ds.first(where: { $0.id == current }) {
            return IslandPlacement(display: d, host: IslandDisplays.host(for: d, fakeNotchless: prefs.fakeNotchless))
        }
        if displays.transient, model.phase != .collapsed, let p = displays.placement,
           let d = ds.first(where: { $0.id == p.display.id }) {
            return IslandPlacement(display: d, host: IslandDisplays.host(for: d, fakeNotchless: true))
        }
        return IslandDisplays.place(ds, mode: mode, pointer: pointer, fakeNotchless: prefs.fakeNotchless)
    }

    /// Re-read the displays (screen added/removed/resized, mode changed) and re-place.
    func refreshPlacement() {
        displays.displays = readDisplays()
        let next = resolvePlacement()
        if next == nil, displays.transient, model.phase != .collapsed { return }
        if next != nil || model.phase == .collapsed { displays.transient = false }
        displays.placement = next
        IslandDisplayState.activeID = next?.display.id
    }

    /// A pointer move (HotEdges): a collapsed island follows the pointer to its display.
    func followPointerDisplay(_ p: NSPoint) {
        guard prefs.displayMode != .builtInOnly else { return }
        let target = displays.displays.first { $0.contains(p) }?.id
        let idle = model.phase == .collapsed && inkState.flow.stage == .idle && !model.heartbeat
            && Date.now.timeIntervalSince(features.lastCollapseAt) > 0.7
        guard IslandDisplays.shouldFollow(mode: prefs.displayMode, currentID: displays.placement?.display.id,
                                          pointerDisplayID: target, idle: idle) else { return }
        moveIsland(reason: "pointer")
    }

    /// An explicit open (click, ⌥Space, the menu, a page hook): on the pointer's display, and
    /// when the island has no home (built-in only, lid closed) as a transient floating island.
    func placeForOpen() {
        guard model.phase == .collapsed else { return }
        if prefs.displayMode != .builtInOnly {
            let target = displays.displays.first { $0.contains(NSEvent.mouseLocation) }?.id
            if target != nil, target != displays.placement?.display.id { moveIsland(reason: "open") }
        }
        guard islandOff, let t = IslandDisplays.transient(displays.displays, pointer: NSEvent.mouseLocation) else { return }
        displays.placement = t
        displays.transient = true
        IslandDisplayState.activeID = t.display.id
        DebugLog.write("display: transient island on \(t.display.id) (built-in only, no built-in display)")
        layoutGeometry()
    }

    /// A drag began: the droplet hangs from the pill on the display where the drag is.
    func placeForDrag() {
        guard model.phase == .collapsed, prefs.displayMode != .builtInOnly else { return }
        let target = displays.displays.first { $0.contains(NSEvent.mouseLocation) }?.id
        if target != nil, target != displays.placement?.display.id { moveIsland(reason: "drag", growIn: false) }
    }

    private func moveIsland(reason: String, growIn: Bool = true) {
        displays.lastMoveAt = .now
        let from = displays.placement?.display.id
        refreshPlacement()
        let to = displays.placement
        DebugLog.write("display: island \(from.map(String.init) ?? "none") → \(to.map { "\($0.display.id) \($0.host.isFloating ? "floating" : "hardware")" } ?? "none") (\(reason))")
        layoutGeometry(growIn: growIn)
    }

    /// Frames for the current placement: the panel, the click target, the resting pill.
    func layoutGeometry(growIn: Bool = false) {
        guard let placement = displays.placement else {
            // Nowhere: no catcher in anybody's menu bar (B-8), nothing drawn.
            hitPanel.orderOut(nil)
            if model.phase == .collapsed { model.shapeVisible = false }
            // The island was open (or showing a notice) on the display that went away (the lid
            // closed in "Built-in only"): it must not stay key, invisible, taking the typing (B-180).
            if panel.isKeyWindow { panel.resignKey() }
            if model.phase != .collapsed, model.phase != .droplet {
                DebugLog.write("display: the island's display went away while it was \(model.phase): closing it")
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.displays.placement == nil, self.model.phase != .collapsed else { return }
                    self.collapse()
                }
            }
            updateExtraPills()
            return
        }
        let screen = placement.display
        let island = placement.host.rect
        islandScreenRect = island
        switch placement.host {
        case .hardware:
            model.island = CGSize(width: island.width, height: screen.frame.maxY - island.minY)
        case .floating(let pill):
            // cameraRow (= island.height − topGap − 0.5) comes out as the pill's height; the
            // content's "camera gap" is the pill's width.
            model.island = CGSize(width: pill.width + 1, height: IslandModel.topGap + pill.height + IslandModel.bandBottomInset)
        }
        model.maxBoxHeight = (screen.frame.height * 0.7).rounded()
        let c = Self.canvas
        let h = model.phase == .collapsed ? c.height : max(c.height, panel.frame.height)
        panel.setFrame(NSRect(x: screen.frame.midX - c.width / 2, y: screen.frame.maxY - h, width: c.width, height: h), display: true)
        layoutHitPanel()
        if model.phase == .collapsed {
            if catcherWanted { hitPanel.orderFrontRegardless() } else { hitPanel.orderOut(nil) }
            applyRestingPill(growIn: growIn)
        }
        updateExtraPills()
    }

    /// Collapsed: draw (or stop drawing) Iris's own pill for this host.
    func applyRestingPill(growIn: Bool) {
        guard model.phase == .collapsed else { return }
        let draw = drawsRestingPill || (model.wings != nil && !islandOff && (!isFloating || drawsRestingPill))
        guard draw else {
            if model.wings == nil || isFloating { model.shapeVisible = false }
            refreshPill()
            inkState.view?.setGoal(inkGoal())
            return
        }
        guard growIn, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            refreshPill()
            var t = Transaction(); t.disablesAnimations = true
            withTransaction(t) { snapLive(); model.shapeVisible = true }
            inkState.view?.setGoal(inkGoal())
            return
        }
        // Grows down out of the top edge: hidden → a sliver at the top → the pill (the ink's
        // critically damped pill spring), three turns so the sim sees each.
        var t = Transaction(); t.disablesAnimations = true
        withTransaction(t) { model.shapeVisible = false }
        inkState.view?.setGoal(inkGoal())
        refreshPill()
        let full = model.pillSize
        let sliver = CGSize(width: full.width * 0.45, height: 3)
        withTransaction(t) {
            model.pillSize = sliver
            model.pillTop = 0
            snapLive()
            model.shapeVisible = true
        }
        inkState.view?.setGoal(inkGoal())
        DispatchQueue.main.async { [weak self] in
            guard let self, self.model.phase == .collapsed else { return }
            self.refreshPill()
            withAnimation(.spring(response: 0.34, dampingFraction: 0.86)) { self.snapLive() }
            self.inkState.view?.setGoal(self.inkGoal())
        }
    }

    private func snapLive() {
        model.liveSize = model.pillSize
        model.liveTop = model.pillTop
        model.liveOffsetX = model.pillOffsetX
    }

    // MARK: "All displays": static pills elsewhere

    func updateExtraPills() {
        let fullScreen = QuietCenter.shared.lastSignals.fullScreenDisplay
        let want = IslandDisplays.extraPills(displays.displays, mode: prefs.displayMode, activeID: displays.placement?.display.id,
                                             hiddenIDs: fullScreen.map { [$0] } ?? [], fakeNotchless: prefs.fakeNotchless)
        for (id, w) in displays.extraPills where want[id] == nil { w.orderOut(nil); displays.extraPills[id] = nil }
        for (id, rect) in want {
            let w = displays.extraPills[id] ?? FloatingPillWindow()
            displays.extraPills[id] = w
            w.show(rect, paused: IrisPause.shared.isPaused)
        }
    }

    // MARK: Install

    func installDisplays() {
        QuietPrefs.applyWindowSharing()
        IrisPause.shared.arm()
        let quiet = QuietCenter.shared
        quiet.onChange = { [weak self] in self?.fullScreenChanged() }
        quiet.onReplay = { [weak self] held in self?.replayHeld(held) }
        quiet.onCapsuleTap = { [weak self] in self?.heldCapsuleTapped() }
        quiet.start()
        IrisPause.shared.onChange.append { [weak self] paused in
            guard let self else { return }
            if paused, self.model.phase != .collapsed, self.model.phase != .droplet { self.collapse() }
            self.updateWings()
            self.updateExtraPills()
        }
        let nc = NotificationCenter.default
        displays.observers.append(nc.addObserver(forName: QuietPrefs.displaysChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.layout() }
        })
        layoutGeometry() // init ordered the catcher in before the displays were known
        displays.controlObserver = DistributedNotificationCenter.default().addObserver(
            forName: IrisControl.name, object: nil, queue: .main
        ) { [weak self] note in
            MainActor.assumeIsolated {
                guard let self, let name = note.object as? String, Self.displayHooks.contains(name),
                      let (command, args) = IrisControl.accept(note) else { return }
                self.runDisplayHook(command, args: args)
            }
        }
    }

    private func fullScreenChanged() {
        guard isFloating || prefs.displayMode == .all else { return }
        DebugLog.write("display: full screen now on \(QuietCenter.shared.lastSignals.fullScreenDisplay.map(String.init) ?? "none")")
        layoutGeometry()
        updateWings()
    }

    // MARK: Held notices → the capsule

    func replayHeld(_ held: HeldNotices) {
        guard let s = held.summary else { return }
        enqueue(.held(s))
    }

    func heldCapsuleTapped() {
        DebugLog.write("quiet: capsule tapped → sidebar")
        finishNotice(force: true)
        IrisRouter.showSidebar()
    }

    /// One line for tests (`iris-ctl island-display-state` → iris.log).
    var displayStateLine: String {
        let p = displays.placement
        let host: String = switch p?.host {
        case .hardware?: "hardware"
        case .floating?: displays.transient ? "floating-transient" : "floating"
        case nil: "off"
        }
        let screens = displays.displays.map { "\($0.id)\($0.housing != nil ? "[housing]" : "")\($0.isBuiltIn ? "[built-in]" : "") \(Int($0.frame.width))x\(Int($0.frame.height)) bar \(Int($0.menuBarHeight))" }
        let pill = p.map { r -> String in
            let x = r.host.rect
            return "pill=\(Int(x.width))x\(String(format: "%.1f", x.height))@top\(String(format: "%.1f", r.display.frame.maxY - x.maxY))"
        } ?? "pill=none"
        return "display: mode=\(prefs.displayMode.rawValue) fakeNotchless=\(prefs.fakeNotchless) active=\(p.map { String($0.display.id) } ?? "none") host=\(host) \(pill) "
            + "drawsPill=\(drawsRestingPill) shapeVisible=\(model.shapeVisible) catcher=\(hitPanel.isVisible) extraPills=\(displays.extraPills.count) "
            + "screens=[\(screens.joined(separator: ", "))] | pause=\(IrisPause.shared.isPaused ? IrisPause.shared.label : "off") "
            + "wings=\(model.wings.map { $0.rightSource == .paused ? "paused" : "on" } ?? "none") phase=\(model.phase) | \(QuietCenter.shared.stateLine)"
    }

    // MARK: iris-ctl (all privileged: IrisControl.accept checks the token, S-A1)

    static let displayHooks: Set<String> = [
        "island-display-state", "island-fake-notchless", "island-display-mode", "island-pause",
        "island-quiet-fake", "island-held-demo", "island-pill-menu",
    ]

    func runDisplayHook(_ command: String, args: [String]) {
        DebugLog.write("test hook: \(command) \(args.joined(separator: " "))")
        switch command {
        case "island-display-state":
            QuietCenter.shared.evaluate()
        // Debug only: the floating pill on the built-in display (never persisted).
        case "island-fake-notchless":
            prefs.fakeNotchless = args.first == "on"
        // Persisted: put it back after a test (default: pointer).
        case "island-display-mode":
            if let m = args.first.flatMap(IslandDisplayMode.init(rawValue:)) { prefs.displayMode = m }
        case "island-pause":
            switch args.first {
            case "off", "resume": IrisPause.shared.resume()
            case "tomorrow": IrisPause.shared.pause(.tomorrow)
            case "forever", "indefinitely": IrisPause.shared.pause(.indefinitely)
            case let s? where Double(s) != nil: IrisPause.shared.pause(until: .now.addingTimeInterval(Double(s)!))
            default: IrisPause.shared.pause(.hour)
            }
        // Pretend signals: fullscreen | sharing | focus | off (off re-checks: held notices replay).
        case "island-quiet-fake":
            switch args.first {
            case "fullscreen": QuietCenter.shared.fake = QuietSignals(fullScreenDisplay: displays.placement?.display.id ?? 1)
            case "sharing": QuietCenter.shared.fake = QuietSignals(sharing: "test")
            case "focus": QuietCenter.shared.fake = QuietSignals(focus: true)
            default: QuietCenter.shared.fake = nil
            }
            QuietCenter.shared.recheck()
        // Holds a sample result under a pretend share, then ends it: the capsule. Nothing real
        // is held or answered.
        case "island-held-demo":
            QuietCenter.shared.fake = QuietSignals(sharing: "test")
            showResult(IslandSamples.result(undo: false))
            let wait = Double(args.first ?? "") ?? 0.6
            DispatchQueue.main.asyncAfter(deadline: .now() + wait) {
                QuietCenter.shared.fake = nil
                QuietCenter.shared.recheck()
            }
        // The pill's right-click menu; closes itself after N s (default 4) so captures can't hang.
        case "island-pill-menu":
            let seconds = Double(args.first ?? "") ?? 4
            PillMenu.show(for: self, autoCancel: seconds)
        default: break
        }
        DebugLog.write(displayStateLine)
    }
}

/// A static black pill on another display ("All displays"). Click-through: the live island
/// moves to a display as soon as the pointer gets there, so clicks land on its own catcher.
final class FloatingPillWindow: OverlayPanel {
    private let pill = NSHostingView(rootView: FloatingPillShape(paused: false))

    init() {
        super.init(level: .popUpMenu, takesKey: false)
        ignoresMouseEvents = true
        pill.sizingOptions = []
        contentView = pill
    }

    func show(_ rect: CGRect, paused: Bool) {
        if frame != rect { setFrame(rect, display: true) }
        pill.rootView = FloatingPillShape(paused: paused)
        if !isVisible { orderFrontRegardless() }
    }
}

/// Flat solid black, crisp continuous capsule (no shadow, glow or gradient: I-24).
struct FloatingPillShape: View {
    var paused: Bool
    var body: some View {
        Capsule(style: .continuous).fill(Color.black)
            .overlay {
                if paused {
                    Image(systemName: "pause.fill").font(.system(size: 8, weight: .bold)).foregroundStyle(Theme.tertiary)
                }
            }
    }
}
