import AppKit
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import Vision

/// Where captures live and how they're written (I-111, I-116).
///
///   - Every capture is first written to Iris's private folder
///     (`~/Library/Application Support/Iris/Captures`, 0700, files 0600). The card's actions,
///     the markup editor and Undo work on that file. Kept 7 days / 200 files.
///   - **Save** copies it to the save folder (default `~/Pictures/Iris Captures`, created 0700),
///     under "Iris Capture 2026-12-07 at 14.03.22.png" (never over anything).
///   - **Shelf** hands the Shelf its own copy (`addOwnedFiles` moves it in: I-26).
/// Nothing here uploads anything.
enum CaptureFiles {
    static var privateDir: URL { IrisPaths.support.appendingPathComponent("Captures", isDirectory: true) }

    static let keepDays: Double = 7
    static let keepCount = 200

    /// A folder that exists with mode 0700 (created if needed; an existing one is tightened
    /// only when Iris made it, i.e. the private folder or the default save folder).
    @discardableResult
    static func ensureFolder(_ dir: URL, tighten: Bool = true) throws -> URL {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        if !fm.fileExists(atPath: dir.path, isDirectory: &isDir) {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        } else if !isDir.boolValue {
            throw CocoaError(.fileWriteFileExists)
        }
        if tighten { try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path) }
        return dir
    }

    /// "Iris Capture 2026-12-07 at 14.03.22.png" (scrolling: "Iris Scroll Capture …").
    static func name(for mode: CaptureMode, at date: Date, ext: String) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        let kind = mode == .scrolling ? "Iris Scroll Capture" : "Iris Capture"
        return "\(kind) \(f.string(from: date)).\(ext)"
    }

    /// PNG / JPEG / HEIC data. JPEG and HEIC have no alpha: transparent parts go white.
    static func encode(_ image: CGImage, as format: CaptureFormat, quality: Double = 0.9) throws -> Data {
        var img = image
        if format != .png, image.alphaInfo != .none, image.alphaInfo != .noneSkipLast, image.alphaInfo != .noneSkipFirst,
           let flat = flatten(image) { img = flat }
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, format.utType as CFString, 1, nil) else {
            throw CaptureError.encode(format.title)
        }
        var props: [CFString: Any] = [:]
        if format != .png { props[kCGImageDestinationLossyCompressionQuality] = quality }
        CGImageDestinationAddImage(dest, img, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { throw CaptureError.encode(format.title) }
        return data as Data
    }

    static func flatten(_ image: CGImage, background: CGColor = CGColor(gray: 1, alpha: 1)) -> CGImage? {
        guard let ctx = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        let r = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        ctx.setFillColor(background)
        ctx.fill(r)
        ctx.draw(image, in: r)
        return ctx.makeImage()
    }

    /// Writes a new file (0600) in `dir` under a free name.
    static func write(_ data: Data, named name: String, in dir: URL, tighten: Bool = true) throws -> URL {
        try ensureFolder(dir, tighten: tighten)
        let url = IrisPaths.unique(name, in: dir)
        guard FileManager.default.createFile(atPath: url.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
            throw CaptureError.write(dir.lastPathComponent)
        }
        return url
    }

    /// Replaces a capture's bytes in place (the markup editor's ⌘S; captures are Iris's own).
    static func overwrite(_ url: URL, with data: Data) throws {
        try data.write(to: url, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    /// Copies a capture into the save folder under its own name (a free one if taken).
    static func save(_ file: URL, to folder: URL) throws -> URL {
        // Only the default folder is Iris's to tighten; a folder the owner picked keeps its mode.
        try ensureFolder(folder, tighten: folder.standardizedFileURL == CapturePrefs.defaultFolder.standardizedFileURL)
        let dest = IrisPaths.unique(file.lastPathComponent, in: folder)
        try FileManager.default.copyItem(at: file, to: dest)
        return dest
    }

    /// A copy in a fresh temp folder (what the Shelf moves in, so the card's file stays).
    static func temporaryCopy(_ file: URL) throws -> URL {
        let dest = IrisPaths.temporary("capture").appendingPathComponent(file.lastPathComponent)
        try FileManager.default.copyItem(at: file, to: dest)
        return dest
    }

    /// Old private captures go (older than `keepDays`, or past `keepCount`, oldest first).
    @discardableResult
    static func prune(_ dir: URL = privateDir, now: Date = .now, keepDays: Double = keepDays, keepCount: Int = keepCount) -> Int {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey],
                                                     options: [.skipsHiddenFiles]) else { return 0 }
        let dated = files.map { ($0, (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) }
            .sorted { $0.1 > $1.1 }
        var removed = 0
        for (i, (url, date)) in dated.enumerated() where i >= keepCount || now.timeIntervalSince(date) > keepDays * 86_400 {
            if (try? fm.removeItem(at: url)) != nil { removed += 1 }
        }
        return removed
    }

    /// Loads a capture back (the markup editor).
    static func load(_ url: URL) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(src, 0, nil)
    }

    /// One pixel per point: `image` scaled down by `scale` (high-quality resampling).
    static func downscale(_ image: CGImage, by scale: CGFloat) -> CGImage {
        guard scale > 1.01 else { return image }
        let w = max(1, Int((CGFloat(image.width) / scale).rounded())), h = max(1, Int((CGFloat(image.height) / scale).rounded()))
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: image.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return image }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage() ?? image
    }

    /// The general pasteboard: the image (PNG + TIFF) and the file, so apps take either.
    @MainActor static func copyToPasteboard(image: CGImage, file: URL?) {
        let pb = NSPasteboard.general
        pb.clearContents()
        let item = NSPasteboardItem()
        if let png = try? encode(image, as: .png) { item.setData(png, forType: .png) }
        if let tiff = NSBitmapImageRep(cgImage: image).tiffRepresentation { item.setData(tiff, forType: .tiff) }
        if let file { item.setString(file.absoluteString, forType: .fileURL) }
        pb.writeObjects([item])
    }
}

