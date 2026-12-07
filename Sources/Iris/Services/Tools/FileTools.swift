import AppKit
import AVFoundation
import CoreServices
import Foundation
import ImageIO
import PDFKit
import UniformTypeIdentifiers

/// Files and folders: archives, checksums, batch rename, info, a folder from the
/// selection, duplicates. Rename and New folder change things in place: they return
/// `moves` so the page can Undo them, and never overwrite anything.
enum FileTools {
    static var all: [IrisTool] { [zip, unzip, checksum, rename, ExtraTools.renameByDate, info, folder, duplicates] }
    static let any = Set(ToolFileKind.allCases)

    // MARK: Zip

    static let zip = IrisTool(
        id: "files.zip", title: "Compress (zip)", summary: "One archive, or one per item",
        symbol: "doc.zipper", category: .files, accepts: .files(any),
        options: [
            .choice("mode", "Make", [("one", "One archive"), ("each", "One per item")]),
            .text("name", "Name", placeholder: "Archive", visible: { $0["mode"] == "one" }),
        ],
        mode: .together, requirement: .binaries(["zip", "ditto"]),
        keywords: "zip archive compress bundle",
        verb: "Zip",
        run: { call in
            var p = ToolProduct()
            let each = call.values["mode"] == "each" || call.files.count == 1
            if each {
                for (i, f) in call.files.enumerated() {
                    try Task.checkCancellation()
                    // Finder's naming: "report.pdf" → "report.pdf.zip", "Photos" → "Photos.zip".
                    let out = call.output("\(f.lastPathComponent).zip")
                    // ditto: what Finder's Compress does (resource forks, a top folder).
                    try await ToolBin.run("ditto", ["-c", "-k", "--sequesterRsrc", "--keepParent", f.path, out.path])
                    p.add(out, anchor: f)
                    call.progress(Double(i + 1) / Double(call.files.count))
                }
            } else {
                let name = call.values["name"].trimmingCharacters(in: .whitespaces)
                let out = call.output("\(name.isEmpty ? "Archive" : (name as NSString).deletingPathExtension).zip")
                let parents = Set(call.files.map { $0.deletingLastPathComponent().standardizedFileURL })
                if parents.count == 1, let parent = parents.first {
                    try await ToolBin.run("zip", ["-r", "-y", "-q", out.path] + call.files.map { ToolNames.operand($0.lastPathComponent) } + ["-x", "*.DS_Store"], cwd: parent)
                } else {
                    // Items from different folders: link them side by side, zip the links' targets.
                    let stage = try call.outputFolder("_stage")
                    for f in call.files {
                        try FileManager.default.createSymbolicLink(at: IrisPaths.unique(f.lastPathComponent, in: stage), withDestinationURL: f)
                    }
                    let names = try FileManager.default.contentsOfDirectory(atPath: stage.path).sorted()
                    try await ToolBin.run("zip", ["-r", "-q", out.path] + names.map(ToolNames.operand) + ["-x", "*.DS_Store"], cwd: stage)
                    try? FileManager.default.removeItem(at: stage)
                }
                p.add(out, anchor: call.files.first)
            }
            let total = call.files.reduce(Int64(0)) { $0 + ToolSupport.size($1) }
            let zipped = p.files.reduce(Int64(0)) { $0 + ToolSupport.size($1.url) }
            p.note = ToolSupport.savings(from: total, to: zipped)
            return p
        })

    // MARK: Unzip

