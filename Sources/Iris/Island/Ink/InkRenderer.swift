import AppKit
import Metal
import QuartzCore

// Draws InkSim's frames on the GPU (DECISIONS I-21, I-24, RESEARCH "Ink rendering").
//
// One fragment shader evaluates the ink as a signed-distance field: the body (a rounded
// box with squash), the pill and, for the droplet, one tapered neck joining them, so the
// whole island is one crisp shape at any size. The droplet's flat glyph (dot, progress
// arc, checkmark, exclamation) is drawn in the same pass. Only the ink's bounding box is
// shaded.
//
// The shader is compiled at runtime from source (MTLDevice.makeLibrary(source:)): the OS
// ships the compiler, so build.sh needs no Metal toolchain.
//
// A display link drives it only while something moves: settled = paused (zero work, the
// open window at rest included), otherwise up to 120 Hz. The content above (SwiftUI) is
// masked to the body by a CAShapeLayer updated in the same Core Animation transaction as
// the Metal present (presentsWithTransaction), so the window's content and its ink never
// drift apart.

@MainActor
final class InkView: NSView {
    var sim = InkSim()
    /// The view the content mask applies to (the SwiftUI host).
    weak var maskedView: NSView?
    /// Extra mask rects (panel coordinates, y down) for content outside the body
    /// (the droplet's caption); set by the controller.
    var extraMask: [CGRect] = []
    /// The drag pointer in screen coordinates, or nil (read once per frame).
    var pointer: () -> NSPoint? = { nil }
    /// Frame pacing log (iris.log) for each animation episode.
    var logPacing = true

    private let metalLayer = CAMetalLayer()
    private let maskLayer = CAShapeLayer()
    private let gpu = InkGPU.shared
    private var link: CADisplayLink?
    private var lastTimestamp: CFTimeInterval = 0
    private var lastMask: CGPath?
    private var drewEmpty = true
    private var lowRate = false
    private var pacing = InkPacing()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer = metalLayer
        metalLayer.isOpaque = false
        metalLayer.pixelFormat = .bgra8Unorm
        metalLayer.framebufferOnly = true
        metalLayer.presentsWithTransaction = true
        metalLayer.maximumDrawableCount = 3
        metalLayer.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        metalLayer.backgroundColor = .clear
        metalLayer.device = gpu?.device
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    /// Never takes clicks: the content (or the window's alpha) decides.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateScale()
        if window != nil, link == nil {
            let l = displayLink(target: self, selector: #selector(tick(_:)))
            l.add(to: .main, forMode: .common)
            l.isPaused = true
            link = l
        }
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        updateScale()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        updateScale()
        maskLayer.frame = maskedView?.bounds ?? bounds
        wake()
    }

    private func updateScale() {
        let s = window?.backingScaleFactor ?? 2
        metalLayer.contentsScale = s
        metalLayer.drawableSize = CGSize(width: max(1, bounds.width * s), height: max(1, bounds.height * s))
    }

    // MARK: Driving

    func setGoal(_ g: InkGoal) {
        sim.reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        sim.setGoal(g)
        wake()
    }

    /// Something changed: run frames until it settles.
    func wake() {
        guard let link else { return }
        if link.isPaused {
            lastTimestamp = 0
            pacing.begin()
            link.isPaused = false
        }
        setRate(low: false)
    }

