import CoreGraphics
import Testing
@testable import Iris

/// The ink's physics stepper and the droplet's choreography (DECISIONS I-21).
struct InkTests {
    static let pill = CGRect(x: 465.5, y: 8.5, width: 69, height: 40)
    static let box = CGRect(x: 200, y: 3, width: 600, height: 352)

    private func run(_ sim: inout InkSim, _ seconds: Double, fps: Double = 120, each: (InkSim) -> Void = { _ in }) {
        for _ in 0..<Int(seconds * fps) { sim.step(1 / fps); each(sim) }
    }

    // MARK: Springs

    @Test func underdampedSpringOvershootsThenSettles() {
        var s = InkSpring(0); s.t = 100
        let p = InkSpring.params(response: 0.55, damping: 0.75)
        var peak = 0.0
        for _ in 0..<(120 * 3) { s.step(k: p.k, d: p.d, dt: 1.0 / 120); peak = max(peak, s.v) }
        #expect(peak > 101 && peak < 106, "a touch of overshoot, not a wobble (\(peak))")
        #expect(abs(s.v - 100) < 0.5 && s.settled(0.5))
    }

    @Test func criticalSpringNeverOvershoots() {
        let p = InkSpring.params(response: 0.38, damping: 1)
        var s = InkSpring(600); s.t = 69
        var low = 600.0
        for _ in 0..<(120 * 2) { s.step(k: p.k, d: p.d, dt: 1.0 / 120); low = min(low, s.v) }
        #expect(low >= 69 - 0.01, "folds onto the pill without passing it")
        #expect(abs(s.v - 69) < 0.05)
    }

    @Test func longFramesAreSubsteppedAndStable() {
        var sim = InkSim()
        sim.setGoal(InkGoal(form: .box, body: Self.box, pill: Self.pill, shadow: true))
        for _ in 0..<40 { sim.step(0.1) }   // 10 fps hitches
        let f = sim.frame()
        #expect(abs(f.w - 600) < 1 && abs(f.h - 352) < 1 && f.cx.isFinite)
    }

    // MARK: Shape

    @Test func appearsExactlyOnThePill() {
        var sim = InkSim()
        sim.setGoal(InkGoal(form: .box, body: Self.box, pill: Self.pill))
        let f = sim.frame()
        #expect(abs(f.w - Self.pill.width) < 0.01 && abs(f.h - Self.pill.height) < 0.01)
        #expect(abs(f.cy - Self.pill.midY) < 0.01)
    }

    @Test func pourOpenOvershootsALittleAndCloseIsOneMotion() {
        var sim = InkSim()
        sim.setGoal(InkGoal(form: .box, body: Self.box, pill: Self.pill, shadow: true))
        var widest = 0.0
        var swings = 0, last = 0.0, lastSign = 0.0
        run(&sim, 2.5) { s in
            widest = max(widest, s.w.v)
            let sign = (s.w.v - 600).sign == .minus ? -1.0 : 1.0
            if lastSign != 0, sign != lastSign, abs(s.w.v - last) > 0.01 { swings += 1 }
            lastSign = sign; last = s.w.v
        }
        #expect(widest > 603 && widest < 640, "subtle overshoot (\(widest))")
        #expect(swings <= 3, "no wobble")
        #expect(sim.isSettled, "the open window at rest costs nothing")
        sim.setGoal(InkGoal(form: .pill, body: Self.pill, pill: Self.pill))
        var narrowest = 1000.0
        run(&sim, 1.5) { narrowest = min(narrowest, $0.w.v) }
        #expect(narrowest >= Self.pill.width - 0.05, "never smaller than the pill")
        #expect(abs(sim.w.v - Self.pill.width) < 0.05 && abs(sim.h.v - Self.pill.height) < 0.05)
    }

    @Test func dropletHangsUnderThePillOnOneNeck() {
        var sim = InkSim()
        sim.setGoal(InkGoal(form: .droplet, body: Self.pill, pill: Self.pill, mood: .melt, kind: .magnet))
        run(&sim, 1.5)
        let f = sim.frame()
        #expect(abs(f.cy - (Self.pill.maxY + InkSim.dropBelowPill)) < 1)
        #expect(abs(f.w - 56) < 1)
        #expect(f.neck > 0.99)
        #expect(f.glyph == .dot && f.glyphRGB == InkKind.magnet.rgb && abs(f.glyphValue - 0.3) < 0.01)
        #expect(sim.isSettled, "nothing moves without a pointer")
    }

