import Foundation
import Testing
@testable import Iris

/// WP-C (I-90…I-93): screens without a camera housing, quiet modes, held-notice replay, Pause.
@MainActor @Suite struct DisplaysQuietTests {
    // devMac: 1800 × 1182, 54 pt menu bar, housing 70 × 47.5 in the middle.
    static let devMac = DisplayInfo(id: 1, frame: CGRect(x: 0, y: 0, width: 1800, height: 1182),
                                  visibleFrame: CGRect(x: 0, y: 0, width: 1800, height: 1128),
                                  housing: CGRect(x: 865, y: 1134.5, width: 70, height: 47.5), isBuiltIn: true)
    // A 4K monitor at "looks like 2560 × 1440", right of the reference Mac, 24 pt menu bar, no housing.
    static let ext = DisplayInfo(id: 7, frame: CGRect(x: 1800, y: 0, width: 2560, height: 1440),
                                 visibleFrame: CGRect(x: 1800, y: 0, width: 2560, height: 1416), housing: nil, isBuiltIn: false)
    static let ext2 = DisplayInfo(id: 9, frame: CGRect(x: -1920, y: 0, width: 1920, height: 1080),
                                  visibleFrame: CGRect(x: -1920, y: 0, width: 1920, height: 1080), housing: nil, isBuiltIn: false)

    // MARK: Screen classification

    @Test func housingMeansHardwareElseFloating() {
        #expect(IslandDisplays.host(for: Self.devMac) == .hardware(housing: Self.devMac.housing!))
        #expect(IslandDisplays.host(for: Self.ext).isFloating)
        // The debug override draws Iris's pill on the built-in display too.
        #expect(IslandDisplays.host(for: Self.devMac, fakeNotchless: true).isFloating)
        #expect(IslandDisplays.builtIn([Self.ext, Self.devMac]) == Self.devMac)
        #expect(IslandDisplays.builtIn([Self.ext, Self.ext2]) == nil)
    }

    @Test func hiddenMenuBarCountsAsNominal() {
        #expect(Self.ext.menuBarHeight == 24)
        #expect(Self.ext2.menuBarHeight == FloatingPillGeometry.nominalBar)
        #expect(Self.devMac.menuBarHeight == 54)
    }

    // MARK: Display mode

    @Test func pointerModeFollowsThePointer() {
        let all = [Self.devMac, Self.ext]
        let onExt = IslandDisplays.place(all, mode: .pointer, pointer: CGPoint(x: 2500, y: 700))
        #expect(onExt?.display.id == 7)
        #expect(onExt?.host.isFloating == true)
        let onDevMac = IslandDisplays.place(all, mode: .pointer, pointer: CGPoint(x: 900, y: 1182)) // pushed to the top
        #expect(onDevMac?.host == .hardware(housing: Self.devMac.housing!))
        // No pointer known: the primary display.
        #expect(IslandDisplays.place(all, mode: .pointer, pointer: nil)?.display.id == 1)
        #expect(IslandDisplays.place([], mode: .pointer, pointer: nil) == nil)
    }

    @Test func builtInOnlyIsOffInClamshell() {
        #expect(IslandDisplays.place([Self.devMac, Self.ext], mode: .builtInOnly, pointer: CGPoint(x: 2500, y: 700))?.display.id == 1)
        // Lid closed: no island at all (no click catcher in the external menu bar, B-8)…
        #expect(IslandDisplays.place([Self.ext], mode: .builtInOnly, pointer: CGPoint(x: 2500, y: 700)) == nil)
        // …but an explicit open still works, as a floating island where the pointer is.
        let t = IslandDisplays.transient([Self.ext, Self.ext2], pointer: CGPoint(x: -500, y: 300))
        #expect(t?.display.id == 9)
        #expect(t?.host.isFloating == true)
    }

