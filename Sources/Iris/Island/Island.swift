import AppKit
import SwiftUI

/// The camera island. Click the pill (or ⌥Space, or push the pointer into the
/// strip above it) and it grows into pages with a tab bar at the bottom: Shelf,
/// Tools, Clipboard (island v2 I-16, order I-31). A drag melts it into the droplet
/// (I-22, I-28). Results are short notices.
@Observable
@MainActor
final class IslandModel {
    enum Phase: Equatable {
        case collapsed
        /// The pages (IslandPages.swift).
        case open
        /// After an action: `result` (or "Working…" while it's nil), with Undo.
        case result
        /// A drag is on: the ink hangs under the pill as one droplet (the drop target;
        /// IslandInk.swift, DECISIONS I-21).
        case droplet
        /// Notices held while Iris was quiet, as one capsule (QuietMode.swift, I-92).
        case held(HeldSummary)

        var isNotice: Bool {
            switch self {
            case .result, .held: true
            default: false
            }
        }
    }
    var phase: Phase = .collapsed
    /// The page the open island shows, and which way the last switch went (+1 →).
    var page: IslandPage = .shelf
    var pageDirection: CGFloat = 1
    /// The island's reserved band (points): its width, and how far down from the
    /// top of the screen it reaches (the safe-area inset, 47.5 on the reference Mac).
    var island = CGSize(width: 70, height: 47.5)

    /// A floating island (every corner rounded, a small gap above it), never a
    /// notch: it grows out of the system's island and always covers it, so the
    /// camera sits inside it (owner, 2026-12-06).
    /// Measured from a screenshot of the reference Mac (2026-12-06): the system pill is the
    /// camera band's width, 37.5 pt tall, its top 9.5 pt below the screen edge
    /// (it ends 0.5 pt above the bottom of the 47.5 pt safe-area band).
    static let topGap: CGFloat = 9.5
    static let bandBottomInset: CGFloat = 0.5
    /// The pill's height, and the height of the row beside the camera.
    var cameraRow: CGFloat { island.height - Self.topGap - Self.bandBottomInset }
    struct Shape: Equatable { var size: CGSize; var radius: CGFloat }

    /// The system pill Iris grows out of and folds back into: the plain pill,
    /// or a live activity's wider one (SystemIsland). Top is from the screen
    /// edge; offsetX is its center relative to the panel's.
    var pillSize = CGSize(width: 69, height: 37.5)
    var pillTop: CGFloat = 9.5
    var pillOffsetX: CGFloat = 0
    /// pillSize is the winged pill (Iris's own live activity), not macOS's.
    var pillIsWinged = false
    /// The result notice is the small success capsule (see `shape`).
    var resultIsCompact: Bool { phase == .result && result.map { !$0.failed } == true && !resultUndone }

    var shape: Shape {
        switch phase {
        case .collapsed: return Shape(size: pillSize, radius: min(pillSize.width, pillSize.height) / 2)
        // Opens DOWN and WIDE into a box (owner, 2026-12-06, the Dynamic Island
        // reference): the camera row on top, the page underneath, tabs at the bottom.
        case .open: return Shape(size: pageSize(page), radius: 34)
        // A success is a small capsule around the pill for 2 s (owner, 2026-12-07: "super
        // small … maybe 2 seconds"); only a failure (or "working") gets the full card.
        case .result:
            if resultIsCompact { return Shape(size: CGSize(width: 300, height: 46), radius: 23) }
            return Shape(size: CGSize(width: 600, height: 150), radius: 34)
        case .droplet: return Shape(size: CGSize(width: 96, height: 96), radius: 48)
        case .held: return Shape(size: CGSize(width: 540, height: 46), radius: 23)
        }
    }

    func pageSize(_ p: IslandPage) -> CGSize {
        IslandPageLayout.size(p, shelfCount: shelfCount, maxHeight: maxBoxHeight)
    }
    /// The Shelf page sizes itself by this (the controller keeps it current).
    var shelfCount = 0
    /// The tallest the island may get: 70 % of the screen (then the Shelf scrolls).
    var maxBoxHeight: CGFloat = 820
    /// Open boxes start higher than the resting pill: the system pill grows a
    /// little when it's pressed (or shows a live activity) and peeked out above
    /// a box that started at its resting top (owner screenshot, 2026-12-06).
    static let openTop: CGFloat = 3
    var shapeTop: CGFloat {
        switch phase {
        case .collapsed: pillTop
        case .droplet: pillTop + pillSize.height + InkSim.dropBelowPill - 48
        default: Self.openTop
        }
    }

