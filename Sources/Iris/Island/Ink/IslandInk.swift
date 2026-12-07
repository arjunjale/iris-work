import AppKit
import SwiftUI

// The island as one body of ink (DECISIONS I-21). Any drag on the Mac melts the
// island (open window or closed pill) into a droplet hanging under the pill on a liquid
// neck, lit in the colour of what's dragged. The droplet is the drop target:
//   drop on it      → splat; the Shelf (or the instant action a held modifier picks, I-46;
//                     busy, done, then back to where you were: the Shelf open with the
//                     new tile falling in, or the pill)
//   let go elsewhere → back to where you were
// Results in a notice bloom green (or shake red).
// Never while a system live activity owns the pill (I-7): then drags leave Iris alone.

/// The controller's ink bookkeeping.
struct IslandInkState {
    var view: InkView?
    var flow = InkFlow()
    var goalWatch: IslandWatch<InkGoal>?
    var holdWork: DispatchWorkItem?
    var stageWork: DispatchWorkItem?
    var outsideClose: Timer?
    /// The drop being kept (promised files resolve while it splats).
    var pending: Task<DropPayload, Never>?
    var added: [UUID] = []
    /// iris-ctl ink-*: a pretend drag/drop (no real action ever runs).
    var simulated = false
    var simulateFail = false
    /// The instant action picked by the modifier held at drop time (I-46); nil = default routing.
    var instant: IrisActionSpec?
    var testTimeout: DispatchWorkItem?
    /// iris-ctl ink-eager: a pretend pointer next to the droplet (screen coordinates).
    var fakePointer: NSPoint?
    var heartbeatWork: DispatchWorkItem?
}

/// Flipped container: the ink (Metal) under the SwiftUI content, which is masked to it.
final class InkRootView: NSView {
    override var isFlipped: Bool { true }
}

extension IslandController {
    // MARK: Setup

    func installInk<V: View>(_ root: V) {
        let container = InkRootView(frame: NSRect(origin: .zero, size: Self.canvas))
        let ink = InkView(frame: container.bounds)
        ink.autoresizingMask = [.width, .height]
        let content = InkRootView(frame: container.bounds)
        content.wantsLayer = true
        content.autoresizingMask = [.width, .height]
        let hosting = NSHostingView(rootView: root)
        hosting.sizingOptions = []
        hosting.frame = content.bounds
        hosting.autoresizingMask = [.width, .height]
        content.addSubview(hosting)
        container.addSubview(ink)
        container.addSubview(content)
        panel.contentView = container
        ink.maskedView = content
        ink.pointer = { [weak self] in
            guard let self else { return nil }
            if let p = self.inkState.fakePointer { return p }
            return IrisServices.shared.drag.isDragging ? NSEvent.mouseLocation : nil
        }
        inkState.view = ink
        inkState.goalWatch = IslandWatch({ [weak self] in self?.inkGoal() ?? InkGoal() }) { [weak self] g in
            self?.inkState.view?.setGoal(g)
            self?.updateInkMask()
        }
        ink.setGoal(inkGoal())
    }

    /// What the ink should be, from the island's state.
    func inkGoal() -> InkGoal {
        let W = panel.frame.width > 0 ? panel.frame.width : Self.canvas.width
        var g = InkGoal()
        g.pill = CGRect(x: W / 2 + model.pillOffsetX - model.pillSize.width / 2, y: model.pillTop,
                        width: model.pillSize.width, height: model.pillSize.height)
        let visible = model.phase != .collapsed || model.shapeVisible || model.heartbeat
        guard visible else { return g }
        switch model.phase {
        case .droplet: g.form = .droplet
        // The heartbeat hangs a small droplet under the pill: the pill itself is the
        // camera housing (no pixels to draw a dot on).
        case .collapsed: g.form = model.heartbeat ? .droplet : .pill
        default: g.form = .box
        }
        g.body = CGRect(x: W / 2 + model.liveOffsetX - model.liveSize.width / 2, y: model.liveTop,
                        width: model.liveSize.width, height: model.liveSize.height)
        g.mood = model.inkMood
        g.kind = model.inkKind
        g.progress = model.inkProgress
        g.shadow = g.form == .box
        return g
    }