    static let unzip = IrisTool(
        id: "files.unzip", title: "Extract archive", summary: "zip, tar, gz, xz, 7z into a folder",
        symbol: "archivebox", category: .files, accepts: .files([.archive]),
        keywords: "unzip extract expand decompress untar open archive",
        verb: "Extract",
        run: { call in
            let dir = try call.outputFolder("_extract")
            if call.file.pathExtension.lowercased() == "zip" {
                try await ToolBin.run("ditto", ["-x", "-k", call.file.path, dir.path])
            } else {
                // bsdtar (libarchive) reads tar/gz/bz2/xz/7z/cpio/xar and refuses "../" paths.
                try await ToolBin.run("tar", ["-xf", call.file.path, "-C", dir.path])
            }
            let fm = FileManager.default
            let top = try fm.contentsOfDirectory(atPath: dir.path).filter { $0 != "__MACOSX" && $0 != ".DS_Store" }
            try? fm.removeItem(at: dir.appendingPathComponent("__MACOSX"))
            guard !top.isEmpty else { throw ToolError.nothing("\(call.file.lastPathComponent) is empty.") }
            // One top-level item: that item, not a folder around it (like Archive Utility).
            if top.count == 1 {
                let only = dir.appendingPathComponent(top[0])
                let lifted = call.output(top[0])
                try fm.moveItem(at: only, to: lifted)
                try? fm.removeItem(at: dir)
                return ImageTools.product(lifted, from: call.file)
            }
            let named = call.output(ToolNames.stem(call.file).replacingOccurrences(of: ".tar", with: ""))
            try fm.moveItem(at: dir, to: named)
            var p = ImageTools.product(named, from: call.file)
            p.note = "\(top.count) items"
            return p
        })

    // MARK: Checksum

    static let checksum = IrisTool(
        id: "files.checksum", title: "Checksums", summary: "SHA-256 and BLAKE3, ready to verify",
        symbol: "number", category: .files, accepts: .files(any),
        options: [
            .choice("algo", "Hash", [("both", "SHA-256 + BLAKE3"), ("sha256", "SHA-256"), ("b3", "BLAKE3"), ("md5", "MD5")]),
            .toggle("save", "Save a .txt next to it", false),
        ],
        mode: .together,
        keywords: "hash sha256 b3sum blake3 md5 verify integrity",
        verb: "Hash",
        run: { call in
            let inputs = ToolSupport.expand(call.files)
            guard !inputs.isEmpty else { throw ToolError.nothing("No files to hash (the folders are empty).") }
            let algo = call.values["algo"]
            let wantB3 = algo == "both" || algo == "b3"
            if wantB3, ToolBin.find("b3sum") == nil, algo == "b3" { _ = try ToolBin.require("b3sum") }
            var sha: [String] = [], b3: [String] = [], md5: [String] = []
            for (i, (f, sub)) in inputs.enumerated() {
                try Task.checkCancellation()
                let rel = [sub, f.lastPathComponent].compactMap { $0 }.joined(separator: "/")
                if algo == "both" || algo == "sha256" { sha.append("\(try await FileHash.sha256(of: f))  \(rel)") }
                if wantB3, ToolBin.find("b3sum") != nil {
                    let r = try await ToolBin.run("b3sum", ["--no-names", f.path])
                    b3.append("\(r.stdout.trimmingCharacters(in: .whitespacesAndNewlines))  \(rel)")
                }
                if algo == "md5" {
                    let r = try await ToolBin.run("md5", ["-q", f.path])
                    md5.append("\(r.stdout.trimmingCharacters(in: .whitespacesAndNewlines))  \(rel)")
                }
                call.progress(Double(i + 1) / Double(inputs.count))
            }
            var sections: [String] = []
            if !sha.isEmpty { sections.append("# SHA-256 (sha256sum -c)\n" + sha.joined(separator: "\n")) }
            if !b3.isEmpty { sections.append("# BLAKE3 (b3sum -c)\n" + b3.joined(separator: "\n")) }
            if !md5.isEmpty { sections.append("# MD5 (md5sum -c)\n" + md5.joined(separator: "\n")) }
            let text = sections.joined(separator: "\n\n") + "\n"
            var p = ToolProduct(text: text.trimmingCharacters(in: .newlines))
            if call.values.bool("save") {
                let out = call.output(call.files.count == 1 ? "\(call.files[0].lastPathComponent).checksums.txt" : "checksums.txt")
                try Data(text.utf8).write(to: out)
                p.add(out, anchor: call.files.first)
            }
            return p
        })

    // MARK: Batch rename (in place, undoable)