    /// What's drawn right now. Width, height and corner radius move on their own
    /// springs (IslandController.set), so the island stretches sideways first
    /// and then drops open, and folds back up into the pill the other way.
    var liveSize = CGSize(width: 70, height: 43.5)
    /// The black shape is drawn only while open or animating; at rest the
    /// system's own island shows.
    var shapeVisible = false
    var liveTop: CGFloat = 9.5
    var liveOffsetX: CGFloat = 0

    // MARK: Iris's own live activity ("wings", Wings.swift)
    /// Each wing's width beside the pill (the camera stays clear between them).
    static let wingWidth: CGFloat = 68
    /// The system pill under the pointer, measured pixel by pixel with macOS's
    /// pill alone (2026-12-06, Iris quit): rows 6.5–50.0 pt, i.e. 43.5 tall from
    /// 6.5. The winged pill takes exactly this while hovered, so macOS's pill
    /// never shows above or below it (owner bug report: it poked out 0.5 pt).
    static let hoverPillTop: CGFloat = 6.5
    static let hoverPillHeight: CGFloat = 43.5
    /// The winged pill at rest = macOS's own LIVE-ACTIVITY pill, not the bare one
    /// (owner, 2026-12-06: the resting-pill height was "still not the correct
    /// size"): 40 pt tall, its top 7 pt down (Accessibility, Screen Recording's
    /// compact activity: 130 × 40 at y 7, RESEARCH.md). Hovered it takes the
    /// union with macOS's hover pill: 6.5…50 (hoverPillTop/Height).
    /// Owner-tunable since 2026-12-06 (Settings › Island fit; defaults 7 / 40).
    static var wingTop: CGFloat { CGFloat(IrisSettings.shared.wingTop) }
    static var wingHeight: CGFloat { CGFloat(IrisSettings.shared.wingHeight) }
    /// Hovered: the union of the winged pill and macOS's hover pill.
    static var wingHoverTop: CGFloat { min(wingTop, hoverPillTop) }
    static var wingHoverHeight: CGFloat { max(wingTop + wingHeight, hoverPillTop + hoverPillHeight) - wingHoverTop }
    /// What the wings show; nil = no wings. The controller clears it while a
    /// system live activity shows.
    var wings: Wings?
    /// Bumped to pulse the pill once.
    var pulse = 0

    // MARK: Drops on the open island
    /// A drag is in progress over the open island: drop catchers are laid over
    /// the pages (and tiles light up by what's dragged).
    var dragActive = false
    /// How many things are dragged (header).
    var dragCount = 0
    /// A tab a drag is resting on (spring-loaded).
    var tabDragHover: IslandPage?
    var dropKinds: Set<DragKind> = []
    /// False in snapshots: ImageRenderer can't draw the NSView drop catchers.
    var liveDrops = true

    // MARK: Shelf page (ShelfPage.swift)
    var shelfSelection = ShelfSelection()
    var shelfScroll: CGFloat = 0
    var shelfHover: UUID?
    /// The selection rectangle being dragged (grid content coordinates).
    var marquee: CGRect?
    var shelfDropTargeted = false
    /// Stacks (I-36): the stack the Shelf page is in (nil = the whole Shelf), and which way the
    /// last move went (+1 into a stack, -1 back out).
    var shelfStack: UUID?
    var shelfStackDirection: CGFloat = 1
    /// A drag rests on this tile: a stack takes files from anywhere; a loose tile takes Shelf
    /// tiles (they stack). Highlighted on the tile.
    var shelfDropTile: UUID?
    /// The stack's name is being edited (the header shows a field).
    var stackRenaming = false
    var stackNameDraft = ""
    /// `iris-ctl island-shelf-testonly on`: the page shows only `iris-test-*` tiles (captures).
    var shelfTestOnly = false

    // MARK: Tools page (ToolsPage.swift)
    var toolsSubject = ToolsSubject()