    /// The droplet's catch area and caption, in panel coordinates.
    var dropletGeometry: (center: CGPoint, catchArea: CGRect, caption: CGRect) {
        let W = panel.frame.width
        let cx = W / 2 + model.pillOffsetX
        let pillBottom = model.pillTop + model.pillSize.height
        let cy = pillBottom + InkSim.dropBelowPill
        let catchArea = CGRect(x: cx - 120, y: pillBottom - 2, width: 240, height: cy + 104 - pillBottom)
        let caption = CGRect(x: cx - 160, y: cy + 50, width: 320, height: 30)
        return (CGPoint(x: cx, y: cy), catchArea, caption)
    }

    private func updateInkMask() {
        let g = dropletGeometry
        inkState.view?.extraMask = model.phase == .droplet ? [g.catchArea, g.caption] : []
    }

    // MARK: Drag → droplet

    /// A drag started anywhere on the Mac (DragWatcher).
    func inkDragBegan() {
        // Paused (I-93): drags leave Iris alone. Otherwise the droplet hangs from the pill on the
        // display where the drag is (I-90).
        guard !IrisPause.shared.isPaused else { DebugLog.write("ink: drag ignored (Iris is paused)"); return }
        placeForDrag()
        guard !islandOff else { return }
        guard !liveActivityShowing || (model.phase != .collapsed && model.phase != .droplet) else {
            DebugLog.write("ink: drag ignored (a live activity owns the pill)")
            return
        }
        guard !features.draggingOut, model.phase != .droplet else { return }
        if model.phase == .open, !(inkState.outsideClose != nil),
           shapeScreenRect.contains(NSEvent.mouseLocation) {
            // Started inside the open island (not the Shelf drag-out, guarded above): leave it.
            return
        }
        cancelOutsideClose()
        let home: InkFlow.Home = model.phase == .open ? .open(model.page) : .closed
        let kinds = IrisServices.shared.drag.kinds
        inkState.simulated = false
        perform(inkState.flow.handle(.dragBegan(InkKind.from(kinds), home: home)))
    }

    func inkDragEnded(dropped: Bool) {
        guard !inkState.simulated else { return }
        perform(inkState.flow.handle(.dragEnded(dropped: dropped)))
    }

    /// The poured Drop page lost the drag (it left the box): back into the droplet.
    func inkLeftPoured() -> Bool {
        guard inkState.flow.stage == .poured else { return false }
        perform(inkState.flow.handle(.leftPoured))
        return true
    }

    /// Resting on the droplet does nothing (owner, 2026-12-07: dragging to the top must
    /// never open Iris; the droplet just takes the drop).
    func dropletHover(_ entered: Bool) {
        inkState.holdWork?.cancel()
    }

    /// Dropped on the droplet.
    func dropletDrop(_ pb: NSPasteboard) -> Bool {
        let quick = DropPayload.from(pb)
        guard !(quick.isEmpty && quick.kinds.isEmpty), inkState.flow.stage == .melted else { return false }
        inkState.holdWork?.cancel()
        features.droppedThisDrag = true
        let kinds = quick.kinds.union(IrisServices.shared.drag.kinds)
        // A modifier held at drop time picks an instant action (I-46: ⌘ zip, ⌥ convert,
        // ⇧ strip metadata, ⌃ AirDrop by default; ActionPrefs). Otherwise everything goes on
        // the Shelf (I-28). Never opens Iris either way.
        let modifiers = IrisServices.shared.drag.dropModifiers()
        inkState.instant = ActionPrefs.shared.instantAction(for: modifiers)
        inkState.pending = Task { @MainActor in await DropPayload.resolve(pb) }
        let route = inkState.instant.map { "instant \($0.kind.rawValue)" } ?? "shelf"
        DebugLog.write("ink: drop on the droplet kinds=\(kinds.map(\.rawValue).sorted()) modifiers=\(modifiers.rawValue) → \(route)")
        perform(inkState.flow.handle(.dropped(InkKind.from(kinds), download: false)))
        return true
    }

