import AppKit
import CoreText
import Foundation
import PDFKit
import Vision

/// Local OCR for PDFs (DECISIONS I-132): every page is drawn as it was (vector, images, its own
/// text untouched), Vision reads a rendering of it, and each recognised line is laid over the
/// page as **invisible** text (render mode 3, like ocrmypdf), stretched to the line's box so a
/// selection lands where the words are. Pages that already have text are copied as they are.
enum PDFOCR {
    struct Result: Equatable, Sendable {
        var recognized = 0
        var skipped = 0
    }

    struct Line: Equatable, Sendable {
        let text: String
        /// Normalised to the upright page, origin bottom left (Vision's space).
        let box: CGRect
    }

    /// A page with this much text of its own isn't a scan.
    static func hasText(_ page: PDFPage) -> Bool {
        (page.string ?? "").filter { !$0.isWhitespace }.count >= 12
    }

    /// Renders at ~300 dpi, capped so a page's long side stays under 4,000 px.
    static func scale(for page: PDFPage) -> Double {
        let b = page.bounds(for: .mediaBox)
        return min(300.0 / 72, 4000.0 / Double(max(1, max(b.width, b.height))))
    }

    static func makeSearchable(_ doc: PDFDocument, to url: URL, skipPagesWithText: Bool, accurate: Bool,
                               progress: @escaping @Sendable (Double) -> Void) async throws -> Result {
        var result = Result()
        var info: [CFString: Any] = [kCGPDFContextCreator: "Iris"]
        if let title = doc.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String { info[kCGPDFContextTitle] = title }
        guard let ctx = CGContext(url as CFURL, mediaBox: nil, info as CFDictionary) else {
            throw ToolError.failed("Couldn't write \(url.lastPathComponent).")
        }
        for i in 0..<doc.pageCount {
            try Task.checkCancellation()
            guard let page = doc.page(at: i) else { continue }
            let box = page.bounds(for: .mediaBox)
            let turned = page.rotation % 180 != 0
            var rect = CGRect(x: 0, y: 0, width: turned ? box.height : box.width, height: turned ? box.width : box.height)
            ctx.beginPage(mediaBox: &rect)
            // The page as it was (PDFKit applies its rotation and box origin).
            ctx.saveGState()
            page.draw(with: .mediaBox, to: ctx)
            ctx.restoreGState()
            if skipPagesWithText, hasText(page) {
                result.skipped += 1
            } else {
                let image = try PDFTools.render(page, scale: scale(for: page), opaque: true, box: .mediaBox)
                let lines = try await recognize(image, accurate: accurate)
                if !lines.isEmpty { result.recognized += 1 }
                drawInvisible(lines, in: ctx, size: rect.size)
            }
            ctx.endPage()
            progress(Double(i + 1) / Double(max(1, doc.pageCount)))
        }
        ctx.closePDF()
        return result
    }

    static func recognize(_ image: CGImage, accurate: Bool) async throws -> [Line] {
        try await Task.detached(priority: .userInitiated) {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = accurate ? .accurate : .fast
            request.usesLanguageCorrection = accurate
            request.automaticallyDetectsLanguage = true
            try VNImageRequestHandler(cgImage: image).perform([request])
            return (request.results ?? []).compactMap { o -> Line? in
                guard let s = o.topCandidates(1).first?.string.trimmingCharacters(in: .whitespaces), !s.isEmpty else { return nil }
                return Line(text: s, box: o.boundingBox)
            }
        }.value
    }

    /// Each line as invisible text filling its box (font size from the box height, then
    /// stretched horizontally to its width).
    static func drawInvisible(_ lines: [Line], in ctx: CGContext, size: CGSize) {
        ctx.saveGState()
        ctx.setTextDrawingMode(.invisible)
        for l in lines {
            let r = CGRect(x: l.box.minX * size.width, y: l.box.minY * size.height,
                           width: l.box.width * size.width, height: l.box.height * size.height)
            guard r.width > 1, r.height > 1 else { continue }
            let font = CTFontCreateWithName("Helvetica" as CFString, max(1, r.height * 0.82), nil)
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: l.text, attributes: [.font: font]))
            let width = CTLineGetTypographicBounds(line, nil, nil, nil)
            guard width > 0 else { continue }
            ctx.saveGState()
            ctx.textMatrix = .identity
            ctx.translateBy(x: r.minX, y: r.minY + r.height * 0.18)
            ctx.scaleBy(x: r.width / width, y: 1)
            ctx.textPosition = .zero
            CTLineDraw(line, ctx)
            ctx.restoreGState()
        }
        ctx.restoreGState()
    }
}