    private func setRate(low: Bool) {
        guard low != lowRate || link?.preferredFrameRateRange.maximum == 0 else { return }
        lowRate = low
        link?.preferredFrameRateRange = low
            ? CAFrameRateRange(minimum: 10, maximum: 30, preferred: 30)
            : CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120)
    }

    @objc private func tick(_ link: CADisplayLink) {
        let now = link.timestamp
        let dt = lastTimestamp == 0 ? 1.0 / 120 : now - lastTimestamp
        lastTimestamp = now
        pacing.frame(now, low: lowRate)
        if let p = pointer(), let w = window {
            let local = convert(w.convertPoint(fromScreen: p), from: nil)
            sim.pointer = CGPoint(x: local.x, y: local.y)
        } else {
            sim.pointer = nil
        }
        sim.step(dt)
        render(sim.frame())
        if sim.isSettled {
            link.isPaused = true
            if logPacing, let line = pacing.end() { DebugLog.write(line) }
        } else {
            setRate(low: false)
        }
    }

    /// Draw one frame now (no animation), e.g. after a layout change.
    func renderNow() { render(sim.frame()) }

    // MARK: Rendering

    private func render(_ f: InkFrame) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        updateMask(f)
        draw(f)
        CATransaction.commit()
    }

    private func updateMask(_ f: InkFrame) {
        guard let target = maskedView, let tl = target.layer else { return }
        if tl.mask !== maskLayer {
            maskLayer.frame = target.bounds
            maskLayer.fillColor = NSColor.black.cgColor
            tl.mask = maskLayer
        }
        let path = CGMutablePath()
        if f.visible {
            // Content lives inside the body; inset a hair so it never pokes past the ink's AA edge.
            let r = f.bodyRect.insetBy(dx: 0.5, dy: 0.5)
            if r.width > 1, r.height > 1 {
                let rad = min(f.radius * min(f.sx, f.sy), min(r.width, r.height) / 2)
                path.addRoundedRect(in: flip(r, in: target), cornerWidth: max(0, rad), cornerHeight: max(0, rad))
            }
            // Wings and the approval ring sit on the pill.
            path.addRect(flip(f.pill.insetBy(dx: -18, dy: -12), in: target))
        } else {
            // Collapsed at rest: the pill's neighbourhood (wings, pulse ring) only.
            path.addRect(flip(f.pill.insetBy(dx: -90, dy: -14), in: target))
        }
        for r in extraMask { path.addRect(flip(r, in: target)) }
        if let last = lastMask, last == path { return }
        lastMask = path
        maskLayer.path = path
    }

    /// Panel coordinates (y down) → the masked layer's coordinates.
    private func flip(_ r: CGRect, in view: NSView) -> CGRect {
        guard let l = view.layer, !l.isGeometryFlipped, !view.isFlipped else { return r }
        return CGRect(x: r.minX, y: view.bounds.height - r.maxY, width: r.width, height: r.height)
    }

    private func draw(_ f: InkFrame) {
        guard let gpu, bounds.width > 0, bounds.height > 0 else { return }
        if !f.visible, drewEmpty { return }
        guard let drawable = metalLayer.nextDrawable(),
              let cb = gpu.encode(f, into: drawable.texture, size: bounds.size, scale: Float(metalLayer.contentsScale)) else { return }
        cb.commit()
        cb.waitUntilScheduled()
        drawable.present()
        drewEmpty = !f.visible
    }
}

/// The Metal device, the compiled shader and the encoder, shared by the live view and
/// the headless frame renderer (`Iris --ink-frames`).
@MainActor
final class InkGPU {
    static let shared = InkGPU()
    let device: MTLDevice
    let queue: MTLCommandQueue
    let pipeline: MTLRenderPipelineState

    private init?() {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { return nil }
        do {
            let lib = try device.makeLibrary(source: InkShader.source, options: nil)
            let desc = MTLRenderPipelineDescriptor()
            desc.vertexFunction = lib.makeFunction(name: "inkVertex")
            desc.fragmentFunction = lib.makeFunction(name: "inkFragment")
            desc.colorAttachments[0].pixelFormat = .bgra8Unorm
            pipeline = try device.makeRenderPipelineState(descriptor: desc)
        } catch {
            DebugLog.write("ink: shader failed: \(error)")
            return nil
        }
        self.device = device
        self.queue = queue
    }

    /// Clear `texture` and draw the frame into it (points × scale = pixels).
    func encode(_ f: InkFrame, into texture: MTLTexture, size: CGSize, scale: Float) -> MTLCommandBuffer? {
        guard let cb = queue.makeCommandBuffer() else { return nil }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        guard let enc = cb.makeRenderCommandEncoder(descriptor: pass) else { return nil }
        let area = f.bounds.intersection(CGRect(origin: .zero, size: size))
        if f.visible, !area.isNull, area.width > 0, area.height > 0 {
            var u = InkShader.uniforms(f, size: size, scale: scale, area: area)
            enc.setRenderPipelineState(pipeline)
            enc.setVertexBytes(&u, length: MemoryLayout<InkShader.Uniforms>.stride, index: 0)
            enc.setFragmentBytes(&u, length: MemoryLayout<InkShader.Uniforms>.stride, index: 0)
            enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }
        enc.endEncoding()
        return cb
    }
}