    @Test func allDisplaysGetStaticPillsOnlyOnNotchlessOthers() {
        let ds = [Self.devMac, Self.ext, Self.ext2]
        let extra = IslandDisplays.extraPills(ds, mode: .all, activeID: 7)
        #expect(Set(extra.keys) == [9]) // not the active one, not the hardware one
        #expect(IslandDisplays.extraPills(ds, mode: .pointer, activeID: 7).isEmpty)
        #expect(IslandDisplays.extraPills(ds, mode: .all, activeID: 1, hiddenIDs: [9]).keys.sorted() == [7])
        #expect(IslandDisplays.extraPills(ds, mode: .all, activeID: 7, fakeNotchless: true).keys.sorted() == [1, 9])
    }

    @Test func followOnlyBetweenGestures() {
        #expect(IslandDisplays.shouldFollow(mode: .pointer, currentID: 1, pointerDisplayID: 7, idle: true))
        #expect(!IslandDisplays.shouldFollow(mode: .pointer, currentID: 1, pointerDisplayID: 7, idle: false))
        #expect(!IslandDisplays.shouldFollow(mode: .pointer, currentID: 7, pointerDisplayID: 7, idle: true))
        #expect(!IslandDisplays.shouldFollow(mode: .builtInOnly, currentID: 1, pointerDisplayID: 7, idle: true))
        #expect(IslandDisplays.shouldFollow(mode: .all, currentID: nil, pointerDisplayID: 9, idle: true))
        #expect(!IslandDisplays.shouldFollow(mode: .all, currentID: 1, pointerDisplayID: nil, idle: true))
    }

    // MARK: Floating pill geometry

    @Test func floatingPillSitsInsideTheMenuBar() {
        for bar: CGFloat in [22, 24, 25, 30, 37, 44, 54, 64] {
            let (s, top) = FloatingPillGeometry.size(menuBar: bar)
            #expect(top >= 0 && top + s.height <= bar, "bar \(bar)")
            #expect(s.height <= 37.5 && s.width >= FloatingPillGeometry.minWidth)
            #expect(s.width / s.height >= 69 / 37.5 - 0.05, "never taller than the resting pill's proportions")
        }
        // the reference Mac's 54 pt bar gives the measured resting pill.
        let (z, zTop) = FloatingPillGeometry.size(menuBar: 54)
        #expect(z == CGSize(width: 69, height: 37.5))
        #expect(zTop == 8)
        let p = FloatingPillGeometry.pill(on: Self.ext)
        #expect(abs(p.midX - Self.ext.frame.midX) <= 0.5)
        #expect(p.maxY <= Self.ext.frame.maxY && p.minY >= Self.ext.visibleFrame.maxY)
    }

    @Test func hoverSwellsButStaysInTheBar() {
        let d = Self.ext
        let p = FloatingPillGeometry.pill(on: d)
        let h = FloatingPillGeometry.hover(p, menuBar: d.menuBarHeight, screenTop: d.frame.maxY)
        #expect(h.width == p.width + 8 && h.height > p.height)
        #expect(h.maxY <= d.frame.maxY && h.minY >= d.frame.maxY - d.menuBarHeight)
        #expect(abs(h.midX - p.midX) < 0.01)
    }

    // MARK: Quiet modes

    @Test func reasonsFollowTheSwitches() {
        let s = QuietSignals(paused: false, fullScreenDisplay: 1, sharing: "call in Zoom", focus: true)
        #expect(QuietPolicy.reasons(s, QuietSwitches()) == [.fullScreen, .sharing, .focus])
        #expect(QuietPolicy.reasons(s, QuietSwitches(fullScreen: false, sharing: true, focus: false)) == [.sharing])
        #expect(QuietPolicy.reasons(QuietSignals(paused: true), QuietSwitches(fullScreen: false, sharing: false, focus: false)) == [.paused])
        #expect(QuietPolicy.reasons(QuietSignals(focus: nil), QuietSwitches()).isEmpty) // unknown Focus never quiets
        #expect(QuietPolicy.reasons(QuietSignals(), QuietSwitches()).isEmpty)
    }

