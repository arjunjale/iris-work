import CoreGraphics
import Foundation

// The island as one body of black ink (DECISIONS I-21, I-24): the pill, the open window
// and the droplet are one crisp shape (InkRenderer draws it on the GPU). This file is the
// physics: springs stepped per frame. Pure and deterministic: InkTests steps it without a
// screen.
//
// Coordinates are the island panel's, in points, origin top-left, y down.

/// A damped spring toward `t` (mass 1): `k` stiffness, `d` damping.
struct InkSpring: Equatable {
    var v: Double
    var t: Double
    var vel: Double = 0

    init(_ v: Double) { self.v = v; t = v }

    /// Semi-implicit Euler (the study's integrator); callers sub-step long frames.
    mutating func step(k: Double, d: Double, dt: Double) {
        let a = k * (t - v) - d * vel
        vel += a * dt
        v += vel * dt
    }

    mutating func snap(_ x: Double) { v = x; t = x; vel = 0 }

    func settled(_ eps: Double) -> Bool { abs(t - v) < eps && abs(vel) < eps * 4 }

    /// Stiffness and damping for a response (s) and damping fraction.
    static func params(response: Double, damping: Double) -> (k: Double, d: Double) {
        let k = pow(2 * .pi / response, 2)
        return (k, 2 * damping * k.squareRoot())
    }
}

/// What's dragged, as a colour of light inside the ink (never the ink itself).
enum InkKind: String, Equatable, Sendable, CaseIterable {
    case file, magnet, link

    var rgb: InkRGB {
        switch self {
        case .file: InkRGB(hex: 0xF5CF62)
        case .magnet: InkRGB(hex: 0x35D6C4)
        case .link: InkRGB(hex: 0x62AEFC)
        }
    }

    static func from(_ kinds: Set<DragKind>) -> InkKind {
        if !kinds.isDisjoint(with: [.magnet, .torrent]) { return .magnet }
        let fileish: Set<DragKind> = [.file, .folder, .image, .raw, .video, .pdf, .html, .stl]
        if !kinds.isDisjoint(with: [.link, .videoPage, .text]), kinds.isDisjoint(with: fileish) { return .link }
        return .file
    }
}

/// The ink's mood (the droplet's emotions; `rest` = just follow the shape).
enum InkMood: String, Equatable, Sendable {
    case rest, melt, splat, busy, done, error, waiting
}

struct InkRGB: Equatable, Sendable {
    var r: Double, g: Double, b: Double
    init(r: Double, g: Double, b: Double) { self.r = r; self.g = g; self.b = b }
    init(hex: UInt32) {
        r = Double((hex >> 16) & 0xFF) / 255; g = Double((hex >> 8) & 0xFF) / 255; b = Double(hex & 0xFF) / 255
    }
    static let white = InkRGB(r: 1, g: 1, b: 1)
    static let done = InkRGB(hex: 0x5FE07C)
    static let error = InkRGB(hex: 0xFF5D55)
    static let wait = InkRGB(hex: 0xFFA33D)
    /// The busy arc's track: a flat dark gray (no gradient).
    static let track = InkRGB(hex: 0x2C2C2E)

    func mixed(toward o: InkRGB, _ f: Double) -> InkRGB {
        InkRGB(r: r + (o.r - r) * f, g: g + (o.g - g) * f, b: b + (o.b - b) * f)
    }
}

/// What the controller wants the ink to be. Set whenever the island's state changes;
/// the simulation springs toward it from wherever it is (interruptible at any time).
struct InkGoal: Equatable {
    enum Form: Equatable { case hidden, pill, box, droplet }
    var form: Form = .hidden
    /// The box (open / notices) or the pill (collapsed) the body springs to.
    var body: CGRect = .zero
    /// macOS's pill (plain, hovered, winged or a live activity's): the neck hangs from it.
    var pill: CGRect = .zero
    var mood: InkMood = .rest
    var kind: InkKind = .file
    /// Busy progress 0…1; nil = indeterminate (the liquid creeps up).
    var progress: Double?
    /// A soft shadow under open boxes.
    var shadow = false
}

/// The flat glyph inside the droplet (owner, 2026-12-07: no gradients, no glows, no glass;
/// solid colour on black, crisp edges, motion by shape and timing).
enum InkGlyph: Int, Equatable, Sendable {
    case none = 0, dot, arc, check, exclaim
}

/// Everything InkRenderer needs for one frame.
struct InkFrame: Equatable {
    struct Fly: Equatable { var cx, cy, w, h, angle, alpha: Double; var rgb: InkRGB }

