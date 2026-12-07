import AppKit
import Foundation
import PDFKit
import Quartz
import Vision

/// PDF tools, all in-process with PDFKit / Quartz / Vision.
enum PDFTools {
    static var all: [IrisTool] { [merge, split, extract, rotate, compress, toImages, text, markdown, ocr, protect, unlock] }

    static func open(_ url: URL, password: String? = nil) throws -> PDFDocument {
        guard let doc = PDFDocument(url: url) else { throw ToolError.failed("Can't open \(url.lastPathComponent) as a PDF.") }
        if doc.isLocked {
            guard let pw = password, !pw.isEmpty, doc.unlock(withPassword: pw) else {
                throw ToolError.failed(password?.isEmpty == false
                    ? "That password doesn't open \(url.lastPathComponent)."
                    : "\(url.lastPathComponent) is password-protected: use Remove password first.")
            }
        }
        return doc
    }

    static func write(_ doc: PDFDocument, to url: URL, options: [PDFDocumentWriteOption: Any]? = nil) throws {
        let ok = options.map { doc.write(to: url, withOptions: $0) } ?? doc.write(to: url)
        guard ok else { throw ToolError.failed("Couldn't write \(url.lastPathComponent).") }
    }

    /// A new document holding copies of `pages` (1-based) of `doc`.
    static func subset(_ doc: PDFDocument, _ ranges: [ClosedRange<Int>]) -> PDFDocument {
        let out = PDFDocument()
        for r in ranges {
            for n in r { if let p = doc.page(at: n - 1)?.copy() as? PDFPage { out.insert(p, at: out.pageCount) } }
        }
        return out
    }

    // MARK: Merge

    static let merge = IrisTool(
        id: "pdf.merge", title: "Merge PDFs", summary: "One PDF, in the order selected",
        symbol: "doc.on.doc", category: .pdf, accepts: .files([.pdf], min: 2),
        mode: .together,
        keywords: "combine join append pdf",
        verb: "Merge",
        run: { call in
            let merged = PDFDocument()
            for (i, f) in call.files.enumerated() {
                try Task.checkCancellation()
                let doc = try open(f)
                for n in 0..<doc.pageCount {
                    if let p = doc.page(at: n)?.copy() as? PDFPage { merged.insert(p, at: merged.pageCount) }
                }
                call.progress(Double(i + 1) / Double(call.files.count))
            }
            let out = call.output("\(call.stem) merged.pdf")
            try write(merged, to: out)
            var p = ImageTools.product(out, from: call.files.first)
            p.note = "\(merged.pageCount) pages"
            return p
        })

    // MARK: Split

    static let split = IrisTool(
        id: "pdf.split", title: "Split PDF", summary: "Every page, every N pages, or by ranges",
        symbol: "rectangle.split.3x1", category: .pdf, accepts: .files([.pdf]),
        options: [
            .choice("mode", "Split", [("each", "Every page"), ("every", "Every N pages"), ("ranges", "By ranges")]),
            .number("n", "Pages each", 2, min: 1, max: 9999, visible: { $0["mode"] == "every" }),
            .text("ranges", "Ranges", placeholder: "1-3, 4-6, 7-", visible: { $0["mode"] == "ranges" }),
        ],
        keywords: "separate pages break apart",
        verb: "Split",
        run: { call in
            let doc = try open(call.file)
            let count = doc.pageCount
            let ranges: [ClosedRange<Int>]
            switch call.values["mode"] {
            case "every":
                let n = max(1, call.values.int("n", 2))
                ranges = stride(from: 1, through: count, by: n).map { $0...min($0 + n - 1, count) }
            case "ranges":
                ranges = try ToolSupport.pageRanges(call.values["ranges"], pageCount: count)
            default:
                ranges = (1...max(count, 1)).map { $0...$0 }
            }
            guard count > 1 || ranges.count > 1 else { throw ToolError.nothing("\(call.file.lastPathComponent) has only one page.") }
            let dir = try call.outputFolder("\(call.stem) pages")
            for (i, r) in ranges.enumerated() {
                try Task.checkCancellation()
                let name = r.count == 1 ? "\(call.stem) p\(r.lowerBound).pdf" : "\(call.stem) p\(r.lowerBound)-\(r.upperBound).pdf"
                try write(subset(doc, [r]), to: IrisPaths.unique(name, in: dir))
                call.progress(Double(i + 1) / Double(ranges.count))
            }
            var p = ImageTools.product(dir, from: call.file)
            p.note = "\(ranges.count) files"
            return p
        })