    @Test func dispositionPerKind() {
        #expect(QuietPolicy.disposition(.alert, reasons: [], interacting: false) == .show)
        #expect(QuietPolicy.disposition(.alert, reasons: [.fullScreen], interacting: false) == .hold)
        #expect(QuietPolicy.disposition(.approval, reasons: [.focus], interacting: true) == .hold)
        // A clipboard prompt shows the clip: never while quiet, never replayed.
        #expect(QuietPolicy.disposition(.clip, reasons: [.fullScreen], interacting: true) == .drop)
        // The result of what you just did in Iris still shows… unless sharing or paused.
        #expect(QuietPolicy.disposition(.result, reasons: [.fullScreen], interacting: true) == .show)
        #expect(QuietPolicy.disposition(.result, reasons: [.fullScreen], interacting: false) == .hold)
        #expect(QuietPolicy.disposition(.result, reasons: [.sharing], interacting: true) == .hold)
        #expect(QuietPolicy.disposition(.result, reasons: [.paused], interacting: true) == .hold)
    }

    @Test func heldNoticesSummariseAndDedupe() {
        var h = HeldNotices()
        #expect(h.summary == nil)
        let now = Date()
        let summary = HeldSummary(count: 1, detail: "x")
        h.add(.alert, .held(summary), at: now)
        h.add(.alert, .held(summary), at: now) // the same notice twice counts once
        h.add(.result, .result, at: now)
        h.add(.result, .result, at: now)       // results always count
        #expect(h.count == 3)
        #expect(h.summary == HeldSummary(count: 3, detail: "1 alert · 2 results"))
        #expect(h.summary?.title == "while you were busy")
        #expect(h.replayableAlerts(now: now.addingTimeInterval(700)).isEmpty) // stale for replay
        #expect(h.replayableAlerts(now: now).count == 1)
    }

    private struct FakeProbe: QuietProbe {
        var full: UInt32?
        var share: String?
        func fullScreenDisplay() -> UInt32? { full }
        func sharing() -> String? { share }
        func focus() -> Bool? { nil }
    }

    @Test func heldNoticesReplayOnceAsOneCapsule() {
        let c = QuietCenter()
        var probe = FakeProbe(full: 1, share: nil)
        c.probe = probe
        c.switches = { QuietSwitches() }
        c.paused = { false }
        c.interacting = { false }
        var replays: [HeldNotices] = []
        c.onReplay = { replays.append($0) }
        var changes = 0
        c.onChange = { changes += 1 }

        #expect(!c.admit(.alert, .held(HeldSummary(count: 1, detail: "a"))))
        #expect(!c.admit(.approval, .held(HeldSummary(count: 1, detail: "b"))))
        #expect(!c.admit(.clip, .result))   // dropped, not counted
        #expect(!c.admit(.result, .result))
        #expect(c.held.count == 3)
        c.recheck()
        #expect(replays.isEmpty) // still full screen

        probe.full = nil
        c.probe = probe
        c.recheck()
        #expect(replays.count == 1)
        #expect(replays.first?.summary?.count == 3)
        #expect(c.held.isEmpty)
        #expect(changes >= 1) // full screen ended: the floating pill comes back
        c.recheck()
        #expect(replays.count == 1)
        // Not quiet: everything shows.
        #expect(c.admit(.clip, .result))
        #expect(c.admit(.alert, .held(HeldSummary(count: 1, detail: "a"))))
    }

    @Test func fakeSignalsWinAndPauseHolds() {
        let c = QuietCenter()
        c.probe = FakeProbe()
        c.switches = { QuietSwitches() }
        var paused = true
        c.paused = { paused }
        c.interacting = { true }
        #expect(c.evaluate() == [.paused])
        #expect(!c.admit(.result, .result)) // paused holds even your own results
        paused = false
        c.fake = QuietSignals(sharing: "test")
        #expect(c.evaluate() == [.sharing])
        c.fake = nil
        var replayed = 0
        c.onReplay = { replayed = $0.count }
        c.recheck()
        #expect(replayed == 1)
    }

