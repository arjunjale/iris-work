import AppKit
import AVFoundation
import Foundation
import ImageIO
import PDFKit

/// Shared helpers for the tool families: ffmpeg with progress, media facts, time and
/// page-range parsing, image sizes, reading text out of documents.
enum ToolSupport {
    // MARK: ffmpeg

    /// Runs ffmpeg with `-progress pipe:1`, reporting 0…1 against `duration` seconds.
    static func ffmpeg(_ args: [String], duration: Double?, progress: @escaping @Sendable (Double) -> Void) async throws {
        try await ToolBin.run("ffmpeg", ffmpegArguments(args), onLine: { line in
            guard let d = duration, d > 0, line.hasPrefix("out_time_us=") || line.hasPrefix("out_time_ms="),
                  let us = Double(line.split(separator: "=").last ?? "") else { return }
            progress(min(1, max(0, us / 1_000_000 / d)))
        })
    }

    /// Local inputs only (SECURITY.md S-A3): a playlist / concat / HLS file can name URLs,
    /// which would make ffmpeg fetch them (SSRF, a beacon) — every input reads `file` only.
    static let ffmpegProtocols = ["-protocol_whitelist", "file,pipe"]

    /// The full ffmpeg command line: quiet, never overwrite (`-n`: outputs are fresh names;
    /// a file that appeared meanwhile makes it fail instead of being replaced), progress on
    /// stdout, and the protocol whitelist in front of every `-i`.
    static func ffmpegArguments(_ args: [String]) -> [String] {
        var withInputs: [String] = []
        for a in args.dropLast() {
            if a == "-i" { withInputs += ffmpegProtocols }
            withInputs.append(a)
        }
        return ["-nostdin", "-hide_banner", "-loglevel", "error", "-n"] + withInputs
            + ["-progress", "pipe:1", "-nostats"] + (args.last.map { [$0] } ?? [])
    }

    /// Seconds, or nil when unknown.
    static func duration(of url: URL) async -> Double? {
        if let d = try? await AVURLAsset(url: url).load(.duration).seconds, d.isFinite, d > 0 { return d }
        guard ToolBin.find("ffprobe") != nil,
              let out = try? await ToolBin.run("ffprobe", ffmpegProtocols + ["-v", "error", "-show_entries", "format=duration", "-of", "csv=p=0", url.path])
        else { return nil }
        return Double(out.stdout.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// The streams ffprobe sees: codec names by type ("video": "h264").
    static func codecs(of url: URL) async -> [String: String] {
        guard let out = try? await ToolBin.run("ffprobe", ffmpegProtocols + ["-v", "error", "-show_entries", "stream=codec_type,codec_name",
                                                           "-of", "csv=p=0", url.path]) else { return [:] }
        var r: [String: String] = [:]
        for line in out.stdout.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: ",").map(String.init)
            guard parts.count >= 2 else { continue }
            // csv order follows show_entries order in the stream section: codec_name,codec_type
            let (name, type) = ["video", "audio", "subtitle", "data"].contains(parts[1]) ? (parts[0], parts[1]) : (parts[1], parts[0])
            if r[type] == nil { r[type] = name }
        }
        return r
    }

    /// The rotation ffprobe reports (display matrix), in degrees.
    static func rotation(of url: URL) async -> Int {
        guard let out = try? await ToolBin.run("ffprobe", ffmpegProtocols + ["-v", "error", "-select_streams", "v:0", "-show_entries",
                                                           "stream_side_data=rotation", "-of", "csv=p=0", url.path]) else { return 0 }
        return Int(out.stdout.split(whereSeparator: { $0 == "\n" || $0 == "," }).first.map(String.init) ?? "") ?? 0
    }

    // MARK: Time