    // MARK: Extract pages

    static let extract = IrisTool(
        id: "pdf.extract", title: "Extract pages", summary: "Chosen pages into a new PDF",
        symbol: "doc.badge.ellipsis", category: .pdf, accepts: .files([.pdf]),
        options: [.text("pages", "Pages", placeholder: "1-3, 5", default: "1")],
        keywords: "pages pick select subset",
        verb: "Extract",
        run: { call in
            let doc = try open(call.file)
            let ranges = try ToolSupport.pageRanges(call.values["pages"], pageCount: doc.pageCount)
            let label = ranges.map { $0.count == 1 ? "\($0.lowerBound)" : "\($0.lowerBound)-\($0.upperBound)" }.joined(separator: ",")
            let out = call.output(ToolNames.tagged(call.file, "p\(label)"))
            let sub = subset(doc, ranges)
            try write(sub, to: out)
            var p = ImageTools.product(out, from: call.file)
            p.note = "\(sub.pageCount) of \(doc.pageCount) pages"
            return p
        })

    // MARK: Rotate

    static let rotate = IrisTool(
        id: "pdf.rotate", title: "Rotate pages", summary: "All pages, or just some",
        symbol: "rotate.right", category: .pdf, accepts: .files([.pdf]),
        options: [
            .choice("turn", "Turn", [("90", "Right 90°"), ("-90", "Left 90°"), ("180", "180°")]),
            .text("pages", "Pages", placeholder: "all", default: ""),
        ],
        keywords: "rotate turn sideways landscape",
        verb: "Rotate",
        run: { call in
            let doc = try open(call.file)
            let ranges = try ToolSupport.pageRanges(call.values["pages"], pageCount: doc.pageCount)
            let delta = Int(call.values["turn"]) ?? 90
            var touched = Set<Int>()
            for r in ranges { for n in r where touched.insert(n).inserted {
                if let page = doc.page(at: n - 1) { page.rotation = ((page.rotation + delta) % 360 + 360) % 360 }
            } }
            let out = call.output(ToolNames.tagged(call.file, "rotated"))
            try write(doc, to: out)
            return ImageTools.product(out, from: call.file)
        })

    // MARK: Compress (Quartz filter)

    static let compress = IrisTool(
        id: "pdf.compress", title: "Compress PDF", summary: "Downsamples and recompresses images",
        symbol: "arrow.down.doc", category: .pdf, accepts: .files([.pdf]),
        options: [.choice("level", "Level", [("light", "Light"), ("medium", "Medium"), ("strong", "Strong")], default: "medium")],
        keywords: "smaller shrink reduce size optimize email",
        verb: "Compress",
        run: { call in
            let doc = try open(call.file)
            let (quality, dpi, maxPx): (Double, Int, Int) = switch call.values["level"] {
            case "light": (0.8, 200, 3000)
            case "strong": (0.45, 110, 1400)
            default: (0.65, 150, 2000)
            }
            let filterURL = call.output("_compress.qfilter")
            try filterPlist(quality: quality, dpi: dpi, maxPixels: maxPx).write(to: filterURL)
            guard let filter = QuartzFilter(url: filterURL) else { throw ToolError.failed("Couldn't set up compression.") }
            let out = call.output(ToolNames.tagged(call.file, "compressed"))
            try write(doc, to: out, options: [PDFDocumentWriteOption(rawValue: "QuartzFilter"): filter])
            try? FileManager.default.removeItem(at: filterURL)
            let before = ToolSupport.size(call.file), after = ToolSupport.size(out)
            if after >= before {
                try? FileManager.default.removeItem(at: out)
                throw ToolError.nothing("\(call.file.lastPathComponent) is already as small as this makes it (\(ToolSupport.bytes(before))).")
            }
            var p = ImageTools.product(out, from: call.file)
            p.note = ToolSupport.savings(from: before, to: after)
            return p
        })