    @Test func eagerWhenThePointerIsNear() {
        var sim = InkSim()
        sim.setGoal(InkGoal(form: .droplet, body: Self.pill, pill: Self.pill, mood: .melt))
        run(&sim, 1)
        sim.pointer = CGPoint(x: Self.pill.midX + 80, y: sim.cy.v + 40)
        run(&sim, 1)
        #expect(sim.eager)
        #expect(sim.w.v > 64, "swells")
        #expect(sim.cx.v > Self.pill.midX + 15, "leans toward the pointer")
        #expect(sim.frame().glyphValue > 0.4, "the dot grows")
        #expect(!sim.isSettled, "frames keep coming while dragging")
    }

    // MARK: Drop

    @Test func dropSquashesCrisplyAndSettles() {
        var sim = InkSim()
        sim.setGoal(InkGoal(form: .droplet, body: Self.pill, pill: Self.pill, mood: .splat))
        run(&sim, 1)
        sim.splat(kind: .link, from: CGPoint(x: 560, y: 260))
        var maxSquash = 0.0, crossings = 0, lastSign = 0.0
        run(&sim, 0.3) { maxSquash = max(maxSquash, abs($0.sx.v - 1)) }
        run(&sim, 2) { s in
            let sign = s.sx.v >= 1 ? 1.0 : -1.0
            if lastSign != 0, sign != lastSign, abs(s.sx.v - 1) > 0.004 { crossings += 1 }
            lastSign = sign
        }
        #expect(maxSquash > 0.08 && maxSquash < 0.3)
        #expect(crossings <= 2, "squash and settle, no jelly")
        #expect(abs(sim.sx.v - 1) < 0.01 && abs(sim.sy.v - 1) < 0.01 && sim.fly == nil)
    }

    @Test func glyphsFollowTheMood() {
        var sim = InkSim()
        var g = InkGoal(form: .droplet, body: Self.pill, pill: Self.pill, mood: .busy, kind: .file, progress: 0.3)
        sim.setGoal(g)
        run(&sim, 1.2)
        var f = sim.frame()
        #expect(f.glyph == .arc && abs(f.glyphValue - 0.3) < 0.01 && f.glyphRGB == InkKind.file.rgb)
        g.progress = 0.8; sim.setGoal(g); run(&sim, 1)
        #expect(abs(sim.frame().glyphValue - 0.8) < 0.01, "the arc follows real progress")
        g.mood = .done; sim.setGoal(g)
        f = sim.frame()
        #expect(f.glyph == .check && f.glyphValue < 0.01 && f.glyphScale < 0.7, "the check pops in and draws on")
        run(&sim, 1)
        f = sim.frame()
        #expect(f.glyphValue > 0.99 && abs(f.glyphScale - 1) < 0.01 && f.glyphRGB == .done)
        g.mood = .error; sim.setGoal(g)
        run(&sim, 0.1)
        #expect(sim.frame().glyph == .exclaim && sim.frame().glyphRGB == .error)
        #expect(abs(sim.frame().cx - sim.cx.v) > 0.5, "it shakes")
        run(&sim, 1)
        #expect(sim.frame().cx == sim.cx.v, "briefly")
        #expect(InkSim.glyph(for: InkGoal(form: .box, body: Self.box, pill: Self.pill, mood: .done)) == InkGlyph.none)
    }

    @Test func waitingBeatsInSize() {
        var sim = InkSim()
        sim.setGoal(InkGoal(form: .droplet, body: Self.pill, pill: Self.pill, mood: .waiting))
        var lo = 9.0, hi = 0.0
        run(&sim, 2.4) { s in
            guard s.time > 0.8 else { return }
            let v = s.frame().glyphValue; lo = min(lo, v); hi = max(hi, v)
        }
        #expect(sim.frame().glyph == .dot && sim.frame().glyphRGB == .wait)
        #expect(hi > lo * 1.25, "a size pulse (\(lo)…\(hi))")
        #expect(!sim.isSettled)
    }

    @Test func reduceMotionHasNoOvershootOrSquash() {
        var sim = InkSim()
        sim.reduceMotion = true
        sim.setGoal(InkGoal(form: .box, body: Self.box, pill: Self.pill))
        var widest = 0.0
        run(&sim, 2) { widest = max(widest, $0.w.v) }
        #expect(widest <= 600.5, "plain springs")
        #expect(sim.isSettled)
        sim.setGoal(InkGoal(form: .droplet, body: Self.box, pill: Self.pill, mood: .splat))
        sim.splat(kind: .file, from: nil)
        #expect(sim.sx.vel == 0)
    }

    // MARK: Idle

    @Test func idleCostsNothingClosedOrOpen() {
        var sim = InkSim()
        #expect(sim.isSettled, "hidden: no frames")
        sim.setGoal(InkGoal(form: .pill, body: Self.pill, pill: Self.pill))
        run(&sim, 1)
        #expect(sim.isSettled, "the winged pill at rest: no frames")
        sim.setGoal(InkGoal(form: .box, body: Self.box, pill: Self.pill, shadow: true))
        run(&sim, 3)
        #expect(sim.isSettled, "the open window at rest: no frames")
        sim.setGoal(InkGoal())
        #expect(sim.isSettled && !sim.frame().visible)
    }

