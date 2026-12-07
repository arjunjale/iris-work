import Foundation

// The Clipboard page's pure rules (ui3, DECISIONS I-32): ordering, search and filters,
// what a text clip "is" (code, colours, a link's domain), counts, and the quick
// transforms. No AppKit, no state: all tested (ClipboardPageTests).

/// What the page lists: pinned clips first (newest pin first), then the rest, newest first.
enum ClipList {
    static func ordered(_ history: [ClipItem]) -> [ClipItem] {
        let pinned = history.filter(\.isPinned).sorted { ($0.pinnedAt ?? .distantPast) > ($1.pinnedAt ?? .distantPast) }
        return pinned + history.filter { !$0.isPinned }
    }
}

/// The filter chips above the list.
enum ClipFilter: String, CaseIterable, Identifiable, Sendable {
    case all, pinned, text, links, images, files, code, colors
    var id: String { rawValue }
    var title: String {
        switch self {
        case .all: "All"
        case .pinned: "Pinned"
        case .text: "Text"
        case .links: "Links"
        case .images: "Images"
        case .files: "Files"
        case .code: "Code"
        case .colors: "Colors"
        }
    }

    /// `text`: the clip's full text (text-like kinds), for code / colour detection.
    func admits(_ item: ClipItem, text: String?) -> Bool {
        switch self {
        case .all: true
        case .pinned: item.isPinned
        case .text: item.kind == .text || item.kind == .address
        case .links: item.kind == .link || item.kind == .magnet || item.kind == .videoPage
        case .images: item.kind == .image
        case .files: item.kind == .file
        case .code: item.kind == .text && ClipDetect.looksLikeCode(text ?? item.preview)
        case .colors: (item.kind == .text || item.kind == .address) && !ClipDetect.colors(in: text ?? item.preview).isEmpty
        }
    }
}

enum ClipSearch {
    /// Every word of the query appears somewhere in the clip (its text, preview, the app it
    /// came from, its kind); case and accents don't matter. An empty query matches all.
    static func matches(_ query: String, item: ClipItem, text: String?) -> Bool {
        let words = query.split(whereSeparator: \.isWhitespace)
        guard !words.isEmpty else { return true }
        let hay = [String((text ?? "").prefix(50_000)), item.preview, item.sourceApp ?? "", ClipDetect.kindLabel(item.kind)]
            .joined(separator: "\n")
        return words.allSatisfy { hay.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
    }

    /// The page's list: ordered (pins first), filtered by the chip, then by the query.
    static func visible(_ history: [ClipItem], query: String, filter: ClipFilter, text: (UUID) -> String?) -> [ClipItem] {
        ClipList.ordered(history).filter { item in
            let t = text(item.id)
            return filter.admits(item, text: t) && matches(query, item: item, text: t)
        }
    }
}

/// A colour found in a clip's text (#RGB, #RRGGBB, #RRGGBBAA, rgb()/rgba()).
struct ClipColor: Hashable, Sendable {
    let text: String
    let red: Double, green: Double, blue: Double, alpha: Double
    /// Upper-case #RRGGBB (what a swatch's click copies).
    var hex: String { String(format: "#%02X%02X%02X", Int((red * 255).rounded()), Int((green * 255).rounded()), Int((blue * 255).rounded())) }
}

enum ClipDetect {
    static func kindLabel(_ k: ClipItem.Kind) -> String {
        switch k {
        case .link: "Link"
        case .magnet: "Magnet"
        case .videoPage: "Video"
        case .address: "Address"
        case .text: "Text"
        case .image: "Image"
        case .file: "File"
        }
    }