    /// "90", "1:30", "01:02:03.5", "1m30s" → seconds. Empty → nil.
    static func seconds(_ s: String) -> Double? {
        let t = s.trimmingCharacters(in: .whitespaces).lowercased()
        guard !t.isEmpty else { return nil }
        if t.contains(":") {
            let parts = t.split(separator: ":").map { Double($0) }
            guard parts.count <= 3, parts.allSatisfy({ $0 != nil && $0! >= 0 }) else { return nil }
            return parts.compactMap { $0 }.reduce(0) { $0 * 60 + $1 }
        }
        if let v = Double(t), v >= 0 { return v }
        var total = 0.0, num = ""
        for c in t {
            if c.isNumber || c == "." { num.append(c); continue }
            guard let v = Double(num) else { return nil }
            switch c {
            case "h": total += v * 3600
            case "m": total += v * 60
            case "s": total += v
            default: return nil
            }
            num = ""
        }
        if !num.isEmpty { guard let v = Double(num) else { return nil }; total += v }
        return total
    }

    /// 83.25 → "1:23.25" (ffmpeg accepts plain seconds; this is for names).
    static func clock(_ s: Double) -> String {
        let whole = Int(s)
        let frac = s - Double(whole)
        let base = whole >= 3600 ? String(format: "%d:%02d:%02d", whole / 3600, whole / 60 % 60, whole % 60)
            : String(format: "%d:%02d", whole / 60, whole % 60)
        return frac > 0.001 ? base + String(format: ".%02d", Int((frac * 100).rounded())) : base
    }

    /// SubRip time: 00:01:02,345.
    static func srtTime(_ s: Double) -> String {
        let ms = Int((max(0, s) * 1000).rounded())
        return String(format: "%02d:%02d:%02d,%03d", ms / 3_600_000, ms / 60_000 % 60, ms / 1000 % 60, ms % 1000)
    }

    // MARK: Page ranges

    /// "1-3, 5, 8-" → [1…3, 5…5, 8…pageCount] (1-based, clamped, in order given).
    /// Empty → every page. Throws a plain sentence on nonsense.
    static func pageRanges(_ spec: String, pageCount: Int) throws -> [ClosedRange<Int>] {
        let t = spec.trimmingCharacters(in: .whitespaces).lowercased()
        guard pageCount > 0 else { throw ToolError.nothing("The PDF has no pages.") }
        if t.isEmpty || t == "all" { return [1...pageCount] }
        var out: [ClosedRange<Int>] = []
        for part in t.split(whereSeparator: { $0 == "," || $0 == ";" || $0 == " " }) {
            let p = part.trimmingCharacters(in: .whitespaces)
            guard !p.isEmpty else { continue }
            let ends = p.split(separator: "-", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
            let lo: Int?, hi: Int?
            switch ends.count {
            case 1: lo = Int(ends[0]); hi = lo
            case 2: lo = ends[0].isEmpty ? 1 : Int(ends[0]); hi = ends[1].isEmpty ? pageCount : Int(ends[1])
            default: lo = nil; hi = nil
            }
            guard let a = lo, let b = hi, a >= 1, b >= a else {
                throw ToolError.failed("“\(p)” isn't a page range. Use pages like 1-3, 5, 8-.")
            }
            guard a <= pageCount else { throw ToolError.failed("Page \(a) doesn't exist: the PDF has \(pageCount) pages.") }
            out.append(a...min(b, pageCount))
        }
        guard !out.isEmpty else { throw ToolError.failed("No pages given.") }
        return out
    }

    static func rangeLabel(_ r: ClosedRange<Int>) -> String { r.count == 1 ? "page \(r.lowerBound)" : "pages \(r.lowerBound)-\(r.upperBound)" }

    // MARK: Images

    /// Pixel size after EXIF orientation.
    static func pixelSize(_ url: URL) -> CGSize? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = p[kCGImagePropertyPixelWidth] as? Int, let h = p[kCGImagePropertyPixelHeight] as? Int else { return nil }
        let o = p[kCGImagePropertyOrientation] as? Int ?? 1
        return o >= 5 ? CGSize(width: h, height: w) : CGSize(width: w, height: h)
    }