    // MARK: Clipboard page (ClipboardPage.swift)
    /// The search field's text (the field has the keyboard while the page shows).
    var clipQuery = ""
    var clipFilter: ClipFilter = .all
    /// Selected clips (Finder rules, like the Shelf: click, ⌘-click, ⇧-click; ↑/↓ move).
    var clipSelection = ShelfSelection()
    /// Bumped to put the keyboard in the search field (⌘F, typing elsewhere on the page).
    var clipFocus = 0
    /// The clip ↑/↓ moves from (the moving end of a ⇧ selection).
    var clipCursor: UUID?
    /// `iris-ctl island-clip-demo on`: the page shows a synthetic, in-memory history on a
    /// private pasteboard (recordings never show — or touch — the owner's clipboard).
    var clipDemo: ClipboardWatcher?
    /// A short confirmation in the page's hint row ("Copied", "On the Shelf"…).
    var clipFlash: String?

    // MARK: Ink (IslandInk.swift)
    /// The droplet's mood and what's dragged (its light), the busy progress, a caption under it.
    var inkMood: InkMood = .rest
    var inkKind: InkKind = .file
    var inkProgress: Double?
    var inkCaption: String?
    /// The pill's amber heartbeat (something waits on you) is playing.
    var heartbeat = false
    /// Shelf tiles that just arrived from a drop: they fall in with a squash when the Shelf pours open.
    var shelfArriving: Set<UUID> = []
    /// Snapshots draw the black box in SwiftUI (ImageRenderer can't see the Metal ink).
    var drawsInk = false

    // MARK: Result (Notices.swift)
    var result: ActionResult?
    var resultUndone = false
}

@MainActor
final class IslandController {
    /// The panel's resting size. It grows (top pinned) while a tall page shows
    /// (`ensureCanvas`) and comes back after the island folds.
    static let canvas = CGSize(width: 1000, height: 470)
    /// Below the box: its shadow.
    static let shadowRoom: CGFloat = 70
    let panel = OverlayPanel(level: .popUpMenu)
    /// Sits exactly on the island while it's collapsed: click it to open.
    /// (With wings showing it also covers them: tap a wing → glance.)
    let hitPanel = OverlayPanel(level: .popUpMenu, takesKey: false)
    private let catcher = ClickCatcher()
    let model = IslandModel()
    /// Long local jobs (IslandFeed.swift).
    let feed = IslandFeed()
    let shelf: ShelfStore
    let outcomes: OutcomeLog
    var collapseWork: DispatchWorkItem?
    /// Island features' timers, observers and queue (IslandFeatures.swift).
    var features = IslandFeatureState()
    /// The ink: renderer, droplet choreography, timers (IslandInk.swift).
    var inkState = IslandInkState()
    /// Which display the island is on and how (FloatingPillDisplays.swift, I-90).
    var displays = IslandDisplayState()

    var phase: IslandModel.Phase { model.phase }
    /// Where the island is, in screen coordinates (hover target).
    var islandScreenRect: NSRect = .zero
    /// The current capsule, in screen coordinates.
    var shapeScreenRect: NSRect {
        let f = panel.frame
        let s = model.shape.size
        return NSRect(x: f.midX - s.width / 2, y: f.maxY - model.shapeTop - s.height, width: s.width, height: s.height)
    }