    var visible = false
    var time: Double = 0
    /// The body: center, size (before squash), squash scale, corner radius, and whether
    /// it squashes from its top edge (boxes hang from the screen top) or its center.
    var cx = 0.0, cy = 0.0, w = 0.0, h = 0.0, sx = 1.0, sy = 1.0, radius = 0.0
    var anchorTop = false
    var pill: CGRect = .zero
    var shadow = 0.0
    /// The droplet's neck (0…1): one tapered shape from the pill to the droplet.
    var neck = 0.0
    var glyph = InkGlyph.none
    var glyphRGB = InkRGB.white
    /// Pop-in scale of the glyph (springs to 1 on every change).
    var glyphScale = 1.0
    /// dot: radius as a fraction of the droplet's; arc: progress; check: how much is drawn.
    var glyphValue = 0.0
    var fly: Fly?

    /// The body as drawn (squash applied), for the content mask.
    var bodyRect: CGRect {
        let W = w * sx, H = h * sy
        let top = anchorTop ? cy - h / 2 : cy - H / 2
        return CGRect(x: cx - W / 2, y: top, width: W, height: H)
    }

    /// Everything that draws, plus room for the shadow and AA (render bounds).
    var bounds: CGRect {
        guard visible else { return .zero }
        var r = bodyRect.insetBy(dx: -4, dy: -4)
        if shadow > 0 { r = r.union(bodyRect.insetBy(dx: -34, dy: -24).offsetBy(dx: 0, dy: 14)) }
        r = r.union(pill.insetBy(dx: -2, dy: -2))
        if neck > 0 {
            r = r.union(CGRect(x: min(pill.midX, cx) - 24, y: pill.minY, width: abs(pill.midX - cx) + 48,
                               height: max(0, cy - pill.minY)))
        }
        if let f = fly { let m = max(f.w, f.h); r = r.union(CGRect(x: f.cx - m, y: f.cy - m, width: 2 * m, height: 2 * m)) }
        return r
    }
}

/// The ink's physics: springs for the body, its squash, the neck, the shadow and the
/// glyph; the item flying in. Shape and timing carry the motion (no particles, no light).
struct InkSim {
    var cx = InkSpring(0), cy = InkSpring(0), w = InkSpring(0), h = InkSpring(0)
    /// The top edge: boxes and the pill spring their TOP (the island hangs from the top of
    /// the screen and drops open downward; owner 2026-12-07), and `cy` follows from it.
    var top = InkSpring(0)
    var sx = InkSpring(1), sy = InkSpring(1)
    var neck = InkSpring(0), shadow = InkSpring(0)
    /// Glyph: pop-in scale, value (dot radius / arc progress / check draw-on).
    var glyphScale = InkSpring(1), glyphValue = InkSpring(0)

    private(set) var goal = InkGoal()
    private(set) var visible = false
    private(set) var time: Double = 0
    var reduceMotion = false
    /// The drag's pointer (panel coordinates) while dragging; the droplet leans to it.
    var pointer: CGPoint?
    private(set) var eager = false

    struct FlyFX: Equatable { var fromX, fromY: Double; var born: Double; var rgb: InkRGB }
    private(set) var fly: FlyFX?
    private(set) var glyph = InkGlyph.none
    private var errorAt = -10.0
    private var heartbeatAt = 0.0
    /// Critically damped response for the pill (close / wings hover), chosen per goal.
    private var pillResponse = 0.38

    static let flyTime = 0.33
    /// Box corners (DECISIONS I-9): min(34, min(w, h) / 2).
    static let boxRadius = 34.0
    /// How far below the pill's bottom the droplet's center hangs.
    static let dropBelowPill = 62.0
    static let pointerNear = 120.0
    static let shakeTime = 0.45

    init() {}

    // MARK: Goal

    mutating func setGoal(_ g: InkGoal) {
        let old = goal
        goal = g
        if g.form == .hidden {
            visible = false
            fly = nil
            glyph = .none
            return
        }
        if !visible {
            // Out of the hardware pill: the first frame sits exactly on it.
            visible = true
            let p = g.pill == .zero ? g.body : g.pill
            cx.snap(p.midX); cy.snap(p.midY); w.snap(p.width); h.snap(p.height); top.snap(p.minY)
            sx.snap(1); sy.snap(1); neck.snap(0); shadow.snap(0); glyphScale.snap(1); glyphValue.snap(0)
        }
        if g.form == .pill {
            let delta = abs(w.v - g.body.width) + abs(h.v - g.body.height) + abs(cy.v - g.body.midY)
            pillResponse = delta < 24 ? 0.2 : 0.38
        }
        if g.mood != old.mood || g.form != old.form { enter(g.mood) }
    }