    /// The image, upright (EXIF orientation applied), full size.
    static func uprightImage(_ url: URL, maxPixel: Int? = nil) throws -> CGImage {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { throw ToolError.failed("Can't read \(url.lastPathComponent).") }
        let size = pixelSize(url).map { Int(max($0.width, $0.height)) } ?? 16384
        let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                     kCGImageSourceCreateThumbnailWithTransform: true,
                                     kCGImageSourceShouldCacheImmediately: true,
                                     kCGImageSourceThumbnailMaxPixelSize: maxPixel ?? size]
        guard let img = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else {
            throw ToolError.failed("Can't read \(url.lastPathComponent) as an image.")
        }
        return img
    }

    static func writePNG(_ image: CGImage, to url: URL) throws {
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) else {
            throw ToolError.failed("Couldn't write \(url.lastPathComponent).")
        }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { throw ToolError.failed("Couldn't write \(url.lastPathComponent).") }
    }

    static func writeJPEG(_ image: CGImage, to url: URL, quality: Double = 0.9) throws {
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.jpeg" as CFString, 1, nil) else {
            throw ToolError.failed("Couldn't write \(url.lastPathComponent).")
        }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { throw ToolError.failed("Couldn't write \(url.lastPathComponent).") }
    }

    // MARK: Folders

    /// Every regular file under `urls` (folders walked, hidden files skipped), with its
    /// folder path relative to the dropped item ("Photos/2024"). Sorted per folder.
    static func expand(_ urls: [URL]) -> [(URL, String?)] {
        var out: [(URL, String?)] = []
        for url in urls {
            guard DropClassifier.isDirectory(url) else { out.append((url, nil)); continue }
            let base = url.standardizedFileURL.resolvingSymlinksInPath()
            guard let e = FileManager.default.enumerator(at: base, includingPropertiesForKeys: [.isRegularFileKey],
                                                         options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
            var files: [URL] = []
            for case let f as URL in e where (try? f.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true {
                files.append(f)
            }
            for f in files.sorted(by: { $0.path < $1.path }) {
                let rel = f.resolvingSymlinksInPath().deletingLastPathComponent().path
                    .dropFirst(base.path.count).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                out.append((f, rel.isEmpty ? url.lastPathComponent : "\(url.lastPathComponent)/\(rel)"))
            }
        }
        return out
    }

    // MARK: Text

    /// Plain text out of txt/md/rtf/docx/html/pdf/…; throws when there's none.
    static func readText(_ url: URL) throws -> String {
        let ext = url.pathExtension.lowercased()
        var text: String?
        if ext == "pdf" {
            guard let doc = PDFDocument(url: url) else { throw ToolError.failed("Can't open \(url.lastPathComponent).") }
            if doc.isLocked { throw ToolError.failed("\(url.lastPathComponent) is password-protected: remove the password first.") }
            text = doc.string
        } else if ["txt", "text", "md", "markdown", "csv", "json", "log", "xml", "yaml", "yml", "srt", "vtt"].contains(ext) {
            text = (try? String(contentsOf: url, encoding: .utf8)) ?? (try? String(contentsOf: url, encoding: .isoLatin1))
        } else if let a = try? NSAttributedString(url: url, options: [:], documentAttributes: nil) {
            text = a.string
        }
        guard let t = text?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else {
            throw ToolError.nothing("No text found in \(url.lastPathComponent).")
        }
        return t
    }

    /// Byte count as Finder shows it.
    static func bytes(_ n: Int64) -> String { ByteCountFormatter.string(fromByteCount: n, countStyle: .file) }

    static func size(_ url: URL) -> Int64 { ShelfStore.byteCount(url) }

    /// "Saved 42 % (3.1 MB → 1.8 MB)" or "Bigger than the original (…)".
    static func savings(from a: Int64, to b: Int64) -> String {
        guard a > 0 else { return bytes(b) }
        let pct = Int((1 - Double(b) / Double(a)) * 100)
        return pct > 0 ? "\(pct) % smaller (\(bytes(a)) → \(bytes(b)))" : "Not smaller (\(bytes(a)) → \(bytes(b)))"
    }
}