    init(shelf: ShelfStore? = nil, outcomes: OutcomeLog? = nil) {
        self.shelf = shelf ?? IrisServices.shared.shelf
        self.outcomes = outcomes ?? IrisServices.shared.outcomes
        installInk(IslandView(model: model, shelf: self.shelf,
                              feed: feed, handlers: IslandHandlers.make(for: self)))
        panel.ignoresMouseEvents = true
        ShelfQuickLook.islandLevel = panel.level
        // Quick Look closed: the open island takes the keyboard back. A closed one must not keep
        // it (AppKit hands key back to the last key window, which would swallow your typing).
        ShelfQuickLook.shared.onClose = { [weak self] in
            // AppKit hands key back a beat after Quick Look orders out: check again shortly after,
            // or a closed island stayed key and took the next typing (B-154, seen with ql-state).
            for delay in [0.0, 0.15, 0.4] {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                    guard let self else { return }
                    if self.model.phase == .open { if delay == 0 { self.panel.makeKey() } }
                    else if self.panel.isKeyWindow { self.panel.resignKey() }
                }
            }
        }
        catcher.onClick = { [weak self] in
            guard let self else { return }
            // Paused: the click shows the menu (Resume is in it; I-93).
            if IrisPause.shared.isPaused { PillMenu.show(for: self); return }
            if ClipStackPill.handleClick(self.model.wings) { return } // paste stack hook (I-120)
            self.open()
        }
        catcher.onMenu = { [weak self] in if let self { PillMenu.show(for: self) } }
        catcher.onMove = { [weak self] in if self?.model.wings != nil { self?.followHover() } }
        hitPanel.contentView = catcher
        layout()
        panel.orderFrontRegardless()
        hitPanel.orderFrontRegardless()
        NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: panel, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                // Not while Iris's own drag out of the Shelf is running. Deferred a beat: a
                // drag starting where you clicked melts the window instead (IslandInk.swift).
                if self.model.phase == .open, !self.features.draggingOut, !ShelfQuickLook.isVisible, !AirDrop.shared.isPresenting {
                    self.outsideClick(" (Iris lost key focus)")
                } else if self.model.phase == .open {
                    DebugLog.write("outside click: lost key focus, kept open (drag out \(self.features.draggingOut), Quick Look \(ShelfQuickLook.isVisible), AirDrop \(AirDrop.shared.isPresenting))")
                }
            }
        }
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, event.window === self.panel else { return event }
            return self.handleKey(event) ? nil : event
        }
        startFeatures()
        installDisplays()
    }

    /// Screens changed (added, removed, resized), the display mode changed, or launch: re-place
    /// the island (I-90: the hardware pill, Iris's own pill, or nowhere) and lay it out.
    func layout() {
        refreshPlacement()
        layoutGeometry()
    }

    /// Grow the panel (top pinned) so a box `height` tall and its shadow fit. Grows
    /// at once (before the box does); shrinks back only once folded (`afterCollapse`).
    func ensureCanvas(_ height: CGFloat) {
        guard let screen = NSScreen.islandScreen else { return }
        // Room for the jelly overshoot (≈15 % on an open) and the shadow.
        let need = min(screen.frame.height, max(Self.canvas.height, height * 1.16 + IslandModel.openTop + Self.shadowRoom))
        let f = panel.frame
        guard need > f.height + 0.5 else { return }
        panel.setFrame(NSRect(x: f.minX, y: f.maxY - need, width: f.width, height: need), display: true)
    }

    func resetCanvas() {
        let f = panel.frame
        guard model.phase == .collapsed, f.height != Self.canvas.height else { return }
        panel.setFrame(NSRect(x: f.minX, y: f.maxY - Self.canvas.height, width: f.width, height: Self.canvas.height), display: true)
    }

    /// The click target over the pill, widened over the wings while they show.
    func layoutHitPanel() {
        guard let screen = NSScreen.islandScreen else { return }
        let island = islandScreenRect
        let shape = model.wings != nil ? wingRest : restingPill
        hitPanel.setFrame(NSRect(x: island.midX - shape.size.width / 2, y: screen.frame.maxY - shape.top - shape.size.height,
                                 width: shape.size.width, height: shape.size.height), display: true)
    }

    /// Click on the island (or ⌥Space): the pages, on `page` (the Shelf by default),
    /// with the keyboard. Esc, a click elsewhere or another app taking focus closes it.
    func open(page: IslandPage? = nil) {
        if model.phase == .open {
            if let page { switchPage(page) }
            openedByHover = false
            openedByDrag = false
            panel.makeKey()
            return
        }
        guard model.phase == .collapsed || model.phase.isNotice || model.phase == .droplet else { return }
        placeForOpen() // on the pointer's display (I-90)
        guard !islandOff else { return }
        features.noticeWork?.cancel()
        openedByHover = false
        openedByDrag = false
        // No page asked for: back where it was if it closed within the remember window (I-40).
        if let page { showPage(page) } else { let r = resumePage(); showPage(r.page, restoring: r.restored) }
        panel.makeKey()
    }

    /// Opened because the pointer was pushed into the strip above the pill: it
    /// doesn't take the keyboard, and it closes when the pointer leaves the
    /// box, unless you've clicked inside it (then it behaves like a click-open).
    var openedByHover = false
    /// Opened by a drag coming up to the top: closes when the drag ends without
    /// a drop, or leaves.
    var openedByDrag = false
    func openByHover() {
        guard model.phase == .collapsed, !liveActivityShowing, !IrisPause.shared.isPaused, !islandOff else { return }
        openedByHover = true
        openedByDrag = false
        let r = resumePage()
        showPage(r.page, restoring: r.restored)
    }

    /// Into the open phase on `page` (from collapsed: the morph out of the pill;
    /// from a notice: box to box).
    func showPage(_ page: IslandPage, restoring: Bool = false) {
        guard model.phase != .open else { switchPage(page); return }
        prepare(page, restoring: restoring)
        model.page = page
        model.shelfCount = shelfEntryIds.count
        ensureCanvas(model.pageSize(page).height)
        set(.open)
    }

    /// Page to page while open: the box springs to the new page's size (corners
    /// follow it), the tab capsule slides, the pages slide past each other.
    func switchPage(_ page: IslandPage) {
        guard model.phase == .open, page != model.page else { return }
        prepare(page)
        // The direction first, rendered, so the leaving page's transition knows it.
        model.pageDirection = page.index > model.page.index ? 1 : -1
        let target = model.pageSize(page)
        ensureCanvas(target.height)
        DispatchQueue.main.async { [weak self] in
            guard let self, self.model.phase == .open else { return }
            DebugLog.write("page: \(self.model.page.rawValue) → \(page.rawValue) \(Int(target.width))×\(Int(target.height))")
            withAnimation(Self.pageSpring) {
                self.model.page = page
                self.model.liveSize = target
            }
        }
    }

    /// The box-to-box spring (page switches, the Shelf growing): soft, a hint of bounce.
    static var pageSpring: Animation { Theme.motion(.spring(response: 0.5, dampingFraction: 0.8)) }
    var isKey: Bool { panel.isKeyWindow }

    /// The only hover trigger (owner, 2026-12-06): the strip between the top of
    /// the pill and the bezel, across the pill's width. Push the pointer up
    /// through the island and it opens; resting on the pill itself doesn't.
    /// +1 above the screen: pushed all the way up, the pointer reports
    /// y == maxY, which a plain NSRect.contains treats as outside.
    var topEdgeZone: NSRect {
        guard let screen = NSScreen.islandScreen else { return .zero }
        guard !islandOff else { return .zero }
        // Floating pills sit a few points under the edge (I-90): the strip is that gap, at least 2 pt.
        let gap = max(2, restingPill.top)
        return NSRect(x: islandScreenRect.minX, y: screen.frame.maxY - gap, width: islandScreenRect.width, height: gap + 1)
    }

    /// The pill's hover target in screen coordinates.
    var pillHoverZone: NSRect {
        guard let screen = NSScreen.islandScreen else { return .zero }
        return NSRect(x: islandScreenRect.midX - 40, y: screen.frame.maxY - 50, width: 80, height: 51)
    }

    /// Whether the island opened over a live activity. Only then does closing
    /// ask macOS again: a click ON the pill gives it a transient "pressed"
    /// frame (bigger, off-center), and folding into that made the close slide
    /// sideways (recorded 2026-12-06).
    private var openedOverLiveActivity = false

    /// Where the system pill is right now (a live activity makes it wider).
    func refreshPill(closing: Bool = false) {
        guard let screen = NSScreen.islandScreen else { return }
        // A live activity belongs to the hardware pill only (a floating pill never has one).
        let live = (closing && !openedOverLiveActivity) || isFloating ? nil : SystemIsland.steadyLiveRect
        if !closing { openedOverLiveActivity = live != nil }
        model.pillIsWinged = false
        // Iris's own live activity: the resting pill plus a wing each side
        // (only while no system activity shows; the controller clears `wings`
        // then). Opens out of it and folds back into it.
        if live == nil, model.wings != nil, !liveActivityShowing {
            // Hover height while the pointer is on the pill, so macOS's grown
            // pill doesn't poke out of the winged one.
            let hover = pillHoverRect.contains(NSEvent.mouseLocation)
            let w = hover ? wingHover : wingRest
            model.pillSize = w.size
            model.pillTop = w.top
            model.pillOffsetX = 0
            model.pillIsWinged = true
            return
        }
        // The pointer on the pill makes macOS grow it (measured from a recording,
        // 2026-12-06: 79.5 x 43 pt, 7 pt down, vs 69 x 37.5 at rest). Clicking the
        // pill to close leaves the pointer there, so land on the hover shape.
        let mouse = NSEvent.mouseLocation
        let hoverZone = pillHoverRect
        if live == nil, hoverZone.contains(mouse) {
            let h = hoverPill
            model.pillSize = h.size
            model.pillTop = h.top
            model.pillOffsetX = 0
            return
        }
        if let live {
            model.pillSize = live.size
            model.pillTop = screen.frame.maxY - live.maxY
            model.pillOffsetX = live.midX - panel.frame.midX
        } else {
            let r = restingPill
            model.pillSize = r.size
            model.pillTop = r.top
            model.pillOffsetX = 0
        }
    }

    /// Where the pointer makes macOS grow the pill to its hover shape.
    /// Where the pointer makes macOS show its bigger "hover" pill: anywhere in the menu bar
    /// of the island's screen, not only over the pill (owner, 2026-12-07). +1 above the top
    /// edge: pushed all the way up, the pointer reports y == maxY.
    var pillHoverRect: NSRect {
        guard let screen = NSScreen.islandScreen else { return .zero }
        let bar = max(24, screen.frame.maxY - screen.visibleFrame.maxY)
        return NSRect(x: screen.frame.minX, y: screen.frame.maxY - bar, width: screen.frame.width, height: bar + 1)
    }

    /// True while a live activity owns the pill: a click there is macOS's.
    var liveActivityShowing: Bool { !isFloating && SystemIsland.steadyLiveRect != nil }

    /// ⌥Space: open (with the keyboard) or close.
    func togglePages() {
        if model.phase == .open { collapse() } else { open() }
    }

    func collapse() {
        collapseWork?.cancel()
        features.noticeWork?.cancel()
        if panel.isKeyWindow { panel.resignKey() }
        let wasOpen = model.phase != .collapsed
        if model.stackRenaming { shelfCommitRename(model.stackNameDraft) }
        if model.phase == .open { captureRecall() }
        set(.collapsed)
        if wasOpen { afterCollapse() }
    }

    func set(_ phase: IslandModel.Phase) {
        let from = model.phase
        guard from != phase else { return }
        let target = { () -> IslandModel.Shape in
            let saved = model.phase; model.phase = phase; let t = model.shape; model.phase = saved; return t
        }()
        panel.ignoresMouseEvents = phase == .collapsed
        // Closing with Quick Look up (⌥Space, a notice taking over): it goes too, and with it
        // the Space / Esc / ← / → it holds system-wide; otherwise the next space typed in
        // another app was eaten (B-154).
        if phase == .collapsed, ShelfQuickLook.isVisible || ShelfQuickLook.shared.heldKeys > 0 {
            DebugLog.write("quick look: island closing, closing it too")
            ShelfQuickLook.shared.close()
        }
        if phase == .collapsed, catcherWanted { hitPanel.orderFrontRegardless() } else { hitPanel.orderOut(nil) }
        // Only the box takes the pointer; the rest of the big panel lets clicks through (I-41).
        DispatchQueue.main.async { [weak self] in self?.updatePassThrough() }

        if phase == .droplet {
            // Melt: the window (or the pill) becomes the droplet; the ink's own springs
            // do the motion (InkSim), the content just fades out.
            if panel.isKeyWindow { panel.resignKey() }
            if from == .collapsed { refreshPill() }
            model.shapeVisible = true
            withAnimation(.easeIn(duration: 0.12)) { model.phase = .droplet }
            return
        }
        if from == .droplet, phase != .collapsed {
            // Pour open out of the droplet.
            ensureCanvas(target.size.height)
            withAnimation(.spring(response: 0.45, dampingFraction: 0.78)) {
                model.phase = phase
                model.liveSize = target.size
                model.liveTop = IslandModel.openTop
                model.liveOffsetX = 0
            }
            return
        }

        if from == .collapsed {
            // OUT of the pill. First draw the black shape exactly on the system
            // pill (live activity or not) with no animation, and let that frame
            // render; only then spring it open. Doing both in one turn merged
            // them, so the box just appeared at full size (owner recording).
            refreshPill()
            var t = Transaction(); t.disablesAnimations = true
            withTransaction(t) {
                model.liveSize = model.pillSize
                model.liveTop = model.pillTop
                model.liveOffsetX = model.pillOffsetX
                model.shapeVisible = true
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.model.phase == from else { return }
                // Taller first, fast (owner, 2026-12-07: "needs to get taller much quicker"),
                // then wider a beat behind.
                withAnimation(.spring(response: 0.36, dampingFraction: 0.78).delay(0.05)) {
                    self.model.liveSize.width = target.size.width
                    self.model.liveOffsetX = 0
                }
                withAnimation(.spring(response: 0.22, dampingFraction: 0.8)) {
                    self.model.liveSize.height = target.size.height
                    self.model.liveTop = IslandModel.openTop
                }
                withAnimation(.spring(response: 0.32, dampingFraction: 0.85).delay(0.04)) { self.model.phase = phase }
            }
        } else if phase == .collapsed {
            for t in stride(from: 0.0, through: 1.0, by: 0.1) {
                DispatchQueue.main.asyncAfter(deadline: .now() + t) {
                    DebugLog.write(String(format: "  +%.1fs system pill (raw AX): %@", t, String(describing: SystemIsland.liveActivityRect())))
                }
            }
            // INTO the pill, in one motion, onto wherever the system pill is now.
            refreshPill(closing: true)
            let pill = model.pillSize
            withAnimation(.easeIn(duration: 0.1)) { model.phase = phase }
            withAnimation(.spring(response: 0.4, dampingFraction: 1.0).delay(0.02)) {
                model.liveSize = pill
                model.liveTop = model.pillTop
                model.liveOffsetX = model.pillOffsetX
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.55) { [weak self] in
                guard let self, self.model.phase == .collapsed else { return }
                // Folded into Iris's wings (or its own floating pill, I-90): they stay drawn.
                self.model.shapeVisible = self.model.wings != nil || self.drawsRestingPill
                // A transient island (built-in only, lid closed) goes away entirely.
                if self.displays.transient { self.layout() }
            }
        } else {
            // Box to box (pages ↔ notices): one soft spring.
            ensureCanvas(target.size.height)
            withAnimation(.spring(response: 0.45, dampingFraction: 0.78)) {
                model.phase = phase
                model.liveSize = target.size
            }
        }
    }

}