    // Compiled once (rows and the detail ask for every clip they draw).
    nonisolated(unsafe) private static let hex = try? NSRegularExpression(
        pattern: #"(?<![\w&#])#([0-9A-Fa-f]{8}|[0-9A-Fa-f]{6}|[0-9A-Fa-f]{3})(?![\w])"#)
    nonisolated(unsafe) private static let rgb = try? NSRegularExpression(
        pattern: #"rgba?\(\s*(\d{1,3})\s*,\s*(\d{1,3})\s*,\s*(\d{1,3})\s*(?:,\s*([0-9.]+)\s*)?\)"#, options: .caseInsensitive)

    /// Colours written in the text, in order, without repeats (at most 12).
    static func colors(in s: String) -> [ClipColor] {
        guard s.count <= 20_000, s.contains("#") || s.lowercased().contains("rgb") else { return [] }
        var out: [ClipColor] = []
        let ns = s as NSString
        var found: [(Int, ClipColor)] = []
        for m in hex?.matches(in: s, range: NSRange(location: 0, length: ns.length)) ?? [] {
            let digits = ns.substring(with: m.range(at: 1))
            if let c = parseHex(digits, text: ns.substring(with: m.range)) { found.append((m.range.location, c)) }
        }
        for m in rgb?.matches(in: s, range: NSRange(location: 0, length: ns.length)) ?? [] {
            let v = (1...3).map { Double(ns.substring(with: m.range(at: $0))) ?? 0 }
            guard v.allSatisfy({ $0 <= 255 }) else { continue }
            let a = m.range(at: 4).location == NSNotFound ? 1 : min(1, Double(ns.substring(with: m.range(at: 4))) ?? 1)
            found.append((m.range.location, ClipColor(text: ns.substring(with: m.range), red: v[0] / 255, green: v[1] / 255,
                                                      blue: v[2] / 255, alpha: a)))
        }
        for (_, c) in found.sorted(by: { $0.0 < $1.0 }) where !out.contains(where: { $0.hex == c.hex && $0.alpha == c.alpha }) {
            out.append(c)
            if out.count == 12 { break }
        }
        return out
    }

    private static func parseHex(_ d: String, text: String) -> ClipColor? {
        var digits = d
        if digits.count == 3 { digits = digits.map { "\($0)\($0)" }.joined() }
        guard let v = UInt64(digits, radix: 16) else { return nil }
        if digits.count == 8 {
            return ClipColor(text: text, red: Double((v >> 24) & 0xFF) / 255, green: Double((v >> 16) & 0xFF) / 255,
                             blue: Double((v >> 8) & 0xFF) / 255, alpha: Double(v & 0xFF) / 255)
        }
        return ClipColor(text: text, red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255,
                         blue: Double(v & 0xFF) / 255, alpha: 1)
    }

    /// Code, by a few cheap signals (two are enough): braces, statement semicolons,
    /// operators, keywords starting a line, indented lines, a shell prompt. Prose and
    /// single URLs stay text.
    static func looksLikeCode(_ s: String) -> Bool {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.count >= 6, t.count <= 200_000 else { return false }
        if !t.contains(where: \.isWhitespace), t.contains("://") { return false }
        let lines = t.split(whereSeparator: \.isNewline).map(String.init)
        var score = 0
        if t.contains("{") && t.contains("}") { score += 1 }
        let semis = lines.filter { $0.trimmingCharacters(in: .whitespaces).hasSuffix(";") }.count
        if semis >= 1 && semis * 3 >= lines.count { score += 1 }
        let ops = ["=>", "->", "==", "!=", "&&", "||", ":=", "::", "</", "/>", "+=", "()"]
        if ops.contains(where: t.contains) { score += 1 }
        let keywords = ["func ", "def ", "class ", "struct ", "import ", "from ", "let ", "var ", "const ", "return ",
                        "if (", "for (", "while (", "#include", "package ", "public ", "private ", "fn ", "SELECT ",
                        "select ", "export ", "async ", "await ", "#!/", "$ ", "sudo ", "git ", "@objc", "enum ", "case "]
        let kwLines = lines.filter { line in
            let l = line.trimmingCharacters(in: .whitespaces)
            return keywords.contains { l.hasPrefix($0) }
        }.count
        if kwLines >= 1 { score += 1 }
        if kwLines >= 2 { score += 1 }
        let indented = lines.dropFirst().filter { $0.hasPrefix("    ") || $0.hasPrefix("\t") || $0.hasPrefix("  ") }.count
        if lines.count >= 3, indented * 3 >= lines.count { score += 1 }
        // Prose: mostly words and sentence punctuation.
        let letters = t.unicodeScalars.filter { CharacterSet.letters.contains($0) || $0 == " " }.count
        if Double(letters) / Double(t.unicodeScalars.count) > 0.9, !t.contains("{") { score -= 1 }
        return score >= 2
    }

    /// A link's domain without "www.", for the clean chip (no favicons: nothing is fetched).
    static func domain(of link: String) -> String? {
        guard let host = URL(string: link.trimmingCharacters(in: .whitespacesAndNewlines))?.host(), !host.isEmpty else { return nil }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }
}

/// Counts for a text clip.
struct ClipStats: Equatable, Sendable {
    let words: Int
    let characters: Int
    let lines: Int

    init(_ s: String) {
        characters = s.count
        words = s.split { $0.isWhitespace || $0.isNewline }.count
        lines = s.isEmpty ? 0 : s.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).count
    }

    var summary: String {
        func n(_ v: Int, _ one: String) -> String { "\(v.formatted()) \(one)\(v == 1 ? "" : "s")" }
        return [n(words, "word"), n(characters, "character"), n(lines, "line")].joined(separator: " · ")
    }
}

/// Quick transforms on a text clip. The result becomes a new clip on top (and is copied);
/// the original stays.
enum ClipTransform: String, CaseIterable, Identifiable, Sendable {
    case upper, lower, title, trim, jsonPretty, jsonMinify, urlEncode, urlDecode, base64Encode, base64Decode
    var id: String { rawValue }

    var title: String {
        switch self {
        case .upper: "UPPER"
        case .lower: "lower"
        case .title: "Title Case"
        case .trim: "Trim"
        case .jsonPretty: "Pretty JSON"
        case .jsonMinify: "Minify JSON"
        case .urlEncode: "URL encode"
        case .urlDecode: "URL decode"
        case .base64Encode: "Base64"
        case .base64Decode: "Decode Base64"
        }
    }