    private mutating func enter(_ mood: InkMood) {
        let next = Self.glyph(for: goal)
        if next != glyph {
            glyph = next
            // A clean symbol change: the new glyph pops in from 60 %.
            glyphScale.v = reduceMotion ? 1 : 0.6
            glyphScale.t = 1
            if next == .check || next == .arc { glyphValue.snap(0) }
        }
        switch mood {
        case .error: errorAt = time
        case .waiting: heartbeatAt = time
        case .done where !reduceMotion: sy.vel -= 1.2   // a small hop
        default: break
        }
    }

    static func glyph(for g: InkGoal) -> InkGlyph {
        guard g.form == .droplet else { return .none }
        switch g.mood {
        case .rest, .melt, .splat, .waiting: return .dot
        case .busy: return .arc
        case .done: return .check
        case .error: return .exclaim
        }
    }

    // MARK: Impulses

    /// The drop: the item flies in from `from`, the droplet takes a crisp squash and settles.
    mutating func splat(kind: InkKind, from: CGPoint?) {
        if let from { fly = FlyFX(fromX: from.x, fromY: from.y, born: time, rgb: kind.rgb) }
        guard !reduceMotion else { return }
        sx.vel += 5.5; sy.vel -= 5
        glyphScale.vel += 6
    }

    /// A result in an open box: a failure shakes it (a success is the notice itself).
    mutating func emote(failed: Bool) {
        if failed { errorAt = time }
    }

    // MARK: Step

    /// Advance by `dt` seconds (long frames are sub-stepped, so a hitch never explodes).
    mutating func step(_ dt: Double) {
        guard visible else { return }
        var left = min(dt, 0.1)
        while left > 1e-6 {
            let h = min(left, 1.0 / 240)
            substep(h)
            left -= h
        }
    }

    private mutating func substep(_ dt: Double) {
        time += dt
        let g = goal
        var neckT = 0.0, dotT = 0.0
        switch g.form {
        case .hidden: return
        case .box, .pill:
            cx.t = g.body.midX; cy.t = g.body.midY; w.t = g.body.width; h.t = g.body.height; top.t = g.body.minY
            eager = false
        case .droplet:
            let base = g.pill.midX
            let near = pointer.map { hypot($0.x - cx.v, $0.y - cy.v) < (eager ? Self.pointerNear + 20 : Self.pointerNear) } ?? false
            eager = g.mood == .melt && near
            var size = 56.0, x = base
            var y = g.pill.maxY + Self.dropBelowPill
            switch g.mood {
            case .melt where eager:
                size = 68; dotT = 0.42
                if let p = pointer {
                    x = base + clamp((p.x - base) * 0.3, -60, 60)
                    y += clamp((p.y - (y + 30)) * 0.2, -6, 24)
                }
            case .melt, .rest:
                dotT = 0.3
                if let p = pointer { x = base + clamp((p.x - base) * 0.1, -30, 30) }
            case .splat: size = 62; dotT = 0.34
            case .busy: size = 62
            case .done: size = 64; y -= 6
            case .error: size = 60
            case .waiting: size = 38; y = g.pill.maxY + 30; dotT = 0.34
            }
            cx.t = x; cy.t = y; w.t = size; h.t = size
            neckT = 1
        }
        neck.t = neckT
        shadow.t = g.shadow ? 1 : 0
        switch glyph {
        case .dot: glyphValue.t = dotT
        case .arc: glyphValue.t = g.progress ?? 0.9
        case .check: glyphValue.t = 1
        default: glyphValue.t = 0
        }

        // Springs: a touch of overshoot on size changes, never a wobble; critically damped
        // into the pill (I-9). Reduce Motion: no overshoot at all.
        if g.form == .pill || reduceMotion {
            let p = InkSpring.params(response: g.form == .pill ? pillResponse : 0.42, damping: 1)
            cx.step(k: p.k, d: p.d, dt: dt); top.step(k: p.k, d: p.d, dt: dt)
            w.step(k: p.k, d: p.d, dt: dt); h.step(k: p.k, d: p.d, dt: dt)
            cy.v = top.v + h.v / 2; cy.vel = top.vel + h.vel / 2
        } else if g.form == .box {
            // Drops open from the top: the top edge barely moves (critically damped), the
            // height comes fast with a touch of overshoot, the width follows a beat slower.
            let pt = InkSpring.params(response: 0.22, damping: 1)
            let ph = InkSpring.params(response: 0.26, damping: 0.82)
            let pw = InkSpring.params(response: 0.4, damping: 0.8)
            cx.step(k: pt.k, d: pt.d, dt: dt); top.step(k: pt.k, d: pt.d, dt: dt)
            h.step(k: ph.k, d: ph.d, dt: dt); w.step(k: pw.k, d: pw.d, dt: dt)
            cy.v = top.v + h.v / 2; cy.vel = top.vel + h.vel / 2
        } else if w.v > 200 {
            let pc = InkSpring.params(response: 0.5, damping: 0.85), ps = InkSpring.params(response: 0.55, damping: 0.75)
            cx.step(k: pc.k, d: pc.d, dt: dt); cy.step(k: pc.k, d: pc.d, dt: dt)
            w.step(k: ps.k, d: ps.d, dt: dt); h.step(k: ps.k, d: ps.d, dt: dt)
            top.v = cy.v - h.v / 2; top.vel = cy.vel - h.vel / 2
        } else {
            let pc = InkSpring.params(response: 0.42, damping: 0.8), ps = InkSpring.params(response: 0.4, damping: 0.68)
            cx.step(k: pc.k, d: pc.d, dt: dt); cy.step(k: pc.k, d: pc.d, dt: dt)
            w.step(k: ps.k, d: ps.d, dt: dt); h.step(k: ps.k, d: ps.d, dt: dt)
            top.v = cy.v - h.v / 2; top.vel = cy.vel - h.vel / 2
        }
        let sq = InkSpring.params(response: 0.32, damping: reduceMotion ? 1 : 0.5)
        sx.step(k: sq.k, d: sq.d, dt: dt); sy.step(k: sq.k, d: sq.d, dt: dt)
        let soft = InkSpring.params(response: 0.32, damping: 1)
        // The neck lets go slowly as the droplet rises home, so it merges without a waist.
        let nk = InkSpring.params(response: neck.t < neck.v ? 0.6 : 0.32, damping: 1)
        neck.step(k: nk.k, d: nk.d, dt: dt); shadow.step(k: soft.k, d: soft.d, dt: dt)
        let pop = InkSpring.params(response: 0.3, damping: 0.6)
        glyphScale.step(k: pop.k, d: pop.d, dt: dt)
        if glyph == .arc, g.progress == nil {
            glyphValue.step(k: 2.5, d: 3.2, dt: dt)          // unknown progress creeps up
        } else {
            let gv = InkSpring.params(response: glyph == .check ? 0.38 : 0.3, damping: 0.9)
            glyphValue.step(k: gv.k, d: gv.d, dt: dt)
        }
        if let f = fly, time - f.born >= Self.flyTime { fly = nil }
    }