    static let rename = IrisTool(
        id: "files.rename", title: "Batch rename", summary: "A pattern with {name}, {n}, {date}",
        symbol: "character.cursor.ibeam", category: .files, accepts: .files(any),
        options: [
            .text("pattern", "Pattern", placeholder: "{date} {name}", default: "{name} {n}",
                  help: "{name} old name · {n} number · {date} taken/created · {time} · {stamp} 20261207_140322 · {parent} folder"),
            .number("start", "Start at", 1, min: 0, max: 999_999),
            .choice("case", "Case", [("keep", "As is"), ("lower", "lowercase"), ("upper", "UPPERCASE")]),
        ],
        mode: .together,
        keywords: "rename names pattern sequence number date",
        inPlace: true,
        verb: "Rename",
        run: { call in
            let plan = try renamePlan(call.files, values: call.values)
            guard plan.contains(where: { $0.from != $0.to }) else { throw ToolError.nothing("The names wouldn't change.") }
            let moves = try applyMoves(plan.filter { $0.from != $0.to })
            var p = ToolProduct()
            p.moves = moves
            p.references = moves.map(\.to)
            p.note = "Renamed \(moves.count) item\(moves.count == 1 ? "" : "s")"
            return p
        })

    /// The new name of each file (pure apart from reading dates). Never two the same,
    /// never an existing file that isn't part of the batch.
    static func renamePlan(_ files: [URL], values: ToolValues, dates: (URL) -> Date? = captureDate) throws -> [ToolMove] {
        let pattern = values["pattern"].trimmingCharacters(in: .whitespaces)
        guard !pattern.isEmpty else { throw ToolError.failed("Type a pattern, like {date} {name}.") }
        let start = values.int("start", 1)
        let width = max(String(start + files.count - 1).count, files.count >= 10 ? 2 : 1)
        let day = DateFormatter(), time = DateFormatter(), stamp = DateFormatter()
        day.dateFormat = "yyyy-MM-dd"; time.dateFormat = "HH.mm.ss"; stamp.dateFormat = "yyyyMMdd_HHmmss"
        let fm = FileManager.default
        let batch = Set(files.map { ShelfStore.pathKey($0) })
        var taken = Set<String>()
        var out: [ToolMove] = []
        for (i, f) in files.enumerated() {
            let d = ["{date}", "{time}", "{stamp}"].contains(where: pattern.contains) ? dates(f) : nil
            var name = pattern
                .replacingOccurrences(of: "{name}", with: ToolNames.stem(f))
                .replacingOccurrences(of: "{n}", with: String(format: "%0\(width)d", start + i))
                .replacingOccurrences(of: "{date}", with: d.map(day.string) ?? "undated")
                .replacingOccurrences(of: "{time}", with: d.map(time.string) ?? "")
                .replacingOccurrences(of: "{stamp}", with: d.map(stamp.string) ?? "undated")
                .replacingOccurrences(of: "{parent}", with: f.deletingLastPathComponent().lastPathComponent)
                .trimmingCharacters(in: .whitespaces)
            switch values["case"] {
            case "lower": name = name.lowercased()
            case "upper": name = name.uppercased()
            default: break
            }
            name = ToolNames.safe(name)
            let ext = DropClassifier.isDirectory(f) ? "" : f.pathExtension
            let dir = f.deletingLastPathComponent()
            var candidate = dir.appendingPathComponent(ext.isEmpty ? name : "\(name).\(ext)")
            var n = 2
            func clash(_ u: URL) -> Bool {
                let key = ShelfStore.pathKey(u)
                if taken.contains(key) { return true }
                // An existing file blocks the name unless it's this file or one being renamed away.
                return fm.fileExists(atPath: u.path) && key != ShelfStore.pathKey(f) && !batch.contains(key)
            }
            while clash(candidate) {
                candidate = dir.appendingPathComponent(ext.isEmpty ? "\(name) (\(n))" : "\(name) (\(n)).\(ext)")
                n += 1
            }
            taken.insert(ShelfStore.pathKey(candidate))
            out.append(ToolMove(from: f, to: candidate))
        }
        return out
    }