/// A PDF's text as Markdown: headings from font size (against the body size), bullets, and
/// paragraphs re-flowed from wrapped lines. Pure apart from reading the document.
enum PDFMarkdown {
    struct Run: Equatable {
        let text: String
        let size: CGFloat
        let bold: Bool
    }

    static func convert(_ doc: PDFDocument, pageBreaks: Bool) -> String {
        var pages: [[Run]] = []
        for i in 0..<doc.pageCount {
            guard let a = doc.page(at: i)?.attributedString else { pages.append([]); continue }
            pages.append(lines(a))
        }
        return markdown(pages, pageBreaks: pageBreaks)
    }

    /// One Run per line: its text and the font of its longest stretch.
    static func lines(_ a: NSAttributedString) -> [Run] {
        let s = a.string as NSString
        var out: [Run] = []
        var start = 0
        while start <= s.length {
            let range = s.lineRange(for: NSRange(location: min(start, max(0, s.length - 1)), length: 0))
            guard s.length > 0, range.length > 0 else { break }
            let text = s.substring(with: range).trimmingCharacters(in: .whitespacesAndNewlines)
            var best: (NSFont?, Int) = (nil, 0)
            a.enumerateAttribute(.font, in: range) { v, r, _ in
                if r.length > best.1 { best = (v as? NSFont, r.length) }
            }
            let f = best.0
            out.append(Run(text: text, size: f?.pointSize ?? 12,
                           bold: f.map { NSFontManager.shared.traits(of: $0).contains(.boldFontMask) || $0.fontName.lowercased().contains("bold") } ?? false))
            start = range.location + range.length
            if start >= s.length { break }
        }
        return out
    }

    static let bullets: [Character] = ["•", "◦", "▪", "‣", "●", "○", "■", "–", "*"]

    static func markdown(_ pages: [[Run]], pageBreaks: Bool) -> String {
        // The body size: the size carrying the most characters.
        var weight: [CGFloat: Int] = [:]
        for r in pages.flatMap({ $0 }) where !r.text.isEmpty { weight[(r.size * 2).rounded() / 2, default: 0] += r.text.count }
        let body = weight.max { $0.value < $1.value }?.key ?? 12
        var blocks: [String] = []
        var para: [String] = []
        func flush() {
            guard !para.isEmpty else { return }
            var joined = ""
            for l in para {
                if joined.hasSuffix("-"), let f = l.first, f.isLowercase { joined.removeLast(); joined += l }
                else { joined += joined.isEmpty ? l : " " + l }
            }
            blocks.append(joined)
            para = []
        }
        for (pi, page) in pages.enumerated() {
            if pi > 0 {
                flush()
                if pageBreaks { blocks.append("---") }
            }
            let longest = page.map(\.text.count).max() ?? 0
            for r in page {
                let t = r.text
                if t.isEmpty { flush(); continue }
                let ratio = r.size / max(1, body)
                if ratio >= 1.6 || (ratio >= 1.25 && t.count < 90) || (ratio >= 1.1 && r.bold && t.count < 90) {
                    flush()
                    let level = ratio >= 1.6 ? "#" : ratio >= 1.25 ? "##" : "###"
                    blocks.append("\(level) \(t)")
                    continue
                }
                if let c = t.first, bullets.contains(c), t.count > 1 {
                    flush()
                    blocks.append("- " + t.dropFirst().trimmingCharacters(in: .whitespaces))
                    continue
                }
                if t.range(of: #"^\d{1,3}[.)]\s"#, options: .regularExpression) != nil {
                    flush()
                    blocks.append(t)
                    continue
                }
                para.append(t)
                // A short line ending a sentence ends the paragraph.
                if let last = t.last, ".:!?".contains(last), Double(t.count) < Double(longest) * 0.7 { flush() }
            }
        }
        flush()
        // Lists stay tight; everything else gets a blank line between blocks.
        var out = ""
        for (i, b) in blocks.enumerated() {
            if i > 0 {
                let tight = b.hasPrefix("- ") && blocks[i - 1].hasPrefix("- ")
                out += tight ? "\n" : "\n\n"
            }
            out += b
        }
        return out + (out.isEmpty ? "" : "\n")
    }
}