    // MARK: Idle

    /// Nothing moves: no frames at all (the display link stops) — the open window at rest
    /// included. A drag keeps frames coming (the droplet follows the pointer).
    var isSettled: Bool {
        guard visible else { return true }
        let e = 0.05
        let springs = cx.settled(e) && cy.settled(e) && w.settled(e) && h.settled(e)
            && sx.settled(0.0008) && sy.settled(0.0008) && neck.settled(0.004) && shadow.settled(0.004)
            && glyphScale.settled(0.002) && glyphValue.settled(0.002)
        let shaking = time - errorAt < Self.shakeTime
        let beating = goal.mood == .waiting && !reduceMotion
        return springs && fly == nil && !shaking && !beating && pointer == nil
    }

    // MARK: Frame

    func frame() -> InkFrame {
        var f = InkFrame()
        guard visible else { return f }
        let T = time
        f.visible = true
        f.time = T
        var cxv = cx.v
        let wv = max(0, w.v), hv = max(0, h.v)
        if !reduceMotion {
            let since = T - errorAt
            if since < Self.shakeTime {
                // A short horizontal shake, decaying.
                cxv += sin(since * 2 * .pi * 9) * (goal.form == .box ? 5 : 7) * (1 - since / Self.shakeTime)
            }
        }
        f.cx = cxv; f.cy = cy.v; f.w = wv; f.h = hv; f.sx = sx.v; f.sy = sy.v
        f.radius = min(Self.boxRadius, min(wv, hv) / 2)
        f.anchorTop = goal.form == .box
        f.pill = goal.pill
        f.shadow = shadow.v
        f.neck = max(0, min(1, neck.v))
        f.glyph = glyph
        f.glyphScale = max(0, glyphScale.v)
        var value = glyphValue.v
        if glyph == .dot, goal.mood == .waiting, !reduceMotion {
            // The amber dot beats in size: lub-dub, rest.
            let p = (T - heartbeatAt).truncatingRemainder(dividingBy: 1.2)
            let b = (p < 0.14 ? sin(p / 0.14 * .pi) : 0) + (p > 0.24 && p < 0.38 ? 0.6 * sin((p - 0.24) / 0.14 * .pi) : 0)
            value *= 1 + 0.35 * b
        }
        f.glyphValue = value
        f.glyphRGB = {
            switch goal.mood {
            case .done: return .done
            case .error: return .error
            case .waiting: return .wait
            default: return goal.kind.rgb
            }
        }()
        if let fl = fly {
            let p = min(1, (T - fl.born) / Self.flyTime), e = p * p * (3 - 2 * p)
            let x = fl.fromX + (cxv - fl.fromX) * e
            let y = fl.fromY + (cy.v - fl.fromY) * e - sin(p * .pi) * 30
            f.fly = .init(cx: x, cy: y, w: 52 * (1 - e * 0.8), h: 36 * (1 - e * 0.9), angle: -e * 14 * .pi / 180,
                          alpha: 1 - p * p * 0.9, rgb: fl.rgb)
        }
        return f
    }
}

