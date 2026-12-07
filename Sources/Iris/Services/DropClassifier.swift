import AppKit
import Foundation
import UniformTypeIdentifiers

/// Turns what's on a pasteboard (a drag or the general clipboard) into a `DropPayload`.
/// The pure parts (`kinds(forFile:)`, `classifyLink`, `payload(fileURLs:webURLs:string:)`)
/// are what the tests drive.
enum DropClassifier {
    /// the server's default `ytdlp_hosts` (plan §1.5). A link on one of these (or a
    /// subdomain: www., m., music.) is a `.videoPage` and goes through yt-dlp.
    static let ytdlpHosts: Set<String> = ["youtube.com", "youtu.be", "vimeo.com", "x.com", "twitter.com",
                                          "instagram.com", "reddit.com", "tiktok.com"]
    static let rawExtensions: Set<String> = ["raf", "arw", "dng", "cr3", "cr2", "nef", "orf", "rw2", "pef", "srw"]
    static let modelExtensions: Set<String> = ["stl", "3mf", "step", "stp", "obj"]
    static let htmlExtensions: Set<String> = ["html", "htm", "xhtml"]
    static let heicExtensions: Set<String> = ["heic", "heif"]

    // MARK: Links

    /// `.magnet`, `.videoPage` (yt-dlp host), `.link` (other http/https), or nil.
    static func classifyLink(_ s: String) -> DragKind? {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = t.lowercased()
        if lower.hasPrefix("magnet:?") { return .magnet }
        guard lower.hasPrefix("http://") || lower.hasPrefix("https://"),
              let url = URL(string: t), let host = url.host()?.lowercased(), !host.isEmpty else { return nil }
        return isVideoHost(host) ? .videoPage : .link
    }

    static func isVideoHost(_ host: String) -> Bool {
        let h = host.lowercased()
        return ytdlpHosts.contains { h == $0 || h.hasSuffix("." + $0) }
    }

    // MARK: Files

    static func isDirectory(_ url: URL) -> Bool {
        let v = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
        return (v?.isDirectory ?? false) && !(v?.isPackage ?? false)
    }

    /// Kinds of one file on disk (by extension, then by UTType). Every non-folder gets
    /// `.file` too, so "any file" targets (the server, Share) light up.
    static func kinds(forFile url: URL, isDirectory: Bool) -> Set<DragKind> {
        if isDirectory { return [.folder] }
        let ext = url.pathExtension.lowercased()
        var k: Set<DragKind> = [.file]
        if ext == "torrent" { return [.torrent] }
        if ext == "webloc" { return [.link] }
        if rawExtensions.contains(ext) { k.insert(.raw); return k }
        if modelExtensions.contains(ext) { k.insert(.stl); return k }
        if htmlExtensions.contains(ext) { k.insert(.html); return k }
        if ext == "pdf" { k.insert(.pdf); return k }
        if let type = UTType(filenameExtension: ext) {
            if type.conforms(to: .rawImage) { k.insert(.raw) }
            else if type.conforms(to: .image) { k.insert(.image) }
            else if type.conforms(to: .movie) || type.conforms(to: .video) { k.insert(.video) }
            else if type.conforms(to: .pdf) { k.insert(.pdf) }
            else if type.conforms(to: .html) { k.insert(.html) }
        }
        return k
    }

    /// The URL inside a `.webloc` (a plist with a `URL` key).
    static func weblocURL(_ url: URL) -> String? {
        guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size < 1 << 20,
              let data = try? Data(contentsOf: url), data.count < 1 << 20,
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        else { return nil }
        return plist["URL"] as? String
    }

    // MARK: Payload

    /// - Parameters:
    ///   - readFiles: read `.torrent` / `.webloc` files to turn them into links. Off while a
    ///     drag is in flight (only kinds are needed), on for the drop.
    static func payload(fileURLs: [URL], webURLs: [URL] = [], string: String?, readFiles: Bool = true) -> DropPayload {
        var p = DropPayload()
        func addLink(_ s: String) {
            guard let kind = classifyLink(s) else { return }
            let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
            if !p.links.contains(t) { p.links.append(t) }
            p.kinds.insert(kind)
        }

        for url in fileURLs where url.isFileURL {
            let dir = isDirectory(url)
            let kinds = kinds(forFile: url, isDirectory: dir)
            let ext = url.pathExtension.lowercased()
            if readFiles, ext == "webloc", let link = weblocURL(url) {
                addLink(link)
                continue
            }
            if !p.fileURLs.contains(url) { p.fileURLs.append(url) }
            p.kinds.formUnion(kinds)
        }
        for url in webURLs where !url.isFileURL { addLink(url.absoluteString) }

        // Finder puts the file name in the string flavour; a link drag puts the URL there.
        if p.fileURLs.isEmpty, let s = string?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty {
            let found = LinkScan.links(in: s)
            var rest = s
            for l in found { rest = rest.replacingOccurrences(of: l, with: " ") }
            if !found.isEmpty, rest.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                found.forEach(addLink)
            } else if p.links.isEmpty {
                p.text = s
                p.kinds.insert(.text)
            }
        }
        return p
    }

    /// Reads the flavours Iris understands off a pasteboard.
    @MainActor static func payload(from pasteboard: NSPasteboard, readFiles: Bool) -> DropPayload {
        let files = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        let all = pasteboard.readObjects(forClasses: [NSURL.self], options: nil) as? [URL] ?? []
        let string = pasteboard.string(forType: .string)
        var p = payload(fileURLs: files, webURLs: all.filter { !$0.isFileURL }, string: string, readFiles: readFiles)
        // Photos, Mail attachments, … drag file promises, not URLs: light the file targets
        // (the drop receives them with `DropPayload.resolve`).
        if p.fileURLs.isEmpty, hasFilePromises(pasteboard) {
            p.kinds.insert(.file)
            if let types = pasteboard.types, types.contains(where: { UTType($0.rawValue)?.conforms(to: .image) == true }) {
                p.kinds.insert(.image)
            }
        }
        return p
    }

    @MainActor static func hasFilePromises(_ pasteboard: NSPasteboard) -> Bool {
        let promised = Set(NSFilePromiseReceiver.readableDraggedTypes)
        return pasteboard.types?.contains { promised.contains($0.rawValue) } ?? false
    }
}