    @Test func boundsCoverTheNeckAndTheFlyingItem() {
        var sim = InkSim()
        sim.setGoal(InkGoal(form: .droplet, body: Self.pill, pill: Self.pill, mood: .splat))
        run(&sim, 1)
        sim.splat(kind: .file, from: CGPoint(x: 570, y: 275))
        run(&sim, 0.1)
        let f = sim.frame()
        #expect(f.bounds.contains(CGPoint(x: Self.pill.midX, y: Self.pill.maxY + 10)))
        #expect(f.bounds.contains(f.bodyRect))
        if let fly = f.fly { #expect(f.bounds.contains(CGPoint(x: fly.cx, y: fly.cy))) }
    }

    @Test func kindsColourTheLight() {
        #expect(InkKind.from([.magnet, .link]) == .magnet)
        #expect(InkKind.from([.torrent, .file]) == .magnet)
        #expect(InkKind.from([.link]) == .link)
        #expect(InkKind.from([.videoPage, .link]) == .link)
        #expect(InkKind.from([.image, .file]) == .file)
        #expect(InkKind.from([.link, .file]) == .file)
        #expect(InkKind.from([]) == .file)
    }

    // MARK: Choreography

    @Test func dropOnTheDropletFromTheOpenShelf() {
        var f = InkFlow()
        #expect(f.handle(.dragBegan(.file, home: .open(.tools))) == [.melt])
        #expect(f.mood == .melt)
        #expect(f.handle(.dropped(.file, download: false)) == [.splat])
        #expect(f.handle(.dragEnded(dropped: true)) == [], "the drop owns it now")
        #expect(f.handle(.splatDone) == [.busy, .startWork])
        #expect(f.mood == .busy)
        #expect(f.handle(.workDone(ok: true)) == [.done])
        #expect(f.handle(.emotionDone) == [.returnHome(.open(.shelf))], "the Shelf pours back with the new tile")
        #expect(f.stage == .idle)
    }

    @Test func dropFromTheClosedPillReturnsToThePill() {
        var f = InkFlow()
        _ = f.handle(.dragBegan(.file, home: .closed))
        _ = f.handle(.dropped(.file, download: false))
        _ = f.handle(.splatDone)
        #expect(f.handle(.workDone(ok: false)) == [.error])
        #expect(f.mood == .error)
        #expect(f.handle(.emotionDone) == [.returnHome(.closed)])
    }

    @Test func linksGoToTheDownloadForm() {
        var f = InkFlow()
        _ = f.handle(.dragBegan(.magnet, home: .closed))
        #expect(f.handle(.dropped(.magnet, download: true)) == [.splat])
        #expect(f.handle(.splatDone) == [.openDownload])
        #expect(f.stage == .idle)
    }

    @Test func holdPoursEveryTargetAndLeavingMeltsBack() {
        var f = InkFlow()
        _ = f.handle(.dragBegan(.link, home: .closed))
        #expect(f.handle(.held) == [.pourDropPage])
        #expect(f.handle(.leftPoured) == [.melt])
        #expect(f.handle(.held) == [.pourDropPage])
        #expect(f.handle(.dragEnded(dropped: true)) == [], "a tile took it")
        _ = f.handle(.dragBegan(.link, home: .open(.shelf)))
        _ = f.handle(.held)
        #expect(f.handle(.dragEnded(dropped: false)) == [.returnHome(.open(.shelf))])
    }

    @Test func letGoElsewhereGoesHome() {
        var f = InkFlow()
        _ = f.handle(.dragBegan(.file, home: .open(.shelf)))
        #expect(f.handle(.dragEnded(dropped: false)) == [.returnHome(.open(.shelf))])
    }

    @Test func aNewDragMidDropMeltsAgain() {
        var f = InkFlow()
        _ = f.handle(.dragBegan(.file, home: .closed))
        _ = f.handle(.dropped(.file, download: false))
        _ = f.handle(.splatDone)
        #expect(f.handle(.dragBegan(.link, home: .closed)) == [.melt])
        #expect(f.kind == .link && f.mood == .melt)
        #expect(f.handle(.workDone(ok: true)) == [], "the old drop finishes quietly")
        #expect(f.handle(.held) == [.pourDropPage])
    }

    @Test func strayEventsDoNothing() {
        var f = InkFlow()
        #expect(f.handle(.held) == [] && f.handle(.splatDone) == [] && f.handle(.emotionDone) == [])
        #expect(f.handle(.dropped(.file, download: false)) == [])
        #expect(f.stage == .idle)
    }
}
