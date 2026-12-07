import AppKit
import ImageIO
import Metal
import UniformTypeIdentifiers

/// `Iris --ink-frames <dir> [scenario…]`: steps InkSim through a scenario at 120 Hz and
/// renders frames with the real shader into an offscreen texture, over a plain gray desk
/// (so the black ink's edges show). No window ever opens: this is how the ink's shapes
/// are reviewed frame by frame (TESTING.md). Scenarios: open, melt, splat, done, error,
/// wait, eager, close.
@MainActor
enum InkFrames {
    static let size = CGSize(width: 1000, height: 470)
    static let pill = CGRect(x: 465.5, y: 8.5, width: 69, height: 40)
    static let shelf = CGRect(x: 200, y: 3, width: 600, height: 352)

    static func run(into dir: String, scenarios: [String]) {
        guard let gpu = InkGPU.shared else { print("no Metal"); return }
        let url = URL(fileURLWithPath: dir)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        let all = ["open", "rest", "melt", "splat", "busy", "done", "error", "wait", "eager", "close"]
        for name in scenarios.isEmpty ? all : scenarios {
            var sim = InkSim()
            var frames: [InkFrame] = []
            let capture = { (s: InkSim, seconds: Double, every: Int, into: inout [InkFrame], sim: inout InkSim) in
                for i in 0..<Int(seconds * 120) {
                    sim.step(1.0 / 120)
                    if i % every == 0 { into.append(sim.frame()) }
                }
            }
            func settle(_ s: Double) { for _ in 0..<Int(s * 120) { sim.step(1.0 / 120) } }
            let drop = InkGoal(form: .droplet, body: pill, pill: pill, mood: .melt, kind: .file)
            switch name {
            case "open":
                sim.setGoal(InkGoal(form: .box, body: shelf, pill: pill, shadow: true))
                capture(sim, 1.0, 4, &frames, &sim)
            case "rest":
                // The open window at rest: lobes morphing (one frame every 0.5 s for 6 s).
                sim.setGoal(InkGoal(form: .box, body: shelf, pill: pill, shadow: true)); settle(2)
                capture(sim, 6, 60, &frames, &sim)
            case "busy":
                var g = drop; g.mood = .splat; sim.setGoal(drop); settle(1.2); sim.setGoal(g)
                sim.splat(kind: .file, from: nil); settle(0.6)
                g.progress = 0
                g.mood = .busy
                for i in 0...10 {
                    g.progress = Double(i) / 10; sim.setGoal(g)
                    capture(sim, 0.25, 15, &frames, &sim)
                }
            case "melt":
                sim.setGoal(InkGoal(form: .box, body: shelf, pill: pill, shadow: true)); settle(2)
                sim.setGoal(drop)
                capture(sim, 1.0, 4, &frames, &sim)
            case "splat":
                sim.setGoal(drop); settle(1.5)
                var g = drop; g.mood = .splat; sim.setGoal(g)
                sim.splat(kind: .file, from: CGPoint(x: 570, y: 275))
                capture(sim, 1.3, 4, &frames, &sim)
            case "done":
                var g = drop; g.mood = .busy; g.progress = 1; sim.setGoal(g); settle(1)
                g.mood = .done; sim.setGoal(g)
                capture(sim, 0.6, 4, &frames, &sim)
                sim.setGoal(InkGoal(form: .pill, body: pill, pill: pill, mood: .rest, kind: .file))
                capture(sim, 0.6, 4, &frames, &sim)
            case "error":
                var g = drop; g.mood = .error; sim.setGoal(drop); settle(1.5); sim.setGoal(g)
                capture(sim, 1.0, 4, &frames, &sim)
            case "wait":
                sim.setGoal(InkGoal(form: .droplet, body: pill, pill: pill, mood: .waiting))
                capture(sim, 2.4, 8, &frames, &sim)
            case "eager":
                sim.setGoal(drop); settle(1)
                sim.pointer = CGPoint(x: 590, y: 170)
                capture(sim, 1.0, 4, &frames, &sim)
            case "close":
                sim.setGoal(InkGoal(form: .box, body: shelf, pill: pill, shadow: true)); settle(2)
                sim.setGoal(InkGoal(form: .pill, body: pill, pill: pill))
                capture(sim, 0.6, 3, &frames, &sim)
            default: continue
            }
            for (i, f) in frames.enumerated() {
                write(f, gpu: gpu, to: url.appendingPathComponent(String(format: "%@-%03d.png", name, i)))
            }
            print("\(name): \(frames.count) frames")
        }
    }

    private static func write(_ f: InkFrame, gpu: InkGPU, to url: URL) {
        let scale: CGFloat = 1
        let w = Int(size.width * scale), h = Int(size.height * scale)
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: w, height: h, mipmapped: false)
        desc.usage = [.renderTarget, .shaderRead]
        desc.storageMode = .shared
        guard let tex = gpu.device.makeTexture(descriptor: desc),
              let cb = gpu.encode(f, into: tex, size: size, scale: Float(scale)) else { return }
        cb.commit()
        cb.waitUntilCompleted()
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        tex.getBytes(&bytes, bytesPerRow: w * 4, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        guard let provider = CGDataProvider(data: Data(bytes) as CFData),
              let ink = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4, space: cs,
                                bitmapInfo: info, provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent),
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
        // A desk and a menu bar strip, like the motion study's stage.
        ctx.setFillColor(CGColor(red: 0.27, green: 0.31, blue: 0.37, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.setFillColor(CGColor(red: 0.2, green: 0.35, blue: 0.45, alpha: 1))
        ctx.fill(CGRect(x: 0, y: CGFloat(h) - 54 * scale, width: CGFloat(w), height: 54 * scale))
        ctx.draw(ink, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let out = ctx.makeImage(),
              let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(dest, out, nil)
        CGImageDestinationFinalize(dest)
    }
}
