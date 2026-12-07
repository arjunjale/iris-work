import Foundation

// Ask (DECISIONS I-130): what the planner may use, and how tools chain.
//
// The catalog is the ONLY vocabulary a plan can name: registered file tools, never the Send
// targets (nothing in a plan can reach the network), never anything a model invents.

/// What a tool's results are, so steps can be chained (and checked before anything runs).
enum ToolYield: Sendable, Equatable {
    /// Files of the kind it was given (trim a video → a video).
    case sameKind
    case kind(ToolFileKind)
    /// Text on the page (and, with Save on, a .txt): a next step that takes text gets the text.
    case text
    /// Renames / moves where things are: nothing to hand on.
    case inPlace
    /// Could be anything (an archive's contents).
    case unknown
}

enum AskCatalog {
    /// Every tool a plan may name.
    static var tools: [IrisTool] { ToolRegistry.all }

    static func tool(_ id: String) -> IrisTool? { tools.first { $0.id == id } }

    static let yieldTable: [String: ToolYield] = [
        "image.strip": .sameKind, "image.pdf": .kind(.pdf), "image.ocr": .text, "image.codes": .text, "image.palette": .text,
        "image.icon": .kind(.other),
        "video.audio": .kind(.audio), "video.gif": .kind(.image), "video.frames": .kind(.image),
        "media.transcribe": .text, "media.waveform": .kind(.image),
        "pdf.images": .kind(.image), "pdf.text": .text, "pdf.markdown": .text,
        "doc.convert": .kind(.document), "text.summarize": .text, "text.question": .text, "text.translate": .text,
        "text.count": .text, "text.qr": .kind(.image),
        "files.zip": .kind(.archive), "files.unzip": .unknown, "files.checksum": .text, "files.info": .text,
        "files.duplicates": .text,
    ]

    static func yields(_ tool: IrisTool) -> ToolYield {
        if tool.inPlace { return .inPlace }
        if let y = yieldTable[tool.id] { return y }
        // Every other image tool makes an image (a RAW in, a JPEG/PNG out).
        return tool.category == .image ? .kind(.image) : .sameKind
    }

    /// The kinds of file a step hands on, given what it got.
    static func outputKinds(_ tool: IrisTool, from input: Set<ToolFileKind>) -> Set<ToolFileKind> {
        switch yields(tool) {
        case .sameKind: input.intersection(tool.accepts.kinds).isEmpty ? input : input.intersection(tool.accepts.kinds)
        case .kind(let k): [k]
        case .text: [.document]
        case .inPlace: []
        case .unknown: Set(ToolFileKind.allCases)
        }
    }

    /// Can `next` take what `previous` made from `input`?
    static func chains(_ previous: IrisTool, into next: IrisTool, input: Set<ToolFileKind>) -> Bool {
        if yields(previous) == .text, next.accepts.text { return true }
        return !outputKinds(previous, from: input).isDisjoint(with: next.accepts.kinds)
    }

    // MARK: Ranking (keyword planner, and which tools the model is shown)

    static let stopwords: Set<String> = [
        "a", "an", "the", "this", "these", "that", "those", "it", "them", "my", "me", "to", "into", "in", "of", "for",
        "and", "then", "with", "from", "please", "can", "you", "make", "turn", "i", "want", "be", "is", "are", "so",
        "on", "as", "at", "all", "each", "one", "file", "files", "do", "get", "just", "enough", "up", "out", "by",
    ]

    /// Plain words → the words tools use.
    static let synonyms: [String: [String]] = [
        "small": ["compress", "smaller"], "smaller": ["compress"], "shrink": ["compress", "smaller"], "email": ["compress", "email"],
        "lighter": ["compress"], "reduce": ["compress"], "tiny": ["compress"],
        "combine": ["merge", "combine"], "join": ["merge"], "together": ["merge", "combine"], "single": ["merge", "combine"],
        "searchable": ["ocr", "searchable"], "scanned": ["ocr", "scan"],
        "taken": ["date", "taken"], "chronological": ["date"], "dates": ["date"],
        "subtitles": ["transcribe"], "transcript": ["transcribe", "transcript"], "said": ["transcribe"], "says": ["transcribe"],
        "spoken": ["transcribe"], "speech": ["transcribe"],
        "summary": ["summarize"], "summarise": ["summarize"], "summarize": ["summarize"], "tldr": ["summarize"], "gist": ["summarize"],
        "animation": ["gif"], "animated": ["gif"], "soundtrack": ["audio"], "mp3": ["audio", "mp3"],
        "icon": ["icon", "icns"], "logo": ["watermark"], "copyright": ["watermark"],
        "jpg": ["jpeg", "jpg"], "photos": ["photos"], "bigger": ["upscale"], "enlarge": ["upscale"], "sharper": ["upscale"],
        "md": ["markdown"], "notes": ["markdown"], "silent": ["mute", "sound"], "mute": ["mute"],
    ]