/// Frame pacing per animation episode: frames, duration, and frames that came late
/// (an interval over 1.5× the display's 120 Hz period).
struct InkPacing {
    private var start: CFTimeInterval = 0
    private var last: CFTimeInterval = 0
    private var frames = 0
    private var late = 0
    private var worst: CFTimeInterval = 0
    private var lowFrames = 0

    private var fullTime: CFTimeInterval = 0
    mutating func begin() { start = 0; last = 0; frames = 0; late = 0; worst = 0; lowFrames = 0; fullTime = 0 }

    mutating func frame(_ t: CFTimeInterval, low: Bool) {
        if start == 0 { start = t }
        if last > 0, !low {
            let d = t - last
            fullTime += d
            worst = max(worst, d)
            if d > 1.5 / 120 { late += 1 }
        }
        if low { lowFrames += 1 }
        last = t
        frames += 1
    }

    mutating func end() -> String? {
        guard frames > 2 else { return nil }
        let dur = last - start
        let fullRate = frames - lowFrames
        return String(format: "ink: %d frames in %.2f s (%.0f fps while animating), %d late (>12.5 ms), worst %.1f ms, %d at a reduced rate",
                      frames, dur, fullTime > 0 ? Double(fullRate) / fullTime : 0, late, worst * 1000, lowFrames)
    }
}

/// The ink shader (Metal source, compiled at runtime) and its uniforms.
enum InkShader {
    /// Must match `struct U` in the source (float4s only: no padding surprises).
    struct Uniforms {
        var view: SIMD4<Float>      // width, height, scale, time
        var area: SIMD4<Float>      // minX, minY, maxX, maxY (points)
        var body: SIMD4<Float>      // cx, cy, w, h
        var bodyX: SIMD4<Float>     // sx, sy, radius, anchorTop
        var pill: SIMD4<Float>      // cx, cy, w, h
        var misc: SIMD4<Float>      // shadow, rim, neck, -
        var glyph: SIMD4<Float>     // r, g, b, type (InkGlyph)
        var glyphX: SIMD4<Float>    // scale, value, -, -
        var track: SIMD4<Float>     // the busy arc's track colour
        var fly: SIMD4<Float>       // cx, cy, w, h
        var flyX: SIMD4<Float>      // angle, alpha, -, -
        var flyRGB: SIMD4<Float>
    }

    static func uniforms(_ f: InkFrame, size: CGSize, scale: Float, area: CGRect) -> Uniforms {
        let fly = f.fly
        let t = InkRGB.track
        return Uniforms(
            view: SIMD4(Float(size.width), Float(size.height), scale, Float(f.time.truncatingRemainder(dividingBy: 10_000))),
            area: SIMD4(Float(area.minX), Float(area.minY), Float(area.maxX), Float(area.maxY)),
            body: SIMD4(Float(f.cx), Float(f.cy), Float(f.w), Float(f.h)),
            bodyX: SIMD4(Float(f.sx), Float(f.sy), Float(f.radius), f.anchorTop ? 1 : 0),
            pill: SIMD4(Float(f.pill.midX), Float(f.pill.midY), Float(f.pill.width), Float(f.pill.height)),
            misc: SIMD4(Float(f.shadow), Float(min(1, f.shadow)), Float(f.neck), 0),
            glyph: SIMD4(Float(f.glyphRGB.r), Float(f.glyphRGB.g), Float(f.glyphRGB.b), Float(f.glyph.rawValue)),
            glyphX: SIMD4(Float(f.glyphScale), Float(f.glyphValue), 0, 0),
            track: SIMD4(Float(t.r), Float(t.g), Float(t.b), 1),
            fly: SIMD4(Float(fly?.cx ?? -1000), Float(fly?.cy ?? -1000), Float(fly?.w ?? 0), Float(fly?.h ?? 0)),
            flyX: SIMD4(Float(fly?.angle ?? 0), Float(fly?.alpha ?? 0), 0, 0),
            flyRGB: SIMD4(Float(fly?.rgb.r ?? 0), Float(fly?.rgb.g ?? 0), Float(fly?.rgb.b ?? 0), 0))
    }