    /// Two-phase (via temporary names) so swaps and case-only changes work; rolls back on failure.
    static func applyMoves(_ moves: [ToolMove]) throws -> [ToolMove] {
        let fm = FileManager.default
        var staged: [(ToolMove, URL)] = []
        do {
            for m in moves {
                let tmp = m.from.deletingLastPathComponent().appendingPathComponent(".iris-rename-\(UUID().uuidString.prefix(8))")
                try fm.moveItem(at: m.from, to: tmp)
                staged.append((m, tmp))
            }
            var done: [ToolMove] = []
            for (m, tmp) in staged {
                guard !fm.fileExists(atPath: m.to.path) else { throw ToolError.failed("\(m.to.lastPathComponent) appeared meanwhile.") }
                try fm.moveItem(at: tmp, to: m.to)
                done.append(m)
            }
            return done
        } catch {
            // Put back whatever moved.
            for (m, tmp) in staged.reversed() {
                if fm.fileExists(atPath: tmp.path) { try? fm.moveItem(at: tmp, to: m.from) }
                else if fm.fileExists(atPath: m.to.path), !fm.fileExists(atPath: m.from.path) { try? fm.moveItem(at: m.to, to: m.from) }
            }
            throw (error as? ToolError) ?? ToolError.failed("Couldn't rename: \(error.localizedDescription)")
        }
    }

    /// Undo: every move reversed (only while the result is where we put it, and the old name is free).
    static func undo(_ moves: [ToolMove]) throws {
        let reverse = moves.reversed().map { ToolMove(from: $0.to, to: $0.from) }
        let fm = FileManager.default
        for m in reverse where !fm.fileExists(atPath: m.from.path) {
            throw ToolError.failed("\(m.from.lastPathComponent) was moved or renamed since: can't undo.")
        }
        _ = try applyMoves(reverse)
    }