extension DropPayload {
    /// Added: the drop-time variant of `from(_:)`. Also receives file promises (Photos,
    /// Mail, Safari images) into a temp folder, so they become `fileURLs`.
    @MainActor static func resolve(_ pasteboard: NSPasteboard) async -> DropPayload {
        var p = DropPayload.from(pasteboard)
        guard p.fileURLs.isEmpty, DropClassifier.hasFilePromises(pasteboard),
              let receivers = pasteboard.readObjects(forClasses: [NSFilePromiseReceiver.self]) as? [NSFilePromiseReceiver],
              !receivers.isEmpty else { return p }
        let dir = IrisPaths.temporary("promises")
        var urls: [URL] = []
        for r in receivers {
            let got: [URL] = await withCheckedContinuation { c in
                let box = PromiseBox(expected: max(1, r.fileNames.count))
                r.receivePromisedFiles(atDestination: dir, options: [:], operationQueue: OperationQueue()) { url, error in
                    if let done = box.add(error == nil ? url : nil) { c.resume(returning: done) }
                }
            }
            urls += got
        }
        let resolved = DropClassifier.payload(fileURLs: urls, string: nil)
        p.fileURLs = resolved.fileURLs
        p.kinds.subtract([.file, .image])
        p.kinds.formUnion(resolved.kinds)
        return p
    }

    /// Added: a payload for files already on disk (Finder selection, Shelf items).
    static func files(_ urls: [URL]) -> DropPayload { DropClassifier.payload(fileURLs: urls, string: nil) }

    /// Added: a payload for links / text (clipboard prompts, context actions).
    static func text(_ s: String) -> DropPayload { DropClassifier.payload(fileURLs: [], string: s) }
}

/// Collects promised files from the receiver's callbacks (one per file, any queue).
private final class PromiseBox: @unchecked Sendable {
    private let lock = NSLock()
    private var urls: [URL] = []
    private var calls = 0
    private let expected: Int
    init(expected: Int) { self.expected = expected }
    /// Returns the URLs once every callback has arrived (exactly once).
    func add(_ url: URL?) -> [URL]? {
        lock.withLock {
            calls += 1
            if let url { urls.append(url) }
            return calls == expected ? urls : nil
        }
    }
}

/// Where Iris keeps things on the Mac.
enum IrisPaths {
    /// ~/Library/Application Support/Iris
    static var support: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Iris", isDirectory: true)
    }

    /// A fresh folder under the temp dir (`$TMPDIR/Iris/<purpose>/<uuid>`).
    static func temporary(_ purpose: String) -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("Iris/\(purpose)/\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// `dir/name`, or `dir/name (2).ext`, … when taken.
    static func unique(_ name: String, in dir: URL) -> URL {
        let fm = FileManager.default
        var url = dir.appendingPathComponent(name)
        guard fm.fileExists(atPath: url.path) else { return url }
        let ext = (name as NSString).pathExtension
        let stem = (name as NSString).deletingPathExtension
        var n = 2
        repeat {
            url = dir.appendingPathComponent(ext.isEmpty ? "\(stem) (\(n))" : "\(stem) (\(n)).\(ext)")
            n += 1
        } while fm.fileExists(atPath: url.path)
        return url
    }
}

/// Iris's own writes to the general pasteboard (copied links), so the clipboard watcher
/// doesn't prompt about them.
@MainActor
enum IrisPasteboard {
    private(set) static var lastOwnChangeCount = -1

    static func copy(_ s: String, to pasteboard: NSPasteboard = .general) {
        pasteboard.clearContents()
        pasteboard.setString(s, forType: .string)
        if pasteboard == .general { lastOwnChangeCount = pasteboard.changeCount }
    }
}
