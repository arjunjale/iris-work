import AppKit
import SwiftUI

/// The island features' bookkeeping (lives on IslandController).
struct IslandFeatureState {
    struct Queued { let phase: IslandModel.Phase; let at: Date }
    /// Ends the notice on screen (result / held capsule).
    var noticeWork: DispatchWorkItem?
    /// How many times the notice was kept because the pointer was on it.
    var noticeHolds = 0
    /// Notices waiting for the island to be free.
    var queue: [Queued] = []
    var lastCollapseAt = Date.distantPast
    var lastResultId: UUID?
    /// Instant actions the droplet handed off and that still run (B-152): the wings show them.
    var instantBusy: [UUID: Wings.Background] = [:]
    /// Results from other surfaces that arrived while the droplet was busy: shown once it's
    /// idle again, not dropped (B-152).
    var heldResults: [ActionResult] = []
    /// The droplet's own results (its download): it already showed them, never replayed.
    var dropletResultIds: Set<UUID> = []
    var lastClipId: UUID?
    var watches: [AnyObject] = []
    var wingsTimer: Timer?
    var dragTimer: Timer?
    var dropOutSince: Date?
    var springWork: DispatchWorkItem?
    var tabSpringWork: DispatchWorkItem?
    /// Iris's own drag out of the Shelf is running (don't treat it as a drag in).
    var draggingOut = false
    /// Something was dropped during the current drag (don't close when it ends).
    var droppedThisDrag = false
    /// `iris-ctl island-wings`: sample wings for recordings.
    var forcedWings: Wings?
    var controlObserver: NSObjectProtocol?
    /// Settings › Island fit is being adjusted: sample wings shown until it goes quiet.
    var fitPreviewEnd: DispatchWorkItem?
    /// Ends the Clipboard page's "Copied" line.
    var clipFlashWork: DispatchWorkItem?
    /// Where the open island was when it last closed (IslandMemory.swift, I-40).
    var recall: IslandRecall?
}

extension IslandHandlers {
    @MainActor static func make(for c: IslandController) -> IslandHandlers {
        var h = IslandHandlers()
        h.undo = { [weak c] id in c?.undo(id) }
        h.dismissNotice = { [weak c] in c?.finishNotice(force: true) }
        h.dropletHover = { [weak c] on in c?.dropletHover(on) }
        h.dropletDrop = { [weak c] pb in c?.dropletDrop(pb) ?? false }
        h.selectPage = { [weak c] p in c?.switchPage(p) }
        h.tabDragHover = { [weak c] p, entered in c?.tabDragHover(p, entered) }
        h.tabDrop = { [weak c] p, pb in c?.tabDrop(p, pb) ?? false }
        h.shelfOpen = { [weak c] ids in c?.shelfOpen(ids) }
        h.shelfReveal = { [weak c] in c?.shelfReveal() }
        h.shelfQuickLook = { [weak c] in c?.shelfQuickLook() }
        h.shelfTogglePin = { [weak c] in c?.shelfTogglePin() }
        h.shelfRemove = { [weak c] in c?.shelfRemoveSelected() }
        h.shelfTools = { [weak c] in c?.shelfToTools() }
        h.shelfSelectAll = { [weak c] in c?.shelfSelectAll() }
        h.shelfUndoRemove = { [weak c] in c?.shelfUndoRemove() }
        h.shelfDragOut = { [weak c] began in c?.shelfDragOut(began) }
        h.shelfDropHover = { [weak c] on in c?.model.shelfDropTargeted = on }
        h.shelfDropIn = { [weak c] pb in c?.shelfDropIn(pb) ?? false }
        h.shelfPaste = { [weak c] in _ = c?.shelfDropIn(.general) }
        h.shelfEnterStack = { [weak c] id in c?.shelfEnterStack(id) }
        h.shelfLeaveStack = { [weak c] in c?.shelfLeaveStack() }
        h.shelfMakeStack = { [weak c] in c?.shelfMakeStack() }
        h.shelfUnstack = { [weak c] in c?.shelfUnstack() }
        h.shelfMoveOutOfStack = { [weak c] in c?.shelfMoveOutOfStack() }
        h.shelfBeginRename = { [weak c] in c?.shelfBeginRename() }
        h.shelfCommitRename = { [weak c] name in c?.shelfCommitRename(name) }
        h.shelfStackDrop = { [weak c] target, dragged in c?.shelfStackDrop(onto: target, dragged: dragged) ?? false }
        h.shelfDropIntoStack = { [weak c] pb, id in c?.shelfDropIntoStack(pb, stack: id) ?? false }
        h.shelfAirDrop = { [weak c] in c?.shelfAirDrop() }
        h.airDrop = { [weak c] urls in c?.airDrop(urls) }
        h.toolsDrop = { [weak c] pb in c?.toolsDrop(pb) ?? false }
        h.clipClick = { [weak c] id in c?.clipClick(id) }
        h.clipAction = { [weak c] a in c?.clipAct(a) }
        h.clipTransform = { [weak c] t in c?.clipTransform(t) }
        h.clipCopyText = { [weak c] s in c?.clipCopyText(s) }
        h.clipCommand = { [weak c] cmd in c?.clipCommand(cmd) }
        h.clipFilter = { [weak c] f in
            guard let c else { return }
            withAnimation(Theme.quick) { c.model.clipFilter = f }
            c.clipRefreshSelection()
            c.model.clipFocus += 1
        }
        return h
    }
}