private func clamp(_ x: Double, _ lo: Double, _ hi: Double) -> Double { min(hi, max(lo, x)) }

/// The droplet's choreography (what a drop does), pure so it can be tested. The
/// controller feeds it events and performs the effects it returns, with timers.
struct InkFlow: Equatable {
    enum Home: Equatable { case closed, open(IslandPage) }
    enum Stage: Equatable { case idle, melted, poured, splat, busy, done, error }
    enum Event: Equatable {
        /// A drag started (`home`: what the island was showing).
        case dragBegan(InkKind, home: Home)
        /// Held over the droplet ~0.6 s: every target (the Drop page).
        case held
        /// The drag left the poured Drop page: melt back into the droplet.
        case leftPoured
        case dragEnded(dropped: Bool)
        /// Dropped on the droplet; `download`: a magnet / torrent / link (the form).
        case dropped(InkKind, download: Bool)
        case splatDone
        case workDone(ok: Bool)
        /// The work is still running but no longer needs the droplet (a long instant action,
        /// B-152): straight back home; its result arrives later as an ordinary notice.
        case handedOff
        case emotionDone
    }
    enum Effect: Equatable {
        case melt, pourDropPage, returnHome(Home), splat, openDownload, startWork, busy, done, error
    }

    var stage: Stage = .idle
    var home: Home = .closed
    var kind: InkKind = .file
    /// Dropped a link: the Download page takes over after the splat.
    var toDownload = false

    var mood: InkMood {
        switch stage {
        case .idle, .poured: .rest
        case .melted: .melt
        case .splat: .splat
        case .busy: .busy
        case .done: .done
        case .error: .error
        }
    }

    /// Where a finished drop goes: the Shelf if it was open (the new tile lands there),
    /// else back to the pill.
    var afterDrop: Home {
        if case .open = home { return .open(.shelf) }
        return .closed
    }

    mutating func handle(_ e: Event) -> [Effect] {
        switch (stage, e) {
        case (.idle, .dragBegan(let k, let h)):
            kind = k; home = h; toDownload = false; stage = .melted
            return [.melt]
        case (.splat, .dragBegan(let k, _)), (.busy, .dragBegan(let k, _)), (.done, .dragBegan(let k, _)),
             (.error, .dragBegan(let k, _)):
            // A new drag mid-drop: melt from wherever it is; the drop keeps working.
            kind = k; stage = .melted
            return [.melt]
        case (.melted, .held):
            stage = .poured
            return [.pourDropPage]
        case (.poured, .leftPoured):
            stage = .melted
            return [.melt]
        case (.melted, .dragEnded(dropped: false)), (.poured, .dragEnded(dropped: false)):
            stage = .idle
            return [.returnHome(home)]
        case (.poured, .dragEnded(dropped: true)):
            // The Drop page took it (its own result notice follows).
            stage = .idle
            return []
        case (.melted, .dropped(let k, let download)):
            kind = k; toDownload = download; stage = .splat
            return [.splat]
        case (.splat, .splatDone):
            if toDownload { stage = .idle; return [.openDownload] }
            stage = .busy
            return [.busy, .startWork]
        case (.busy, .workDone(let ok)):
            stage = ok ? .done : .error
            return [ok ? .done : .error]
        case (.busy, .handedOff):
            stage = .idle
            return [.returnHome(afterDrop)]
        case (.done, .emotionDone):
            stage = .idle
            return [.returnHome(afterDrop)]
        case (.error, .emotionDone):
            stage = .idle
            return [.returnHome(home)]
        default:
            return []
        }
    }
}