    static let source = """
    #include <metal_stdlib>
    using namespace metal;

    struct U {
        float4 view; float4 area; float4 body; float4 bodyX; float4 pill; float4 misc;
        float4 glyph; float4 glyphX; float4 track; float4 fly; float4 flyX; float4 flyRGB;
    };
    struct VOut { float4 pos [[position]]; float2 p; };

    vertex VOut inkVertex(uint vid [[vertex_id]], constant U &u [[buffer(0)]]) {
        float2 corner = float2(vid & 1, vid >> 1);
        float2 p = mix(u.area.xy, u.area.zw, corner);
        VOut o;
        o.pos = float4(p.x / u.view.x * 2.0 - 1.0, 1.0 - p.y / u.view.y * 2.0, 0, 1);
        o.p = p;
        return o;
    }

    static float sdBox(float2 p, float2 b, float r) {
        float2 q = abs(p) - b + r;
        return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - r;
    }
    static float smin(float a, float b, float k) {
        float h = max(k - abs(a - b), 0.0) / k;
        return min(a, b) - h * h * k * 0.25;
    }
    // A tapered capsule from pa (radius ra) to pb (radius rb): the droplet's neck, one shape.
    static float sdUnevenCapsule(float2 p, float2 pa, float2 pb, float ra, float rb) {
        p -= pa; pb -= pa;
        float h = dot(pb, pb);
        float2 q = float2(dot(p, float2(pb.y, -pb.x)), dot(p, pb)) / h;
        q.x = abs(q.x);
        float b = ra - rb;
        float2 c = float2(sqrt(max(h - b * b, 0.0)), b);
        float k = c.x * q.y - c.y * q.x;
        float m = dot(c, q);
        float n = dot(q, q);
        if (k < 0.0) return sqrt(h * n) - ra;
        if (k > c.x) return sqrt(h * (n + 1.0 - 2.0 * q.y)) - rb;
        return m - ra;
    }
    static float sdSeg(float2 p, float2 a, float2 b) {
        float2 pa = p - a, ba = b - a;
        float h = clamp(dot(pa, ba) / max(dot(ba, ba), 1e-5), 0.0, 1.0);
        return length(pa - ba * h);
    }
    static float4 over(float4 d, float4 s) { return s + d * (1.0 - s.a); }

    fragment float4 inkFragment(VOut in [[stage_in]], constant U &u [[buffer(0)]]) {
        float2 p = in.p;
        float scale = u.view.z, aa = 1.0 / scale;
        float2 c = u.body.xy, half_ = u.body.zw * 0.5;
        float2 s = max(u.bodyX.xy, float2(0.05));
        float2 pivot = u.bodyX.w > 0.5 ? float2(c.x, c.y - half_.y) : c;
        float2 q = (p - pivot) / s + pivot - c;
        float rad = u.bodyX.z;
        float body = sdBox(q, half_, rad) * min(s.x, s.y);
        if (half_.x <= 0.01 || half_.y <= 0.01) body = 1e4;
        float pill = sdBox(p - u.pill.xy, u.pill.zw * 0.5, min(u.pill.z, u.pill.w) * 0.5);
        if (u.pill.z <= 0.0) pill = 1e4;
        float neck0 = u.misc.z;
        // While a droplet hangs (or rises home) body and pill join smoothly; at rest, exact.
        float d = neck0 > 0.02 ? smin(body, pill, 20.0 * neck0) : min(body, pill);
        // The neck: a single tapered shape from under the pill to the droplet, joined smoothly.
        float neck = u.misc.z;
        float R = min(half_.x * s.x, half_.y * s.y);
        if (neck > 0.02) {
            float2 a = float2(u.pill.x, u.pill.y + u.pill.w * 0.5 - 6.0);
            float nd = sdUnevenCapsule(p, a, c, 7.0 * neck, R * 0.5 * neck);
            d = smin(d, nd, 8.0 * neck);
        }
        float ia = clamp(0.5 - d / aa, 0.0, 1.0);
        float4 col = float4(0.0, 0.0, 0.0, ia);
        // A faint rim on open boxes (the hairline the island always had).
        float rim = u.misc.y * 0.07 * (1.0 - smoothstep(0.0, 1.0, abs(d + 0.25) * scale * 0.5));
        col.rgb += float3(rim) * ia;
        // Shadow under open boxes (behind the ink).
        if (u.misc.x > 0.001) {
            float ds = sdBox(q - float2(0.0, 10.0), half_, rad);
            float sa = u.misc.x * 0.5 * (1.0 - smoothstep(-8.0, 30.0, ds));
            col = over(float4(0, 0, 0, sa), col);
        }

        // The glyph: flat colour on the black, crisp edges.
        int type = int(u.glyph.w + 0.5);
        if (type > 0 && R > 4.0) {
            float gs = max(u.glyphX.x, 0.01), val = u.glyphX.y;
            R = min(R, 34.0);   // a glyph keeps droplet size while a window melts around it
            float2 v = (p - c) / gs;
            float gd = 1e4;
            float3 gc = u.glyph.rgb;
            if (type == 1) {                                     // dot
                gd = length(v) - val * R;
            } else if (type == 2) {                              // progress arc on a flat track
                float rr = 0.6 * R, hw = 0.085 * R;
                float ring = abs(length(v) - rr) - hw;
                float ta = clamp(0.5 - ring * gs / aa, 0.0, 1.0) * ia;
                col.rgb = mix(col.rgb, u.track.rgb, ta);
                float prog = clamp(val, 0.0, 1.0);
                if (prog > 0.002) {
                    float t = fract(atan2(v.x, -v.y) / 6.2831853 + 1.0);
                    float ea = prog * 6.2831853;
                    float caps = min(length(v - float2(0.0, -rr)), length(v - float2(sin(ea), -cos(ea)) * rr)) - hw;
                    gd = t <= prog ? min(ring, caps) : caps;
                }
            } else if (type == 3) {                              // checkmark, drawn on
                float2 p0 = float2(-0.40, 0.02) * R, p1 = float2(-0.12, 0.30) * R, p2 = float2(0.42, -0.28) * R;
                float l1 = length(p1 - p0), l2 = length(p2 - p1);
                float drawn = clamp(val, 0.0, 1.0) * (l1 + l2);
                float hw = 0.08 * R;
                if (drawn > 0.01) {
                    float2 e1 = p0 + (p1 - p0) * min(drawn, l1) / l1;
                    gd = sdSeg(v, p0, e1) - hw;
                    if (drawn > l1) {
                        float2 e2 = p1 + (p2 - p1) * (drawn - l1) / l2;
                        gd = min(gd, sdSeg(v, p1, e2) - hw);
                    }
                }
            } else if (type == 4) {                              // exclamation
                float hw = 0.085 * R;
                gd = min(sdSeg(v, float2(0.0, -0.40) * R, float2(0.0, 0.10) * R) - hw, length(v - float2(0.0, 0.36) * R) - 0.1 * R);
            }
            float ga = clamp(0.5 - gd * gs / aa, 0.0, 1.0) * ia;
            col.rgb = mix(col.rgb, gc, ga);
        }
        // The dropped item flying in (flat).
        if (u.flyX.y > 0.001) {
            float2 v = p - u.fly.xy;
            float cs = cos(-u.flyX.x), sn = sin(-u.flyX.x);
            v = float2(v.x * cs - v.y * sn, v.x * sn + v.y * cs);
            float df = sdBox(v, u.fly.zw * 0.5, min(7.0, min(u.fly.z, u.fly.w) * 0.5));
            float fa = clamp(0.5 - df / aa, 0.0, 1.0) * u.flyX.y;
            col = over(col, float4(u.flyRGB.rgb * fa, fa));
        }
        return col;
    }
    """
}