    static let kindWords: Set<String> = ["video", "videos", "movie", "clip", "pdf", "pdfs", "image", "images", "picture", "pictures",
                                         "photo", "photos", "audio", "document", "documents", "text"]

    static func words(_ text: String) -> [String] {
        text.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
            .filter { !stopwords.contains($0) }
    }

    /// How well a tool's words match the request (title ×3, keywords ×2, summary ×1).
    static func score(_ tool: IrisTool, _ words: [String]) -> Int {
        let title = Set(Self.words(tool.title)), keys = Set(Self.words(tool.keywords)), summary = Set(Self.words(tool.summary))
        var s = 0
        for w in words.flatMap({ [$0] + (synonyms[$0] ?? []) }) {
            func hit(_ set: Set<String>) -> Bool { set.contains(w) || (w.count >= 5 && set.contains { $0.hasPrefix(w) || w.hasPrefix($0) && $0.count >= 5 }) }
            guard hit(title) || hit(keys) || hit(summary) else { continue }
            // "video", "pdf", "photos" name what the files are more than what to do with them.
            if kindWords.contains(w) { s += 1 } else if hit(title) { s += 3 } else if hit(keys) { s += 2 } else { s += 1 }
        }
        return s
    }

    /// The tools worth showing the model for this subject: what applies to it, plus what applies to
    /// what those make (one hop), plus text tools when something yields text; best matches first.
    static func candidates(for subject: ToolSubjectInfo, request: String, limit: Int = 14) -> [IrisTool] {
        let first = tools.filter { $0.accepts.applies(to: subject) }
        let kinds = Set(subject.kinds)
        var next = Set<String>()
        for t in first {
            let made = outputKinds(t, from: kinds)
            for u in tools where !next.contains(u.id) {
                if (yields(t) == .text && u.accepts.text) || !made.isDisjoint(with: u.accepts.kinds) { next.insert(u.id) }
            }
        }
        let firstIds = Set(first.map(\.id))
        let w = words(request)
        // "Compress" means smaller, not an archive (B-148): zip only when the words say so.
        let wantsArchive = w.contains { ["zip", "archive", "zipped", "bundle"].contains($0) }
        let pool = tools.filter { (firstIds.contains($0.id) || next.contains($0.id)) && ($0.id != FileTools.zip.id || wantsArchive) }
        let ranked = pool.map { ($0, score($0, w) * 2 + (firstIds.contains($0.id) ? 1 : 0)) }
            .sorted { $0.1 > $1.1 }
        // Everything that matches a word, then the rest up to the limit.
        let matched = ranked.filter { $0.1 > 1 }.map(\.0)
        let rest = ranked.filter { $0.1 <= 1 }.map(\.0)
        return Array((matched + rest).prefix(max(limit, matched.count)))
    }

    /// "2 PDFs · 1 image" for prompts (kinds and counts only: never names or contents).
    static func describe(_ subject: ToolSubjectInfo) -> String {
        var parts: [String] = []
        let counts = Dictionary(grouping: subject.kinds, by: { $0 }).mapValues(\.count)
        for k in ToolFileKind.allCases { if let n = counts[k] { parts.append("\(n) \(k.label(n))") } }
        if subject.text != nil { parts.append("some text") }
        if !subject.links.isEmpty { parts.append("\(subject.links.count) link\(subject.links.count == 1 ? "" : "s")") }
        return parts.isEmpty ? "nothing" : parts.joined(separator: ", ")
    }
}

extension ToolFileKind {
    func label(_ n: Int) -> String {
        let one: String = switch self {
        case .image: "image"
        case .raw: "RAW photo"
        case .video: "video"
        case .audio: "audio file"
        case .pdf: "PDF"
        case .document: "document"
        case .archive: "archive"
        case .folder: "folder"
        case .other: "file"
        }
        return n == 1 ? one : one + "s"
    }
}