struct IslandView: View {
    @Bindable var model: IslandModel
    let shelf: ShelfStore
    /// The Clipboard page's history (the app's watcher when nil).
    var clipboard: ClipboardWatcher?
    /// Long local jobs (the wings read it).
    var feed = IslandFeed()
    /// What the buttons, tiles and drop targets do (wired by IslandController).
    var handlers = IslandHandlers()

    /// Keep this much clear in the middle of the top row: the camera (the
    /// plain pill's width when it opened out of Iris's wings).
    private var cameraGap: CGFloat { (model.pillIsWinged ? model.island.width - 1 : model.pillSize.width) + 40 }
    /// Content fades in once the box has mostly opened.
    private var contentIn: AnyTransition {
        .asymmetric(
            insertion: .modifier(active: IslandContentPhase(progress: 0), identity: IslandContentPhase(progress: 1))
                .animation(.spring(response: 0.4, dampingFraction: 0.86).delay(0.14)),
            removal: .modifier(active: IslandContentPhase(progress: 0), identity: IslandContentPhase(progress: 1))
                .animation(.easeIn(duration: 0.12)))
    }

    var body: some View {
        let size = model.liveSize
        // Corners follow the size, never animated on their own: a box keeps its
        // 34 pt corners, and anything shorter than that is a capsule, so the
        // shape stays an island all the way into the pill (a separate radius
        // spring made it a square block mid-close, recorded 2026-12-06).
        let outline = RoundedRectangle(cornerRadius: min(34, min(size.width, size.height) / 2), style: .continuous)
        ZStack(alignment: .top) {
            // Something new waits: a soft gold ring breathes around the pill (any
            // pill: plain, winged or a system live activity's) — never over it.
            if model.phase == .collapsed {
                PulseRing(trigger: model.pulse)
                    .frame(width: model.pillSize.width, height: model.pillSize.height)
                    .padding(.top, model.pillTop)
                    .offset(x: model.pillOffsetX)
                    .allowsHitTesting(false)
            }
            // The black itself is the ink (InkRenderer, Metal), under this view, and this
            // view is masked to the ink's body. Here only a 2 % fill, so a click on the ink
            // lands in Iris rather than falling through to the app below.
            Group {
                if model.drawsInk {
                    outline
                        .fill(Color.black)
                        .overlay(outline.strokeBorder(Color.white.opacity(model.phase == .collapsed ? 0 : 0.07), lineWidth: 0.5))
                        .shadow(color: .black.opacity(model.phase == .collapsed ? 0 : 0.55), radius: 24, y: 10)
                } else {
                    outline.fill(Color.black.opacity(model.phase == .droplet ? 0 : 0.02))
                }
            }
                .overlay(alignment: .top) {
                    content
                        .frame(width: model.shape.size.width, height: model.shape.size.height, alignment: .top)
                        .frame(width: size.width, height: size.height, alignment: .top)
                        // Live, the ink's own mask clips the content (it follows the jelly).
                        .clipShape(model.drawsInk ? AnyShape(outline) : AnyShape(Rectangle().inset(by: -400)))
                }
                .frame(width: size.width, height: size.height)
                .opacity(model.shapeVisible ? 1 : 0)
                .padding(.top, model.liveTop)
                .offset(x: model.liveOffsetX)
            if model.phase == .droplet {
                DropletLayer(model: model, handlers: handlers)
                    .transition(.opacity.animation(.easeOut(duration: 0.18)))
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel("Iris droplet: drop here")
                    .announces(model.inkCaption)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .environment(\.colorScheme, .dark)
    }

    @ViewBuilder private var content: some View {
        switch model.phase {
        case .collapsed:
            if let wings = model.wings {
                WingsView(wings: wings, cameraWidth: model.island.width - 1, height: model.pillSize.height)
                    // In after the wings have spread; out at once when the island opens
                    // (lingering, the ring and count rode up into the open box).
                    .transition(.asymmetric(insertion: .opacity.animation(.easeOut(duration: 0.25).delay(0.12)),
                                            removal: .opacity.animation(.easeOut(duration: 0.08))))
            } else {
                Color.clear
            }
        case .open: pages.transition(contentIn)
        case .result:
            ResultNotice(model: model, handlers: handlers, cameraGap: cameraGap).transition(contentIn)
                .announces(model.result.map { r in [r.failed ? "Didn't work: \(r.title)" : r.title, r.detail].compactMap { $0 }.joined(separator: ". ") })
        case .droplet:
            Color.clear
        case .held(let summary):
            HeldCapsule(summary: summary, cameraGap: cameraGap) { QuietCenter.shared.onCapsuleTap() }.transition(contentIn)
        }
    }

    /// Items on the Shelf (captures mode: only the synthetic ones).
    private var shelfTotal: Int {
        model.shelfTestOnly ? shelf.items.filter { $0.title.hasPrefix("iris-test-") }.count : shelf.items.count
    }

    // MARK: Pages

    /// The page (each laid out at its own size, so the one leaving keeps its
    /// layout while the box springs to the new size) and the tab bar, pinned to
    /// the bottom of the box's target size so it rides the same spring.
    private var pages: some View {
        let p = model.page
        return ZStack(alignment: .top) {
            page(p)
                .frame(width: model.pageSize(p).width, height: model.pageSize(p).height, alignment: .top)
                .id(p)
                .transition(.islandPage(direction: model.pageDirection))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .overlay(alignment: .bottom) {
            IslandTabBar(model: model, handlers: handlers, shelfCount: shelfTotal)
                .padding(.bottom, 12)
        }
        .overlay(alignment: .bottomLeading) {
            // Beside the tabs, only on boxes wide enough for both (I-101).
            if model.pageSize(model.page).width >= 600 {
                UndoCapsule(hiding: model.page == .shelf ? ["shelf"] : [], compact: true)
                    .padding(.leading, Theme.Space.lg).padding(.bottom, 12 + 7)
            }
        }
    }

    @ViewBuilder private func page(_ p: IslandPage) -> some View {
        switch p {
        case .shelf:
            ShelfPage(model: model, shelf: shelf, handlers: handlers, cameraGap: cameraGap)
                // Originals may have moved or gone since: re-check when the Shelf shows.
                .onAppear { shelf.refreshAvailability() }
        case .tools:
            ToolsPage(model: model, handlers: handlers, cameraGap: cameraGap)
        case .clipboard:
            ClipboardPage(model: model, clipboard: model.clipDemo ?? clipboard ?? IrisServices.shared.clipboard,
                          handlers: handlers, cameraGap: cameraGap)
                .equatable()
        }
    }
}

/// Content arriving in the island: a fade and a tiny scale from the top, nothing else — no
/// blur on black (owner's flat rule, I-24; I-104). Reduce Motion: the fade alone.
struct IslandContentPhase: ViewModifier {
    let progress: CGFloat
    func body(content: Content) -> some View {
        content
            .opacity(progress)
            .scaleEffect(IrisA11y.reduceMotion ? 1 : 0.96 + 0.04 * progress, anchor: .top)
    }
}