    /// A Quartz filter like Preview's "Reduce File Size", with our numbers.
    static func filterPlist(quality: Double, dpi: Int, maxPixels: Int) throws -> Data {
        let plist: [String: Any] = [
            "Domains": ["Applications": true, "Printing": true],
            "FilterType": 1,
            "Name": "Iris compress",
            "FilterData": ["ColorSettings": ["ImageSettings": [
                "Compression Quality": quality,
                "ImageCompression": "ImageJPEGCompress",
                "ImageScaleSettings": ["ImageResolution": dpi, "ImageScaleInterpolate": true,
                                       "ImageSizeMax": maxPixels, "ImageSizeMin": 0],
            ]]],
        ]
        return try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
    }

    // MARK: PDF → images

    static let toImages = IrisTool(
        id: "pdf.images", title: "PDF to images", summary: "Each page as PNG or JPEG",
        symbol: "photo.on.rectangle", category: .pdf, accepts: .files([.pdf]),
        options: [
            .choice("format", "As", [("png", "PNG"), ("jpg", "JPEG")]),
            .choice("dpi", "Resolution", [("72", "72 dpi"), ("150", "150 dpi"), ("300", "300 dpi")], default: "150"),
            .text("pages", "Pages", placeholder: "all", default: ""),
        ],
        keywords: "png jpg export render pages pictures",
        verb: "Export",
        run: { call in
            let doc = try open(call.file)
            let ranges = try ToolSupport.pageRanges(call.values["pages"], pageCount: doc.pageCount)
            let pages = ranges.flatMap { Array($0) }
            let scale = Double(call.values.int("dpi", 150)) / 72
            let ext = call.values["format"] == "jpg" ? "jpg" : "png"
            let single = pages.count == 1
            let dir = single ? call.workDir : try call.outputFolder("\(call.stem) images")
            var made: URL?
            for (i, n) in pages.enumerated() {
                try Task.checkCancellation()
                guard let page = doc.page(at: n - 1) else { continue }
                let image = try render(page, scale: scale, opaque: true)
                let url = IrisPaths.unique("\(call.stem) p\(n).\(ext)", in: dir)
                if ext == "jpg" { try ToolSupport.writeJPEG(image, to: url, quality: 0.9) } else { try ToolSupport.writePNG(image, to: url) }
                made = url
                call.progress(Double(i + 1) / Double(pages.count))
            }
            var p = ImageTools.product(single ? made! : dir, from: call.file)
            p.note = "\(pages.count) page\(pages.count == 1 ? "" : "s")"
            return p
        })

