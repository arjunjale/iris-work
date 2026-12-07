import AppKit
import CoreImage
import Foundation
import FoundationModels
import NaturalLanguage
import Translation

/// Documents and text: textutil conversions, the on-device language model (summaries),
/// the Translation framework, NaturalLanguage counts, Core Image QR codes.
enum TextTools {
    static var all: [IrisTool] { [convert, summarize, ExtraTools.question, translate, wordCount, qrCode] }
    static let textKinds: Set<ToolFileKind> = [.document, .pdf]

    /// The subject's text: each file's, or the subject's own text / links.
    static func texts(_ call: ToolCall) throws -> [(name: String, text: String)] {
        if let f = call.files.first { return [(f.lastPathComponent, try ToolSupport.readText(f))] }
        guard let t = call.text?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else {
            throw ToolError.nothing("No text to work on.")
        }
        return [("Text", t)]
    }

    // MARK: Convert (textutil)

    static let convert = IrisTool(
        id: "doc.convert", title: "Convert document", summary: "Word, RTF, HTML, ODT or plain text",
        symbol: "doc.text", category: .document, accepts: .files([.document]),
        options: [.choice("format", "To", [("docx", "Word"), ("rtf", "RTF"), ("html", "HTML"), ("txt", "Plain text"), ("odt", "ODT")])],
        requirement: .binary("textutil"),
        keywords: "docx word rtf html txt odt pages format",
        verb: "Convert",
        run: { call in
            let format = call.values["format"]
            let ext = call.file.pathExtension.lowercased()
            let out = call.output(ToolNames.tagged(call.file, ext == format ? "converted" : nil, ext: format))
            var args = ["-convert", format, "-output", out.path]
            // textutil only knows rich formats by extension; anything else is plain text.
            if !["txt", "rtf", "rtfd", "html", "htm", "doc", "docx", "odt", "webarchive", "wordml"].contains(ext) { args += ["-format", "txt"] }
            try await ToolBin.run("textutil", args + [call.file.path])
            return ImageTools.product(out, from: call.file)
        })

    // MARK: Summarize (Foundation Models, on-device)

    @MainActor static var languageModelProblem: String? {
        switch SystemLanguageModel.default.availability {
        case .available: return nil
        case .unavailable(.deviceNotEligible): return "This Mac can't run Apple Intelligence."
        case .unavailable(.appleIntelligenceNotEnabled): return "Turn on Apple Intelligence in System Settings to summarize."
        case .unavailable(.modelNotReady): return "Apple Intelligence is still getting ready (downloading). Try again later."
        case .unavailable: return "The on-device language model isn't available."
        }
    }

    static let summarize = IrisTool(
        id: "text.summarize", title: "Summarize", summary: "Key points, on-device (Apple Intelligence)",
        symbol: "text.append", category: .document, accepts: ToolAccepts(kinds: textKinds, text: true),
        options: [
            .choice("length", "Length", [("short", "3 bullets"), ("paragraph", "Paragraph"), ("detailed", "Detailed")]),
            .toggle("save", "Save a .txt next to it", false),
        ],
        requirement: .languageModel,
        keywords: "summary tldr ai key points digest",
        verb: "Summarize",
        run: { call in
            var product = ToolProduct()
            for (name, text) in try texts(call) {
                let summary = try await summarize(text, length: call.values["length"], progress: call.progress)
                product.text = summary
                if call.values.bool("save"), let f = call.files.first {
                    let out = call.output(ToolNames.tagged(f, "summary", ext: "txt"))
                    try Data(summary.utf8).write(to: out)
                    product.add(out, anchor: f)
                }
                _ = name
            }
            return product
        })