    /// When the photo/video was taken (EXIF / QuickTime), else when the file was created.
    static func captureDate(_ url: URL) -> Date? {
        if let src = CGImageSourceCreateWithURL(url as CFURL, nil),
           let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
           let exif = p[kCGImagePropertyExifDictionary] as? [CFString: Any],
           let s = exif[kCGImagePropertyExifDateTimeOriginal] as? String {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.dateFormat = "yyyy:MM:dd HH:mm:ss"
            if let d = f.date(from: s) { return d }
        }
        // Videos: the recording date Spotlight read from the movie's metadata.
        if let item = MDItemCreateWithURL(nil, url as CFURL),
           let d = MDItemCopyAttribute(item, kMDItemContentCreationDate) as? Date { return d }
        let v = try? url.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey])
        return v?.creationDate ?? v?.contentModificationDate
    }

    // MARK: Info

    static let info = IrisTool(
        id: "files.info", title: "File info", summary: "Size, dimensions, duration, codecs, camera",
        symbol: "info.circle", category: .files, accepts: .files(any),
        keywords: "info details metadata exif size resolution codec duration properties",
        verb: "Show info",
        run: { call in ToolProduct(text: await describe(call.file).joined(separator: "\n")) })

    static func describe(_ url: URL) async -> [String] {
        var lines = ["\(url.lastPathComponent)"]
        let keys: Set<URLResourceKey> = [.creationDateKey, .contentModificationDateKey, .localizedTypeDescriptionKey]
        let v = try? url.resourceValues(forKeys: keys)
        let kind = ToolFileKind.of(url)
        lines.append("Kind: \(v?.localizedTypeDescription ?? kind.rawValue)")
        if kind == .folder {
            let files = ToolSupport.expand([url])
            lines.append("Contains: \(files.count) files, \(ToolSupport.bytes(files.reduce(0) { $0 + ToolSupport.size($1.0) }))")
        } else {
            let n = ToolSupport.size(url)
            lines.append("Size: \(ToolSupport.bytes(n)) (\(n.formatted()) bytes)")
        }
        let df = DateFormatter()
        df.dateStyle = .medium; df.timeStyle = .short
        if let c = v?.creationDate { lines.append("Created: \(df.string(from: c))") }
        if let m = v?.contentModificationDate { lines.append("Modified: \(df.string(from: m))") }
        switch kind {
        case .image, .raw:
            if let s = ToolSupport.pixelSize(url) {
                lines.append("Dimensions: \(Int(s.width)) × \(Int(s.height)) (\(String(format: "%.1f", s.width * s.height / 1_000_000)) MP)")
            }
            lines += await exifLines(url)
        case .video, .audio:
            lines += await mediaLines(url)
            if kind == .video { lines += await exifLines(url, tags: ["Make", "Model", "GPSPosition"]) }
        case .pdf:
            if let doc = PDFDocument(url: url) {
                lines.append("Pages: \(doc.pageCount)\(doc.isEncrypted ? " (password-protected)" : "")")
                if let b = doc.page(at: 0)?.bounds(for: .mediaBox) {
                    lines.append(String(format: "Page size: %.0f × %.0f pt (%.0f × %.0f mm)", b.width, b.height, b.width / 72 * 25.4, b.height / 72 * 25.4))
                }
                let attrs = doc.documentAttributes ?? [:]
                if let t = attrs[PDFDocumentAttribute.titleAttribute] as? String, !t.isEmpty { lines.append("Title: \(t)") }
                if let a = attrs[PDFDocumentAttribute.authorAttribute] as? String, !a.isEmpty { lines.append("Author: \(a)") }
                if let c = attrs[PDFDocumentAttribute.creatorAttribute] as? String, !c.isEmpty { lines.append("Made with: \(c)") }
            }
        case .document:
            if let t = try? ToolSupport.readText(url) {
                let s = TextTools.stats(t)
                lines.append("Words: \(s.words), characters: \(s.characters)")
            }
        default: break
        }
        return lines
    }

    static func mediaLines(_ url: URL) async -> [String] {
        guard ToolBin.find("ffprobe") != nil,
              let out = try? await ToolBin.run("ffprobe", ToolSupport.ffmpegProtocols + ["-v", "error", "-print_format", "json", "-show_format", "-show_streams", url.path]),
              let json = try? JSONSerialization.jsonObject(with: Data(out.stdout.utf8)) as? [String: Any] else {
            if let d = await ToolSupport.duration(of: url) { return ["Duration: \(ToolSupport.clock(d.rounded()))"] }
            return []
        }
        var lines: [String] = []
        let format = json["format"] as? [String: Any] ?? [:]
        if let d = Double(format["duration"] as? String ?? "") { lines.append("Duration: \(ToolSupport.clock(d.rounded()))") }
        if let br = Double(format["bit_rate"] as? String ?? "") { lines.append(String(format: "Bit rate: %.1f Mb/s", br / 1_000_000)) }
        for s in json["streams"] as? [[String: Any]] ?? [] {
            let codec = (s["codec_name"] as? String ?? "?").uppercased()
            switch s["codec_type"] as? String {
            case "video":
                guard (s["disposition"] as? [String: Any])?["attached_pic"] as? Int != 1 else { continue }
                var l = "Video: \(codec)"
                if let w = s["width"] as? Int, let h = s["height"] as? Int { l += ", \(w) × \(h)" }
                if let r = s["avg_frame_rate"] as? String, let fps = fraction(r), fps > 0 { l += String(format: ", %.3g fps", fps) }
                if let p = s["pix_fmt"] as? String, p.contains("10") { l += ", 10-bit" }
                if let t = s["color_transfer"] as? String, ["smpte2084", "arib-std-b67"].contains(t) { l += ", HDR" }
                lines.append(l)
            case "audio":
                var l = "Audio: \(codec)"
                if let ch = s["channels"] as? Int { l += ch == 1 ? ", mono" : ch == 2 ? ", stereo" : ", \(ch) channels" }
                if let sr = Int(s["sample_rate"] as? String ?? "") { l += ", \(sr / 1000) kHz" }
                lines.append(l)
            case "subtitle":
                lines.append("Subtitles: \(codec)\((s["tags"] as? [String: Any])?["language"].map { " (\($0))" } ?? "")")
            default: break
            }
        }
        return lines
    }

    static func fraction(_ s: String) -> Double? {
        let p = s.split(separator: "/").compactMap { Double($0) }
        return p.count == 2 && p[1] != 0 ? p[0] / p[1] : p.first
    }

    static let exifTags = ["Make", "Model", "LensModel", "FocalLength", "FNumber", "ExposureTime", "ISO", "DateTimeOriginal", "GPSPosition"]

    static func exifLines(_ url: URL, tags: [String] = exifTags) async -> [String] {
        guard ToolBin.find("exiftool") != nil,
              let out = try? await ToolBin.run("exiftool", ["-j", "-n"] + tags.map { "-\($0)" } + [url.path]),
              let arr = try? JSONSerialization.jsonObject(with: Data(out.stdout.utf8)) as? [[String: Any]],
              let e = arr.first else { return [] }
        var lines: [String] = []
        let camera = [e["Make"], e["Model"]].compactMap { $0 as? String }.joined(separator: " ")
        if !camera.isEmpty { lines.append("Camera: \(camera)") }
        if let lens = e["LensModel"] as? String { lines.append("Lens: \(lens)") }
        var exposure: [String] = []
        if let f = e["FocalLength"] as? Double { exposure.append("\(Int(f.rounded())) mm") }
        if let a = e["FNumber"] as? Double { exposure.append("ƒ/\(String(format: "%.1f", a))") }
        if let t = e["ExposureTime"] as? Double { exposure.append(t >= 1 ? "\(t) s" : "1/\(Int((1 / t).rounded())) s") }
        if let iso = e["ISO"] as? Int { exposure.append("ISO \(iso)") }
        if !exposure.isEmpty { lines.append("Exposure: \(exposure.joined(separator: " · "))") }
        if let d = e["DateTimeOriginal"] as? String { lines.append("Taken: \(d)") }
        if let g = e["GPSPosition"] as? String {
            let p = g.split(separator: " ").compactMap { Double($0) }
            lines.append(p.count == 2 ? String(format: "Location: %.5f, %.5f", p[0], p[1]) : "Location: \(g)")
        }
        return lines
    }

    // MARK: New folder with the items (in place, undoable)

    static let folder = IrisTool(
        id: "files.folder", title: "New folder with these", summary: "Gathers the items into one folder",
        symbol: "folder.badge.plus", category: .files, accepts: .files(any),
        options: [
            .text("name", "Folder name", placeholder: "New Folder", default: ""),
            .choice("mode", "Items", [("move", "Move in"), ("copy", "Copy in")]),
        ],
        mode: .together,
        keywords: "folder group gather organize new",
        inPlace: true,
        verb: "Make folder",
        run: { call in
            let fm = FileManager.default
            let parent = call.files[0].deletingLastPathComponent()
            let move = call.values["mode"] != "copy"
            // Everything checked before anything changes (B-141): Iris's own Shelf copies (B-140),
            // other disks and read-only folders fail here, with nothing moved.
            if let owned = call.files.first(where: ToolEngine.isIrisOwned) {
                throw ToolError.failed("\(owned.lastPathComponent) is Iris's own copy on the Shelf: drag it into a folder of yours first.")
            }
            guard fm.isWritableFile(atPath: parent.path) else {
                throw ToolError.failed("Can't make a folder in \(parent.lastPathComponent): it's read-only.")
            }
            if move {
                let volume = { (u: URL) in try? u.resourceValues(forKeys: [.volumeIdentifierKey]).volumeIdentifier as? NSObject }
                let target = volume(parent)
                for f in call.files {
                    guard volume(f) == target else { throw ToolError.failed("\(f.lastPathComponent) is on another disk: use Copy in.") }
                    guard fm.isWritableFile(atPath: f.deletingLastPathComponent().path) else {
                        throw ToolError.failed("\(f.lastPathComponent) can't be moved: its folder is read-only. Use Copy in.")
                    }
                }
            }
            let raw = call.values["name"].trimmingCharacters(in: .whitespaces)
            let dir = IrisPaths.unique(ToolNames.safe(raw.isEmpty ? "New Folder" : raw), in: parent)
            do { try fm.createDirectory(at: dir, withIntermediateDirectories: false) } catch {
                throw ToolError.failed("Can't make a folder in \(parent.lastPathComponent): \(error.localizedDescription)")
            }
            var p = ToolProduct()
            p.createdFolders = [dir]
            p.references = [dir]
            var moves: [ToolMove] = []
            var copies: [URL] = []
            do {
                for (i, f) in call.files.enumerated() {
                    try Task.checkCancellation()
                    let dest = IrisPaths.unique(f.lastPathComponent, in: dir)
                    if move {
                        try fm.moveItem(at: f, to: dest)
                        moves.append(ToolMove(from: f, to: dest))
                    } else {
                        try fm.copyItem(at: f, to: dest)
                        copies.append(dest)
                    }
                    call.progress(Double(i + 1) / Double(call.files.count))
                }
            } catch {
                // All or nothing: put back what moved, remove what was copied and the folder.
                for m in moves.reversed() { try? fm.moveItem(at: m.to, to: m.from) }
                for c in copies { try? fm.removeItem(at: c) }
                try? fm.removeItem(at: dir)
                if error is CancellationError { throw error }
                throw ToolError.failed("Nothing was changed: \((error as? ToolError)?.localizedDescription ?? error.localizedDescription)")
            }
            p.moves = moves
            p.copies = copies
            p.note = "\(move ? "Moved" : "Copied") \(call.files.count) item\(call.files.count == 1 ? "" : "s") into \(dir.lastPathComponent)"
            return p
        })

    // MARK: Duplicates

    static let duplicates = IrisTool(
        id: "files.duplicates", title: "Find duplicates", summary: "Identical files by content (SHA-256)",
        symbol: "square.on.square", category: .files, accepts: .files(any),
        mode: .together,
        keywords: "duplicates dupes identical same copies hash",
        verb: "Find",
        run: { call in
            let files = ToolSupport.expand(call.files).map(\.0)
            guard files.count >= 2 else { throw ToolError.nothing("Need at least two files (or a folder) to compare.") }
            let groups = try await duplicateGroups(files, progress: call.progress)
            guard !groups.isEmpty else { return ToolProduct(text: "No duplicates among \(files.count) files.") }
            let wasted = groups.reduce(Int64(0)) { $0 + ToolSupport.size($1[0]) * Int64($1.count - 1) }
            var lines = ["\(groups.count) set\(groups.count == 1 ? "" : "s") of duplicates · \(ToolSupport.bytes(wasted)) in extra copies", ""]
            for g in groups {
                lines.append("\(ToolSupport.bytes(ToolSupport.size(g[0]))) × \(g.count)")
                lines += g.map { "  \($0.path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))" }
            }
            var p = ToolProduct(text: lines.joined(separator: "\n"))
            p.references = groups.flatMap { $0 }
            return p
        })

    /// Same size first (cheap), then SHA-256 within each size. Largest sets first.
    static func duplicateGroups(_ files: [URL], progress: @escaping @Sendable (Double) -> Void) async throws -> [[URL]] {
        var bySize: [Int64: [URL]] = [:]
        for f in files {
            let n = ToolSupport.size(f)
            if n > 0 { bySize[n, default: []].append(f) }
        }
        let candidates = bySize.values.filter { $0.count > 1 }
        let total = max(1, candidates.reduce(0) { $0 + $1.count })
        var done = 0
        var groups: [[URL]] = []
        for c in candidates {
            var byHash: [String: [URL]] = [:]
            for f in c {
                try Task.checkCancellation()
                byHash[try await FileHash.sha256(of: f), default: []].append(f)
                done += 1
                progress(Double(done) / Double(total))
            }
            groups += byHash.values.filter { $0.count > 1 }.map { $0.sorted { $0.path < $1.path } }
        }
        return groups.sorted { ToolSupport.size($0[0]) * Int64($0.count) > ToolSupport.size($1[0]) * Int64($1.count) }
    }
}