    /// The transformed text, or nil when it doesn't apply (invalid JSON / Base64, nothing
    /// to decode) or changes nothing.
    func apply(_ s: String) -> String? {
        let out: String?
        switch self {
        case .upper: out = s.uppercased()
        case .lower: out = s.lowercased()
        case .title: out = s.capitalized
        case .trim:
            out = s.split(separator: "\n", omittingEmptySubsequences: false)
                .map { line in String(line.reversed().drop(while: { $0 == " " || $0 == "\t" || $0 == "\r" }).reversed()) }
                .joined(separator: "\n")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        case .jsonPretty: out = Self.json(s, pretty: true)
        case .jsonMinify: out = Self.json(s, pretty: false)
        case .urlEncode:
            var allowed = CharacterSet.alphanumerics
            allowed.insert(charactersIn: "-._~")
            out = s.addingPercentEncoding(withAllowedCharacters: allowed)
        case .urlDecode:
            guard s.range(of: #"%[0-9A-Fa-f]{2}"#, options: .regularExpression) != nil else { return nil }
            out = s.removingPercentEncoding
        case .base64Encode:
            guard s.utf8.count <= 4 << 20 else { return nil }
            out = Data(s.utf8).base64EncodedString()
        case .base64Decode: out = Self.base64Text(s)
        }
        guard let out, out != s, !out.isEmpty else { return nil }
        return out
    }

    /// The transforms that do something to `s` (the chips under a text clip).
    static func available(for s: String) -> [ClipTransform] {
        guard !s.isEmpty, s.count <= 1_000_000 else { return [] }
        return allCases.filter { $0.apply(s) != nil }
    }

    private static func json(_ s: String, pretty: Bool) -> String? {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = t.first, first == "{" || first == "[", let data = t.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else { return nil }
        var opts: JSONSerialization.WritingOptions = [.withoutEscapingSlashes, .sortedKeys]
        if pretty { opts.insert(.prettyPrinted) }
        guard let out = try? JSONSerialization.data(withJSONObject: obj, options: opts) else { return nil }
        return String(data: out, encoding: .utf8)
    }

    /// Base64 (standard or URL-safe, padding optional) that decodes to readable UTF-8.
    private static func base64Text(_ s: String) -> String? {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.count >= 8, t.count <= 8 << 20,
              t.range(of: #"^[A-Za-z0-9+/_\-]+={0,2}$"#, options: .regularExpression) != nil else { return nil }
        var b = t.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while b.count % 4 != 0 { b += "=" }
        guard let data = Data(base64Encoded: b), let text = String(data: data, encoding: .utf8), !text.isEmpty else { return nil }
        // Readable: no control characters other than whitespace.
        let bad = text.unicodeScalars.filter { CharacterSet.controlCharacters.contains($0) && !CharacterSet.whitespacesAndNewlines.contains($0) }
        return bad.isEmpty ? text : nil
    }
}

/// Merging text clips: in the order they were copied (oldest first), one per line.
enum ClipMerge {
    static func merged(_ items: [(copiedAt: Date, text: String)]) -> String? {
        let texts = items.sorted { $0.copiedAt < $1.copiedAt }.map(\.text).filter { !$0.isEmpty }
        return texts.count >= 2 ? texts.joined(separator: "\n") : nil
    }
}

/// What each clip "is", worked out once per clip (a clip's content never changes): the list
/// rows, the filters and the detail pane ask on every redraw.
@MainActor
final class ClipAnalysis {
    static let shared = ClipAnalysis()
    struct Info { let code: Bool; let colors: [ClipColor] }
    private var info: [UUID: Info] = [:]
    private var transforms: [UUID: [ClipTransform]] = [:]

    func info(_ item: ClipItem, text: String?) -> Info {
        if let i = info[item.id] { return i }
        let t = text ?? item.preview
        let i = Info(code: item.kind == .text && ClipDetect.looksLikeCode(t),
                     colors: (item.kind == .text || item.kind == .address) ? ClipDetect.colors(in: t) : [])
        if info.count > 2000 { info.removeAll() }
        info[item.id] = i
        return i
    }

    func transforms(_ item: ClipItem, text: String) -> [ClipTransform] {
        if let t = transforms[item.id] { return t }
        let t = ClipTransform.available(for: text)
        if transforms.count > 500 { transforms.removeAll() }
        transforms[item.id] = t
        return t
    }
}

extension ClipSearch {
    /// The page's list for a watcher: history (or one pinboard's clips), the chip, the query —
    /// searching a link's page title and an image's text too (I-123), never a hidden secret (I-125).
    @MainActor static func visible(_ w: ClipboardWatcher, query: String, filter: ClipFilter, board: UUID?) -> [ClipItem] {
        _ = w.indexVersion // re-run when an image's text arrives
        var base = w.history
        if let board, let b = w.boards.board(board) {
            let on = Set(b.clips)
            base = base.filter { on.contains($0.id) }
        }
        return visible(base, query: query, filter: filter) { w.searchText(of: $0) }
    }
}