    /// Chunked map-reduce: the model's context is ~4k tokens.
    static func summarize(_ text: String, length: String, progress: @escaping @Sendable (Double) -> Void) async throws -> String {
        let chunkSize = 6000, maxChunks = 16
        let chunks = chunk(text, size: chunkSize)
        let used = Array(chunks.prefix(maxChunks))
        let style = switch length {
        case "paragraph": "one short paragraph"
        case "detailed": "a detailed summary: a one-line overview, then up to 8 bullet points with specifics (names, numbers, dates)"
        default: "exactly 3 concise bullet points"
        }
        let instructions = "You summarize documents faithfully. Never invent facts. Write in the document's language. Output only the summary."
        do {
            if used.count == 1 {
                let s = LanguageModelSession(instructions: instructions)
                let r = try await s.respond(to: "Summarize this as \(style):\n\n\(used[0])")
                progress(1)
                return r.content.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            var notes: [String] = []
            for (i, c) in used.enumerated() {
                try Task.checkCancellation()
                let s = LanguageModelSession(instructions: instructions)
                let r = try await s.respond(to: "This is part \(i + 1) of \(used.count) of a document. List its key points in up to 5 short bullets:\n\n\(c)")
                notes.append(r.content)
                progress(Double(i + 1) / Double(used.count + 1))
            }
            let s = LanguageModelSession(instructions: instructions)
            let joined = String(notes.joined(separator: "\n").prefix(chunkSize))
            let r = try await s.respond(to: "These are key points from consecutive parts of one document. Summarize the whole document as \(style):\n\n\(joined)")
            progress(1)
            var out = r.content.trimmingCharacters(in: .whitespacesAndNewlines)
            if chunks.count > maxChunks { out += "\n\n(Summarized the first \(maxChunks * chunkSize / 1000)k characters.)" }
            return out
        } catch let e as LanguageModelSession.GenerationError {
            switch e {
            case .guardrailViolation: throw ToolError.failed("Apple Intelligence declined to summarize this text.")
            case .exceededContextWindowSize: throw ToolError.failed("The text was too long for the on-device model.")
            case .unsupportedLanguageOrLocale: throw ToolError.failed("Apple Intelligence doesn't support this language yet.")
            default: throw ToolError.failed("The on-device model couldn't summarize this (\(e.localizedDescription)).")
            }
        }
    }

    /// Splits at paragraph, then sentence boundaries, near `size` characters.
    static func chunk(_ text: String, size: Int) -> [String] {
        var out: [String] = [], cur = ""
        for para in text.components(separatedBy: "\n") {
            if cur.count + para.count + 1 > size, !cur.isEmpty { out.append(cur); cur = "" }
            if para.count > size {
                var rest = Substring(para)
                while rest.count > size {
                    let cut = rest.index(rest.startIndex, offsetBy: size)
                    let end = rest[..<cut].lastIndex(where: { ".!?".contains($0) }).map { rest.index(after: $0) } ?? cut
                    out.append(String(rest[..<end]))
                    rest = rest[end...]
                }
                cur = String(rest)
            } else {
                cur += cur.isEmpty ? para : "\n" + para
            }
        }
        if !cur.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { out.append(cur) }
        return out
    }

    // MARK: Translate (Translation framework, on-device)

    static let languages: [(String, String)] = [
        ("en", "English"), ("es", "Spanish"), ("fr", "French"), ("de", "German"), ("it", "Italian"), ("pt", "Portuguese"),
        ("hi", "Hindi"), ("ja", "Japanese"), ("ko", "Korean"), ("zh-Hans", "Chinese"), ("ar", "Arabic"), ("ru", "Russian"),
    ]

    static let translate = IrisTool(
        id: "text.translate", title: "Translate", summary: "On-device, into the language you pick",
        symbol: "translate", category: .document, accepts: ToolAccepts(kinds: textKinds, text: true),
        options: [
            .choice("to", "Into", languages, default: "en"),
            .toggle("save", "Save a .txt next to it", true),
        ],
        keywords: "translation language english spanish french german hindi",
        verb: "Translate",
        run: { call in
            var product = ToolProduct()
            for (_, text) in try texts(call) {
                let target = call.values["to"]
                let translated = try await translate(text, to: target, progress: call.progress)
                product.text = translated
                if call.values.bool("save"), let f = call.files.first {
                    let name = languages.first { $0.0 == target }?.1 ?? target
                    let out = call.output(ToolNames.tagged(f, name, ext: "txt"))
                    try Data(translated.utf8).write(to: out)
                    product.add(out, anchor: f)
                }
            }
            return product
        })

    static func detectLanguage(_ text: String) -> Locale.Language? {
        let r = NLLanguageRecognizer()
        r.processString(String(text.prefix(4000)))
        return r.dominantLanguage.map { Locale.Language(identifier: $0.rawValue) }
    }

    static func translate(_ text: String, to targetId: String, progress: @escaping @Sendable (Double) -> Void) async throws -> String {
        let target = Locale.Language(identifier: targetId)
        guard let source = detectLanguage(text) else { throw ToolError.failed("Couldn't tell what language this is.") }
        let name = { (l: Locale.Language) in Locale.current.localizedString(forLanguageCode: l.languageCode?.identifier ?? "") ?? l.minimalIdentifier }
        if source.languageCode == target.languageCode { throw ToolError.nothing("It's already in \(name(target)).") }
        switch await LanguageAvailability().status(from: source, to: target) {
        case .installed: break
        case .supported:
            throw ToolError.unavailable("Download \(name(source)) and \(name(target)) in System Settings › General › Language & Region › Translation Languages, then try again.")
        case .unsupported: throw ToolError.unavailable("Can't translate \(name(source)) into \(name(target)) on this Mac.")
        @unknown default: break
        }
        let session = TranslationSession(installedSource: source, target: target)
        // Paragraph by paragraph: keeps the layout and shows progress.
        let paragraphs = text.components(separatedBy: "\n")
        var out: [String] = []
        for (i, p) in paragraphs.enumerated() {
            try Task.checkCancellation()
            if p.trimmingCharacters(in: .whitespaces).isEmpty { out.append(p); continue }
            do {
                out.append(try await session.translate(p).targetText)
            } catch {
                throw ToolError.failed("Translation failed: \(error.localizedDescription)")
            }
            progress(Double(i + 1) / Double(paragraphs.count))
        }
        return out.joined(separator: "\n")
    }

    // MARK: Word count

    static let wordCount = IrisTool(
        id: "text.count", title: "Word count", summary: "Words, characters, sentences, reading time",
        symbol: "number.square", category: .document, accepts: ToolAccepts(kinds: textKinds, text: true),
        keywords: "count words characters length reading time statistics",
        verb: "Count",
        run: { call in
            let (_, text) = try texts(call)[0]
            return ToolProduct(text: stats(text).report.joined(separator: "\n"))
        })

    struct Stats: Equatable {
        var words = 0, characters = 0, charactersNoSpaces = 0, sentences = 0, paragraphs = 0, lines = 0
        var language: String?

        var report: [String] { TextTools.report(self) }
    }

    static func stats(_ text: String) -> Stats {
        var s = Stats()
        s.characters = text.count
        s.charactersNoSpaces = text.filter { !$0.isWhitespace }.count
        s.lines = text.isEmpty ? 0 : text.components(separatedBy: .newlines).count
        s.paragraphs = text.components(separatedBy: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.count
        let words = NLTokenizer(unit: .word)
        words.string = text
        s.words = words.tokens(for: text.startIndex..<text.endIndex).count
        let sentences = NLTokenizer(unit: .sentence)
        sentences.string = text
        s.sentences = sentences.tokens(for: text.startIndex..<text.endIndex)
            .filter { !text[$0].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.count
        s.language = detectLanguage(text).flatMap { Locale.current.localizedString(forLanguageCode: $0.languageCode?.identifier ?? "") }
        return s
    }

    static func report(_ s: Stats) -> [String] {
        func minutes(_ wpm: Double) -> String {
            let m = Double(s.words) / wpm
            return m < 1 ? "under a minute" : "\(Int(m.rounded())) min"
        }
        var r = ["Words: \(s.words)", "Characters: \(s.characters) (\(s.charactersNoSpaces) without spaces)",
                 "Sentences: \(s.sentences)", "Paragraphs: \(s.paragraphs)",
                 "Reading time: \(minutes(238))", "Speaking time: \(minutes(150))"]
        if let l = s.language { r.append("Language: \(l)") }
        return r
    }

    // MARK: QR code

    static let qrCode = IrisTool(
        id: "text.qr", title: "Make QR code", summary: "A PNG from the text or link",
        symbol: "qrcode", category: .document, accepts: ToolAccepts(kinds: [], text: true),
        options: [
            .choice("size", "Size", [("512", "512"), ("1024", "1024"), ("2048", "2048")], default: "1024"),
            .choice("correction", "Error correction", [("L", "Low"), ("M", "Medium"), ("Q", "High"), ("H", "Highest")], default: "M"),
        ],
        keywords: "qr code link share scan",
        verb: "Make QR",
        run: { call in
            guard let text = call.text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
                throw ToolError.nothing("No text or link to encode.")
            }
            let image = try qr(text, size: call.values.int("size", 1024), correction: call.values["correction"])
            let label = ToolNames.safe(String(text.replacingOccurrences(of: "https://", with: "").replacingOccurrences(of: "http://", with: "").prefix(32)))
            let out = call.output("QR \(label).png")
            try ToolSupport.writePNG(image, to: out)
            var p = ToolProduct()
            p.add(out, anchor: nil)
            return p
        })

    static func qr(_ text: String, size: Int, correction: String) throws -> CGImage {
        guard text.utf8.count <= 2900 else { throw ToolError.failed("Too much text for one QR code (max ~2,900 bytes).") }
        let f = CIFilter(name: "CIQRCodeGenerator")!
        f.setValue(Data(text.utf8), forKey: "inputMessage")
        f.setValue(correction, forKey: "inputCorrectionLevel")
        guard let raw = f.outputImage else { throw ToolError.failed("Couldn't make the QR code.") }
        // Whole-pixel scale (crisp modules), then a quiet zone comes from the generator.
        let scale = max(1, (Double(size) / raw.extent.width).rounded(.down))
        let scaled = raw.samplingNearest().transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        guard let cg = CIContext().createCGImage(scaled, from: scaled.extent) else { throw ToolError.failed("Couldn't draw the QR code.") }
        return cg
    }
}