extension IslandController {
    private var services: IrisServices { .shared }

    func startFeatures() {
        let s = services
        features.watches = [
            IslandWatch({ s.drag.isDragging }) { [weak self] d in self?.dragChanged(d) },
            IslandWatch({ s.actions.latest }) { [weak self] r in if let r { self?.showResult(r) } },
            IslandWatch({ s.transfers.active }) { [weak self] t in self?.feed.transfers = t },
            // The tiles the Shelf page shows (stacks are one tile; inside a stack, its items).
            IslandWatch({ [weak self] in self?.shelfEntryIds ?? [] }) { [weak self] ids in self?.shelfChanged(ids) },
            IslandWatch({ s.drag.kinds }) { [weak self] k in
                guard let self, self.model.phase == .open, self.model.dragActive else { return }
                self.model.dropKinds.formUnion(k)
            },
        ]
        feed.transfers = s.transfers.active
        model.shelfCount = shelfEntryIds.count
        installAirDropForActions()
        installOutsideClickWatch()

        // Wings follow the system island (not observable: AX, sampled 0.4 s).
        features.wingsTimer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateWings() }
        }
        installTestHooks()
    }

    // MARK: Shelf size

    /// Items came or went: the Shelf page grows / shrinks with the same spring as a
    /// page switch; the selection forgets what left.
    private func shelfChanged(_ ids: [UUID]) {
        shelfStackCheck()
        let ids = shelfEntryIds
        model.shelfSelection.prune(ids)
        guard ids.count != model.shelfCount else { return }
        let onShelf = model.phase == .open && model.page == .shelf
        if onShelf { ensureCanvas(IslandPageLayout.size(.shelf, shelfCount: ids.count, maxHeight: model.maxBoxHeight).height) }
        withAnimation(Self.pageSpring) {
            model.shelfCount = ids.count
            if onShelf { model.liveSize = model.shape.size }
        }
        let grid = ShelfGridLayout(count: ids.count, maxGridHeight: model.maxBoxHeight - IslandPageLayout.shelfChrome)
        if model.shelfScroll > grid.maxScroll { model.shelfScroll = grid.maxScroll }
    }

    // MARK: Wings

    /// Settings › Island fit changed: re-lay out, and preview the wings for 4 s (sample
    /// ones when nothing is live) so the owner can match the real pill by eye.
    func applyWingGeometry() {
        layout()
        let previewing = features.fitPreviewEnd != nil
        if model.wings == nil, features.forcedWings == nil || previewing {
            features.forcedWings = IslandSamples.wings
            updateWings()
        }
        features.fitPreviewEnd?.cancel()
        let end = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.features.fitPreviewEnd = nil
            if self.features.forcedWings == IslandSamples.wings { self.features.forcedWings = nil; self.updateWings() }
        }
        features.fitPreviewEnd = end
        DispatchQueue.main.asyncAfter(deadline: .now() + 4, execute: end)
        guard model.phase == .collapsed, model.wings != nil else { return }
        refreshPill()
        var t = Transaction(); t.disablesAnimations = true
        withTransaction(t) {
            model.liveSize = model.pillSize
            model.liveTop = model.pillTop
        }
    }

    func updateWings() {
        let live = liveActivityShowing
        // Iris's own wings: long local jobs; none while a system live activity owns the pill (I-7),
        // none where the island is off or its floating pill is hidden (full screen), only the
        // paused mark while paused (I-93).
        let hidden = islandOff || (isFloating && !drawsRestingPill)
        let next: Wings? = live || hidden ? nil : IrisPause.shared.isPaused ? Wings.paused : features.forcedWings ?? ClipStackPill.wings(over: Wings.make(
            transferProgress: feed.transferProgress, transferCount: feed.transfers.count,
            background: Wings.Background.merge(Array(features.instantBusy.values)))) // stack hook (I-120)
        guard next != model.wings else { followHover(); return }
        let had = model.wings != nil
        // Open: the new value is used when it folds back. Same presence: content only.
        guard model.phase == .collapsed, had != (next != nil) else { model.wings = next; return }
        let rest = restingPill
        let plain = rest.size
        if next != nil {
            DebugLog.write("wings: show")
            // Out of the resting pill, sideways: render the pill-sized start frame first.
            var t = Transaction(); t.disablesAnimations = true
            withTransaction(t) {
                model.wings = next
                model.liveSize = plain
                model.liveTop = rest.top
                model.liveOffsetX = 0
                model.shapeVisible = true
            }
            refreshPill()
            DispatchQueue.main.async { [weak self] in
                guard let self, self.model.phase == .collapsed, self.model.wings != nil else { return }
                withAnimation(.spring(response: 0.42, dampingFraction: 0.82)) {
                    self.model.liveSize = self.model.pillSize
                    self.model.liveTop = self.model.pillTop
                }
            }
        } else {
            DebugLog.write("wings: hide (live activity: \(live))")
            model.wings = nil
            withAnimation(.spring(response: 0.36, dampingFraction: 1.0)) {
                model.liveSize = plain
                model.liveTop = rest.top
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self] in
                guard let self, self.model.phase == .collapsed, self.model.wings == nil else { return }
                self.model.shapeVisible = self.drawsRestingPill
                self.refreshPill()
            }
        }
        layoutHitPanel()
    }

    /// Winged and at rest: match macOS's pill growing under the pointer (and
    /// shrinking back), as the close does for the plain pill.
    /// Called on every pointer move near the island (HotEdges, the click
    /// catcher) as well as by the 0.2 s wings timer: macOS grows its pill in
    /// ~0.2 s, so sampling alone let it poke out while ours caught up.
    func followHover() {
        // Winged, or Iris's own floating pill (it swells in the menu bar like macOS's, I-90).
        guard model.phase == .collapsed, model.wings != nil || drawsRestingPill, model.shapeVisible,
              abs(model.liveSize.width - model.pillSize.width) < 0.5 else { return }
        let hover = pillHoverRect.contains(NSEvent.mouseLocation)
        let target = model.wings != nil ? (hover ? wingHover : wingRest) : (hover ? hoverPill : restingPill)
        guard abs(model.pillTop - target.top) > 0.01 || abs(model.pillSize.height - target.size.height) > 0.01
                || abs(model.pillSize.width - target.size.width) > 0.01 else { return }
        refreshPill()
        // As fast as macOS's own growth and never past it (no overshoot).
        withAnimation(.spring(response: 0.2, dampingFraction: 1.0)) {
            model.liveSize = model.pillSize
            model.liveTop = model.pillTop
        }
    }

    /// Something waits on you: the ink's amber heartbeat in the pill (the gold ring over a
    /// system live activity), then `then`.
    func pulse(then: (() -> Void)? = nil) {
        guard model.phase == .collapsed else { then?(); return }
        refreshPill()
        DebugLog.write("pulse")
        inkHeartbeat(then: then)
    }

    // MARK: Drags

    /// The band at the top where a drag counts as "at the island": the top ~120 pt, 800 pt wide.
    var dropZone: NSRect {
        guard let screen = NSScreen.islandScreen else { return .zero }
        let w: CGFloat = 800
        return NSRect(x: islandScreenRect.midX - w / 2, y: screen.frame.maxY - 120, width: w, height: 121)
    }

    private func dragChanged(_ dragging: Bool) {
        features.dragTimer?.invalidate()
        features.dragTimer = nil
        if dragging {
            guard !features.draggingOut else { return }
            features.droppedThisDrag = false
            features.dragTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.dragTick() }
            }
            // The Shelf open (clicked into): it stays, its tiles and stacks are the targets (I-37).
            if shelfHoldsDrags {
                cancelOutsideClose()
                DebugLog.write("shelf: a drag arrives at the open Shelf (it stays open)")
                return
            }
            // The island melts into the droplet (IslandInk.swift).
            inkDragBegan()
        } else {
            features.springWork?.cancel()
            features.tabSpringWork?.cancel()
            model.tabDragHover = nil
            withAnimation(Theme.quick) { model.dragActive = false }
            // The droplet (or the page it poured) and nothing was dropped: back home.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                guard let self, !self.services.drag.isDragging else { return }
                let dropped = self.features.droppedThisDrag
                if self.inkState.flow.stage != .idle {
                    self.inkDragEnded(dropped: dropped)
                    return
                }
                guard self.model.phase == .open, self.openedByDrag, !dropped else { return }
                DebugLog.write("drag: ended without a drop")
                self.collapse()
            }
        }
    }

    /// A drag starting while the Shelf is open (not by hover or by a drag) leaves it open (I-37).
    var shelfHoldsDrags: Bool {
        IslandPrefs.shared.shelfKeepsOpenDuringDrags && model.phase == .open && model.page == .shelf
            && !openedByHover && !openedByDrag && inkState.flow.stage == .idle
    }

    private func dragTick() {
        guard !features.draggingOut else { return }
        let p = NSEvent.mouseLocation
        switch model.phase {
        case .open:
            if !model.dragActive {
                // A drag arriving at an island that was already open.
                model.dropKinds = services.drag.kinds
                model.dragCount = NSPasteboard(name: .drag).pasteboardItems?.count ?? 0
                withAnimation(Theme.quick) { model.dragActive = true }
            }
            guard openedByDrag else { return }
            let stay = shapeScreenRect.insetBy(dx: -48, dy: -48)
            if stay.contains(p) || dropZone.contains(p) {
                features.dropOutSince = nil
            } else if let since = features.dropOutSince {
                if Date.now.timeIntervalSince(since) > 0.3 {
                    features.dropOutSince = nil
                    // Poured from the droplet: melt back into it; else fold.
                    if !inkLeftPoured() { collapse() }
                }
            } else {
                features.dropOutSince = .now
            }
        default:
            // The drag melted the island into the droplet at its start (IslandInk.swift);
            // with a system live activity on the pill, drags leave Iris alone (I-7).
            break
        }
    }

    /// The droplet poured open (a hold): the Shelf, ready to take the drop (work edition: there
    /// is no Drop page).
    func openForDrag(kinds extra: Set<DragKind> = []) {
        let pb = NSPasteboard(name: .drag)
        let payload = DropPayload.from(pb)
        model.dropKinds = services.drag.kinds.union(payload.kinds).union(extra)
        model.dragCount = pb.pasteboardItems?.count ?? 0
        model.dragActive = true
        features.dropOutSince = nil
        collapseWork?.cancel()
        features.noticeWork?.cancel()
        DebugLog.write("drag: open on the Shelf, kinds \(model.dropKinds.map(\.rawValue).sorted())")
        if model.phase == .open {
            switchPage(.shelf)
        } else {
            openedByDrag = true
            openedByHover = false
            showPage(.shelf)
        }
    }

    /// Hand a payload to the services; the island says "Working…" until the
    /// result arrives (then `showResult`).
    func run(_ payload: Task<DropPayload, Never>, on target: DropTarget, convert op: QuickConvert? = nil) {
        model.result = nil
        model.resultUndone = false
        showNotice(.result)
        Task { [weak self] in
            let payload = await payload.value
            guard let self else { return }
            DebugLog.write("drop: \(target.rawValue) convert=\(op?.id ?? "-") files=\(payload.fileURLs.count) links=\(payload.links.count) kinds=\(payload.kinds.map(\.rawValue).sorted())")
            let r = await self.services.actions.perform(payload, on: target, convert: op)
            self.showResult(r)
        }
    }

    // MARK: Pages: what each needs before it shows

    /// Called before a page appears: the Tools subject, a fresh Shelf count.
    func prepare(_ page: IslandPage, restoring: Bool = false) {
        switch page {
        case .tools:
            if restoring {
                break
            } else if !model.shelfSelection.isEmpty {
                setToolsSubject(ToolsSubject(shelfIds: selectedShelfItemIds))
            } else if !model.toolsSubject.shelfIds.isEmpty {
                // The old selection is gone: drop what left the Shelf.
                let keep = model.toolsSubject.shelfIds.filter { shelf.item($0) != nil }
                setToolsSubject(ToolsSubject(shelfIds: keep))
            }
        case .shelf:
            shelfStackCheck()
            model.shelfCount = shelfEntryIds.count
        case .clipboard:
            if !restoring { prepareClipboard() }
        }
    }

    /// Spring-loaded tabs: rest on one during a drag and its page opens.
    fileprivate func tabDragHover(_ page: IslandPage, _ entered: Bool) {
        features.tabSpringWork?.cancel()
        if entered {
            withAnimation(Theme.quick) { model.tabDragHover = page }
            let work = DispatchWorkItem { [weak self] in
                guard let self, self.model.tabDragHover == page else { return }
                self.switchPage(page)
            }
            features.tabSpringWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45, execute: work)
        } else if model.tabDragHover == page {
            withAnimation(Theme.quick) { model.tabDragHover = nil }
        }
    }

    /// Dropped right on a tab: that page takes it.
    fileprivate func tabDrop(_ page: IslandPage, _ pb: NSPasteboard) -> Bool {
        features.tabSpringWork?.cancel()
        model.tabDragHover = nil
        switch page {
        case .shelf:
            guard shelfDropIn(pb) else { return false }
            switchPage(.shelf)
            return true
        case .tools: return toolsDrop(pb)
        case .clipboard: return false
        }
    }

    private func sidebarReveal() { IrisRouter.showSidebar() }

    // MARK: Shelf page

    private var selectedShelfIds: [UUID] { selectedShelfItemIds }

    fileprivate func shelfOpen(_ ids: [UUID]?) {
        for id in ids ?? selectedShelfIds {
            guard let item = shelf.item(id) else { continue }
            // A folder opens in Finder where it lives (else Iris's copy): ShelfStore.openURL.
            if let f = shelf.openURL(for: id) { NSWorkspace.shared.open(f) }
            else if let l = item.link, let u = URL(string: l) { NSWorkspace.shared.open(u) }
            else if let t = item.text { IrisPasteboard.copy(t) }
        }
    }

    fileprivate func shelfReveal() {
        let urls = selectedShelfIds.compactMap { shelf.revealURL(for: $0) }
        if !urls.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(urls) }
    }

    /// Space: Quick Look the selection (Finder's rules). The island keeps the keyboard
    /// focus while Quick Look is up and gets it back when it closes.
    func shelfQuickLook() {
        let items = selectedShelfIds.compactMap { shelf.item($0) }
        guard !items.isEmpty || ShelfQuickLook.isVisible else { return }
        ShelfQuickLook.shared.toggle(items, shelf: shelf)
    }

    /// ⌘P / the tile menu: pin or unpin the selection.
    func shelfTogglePin() {
        let tiles = shelfEntryIds.filter(model.shelfSelection.contains)
        guard !tiles.isEmpty else { return }
        let stacks = tiles.filter(shelf.isStack)
        let items = tiles.filter { !shelf.isStack($0) }
        // Pin all unless they're all pinned already (then unpin), stacks and items alike.
        let all = tiles.allSatisfy { shelf.stack($0)?.isPinned ?? (shelf.item($0)?.isPinned == true) }
        withAnimation(.spring(response: 0.42, dampingFraction: 0.8)) {
            for id in items { shelf.setPinned(id, !all) }
            for id in stacks { shelf.setStackPinned(id, !all) }
        }
        DebugLog.write("shelf: pin toggled on \(tiles.count)")
    }

    /// ⌘⌫ / Remove: off the Shelf (originals are never touched; Iris's own copies go to the
    /// Trash). Undoable through UndoCenter (the bar's Undo, the capsule, ⌘Z), I-101.
    fileprivate func shelfRemoveSelected() {
        let ids = selectedShelfIds
        guard !ids.isEmpty else { return }
        DebugLog.write("shelf: remove \(ids.count) (island)")
        withAnimation(Theme.spring(0.4, 0.8)) {
            shelf.removeUndoably(ids, selecting: { [weak self] back in self?.model.shelfSelection.select(back) })
            model.shelfSelection.clear()
        }
    }

    fileprivate func shelfUndoRemove() {
        UndoCenter.shared.undoLatest(in: ["shelf"])
    }

    fileprivate func shelfToTools() {
        setToolsSubject(ToolsSubject(shelfIds: selectedShelfIds))
        switchPage(.tools)
    }

    fileprivate func shelfSelectAll() {
        withAnimation(Theme.quick) { model.shelfSelection.selectAll(shelfEntryIds) }
    }

    fileprivate func shelfDragOut(_ began: Bool) {
        features.draggingOut = began
        DebugLog.write("shelf: drag out \(began ? "began" : "ended") (\(model.shelfSelection.count) selected)")
        if !began { model.dragActive = false }
    }

    /// Dropped onto the Shelf page (or its tab): kept, the new tiles selected.
    @discardableResult
    func shelfDropIn(_ pb: NSPasteboard) -> Bool {
        let quick = DropPayload.from(pb)
        guard !(quick.isEmpty && quick.kinds.isEmpty) else { return false }
        features.droppedThisDrag = true
        openedByDrag = false
        if !isKey { openedByHover = true }
        // Inside a stack: into that stack.
        let stack = model.phase == .open && model.page == .shelf ? model.shelfStack : nil
        Task { [weak self] in
            let payload = await DropPayload.resolve(pb)
            guard let self, !payload.isEmpty else { return }
            let added = withAnimation(.spring(response: 0.42, dampingFraction: 0.72)) { self.shelf.add(payload, stack: stack) }
            DebugLog.write("shelf: \(added.count) dropped in (island)\(stack == nil ? "" : " into a stack")")
            self.model.shelfSelection.select(added.map(\.id))
            self.model.shelfScroll = 0
        }
        return true
    }

    func showOnShelf(_ ids: [UUID]) {
        // Items in a stack show as their stack.
        let tiles = ids.compactMap { id in shelf.item(id).map { $0.stackId ?? $0.id } }
        model.shelfStack = nil
        model.shelfSelection.select(Array(NSOrderedSet(array: tiles)) as? [UUID] ?? tiles)
        model.shelfScroll = 0
        open(page: .shelf)
    }

    // MARK: Tools page

    func setToolsSubject(_ subject: ToolsSubject) {
        var s = subject
        var payload = DropPayload()
        var previews: [NSImage] = []
        if let d = s.dropped {
            payload = d
            previews = d.fileURLs.prefix(4).map { NSWorkspace.shared.icon(forFile: $0.path) }
            s.title = d.fileURLs.count == 1 ? d.fileURLs[0].lastPathComponent
                : d.fileURLs.isEmpty ? (d.links.first ?? "Text") : "\(d.fileURLs.count) dropped files"
            s.detail = "Dropped here"
        } else {
            let items = s.shelfIds.compactMap { shelf.item($0) }
            payload = Self.merge(items.compactMap { shelf.payload(for: $0.id) })
            previews = items.prefix(4).map { item in
                shelf.thumbnails[item.id] ?? (item.fileURL.map { NSWorkspace.shared.icon(forFile: $0.path) }
                    ?? NSImage(systemSymbolName: item.kind == .link ? "link" : "text.alignleft", accessibilityDescription: nil) ?? NSImage())
            }
            s.title = items.count == 1 ? items[0].title : "\(items.count) items from the Shelf"
            let bytes = items.reduce(Int64(0)) { $0 + shelf.byteCount(of: $1.id) }
            s.detail = items.isEmpty ? "" : "From the Shelf" + (bytes > 0 ? " · \(SidebarFormat.bytes(bytes))" : "")
        }
        let classified = SidebarPayload.payload(payload.fileURLs.map { $0 as NSURL } + payload.links.compactMap { URL(string: $0) as NSURL? })
        s.kinds = payload.kinds.union(classified.kinds).union(payload.text != nil ? [.text] : [])
        s.previews = previews
        model.toolsSubject = s
    }

    static func merge(_ payloads: [DropPayload]) -> DropPayload {
        var out = DropPayload()
        var texts: [String] = []
        for p in payloads {
            out.fileURLs += p.fileURLs
            for l in p.links where !out.links.contains(l) { out.links.append(l) }
            if let t = p.text { texts.append(t) }
            out.kinds.formUnion(p.kinds)
        }
        out.text = texts.isEmpty ? nil : texts.joined(separator: "\n\n")
        return out
    }

    private var toolsPayload: DropPayload {
        if let d = model.toolsSubject.dropped { return d }
        return Self.merge(model.toolsSubject.shelfIds.compactMap { shelf.payload(for: $0) })
    }

    fileprivate func toolsDrop(_ pb: NSPasteboard) -> Bool {
        let quick = DropPayload.from(pb)
        guard !quick.isEmpty || !quick.kinds.isEmpty else { return false }
        features.droppedThisDrag = true
        openedByDrag = false
        if !isKey { openedByHover = true }
        Task { [weak self] in
            let payload = await DropPayload.resolve(pb)
            guard let self, !payload.isEmpty else { return }
            self.setToolsSubject(ToolsSubject(dropped: payload))
            self.switchPage(.tools)
        }
        return true
    }

    // MARK: Keyboard (the island has focus)

    /// The island's keys (I-103, rules at the top of IslandKeyboard.swift): ⌃Tab / ⌃⇧Tab and
    /// ⌘1…⌘3 switch pages; ←/→ switch pages only where the page has no grid; arrows move through
    /// the Shelf and Tools grids; Return = main action, Space = preview, ⌘⌫ = remove,
    /// ⌘Z = undo (UndoCenter); Esc closes; ⌘V pastes (on the Shelf: onto it).
    func handleKey(_ e: NSEvent) -> Bool {
        let editing = panel.firstResponder is NSTextView
        let mods = e.modifierFlags.intersection([.command, .option, .control, .shift])
        if e.keyCode == 53 { // esc
            guard model.phase != .collapsed else { return false }
            if model.phase == .open, model.page == .shelf, model.stackRenaming { shelfCommitRename(nil); return true }
            if model.phase == .open, model.page == .shelf, model.shelfStack != nil, !ShelfQuickLook.isVisible {
                shelfLeaveStack(); return true
            }
            if model.phase == .open, model.page == .clipboard, clipEscape() { return true }
            if model.phase == .open, model.page == .tools, ToolsUI.shared.escape() { return true } // Ask backs out first (I-130)
            if model.phase.isNotice { finishNotice(force: true) } else { collapse() }
            return true
        }
        guard model.phase == .open else { return false }
        let chars = e.charactersIgnoringModifiers ?? ""
        // ⌘, Settings · ⌘Q quit (I-93), like any Mac app's window.
        if mods == .command, chars == "," { collapse(); SettingsWindow.show(); return true }
        if mods == .command, chars == "q" { NSApp.terminate(nil); return true }
        if mods == .command, let d = Int(chars), let page = IslandPage.forDigit(d) { switchPage(page); return true }
        if model.page == .clipboard, handleClipKey(e, mods: mods, editing: editing) { return true }
        if handleSharedKeys(e, mods: mods, editing: editing) { return true }
        guard !editing else { return false }
        if PageKeys.arrowsSwitchPages(model.page), mods.isEmpty || mods == [.function] {
            if e.keyCode == 123 { switchPage(model.page.neighbor(-1)); return true } // ←
            if e.keyCode == 124 { switchPage(model.page.neighbor(1)); return true }  // →
        }
        if mods == .command, chars == "v", model.page != .clipboard { pasteFromClipboard(); return true }
        if model.page == .shelf {
            let tiles = shelfEntryIds.filter(model.shelfSelection.contains)
            let lone = tiles.count == 1 && shelf.isStack(tiles[0]) ? tiles[0] : nil
            if mods == .command, chars == "g" { shelfMakeStack(); return true }                 // ⌘G
            if mods == [.command, .shift], chars.lowercased() == "g" { shelfUnstack(); return true } // ⌘⇧G
            if mods == [.command, .shift], chars.lowercased() == "a" { shelfAirDrop(); return true } // ⌘⇧A
            if mods.contains(.command), e.keyCode == 126, model.shelfStack != nil { shelfLeaveStack(); return true } // ⌘↑
            if mods.contains(.command), e.keyCode == 125, let lone { shelfEnterStack(lone); return true }         // ⌘↓
            if !mods.contains(.command), let m = GridNav.move(for: e.keyCode) {                                   // arrows
                shelfArrow(m, extend: mods.contains(.shift)); return true
            }
            if mods.isEmpty, e.keyCode == 36, let lone { shelfEnterStack(lone); return true }                     // ↩ on a stack
            if mods.isEmpty, e.keyCode == 49 { shelfQuickLook(); return true }                // Space
            if mods == .command, chars == "p" { shelfTogglePin(); return true }
            if mods == .command, chars == "a" { shelfSelectAll(); return true }
            if mods == .command, e.keyCode == 51 { shelfRemoveSelected(); return true } // ⌘⌫
            if mods.isEmpty, e.keyCode == 36, !model.shelfSelection.isEmpty { shelfOpen(nil); return true }
        }
        return false
    }

    private func pasteFromClipboard() {
        let pb = NSPasteboard.general
        if model.page == .shelf { _ = shelfDropIn(pb) }
    }

    // MARK: Result + Undo

    /// `actions.latest` (from any surface) or a drop's own result. Shown once per id.
    func showResult(_ r: ActionResult) {
        // A drop on the droplet shows its own done/error, never a notice on top. Anyone else's
        // result waits until the droplet is done (`replayHeldResults`), instead of being lost (B-152).
        if model.phase == .droplet || inkState.flow.stage != .idle {
            if r.id != features.lastResultId, !features.heldResults.contains(where: { $0.id == r.id }) {
                features.heldResults.append(r)
            }
            return
        }
        let waiting = model.phase == .result && model.result == nil
        guard r.id != features.lastResultId || waiting else { return }
        features.lastResultId = r.id
        model.resultUndone = false
        if model.phase == .result {
            withAnimation(Theme.quick) { model.result = r }
            scheduleNoticeEnd(for: .result)
            inkEmote(failed: r.failed)
        } else {
            guard QuietCenter.shared.admit(.result, .result) else { return } // quiet (I-92): held, in Outcomes
            enqueue(.result, result: r)
            // Once its box has poured open: the bloom (or the shake).
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.32) { [weak self] in
                guard let self, self.model.result?.id == r.id else { return }
                self.inkEmote(failed: r.failed)
            }
        }
    }

    fileprivate func undo(_ id: UUID) {
        features.noticeWork?.cancel()
        Task { [weak self] in
            await self?.services.actions.undo(id)
            guard let self, self.model.phase == .result, self.model.result?.id == id else { return }
            withAnimation(Theme.quick) { self.model.resultUndone = true }
            self.arm(after: 1.4)
        }
    }

    // MARK: Notices (result, held capsule)

    /// Show now if the island is free (or showing a lesser notice, for a
    /// result); otherwise wait until it closes.
    func enqueue(_ phase: IslandModel.Phase, result: ActionResult? = nil) {
        if let result { model.result = result }
        let sinceClose = Date.now.timeIntervalSince(features.lastCollapseAt)
        switch model.phase {
        case .collapsed where sinceClose >= 0.65:
            showNotice(phase)
        case .collapsed:
            // Still folding: open once the fold has finished.
            features.queue.append(.init(phase: phase, at: .now))
            drainQueue(after: 0.65 - sinceClose)
        default:
            features.queue.append(.init(phase: phase, at: .now))
        }
    }

    func showNotice(_ phase: IslandModel.Phase) {
        collapseWork?.cancel()
        features.noticeWork?.cancel()
        features.noticeHolds = 0
        DebugLog.write("notice: \(phase)")
        set(phase)
        scheduleNoticeEnd(for: phase)
    }

    private func scheduleNoticeEnd(for phase: IslandModel.Phase) {
        let duration: TimeInterval
        switch phase {
        case .result:
            // Still working: showResult re-arms; give up on the box after 30 s.
            guard let r = model.result else { arm(after: 30); return }
            // A success is the small capsule for 2 s (no Undo button: remove it from the Shelf instead);
            // a failure keeps its card for 5 s.
            duration = LivePrefs.noticeSeconds(success: !r.failed)
        case .held: duration = 6
        default: return
        }
        arm(after: duration)
    }

    private func arm(after seconds: TimeInterval) {
        features.noticeWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.finishNotice() }
        features.noticeWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    /// Time's up: stay while the pointer rests on it (up to ~8 s more), then
    /// the next queued notice (box to box) or fold back.
    func finishNotice(force: Bool = false) {
        guard model.phase.isNotice else { return }
        if !force, features.noticeHolds < 8, shapeScreenRect.insetBy(dx: -8, dy: -8).contains(NSEvent.mouseLocation) {
            features.noticeHolds += 1
            arm(after: 1)
            return
        }
        if let next = dequeue() { showNotice(next) } else { collapse() }
    }

    private func dequeue() -> IslandModel.Phase? {
        while !features.queue.isEmpty {
            let q = features.queue.removeFirst()
            switch q.phase {
            case .result:
                guard let r = model.result else { continue }
                if Date.now.timeIntervalSince(q.at) > 30, (r.undoUntil ?? .distantPast) < .now { continue }
            default: break
            }
            return q.phase
        }
        return nil
    }

    /// Called by collapse(): remember when, re-fit the click target over the
    /// wings, and show what queued up once the fold has finished.
    func afterCollapse() {
        features.lastCollapseAt = .now
        model.dragActive = false
        model.marquee = nil
        model.shelfHover = nil
        model.shelfDropTargeted = false
        model.tabDragHover = nil
        openedByDrag = false
        layoutHitPanel()
        if !features.queue.isEmpty { drainQueue(after: 0.65) }
        // The panel back to its resting size once the fold is done.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { [weak self] in self?.resetCanvas() }
    }

    private func drainQueue(after seconds: TimeInterval) {
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0.05, seconds)) { [weak self] in
            guard let self, self.model.phase == .collapsed,
                  Date.now.timeIntervalSince(self.features.lastCollapseAt) >= 0.6,
                  let next = self.dequeue() else { return }
            self.showNotice(next)
        }
    }

    // MARK: Test hooks (`iris-ctl island-…`, for recordings; harmless otherwise)

    private func installTestHooks() {
        features.controlObserver = DistributedNotificationCenter.default().addObserver(
            forName: IrisControl.name, object: nil, queue: .main
        ) { [weak self] note in
            MainActor.assumeIsolated {
                // Gated like every control observer (SECURITY.md S-A1): privileged hooks need the token.
                guard let self, let (command, args) = IrisControl.accept(note) else { return }
                if command.hasPrefix("island-") { self.runTestHook(command, args: args) }
                if command.hasPrefix("ink-") { self.runInkHook(command, args: args) }
            }
        }
    }

    func runTestHook(_ command: String, args: [String] = []) {
        DebugLog.write("test hook: \(command) \(args.joined(separator: " "))")
        switch command {
        case "island-page":
            if let p = args.first.flatMap(IslandPage.init(rawValue:)) { open(page: p) }
        // island-shelf-select all|none|<n first>
        case "island-shelf-select":
            let ids = shelfEntryIds
            switch args.first {
            case "all": model.shelfSelection.selectAll(ids)
            case "none", nil: model.shelfSelection.clear()
            case let n?: model.shelfSelection.select(Array(ids.prefix(Int(n) ?? 1)))
            }
        case "island-result": showResult(IslandSamples.result(undo: true))
        case "island-pulse": pulse()
        // What a click on the result's Undo button does.
        case "island-undo": if model.phase == .result, let r = model.result { undo(r.id) }
        // island-quicklook: Space on the Shelf page (toggles Quick Look for the selection).
        case "island-quicklook": shelfQuickLook()
        case "island-wings":
            features.forcedWings = features.forcedWings == nil ? IslandSamples.wings : nil
            updateWings()
        default:
            if command.hasPrefix("island-clip-") { runClipHook(command, args: args) }
            else { runStacksHook(command, args: args) }
        }
    }
}

/// Synthetic content for snapshots and `iris-ctl island-…` (all made up).
enum IslandSamples {
    static func result(undo: Bool, link: Bool = false) -> ActionResult {
        ActionResult(id: UUID(), title: "3 items on the Shelf",
                     detail: "trip-photos.zip · 182 MB",
                     symbol: DropTarget.shelf.symbol,
                     undoUntil: undo ? .now.addingTimeInterval(10) : nil,
                     link: link ? "https://example.com/trip-photos" : nil)
    }
    static let wings = Wings(progress: 0.42, progressSource: .convert, leftText: nil,
                             rightSymbol: "wand.and.stars", rightText: "3", rightSource: .convert)
}