    @Test func fullScreenWindowGeometry() {
        let display = CGRect(x: 0, y: 0, width: 1800, height: 1182)
        #expect(SystemQuietProbe.covers(window: display, display: display, safeTop: 47.5))
        // Below the camera housing (macOS's full-screen placement on notched Macs).
        #expect(SystemQuietProbe.covers(window: CGRect(x: 0, y: 47.5, width: 1800, height: 1134.5), display: display, safeTop: 47.5))
        // A zoomed window under a 54 pt menu bar is not full screen.
        #expect(!SystemQuietProbe.covers(window: CGRect(x: 0, y: 54, width: 1800, height: 1128), display: display, safeTop: 47.5))
        #expect(!SystemQuietProbe.covers(window: CGRect(x: 0, y: 0, width: 1700, height: 1182), display: display, safeTop: 47.5))
    }

    // MARK: Pause

    @Test func pauseLengths() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        let now = cal.date(from: DateComponents(year: 2026, month: 12, day: 7, hour: 22, minute: 15))!
        #expect(IrisPause.end(of: .hour, from: now) == now.addingTimeInterval(3600))
        let tomorrow = IrisPause.end(of: .tomorrow, from: now, calendar: cal)
        #expect(cal.dateComponents([.day, .hour, .minute], from: tomorrow) == DateComponents(day: 8, hour: 8, minute: 0))
        #expect(IrisPause.end(of: .indefinitely, from: now) == .distantFuture)
    }

    @Test func pausePersistsAndExpires() {
        let suite = "iris-pause-\(UUID().uuidString)"
        let d = UserDefaults(suiteName: suite)!
        defer { TestDefaults.remove(suite) }
        let p = IrisPause(defaults: d)
        var events: [Bool] = []
        p.onChange.append { events.append($0) }
        #expect(!p.isPaused)
        p.pause(.indefinitely)
        #expect(p.isPaused && p.label == "Paused until you resume")
        #expect(IrisPause(defaults: d).isPaused) // survives a relaunch
        p.resume()
        #expect(!p.isPaused && events == [true, false])
        #expect(!IrisPause(defaults: d).isPaused)

        var clock = Date()
        p.now = { clock }
        p.pause(.hour)
        #expect(p.isPaused)
        clock = clock.addingTimeInterval(3601)
        #expect(!p.isPaused) // over by itself (the timer also resumes it)
        // An expired pause on disk is cleared at launch.
        d.set(Date().addingTimeInterval(-5), forKey: QuietPrefs.Key.pauseUntil)
        #expect(!IrisPause(defaults: d).isPaused)
        #expect(d.object(forKey: QuietPrefs.Key.pauseUntil) == nil)
    }

    @Test func prefsDefaultsAndDisplayMode() {
        let suite = "iris-quiet-\(UUID().uuidString)"
        let d = UserDefaults(suiteName: suite)!
        defer { TestDefaults.remove(suite) }
        let q = QuietPrefs(defaults: d)
        #expect(q.quietInFullScreen && q.quietWhenSharing && q.quietInFocus && !q.hideFromRecordings)
        #expect(q.displayMode == .pointer)
        q.displayMode = .all
        #expect(QuietPrefs(defaults: d).displayMode == .all)
        d.set("bogus", forKey: QuietPrefs.Key.displayMode)
        #expect(QuietPrefs(defaults: d).displayMode == .pointer)
    }

    @Test func pausedWingsAreOnlyAMark() {
        #expect(Wings.paused.rightSymbol == "pause.fill")
        #expect(Wings.paused.progress == nil && Wings.paused.leftText == nil)
        #expect(Wings.paused.rightSource == .paused)
    }

    @Test func heldCapsuleIsANotice() {
        let m = IslandModel()
        m.phase = .held(HeldSummary(count: 3, detail: "3 alerts"))
        #expect(m.phase.isNotice)
        #expect(m.shape.size == CGSize(width: 540, height: 46))
    }
}