    // MARK: Effects

    func perform(_ effects: [InkFlow.Effect]) {
        for e in effects { perform(e) }
    }

    private func perform(_ e: InkFlow.Effect) {
        let flow = inkState.flow
        DebugLog.write("ink: \(e) (stage \(flow.stage))")
        switch e {
        case .melt:
            inkState.stageWork?.cancel()
            features.noticeWork?.cancel()
            collapseWork?.cancel()
            model.inkKind = flow.kind
            model.inkProgress = nil
            model.inkCaption = nil
            model.inkMood = .melt
            inkState.instant = nil
            model.dragActive = false
            openedByDrag = false
            set(.droplet)
            updateInkMask()
        case .pourDropPage:
            model.inkMood = .rest
            openForDrag()
        case .returnHome(let home):
            model.inkMood = .rest
            model.inkCaption = nil
            inkState.simulated = false
            inkState.instant = nil
            IrisServices.shared.drag.modifierOverride = nil
            IrisServices.shared.drag.kindsOverride = nil
            switch home {
            case .closed:
                // Opened by the owner meanwhile (⌥Space, a click): theirs now, never folded
                // away under them (B-152). Only the droplet itself, or a notice, closes.
                if model.phase == .open {
                    DebugLog.write("ink: back home, but the island was opened meanwhile: leave it open")
                } else if model.phase != .collapsed {
                    collapse()
                }
            case .open(let page):
                let arriving = page == .shelf ? Set(inkState.added) : []
                model.shelfArriving = arriving
                if model.phase == .open { switchPage(page) } else { open(page: page) }
                if !arriving.isEmpty {
                    // The Shelf pours open, then the new tile falls in with its own squash.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.42) { [weak self] in
                        withAnimation(.spring(response: 0.5, dampingFraction: 0.45)) { self?.model.shelfArriving = [] }
                    }
                }
            }
            inkState.added = []
            replayHeldResults()
        case .splat:
            model.inkMood = .splat
            model.inkCaption = nil
            let from: CGPoint? = inkState.simulated ? simulatedFlyFrom : nil
            inkState.view?.sim.splat(kind: flow.kind, from: from)
            inkState.view?.wake()
            after(0.62) { [weak self] in
                guard let self else { return }
                self.perform(self.inkState.flow.handle(.splatDone))
            }
        case .openDownload:
            // Never emitted here (drops are `download: false`); the work edition has no Download page.
            model.inkMood = .rest
            inkState.pending = nil
        case .busy:
            model.inkMood = .busy
            model.inkProgress = nil
            model.inkCaption = inkState.instant?.busyCaption ?? "Keeping it…"
        case .startWork:
            startInkWork()
        case .done:
            model.inkMood = .done
            if model.inkCaption == nil || model.inkCaption == "Keeping it…" { model.inkCaption = "On the Shelf" }
            after(1.1) { [weak self] in
                guard let self else { return }
                self.perform(self.inkState.flow.handle(.emotionDone))
            }
        case .error:
            model.inkMood = .error
            if model.inkCaption == nil || model.inkCaption == "Keeping it…" { model.inkCaption = "Couldn't keep that" }
            after(1.7) { [weak self] in
                guard let self else { return }
                self.perform(self.inkState.flow.handle(.emotionDone))
            }
        }
    }

    private func after(_ s: TimeInterval, _ f: @escaping () -> Void) {
        let work = DispatchWorkItem(block: f)
        inkState.stageWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + s, execute: work)
    }

    /// The drop's real work: onto the Shelf (Iris's own copies); busy until copied.
    private func startInkWork() {
        if inkState.simulated {
            let fail = inkState.simulateFail
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in self?.model.inkProgress = 0.4 }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { [weak self] in self?.model.inkProgress = 0.85 }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.45) { [weak self] in
                guard let self, self.inkState.flow.stage == .busy else { return }
                self.model.inkProgress = fail ? self.model.inkProgress : 1
                self.model.inkCaption = fail ? "Couldn't read that file" : self.simulatedDoneCaption
                self.perform(self.inkState.flow.handle(.workDone(ok: !fail)))
            }
            return
        }
        let pending = inkState.pending
        inkState.pending = nil
        let started = Date.now
        Task { [weak self] in
            let payload = await pending?.value ?? DropPayload()
            guard let self else { return }
            guard !payload.isEmpty else {
                self.model.inkCaption = "Nothing to keep in that"
                self.finishInkWork(ok: false, started: started)
                return
            }
            if let spec = self.inkState.instant {
                // An instant action (I-46): busy until it is done â but never for minutes. Past
                // `instantHandOff` the droplet goes home, the wings show the work, and its result
                // arrives as an ordinary notice (B-152).
                self.inkState.instant = nil
                let work = Task { @MainActor in await ActionRunner.shared.run(spec, on: payload) }
                if let r = await Self.result(of: work, within: Self.instantHandOff) {
                    self.model.inkCaption = r.caption
                    self.finishInkWork(ok: r.ok, started: started)
                } else {
                    self.handOffInstant(spec, work)
                }
                return
            }
            let added = self.shelf.add(payload)
            self.inkState.added = added.map(\.id)
            DebugLog.write("ink: \(added.count) kept on the Shelf")
            if added.isEmpty { self.model.inkCaption = "Couldn't keep that" }
            // Busy while Iris copies the files (progress = how many are done).
            let ids = Set(added.map(\.id))
            var waited = 0.0
            while !ids.isEmpty, waited < 20 {
                let left = ids.intersection(self.shelf.copying).count
                self.model.inkProgress = Double(ids.count - left) / Double(ids.count)
                if left == 0 { break }
                try? await Task.sleep(for: .milliseconds(100))
                waited += 0.1
            }
            self.model.inkCaption = added.count > 1 ? "\(added.count) on the Shelf" : "On the Shelf"
            self.finishInkWork(ok: !added.isEmpty, started: started)
        }
    }

    /// How long the droplet waits for an instant action before handing it off (B-152).
    static let instantHandOff: TimeInterval = 1.5

    /// `work`'s value if it finishes within `seconds`, else nil (the work keeps running).
    /// Not a task group: a group waits for every child, and awaiting `work.value` can't be
    /// cancelled, so the cap would never cap.
    static func result<T: Sendable>(of work: Task<T, Never>, within seconds: TimeInterval) async -> T? {
        let once = ResumeOnce()
        return await withCheckedContinuation { (c: CheckedContinuation<T?, Never>) in
            Task.detached { let v = await work.value; if once.claim() { c.resume(returning: v) } }
            Task.detached { try? await Task.sleep(for: .seconds(seconds)); if once.claim() { c.resume(returning: nil) } }
        }
    }

    /// The droplet lets go of a long instant action: home now (no click-eating panel, no
    /// island yanked shut later), a busy mark in the wings while it runs, then its result as a
    /// notice (held while quiet, in Outcomes either way).
    private func handOffInstant(_ spec: IrisActionSpec, _ work: Task<ActionRunResult, Never>) {
        let key = UUID()
        features.instantBusy[key] = Wings.Background(symbol: spec.dropTarget?.symbol ?? "wand.and.stars")
        updateWings()
        DebugLog.write("ink: instant \(spec.kind.rawValue) handed off (still running)")
        if inkState.flow.stage == .busy {
            model.inkCaption = nil
            perform(inkState.flow.handle(.handedOff))
        }
        Task { [weak self] in
            let r = await work.value
            guard let self else { return }
            self.features.instantBusy[key] = nil
            self.updateWings()
            self.showResult(ActionResult(id: UUID(), title: r.ok ? r.caption : "\(spec.title) didn't work",
                                         detail: r.ok ? r.detail : (r.detail ?? r.caption),
                                         symbol: r.ok ? (spec.dropTarget?.symbol ?? "checkmark") : "exclamationmark.triangle.fill",
                                         failed: !r.ok))
        }
    }

    /// Results that waited for the droplet (B-152), shown once it has gone home.
    private func replayHeldResults() {
        let held = features.heldResults.filter { !features.dropletResultIds.contains($0.id) }
        features.heldResults = []
        features.dropletResultIds = []
        guard !held.isEmpty else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self, self.inkState.flow.stage == .idle else {
                self?.features.heldResults.append(contentsOf: held)
                return
            }
            for r in held { self.showResult(r) }
        }
    }

    private func finishInkWork(ok: Bool, started: Date) {
        // Busy at least half a second, so it reads.
        let wait = max(0, 0.55 - Date.now.timeIntervalSince(started))
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
            guard let self, self.inkState.flow.stage == .busy else { return }
            self.model.inkProgress = ok ? 1 : self.model.inkProgress
            self.perform(self.inkState.flow.handle(.workDone(ok: ok)))
        }
    }

    // MARK: Emotions outside the droplet

    /// A result shows in a notice: a green bloom and a hop, or a red shake.
    func inkEmote(failed: Bool) {
        guard model.phase == .result, let v = inkState.view else { return }
        v.sim.emote(failed: failed)
        v.wake()
    }

    /// A new approval: a small droplet with an amber dot beating in size, then (`then`) its notice pours
    /// open. Not over a system live activity (the gold ring plays there instead).
    func inkHeartbeat(then: (() -> Void)? = nil) {
        guard model.phase == .collapsed, !liveActivityShowing else {
            model.pulse += 1
            then?()
            return
        }
        inkState.heartbeatWork?.cancel()
        refreshPill()
        model.heartbeat = true
        model.inkMood = .waiting
        let rest = DispatchWorkItem { [weak self] in
            guard let self else { return }
            // Back up into the pill, then (the approval) pours open.
            self.model.heartbeat = false
            if self.model.inkMood == .waiting { self.model.inkMood = .rest }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { then?() }
        }
        inkState.heartbeatWork = rest
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5, execute: rest)
    }

    // MARK: Outside clicks

    /// A click outside the open island: close, unless that press turns into a drag (then
    /// the window melts into the droplet and comes back after). Closes on mouse-up or
    /// after 0.35 s held still.
    func outsideClick(_ why: String = "") {
        guard model.phase != .collapsed else { DebugLog.write("outside click\(why): already closed"); return }
        guard model.phase == .open else { DebugLog.write("outside click\(why): closes the notice"); collapse(); return }
        guard inkState.outsideClose == nil else { DebugLog.write("outside click\(why): already closing"); return }
        DebugLog.write("outside click\(why): closes on release")
        let started = Date.now
        let t = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self else { timer.invalidate(); return }
                if self.model.phase != .open { DebugLog.write("outside click: island already \(self.model.phase)"); self.cancelOutsideClose(); return }
                if IrisServices.shared.drag.isDragging { DebugLog.write("outside click: became a drag (no close)"); self.cancelOutsideClose(); return }
                if NSEvent.pressedMouseButtons & 1 == 0 || Date.now.timeIntervalSince(started) > 0.35 {
                    DebugLog.write("outside click: close")
                    self.cancelOutsideClose()
                    self.collapse()
                }
            }
        }
        RunLoop.main.add(t, forMode: .common)
        inkState.outsideClose = t
    }

    func cancelOutsideClose() {
        inkState.outsideClose?.invalidate()
        inkState.outsideClose = nil
    }

    // MARK: Test hooks (iris-ctl ink-…): visuals only, never a real action

    private var simulatedFlyFrom: CGPoint {
        let c = dropletGeometry.center
        return CGPoint(x: c.x + 70, y: c.y + 150)
    }

    private var simulatedDoneCaption: String {
        switch inkState.flow.kind {
        case .file: "On the Shelf · trip-photos.zip"
        case .magnet: "On the Shelf · a link"
        case .link: "Saved to the Shelf"
        }
    }

    func runInkHook(_ command: String, args: [String]) {
        DebugLog.write("test hook: \(command) \(args.joined(separator: " "))")
        let kind = args.first.flatMap(InkKind.init(rawValue:)) ?? .link
        switch command {
        case "ink-melt":
            simulateMelt(kind)
        case "ink-eager":
            if inkState.flow.stage != .melted { simulateMelt(kind) }
            let c = dropletGeometry.center
            let f = panel.frame
            inkState.fakePointer = NSPoint(x: f.minX + c.x + 70, y: f.maxY - (c.y + 50))
            inkState.view?.wake()
        case "ink-hold":
            if inkState.flow.stage != .melted { simulateMelt(kind) }
            perform(inkState.flow.handle(.held))
        case "ink-drop":
            let fail = args.contains("fail")
            if inkState.flow.stage != .melted {
                simulateMelt(kind)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self] in self?.simulateDrop(kind, fail: fail) }
            } else {
                simulateDrop(kind, fail: fail)
            }
        case "ink-done", "ink-error":
            let ok = command == "ink-done"
            if inkState.flow.stage == .busy {
                model.inkCaption = ok ? simulatedDoneCaption : "Couldn't read that file"
                perform(inkState.flow.handle(.workDone(ok: ok)))
            } else if model.phase == .result || model.phase.isNotice {
                inkState.view?.sim.emote(failed: !ok); inkState.view?.wake()
            } else if model.phase == .open {
                // A result box, as an action would show it, with its bloom.
                showResult(ok ? IslandSamples.result(undo: false, link: false)
                              : ActionResult(id: UUID(), title: "Couldn't convert that", detail: "The file couldn't be read (sample)",
                                             symbol: "exclamationmark.triangle.fill", failed: true))
            } else {
                simulateMelt(kind)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self] in self?.simulateDrop(kind, fail: !ok) }
            }
        case "ink-wait":
            inkHeartbeat()
        case "ink-open":
            // Without the keyboard (recordings mustn't take the owner's typing).
            let page = args.first.flatMap(IslandPage.init(rawValue:)) ?? .shelf
            if model.phase == .open { switchPage(page) } else { openedByHover = false; openedByDrag = false; showPage(page) }
        case "ink-close":
            inkState.fakePointer = nil
            if inkState.flow.stage != .idle { inkState.flow = InkFlow() }
            model.inkMood = .rest
            collapse()
        case "ink-end":
            // The pretend drag ends without a drop.
            inkState.fakePointer = nil
            inkState.simulated = false
            IrisServices.shared.drag.modifierOverride = nil
            IrisServices.shared.drag.kindsOverride = nil
            perform(inkState.flow.handle(.dragEnded(dropped: false)))
        case "ink-mod":
            // ink-mod <command|option|shift|control|none>[,…] [drag kinds…]: pretend modifiers
            // (and dragged kinds) for the droplet's caption and the next ink-instant-drop.
            let drag = IrisServices.shared.drag
            var flags: NSEvent.ModifierFlags = []
            for n in (args.first ?? "none").split(separator: ",") {
                if let m = ActionModifier(rawValue: String(n)) { flags.insert(m.flag) }
            }
            drag.modifierOverride = flags
            let ks = args.dropFirst().compactMap(DragKind.init(rawValue:))
            drag.kindsOverride = ks.isEmpty ? nil : Set(ks)
        case "ink-instant-drop":
            instantTestDrop(args)
        default: break
        }
    }

    private func simulateMelt(_ kind: InkKind) {
        let home: InkFlow.Home = model.phase == .open ? .open(model.page) : .closed
        inkState.flow = InkFlow()
        inkState.simulated = true
        perform(inkState.flow.handle(.dragBegan(kind, home: home)))
        inkState.simulated = true
        inkState.testTimeout?.cancel()
        let w = DispatchWorkItem { [weak self] in
            guard let self, self.inkState.simulated, self.inkState.flow.stage == .melted || self.inkState.flow.stage == .poured else { return }
            self.inkState.fakePointer = nil
            self.inkState.simulated = false
            self.perform(self.inkState.flow.handle(.dragEnded(dropped: false)))
        }
        inkState.testTimeout = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 8, execute: w)
    }

    /// `ink-instant-drop <path…>`: a real drop of synthetic files (all named iris-test-*) with
    /// the ink-mod modifiers, running the real instant action. Never the Shelf or AirDrop (the
    /// owner's Shelf, a system picker).
    private func instantTestDrop(_ paths: [String]) {
        guard !paths.isEmpty, paths.allSatisfy({ ($0 as NSString).lastPathComponent.hasPrefix(TestHooks.testPrefix) }) else {
            DebugLog.write("test hook: ink-instant-drop refused (only \(TestHooks.testPrefix)* files)")
            return
        }
        let mods = IrisServices.shared.drag.dropModifiers()
        guard let spec = ActionPrefs.shared.instantAction(for: mods), spec.kind != .shelf, spec.kind != .airdrop else {
            DebugLog.write("test hook: ink-instant-drop refused (modifiers \(mods.rawValue): no action, or Shelf/AirDrop)")
            return
        }
        let payload = TestHooks.payload(paths)
        let drop: @MainActor () -> Void = { [weak self] in
            guard let self, self.inkState.flow.stage == .melted else { return }
            self.inkState.testTimeout?.cancel()
            self.inkState.simulated = false
            self.inkState.fakePointer = nil
            self.inkState.instant = spec
            self.inkState.pending = Task { payload }
            DebugLog.write("ink: test drop on the droplet modifiers=\(mods.rawValue) → instant \(spec.kind.rawValue)")
            self.perform(self.inkState.flow.handle(.dropped(.file, download: false)))
        }
        if inkState.flow.stage == .melted { drop() } else {
            simulateMelt(.file)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { drop() }
        }
    }

    private func simulateDrop(_ kind: InkKind, fail: Bool) {
        guard inkState.flow.stage == .melted else { return }
        inkState.simulated = true
        inkState.simulateFail = fail
        inkState.fakePointer = nil
        perform(inkState.flow.handle(.dropped(kind, download: false)))
    }
}