enum CaptureError: LocalizedError, Equatable {
    case permission
    case cancelled
    case nothing(String)
    case encode(String)
    case write(String)
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .permission: "Iris can't see the screen yet. Allow it in System Settings › Privacy & Security › Screen & System Audio Recording, then capture again."
        case .cancelled: "Cancelled."
        case .nothing(let m): m
        case .encode(let f): "Couldn't make the \(f) file."
        case .write(let d): "Couldn't write into \(d)."
        case .failed(let m): m
        }
    }
}

/// On-device Vision on a capture: the card's Text and QR (I-114). Nothing leaves the Mac.
enum CaptureVision {
    /// Every line of text Vision reads, top to bottom.
    nonisolated static func text(in image: CGImage) async throws -> String {
        try await Task.detached(priority: .userInitiated) {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = true
            request.automaticallyDetectsLanguage = true
            try VNImageRequestHandler(cgImage: image).perform([request])
            return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
        }.value
    }

    /// Every QR / barcode payload, once each, in Vision's order.
    nonisolated static func codes(in image: CGImage) async throws -> [String] {
        try await Task.detached(priority: .userInitiated) {
            let request = VNDetectBarcodesRequest()
            try VNImageRequestHandler(cgImage: image).perform([request])
            var seen: [String] = []
            for r in request.results ?? [] {
                guard let s = r.payloadStringValue, !seen.contains(s) else { continue }
                seen.append(s)
            }
            return seen
        }.value
    }

    /// A decoded payload Iris may open: http(s) only (S-A17's rule). Everything else is copy-only.
    static func openableURL(_ payload: String) -> URL? {
        guard let u = URL(string: payload.trimmingCharacters(in: .whitespacesAndNewlines)),
              let s = u.scheme?.lowercased(), s == "http" || s == "https", u.host() != nil else { return nil }
        return u
    }
}