    /// Draws a page (its crop box, rotation applied) at `scale` × 72 dpi on white.
    static func render(_ page: PDFPage, scale: Double, opaque: Bool, box displayBox: PDFDisplayBox = .cropBox) throws -> CGImage {
        let box = page.bounds(for: displayBox)
        let rotated = page.rotation % 180 != 0
        let w = Int((rotated ? box.height : box.width) * scale), h = Int((rotated ? box.width : box.height) * scale)
        guard w > 0, h > 0, w * h < 400_000_000,
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw ToolError.failed("That page is too big to draw at this resolution.")
        }
        if opaque { ctx.setFillColor(CGColor(gray: 1, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: w, height: h)) }
        ctx.scaleBy(x: scale, y: scale)
        page.draw(with: displayBox, to: ctx)
        guard let img = ctx.makeImage() else { throw ToolError.failed("Couldn't draw the page.") }
        return img
    }

    // MARK: Text

    static let text = IrisTool(
        id: "pdf.text", title: "Extract text", summary: "The PDF's text, copied and saved",
        symbol: "doc.plaintext", category: .pdf, accepts: .files([.pdf]),
        options: [.toggle("save", "Save a .txt next to it", true)],
        keywords: "text copy words content",
        verb: "Extract",
        run: { call in
            let t = try ToolSupport.readText(call.file)
            var p = ToolProduct(text: t)
            if call.values.bool("save") {
                let out = call.output(ToolNames.tagged(call.file, nil, ext: "txt"))
                try Data(t.utf8).write(to: out)
                p.add(out, anchor: call.file)
            }
            return p
        })

    // MARK: OCR (Vision, on this Mac)

    static let ocr = IrisTool(
        id: "pdf.ocr", title: "Make searchable (OCR)", summary: "An invisible text layer over scans, on this Mac",
        symbol: "text.viewfinder", category: .pdf, accepts: .files([.pdf]),
        options: [
            .toggle("skip", "Skip pages that already have text", true),
            .choice("level", "Recognition", [("accurate", "Accurate"), ("fast", "Fast")]),
        ],
        keywords: "ocr scan searchable text layer recognize vision",
        verb: "Make searchable",
        run: { call in
            let doc = try open(call.file)
            let out = call.output(ToolNames.tagged(call.file, "searchable"))
            let r = try await PDFOCR.makeSearchable(doc, to: out, skipPagesWithText: call.values.bool("skip"),
                                                    accurate: call.values["level"] != "fast", progress: call.progress)
            guard r.recognized > 0 else {
                try? FileManager.default.removeItem(at: out)
                throw ToolError.nothing(r.skipped == doc.pageCount
                    ? "\(call.file.lastPathComponent) is already searchable (every page has text)."
                    : "No text found on the pages of \(call.file.lastPathComponent).")
            }
            var p = ImageTools.product(out, from: call.file)
            p.note = "Text found on \(r.recognized) of \(doc.pageCount) page\(doc.pageCount == 1 ? "" : "s")"
                + (r.skipped > 0 ? " · \(r.skipped) already had text" : "")
            return p
        })

    // MARK: PDF → Markdown

    static let markdown = IrisTool(
        id: "pdf.markdown", title: "PDF to Markdown", summary: "Text with headings and lists, as .md",
        symbol: "list.bullet.rectangle.portrait", category: .pdf, accepts: .files([.pdf]),
        options: [.toggle("breaks", "Mark page breaks (---)", false)],
        keywords: "markdown md text headings notes convert export obsidian",
        verb: "Convert",
        run: { call in
            let doc = try open(call.file)
            let md = PDFMarkdown.convert(doc, pageBreaks: call.values.bool("breaks"))
            guard !md.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw ToolError.nothing("No text in \(call.file.lastPathComponent). Scanned? Run Make searchable (OCR) first.")
            }
            let out = call.output(ToolNames.tagged(call.file, nil, ext: "md"))
            try Data(md.utf8).write(to: out)
            var p = ImageTools.product(out, from: call.file)
            p.text = md
            return p
        })

    // MARK: Passwords

    static let protect = IrisTool(
        id: "pdf.protect", title: "Add password", summary: "Needs the password to open (AES)",
        symbol: "lock.doc", category: .pdf, accepts: .files([.pdf]),
        options: [.secret("password", "Password", placeholder: "Password")],
        keywords: "encrypt lock protect password secure",
        verb: "Protect",
        run: { call in
            let pw = call.values["password"]
            guard pw.count >= 4 else { throw ToolError.failed("Type a password of at least 4 characters.") }
            let doc = try open(call.file)
            let out = call.output(ToolNames.tagged(call.file, "protected"))
            try write(doc, to: out, options: [.userPasswordOption: pw, .ownerPasswordOption: pw])
            return ImageTools.product(out, from: call.file)
        })

    static let unlock = IrisTool(
        id: "pdf.unlock", title: "Remove password", summary: "An unlocked copy (you need the password)",
        symbol: "lock.open", category: .pdf, accepts: .files([.pdf]),
        options: [.secret("password", "Password", placeholder: "Current password")],
        keywords: "decrypt unlock password remove",
        verb: "Unlock",
        run: { call in
            guard let doc = PDFDocument(url: call.file) else { throw ToolError.failed("Can't open \(call.file.lastPathComponent).") }
            guard doc.isEncrypted || doc.isLocked else { throw ToolError.nothing("\(call.file.lastPathComponent) has no password.") }
            if doc.isLocked, !doc.unlock(withPassword: call.values["password"]) {
                throw ToolError.failed("That password doesn't open \(call.file.lastPathComponent).")
            }
            // A fresh document with the same pages drops the encryption.
            let plain = PDFDocument()
            for n in 0..<doc.pageCount { if let p = doc.page(at: n)?.copy() as? PDFPage { plain.insert(p, at: plain.pageCount) } }
            plain.documentAttributes = doc.documentAttributes
            let out = call.output(ToolNames.tagged(call.file, "unlocked"))
            try write(plain, to: out)
            return ImageTools.product(out, from: call.file)
        })
}