/// Over the droplet while a drag is on: the (generous) drop target and a caption.
struct DropletLayer: View {
    let model: IslandModel
    let handlers: IslandHandlers

    var body: some View {
        GeometryReader { geo in
            let W = geo.size.width
            let cx = W / 2 + model.pillOffsetX
            let pillBottom = model.pillTop + model.pillSize.height
            let cy = pillBottom + InkSim.dropBelowPill
            ZStack(alignment: .topLeading) {
                if model.liveDrops {
                    // 2 % black: a fully clear window lets a drag fall through.
                    RoundedRectangle(cornerRadius: 110, style: .continuous)
                        .fill(Color.black.opacity(0.02))
                        .overlay(DropCatcher(accepts: true, onHover: { handlers.dropletHover($0) },
                                             onDrop: { handlers.dropletDrop($0) }))
                        .frame(width: 240, height: cy + 104 - pillBottom)
                        .offset(x: cx - 120, y: pillBottom - 2)
                }
                if let text = caption {
                    Text(text)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .padding(.horizontal, 12).frame(height: 24)
                        .background(Capsule(style: .continuous).fill(Color.black))
                        .frame(width: 320, height: 30)
                        .id(text)
                        .transition(.opacity.combined(with: .scale(scale: 0.92)))
                        .offset(x: cx - 160, y: cy + 50)
                        .allowsHitTesting(false)
                }
            }
            .animation(.spring(response: 0.3, dampingFraction: 0.85), value: caption)
        }
    }

    private var caption: String? {
        if let c = model.inkCaption { return c }
        switch model.inkMood {
        case .melt:
            // Follows the held modifier live ("⌥ Compress image"; I-46).
            let drag = IrisServices.shared.drag
            return DropletCaption.melting(kind: model.inkKind, modifiers: drag.effectiveModifiers,
                                          dragKinds: drag.effectiveKinds)
        default: return nil
        }
    }
}

/// The first caller wins (a continuation resumes once).
final class ResumeOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    func claim() -> Bool { lock.withLock { if done { return false }; done = true; return true } }
}
