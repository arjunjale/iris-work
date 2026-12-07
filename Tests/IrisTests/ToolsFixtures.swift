import AppKit
import AVFoundation
import CoreText
import Foundation
import PDFKit
@testable import Iris

// Synthetic inputs for the Tools tests: made here, never the owner's files.

enum ToolFixtures {
    /// A 640×480 picture: white, a red block, a blue disc and big black text.
    static func image(_ name: String = "iris-test-picture.png", in dir: URL, text: String = "IRIS TOOLS 2026",
                      size: CGSize = CGSize(width: 640, height: 480)) throws -> URL {
        let url = dir.appendingPathComponent(name)
        let ctx = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1)); ctx.fill(CGRect(origin: .zero, size: size))
        ctx.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1)); ctx.fill(CGRect(x: 40, y: 40, width: 200, height: 160))
        ctx.setFillColor(CGColor(red: 0, green: 0, blue: 1, alpha: 1)); ctx.fillEllipse(in: CGRect(x: 380, y: 40, width: 180, height: 180))
        draw(text, in: ctx, at: CGPoint(x: 40, y: size.height - 120), size: 54)
        let cg = ctx.makeImage()!
        if url.pathExtension.lowercased() == "jpg" { try ToolSupport.writeJPEG(cg, to: url) } else { try ToolSupport.writePNG(cg, to: url) }
        return url
    }

    static func draw(_ text: String, in ctx: CGContext, at p: CGPoint, size: CGFloat) {
        let font = CTFontCreateWithName("Helvetica-Bold" as CFString, size, nil)
        let attr = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: CGColor(gray: 0, alpha: 1)])
        let line = CTLineCreateWithAttributedString(attr)
        ctx.textPosition = p
        CTLineDraw(line, ctx)
    }

    /// A PDF with `pages` pages, each saying "Page N" plus `text`.
    static func pdf(_ name: String = "iris-test-doc.pdf", in dir: URL, pages: Int = 3, text: String = "Synthetic page",
                    withImage: Bool = false) throws -> URL {
        let url = dir.appendingPathComponent(name)
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        let ctx = CGContext(url as CFURL, mediaBox: &box, nil)!
        for n in 1...pages {
            ctx.beginPDFPage(nil)
            draw("Page \(n)", in: ctx, at: CGPoint(x: 72, y: 700), size: 28)
            draw(text, in: ctx, at: CGPoint(x: 72, y: 650), size: 16)
            if withImage {
                // A noisy 2000×1500 photo-like image: something worth compressing.
                let w = 2000, h = 1500
                let bmp = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                    space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
                var rng = SystemRandomNumberGenerator()
                for y in stride(from: 0, to: h, by: 10) {
                    for x in stride(from: 0, to: w, by: 10) {
                        bmp.setFillColor(CGColor(red: Double(x) / Double(w), green: Double(y) / Double(h),
                                                 blue: Double.random(in: 0...1, using: &rng), alpha: 1))
                        bmp.fill(CGRect(x: x, y: y, width: 10, height: 10))
                    }
                }
                ctx.draw(bmp.makeImage()!, in: CGRect(x: 72, y: 100, width: 468, height: 351))
            }
            ctx.endPDFPage()
        }
        ctx.closePDF()
        return url
    }

    /// One second of a 440 Hz tone (mono 16-bit WAV, 44.1 kHz).
    static func wav(_ name: String = "iris-test-tone.wav", in dir: URL, seconds: Double = 1) throws -> URL {
        let url = dir.appendingPathComponent(name)
        let rate = 44_100.0
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: 1,
                                       AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false]
        let file = try AVAudioFile(forWriting: url, settings: settings)
        let format = file.processingFormat
        let frames = AVAudioFrameCount(rate * seconds)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
        buffer.frameLength = frames
        let data = buffer.floatChannelData![0]
        for i in 0..<Int(frames) { data[i] = Float(0.4 * sin(2 * Double.pi * 440 * Double(i) / rate)) }
        try file.write(from: buffer)
        return url
    }

    /// A 2-second 160×120 test-pattern clip with a tone (ffmpeg's lavfi sources).
    static func video(_ name: String = "iris-test-clip.mp4", in dir: URL, seconds: Int = 2) async throws -> URL {
        let url = dir.appendingPathComponent(name)
        try await ToolBin.run("ffmpeg", ["-nostdin", "-v", "error", "-y",
                                         "-f", "lavfi", "-i", "testsrc=size=160x120:rate=15",
                                         "-f", "lavfi", "-i", "sine=frequency=440:sample_rate=44100",
                                         "-t", String(seconds), "-c:v", "libx264", "-pix_fmt", "yuv420p", "-c:a", "aac",
                                         "-shortest", url.path])
        return url
    }

    static var hasFFmpeg: Bool { ToolBin.find("ffmpeg") != nil && ToolBin.find("ffprobe") != nil }
    static var hasMagick: Bool { ToolBin.find("magick") != nil }
    static var hasExiftool: Bool { ToolBin.find("exiftool") != nil }
}

/// Runs a tool's `run` directly (no placement) with defaults plus `set`.
func callTool(_ tool: IrisTool, _ files: [URL], _ set: [String: String] = [:], text: String? = nil) async throws -> ToolProduct {
    var v = ToolValues.resolved(tool.options, stored: [:])
    for (k, val) in set { v[k] = val }
    return try await tool.run(ToolCall(files: files, text: text, values: v, workDir: scratchDir(), progress: { _ in }))
}

/// An engine that touches nothing of the app's: no Shelf, no Transfers, own defaults.
@MainActor func testEngine(shelf: ShelfStore? = nil) -> ToolEngine {
    let e = ToolEngine(defaults: UserDefaults(suiteName: "iris-tools-test-\(UUID().uuidString)")!)
    e.shelf = { shelf }
    e.transfers = { nil }
    e.fallbackFolder = scratchDir()
    return e
}

@MainActor func runJob(_ engine: ToolEngine, _ tool: IrisTool, _ files: [URL], _ set: [String: String] = [:],
                       text: String? = nil) async -> ToolJob {
    var v = ToolValues.resolved(tool.options, stored: [:])
    for (k, val) in set { v[k] = val }
    let job = engine.run(tool, on: ToolSubjectInfo(files: files, text: text), values: v)
    await job.task?.value
    return job
}

func duration(_ url: URL) async -> Double { await ToolSupport.duration(of: url) ?? 0 }

func pixelSize(_ url: URL) -> CGSize { ToolSupport.pixelSize(url) ?? .zero }
