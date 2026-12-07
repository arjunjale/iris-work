import Foundation
import Observation

/// A saved text template (DECISIONS I-122). Placeholders:
///   `{clipboard}`            what's on the clipboard now (text)
///   `{date}` `{time}`        today / now in the Mac's format
///   `{date:yyyy-MM-dd}`      any `DateFormatter` pattern
///   `{uuid}`                 a fresh UUID
///   `{cursor}`               where the caret ends after the paste (← presses back to it)
///   `{input:Name}`           asked for inline before pasting (same name = same answer)
/// `{{` and `}}` are literal braces; an unknown `{word}` stays as written.
struct Snippet: Identifiable, Codable, Hashable, Sendable {
    var id = UUID()
    var name: String
    var body: String
    var createdAt = Date.now
    var updatedAt = Date.now
    /// Last pasted (the list puts recently used first).
    var usedAt: Date?
    var useCount = 0
}

enum SnippetExpander {
    struct Context {
        var clipboard: String?
        var now: Date = .now
        var locale: Locale = .current
        var timeZone: TimeZone = .current
        var inputs: [String: String] = [:]
        var uuid: () -> UUID = { UUID() }
    }

    struct Result: Equatable {
        let text: String
        /// Characters after `{cursor}` (how many ← to press after the paste); nil = no cursor.
        let cursorFromEnd: Int?
    }

    private enum Token: Equatable {
        case text(String)
        case placeholder(name: String, arg: String?)
    }

    /// The `{input:Name}` names, in order of first appearance, without repeats.
    static func inputNames(_ body: String) -> [String] {
        var out: [String] = []
        for case .placeholder(let name, let arg?) in tokens(body) where name == "input" {
            let n = arg.trimmingCharacters(in: .whitespaces)
            if !n.isEmpty, !out.contains(n) { out.append(n) }
        }
        return out
    }

    /// Whether the snippet reads the clipboard (the page shows it in the preview).
    static func usesClipboard(_ body: String) -> Bool {
        tokens(body).contains { if case .placeholder("clipboard", _) = $0 { true } else { false } }
    }

    static func expand(_ body: String, _ c: Context) -> Result {
        var out = ""
        var cursorAt: Int?
        for token in tokens(body) {
            switch token {
            case .text(let s): out += s
            case .placeholder(let name, let arg):
                switch name {
                case "clipboard": out += c.clipboard ?? ""
                case "date":
                    out += format(c, pattern: arg, date: .medium, time: .none)
                case "time":
                    out += format(c, pattern: arg, date: .none, time: .short)
                case "uuid": out += c.uuid().uuidString
                case "cursor": if cursorAt == nil { cursorAt = out.count }
                case "input": out += c.inputs[(arg ?? "").trimmingCharacters(in: .whitespaces)] ?? ""
                default: out += "{" + name + (arg.map { ":" + $0 } ?? "") + "}"
                }
            }
        }
        return Result(text: out, cursorFromEnd: cursorAt.map { out.count - $0 })
    }

    private static func format(_ c: Context, pattern: String?, date: DateFormatter.Style, time: DateFormatter.Style) -> String {
        let f = DateFormatter()
        f.locale = c.locale
        f.timeZone = c.timeZone
        if let p = pattern, !p.isEmpty { f.dateFormat = p } else { f.dateStyle = date; f.timeStyle = time }
        return f.string(from: c.now)
    }

    /// Known placeholder names; anything else in braces is plain text.
    static let names: Set<String> = ["clipboard", "date", "time", "uuid", "cursor", "input"]

    private static func tokens(_ body: String) -> [Token] {
        var out: [Token] = []
        var text = ""
        var i = body.startIndex
        while i < body.endIndex {
            let ch = body[i]
            let next = body.index(after: i)
            if ch == "{", next < body.endIndex, body[next] == "{" { text.append("{"); i = body.index(after: next); continue }
            if ch == "}", next < body.endIndex, body[next] == "}" { text.append("}"); i = body.index(after: next); continue }
            if ch == "{", let close = body[next...].firstIndex(of: "}") {
                let inner = String(body[next..<close])
                let parts = inner.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
                let name = parts.first.map { $0.trimmingCharacters(in: .whitespaces).lowercased() } ?? ""
                if names.contains(name), !inner.contains("{"), !inner.contains("\n") {
                    if !text.isEmpty { out.append(.text(text)); text = "" }
                    out.append(.placeholder(name: name, arg: parts.count > 1 ? String(parts[1]) : nil))
                    i = body.index(after: close)
                    continue
                }
            }
            text.append(ch)
            i = next
        }
        if !text.isEmpty { out.append(.text(text)) }
        return out
    }
}

/// The saved snippets (`Clipboard/snippets.json`, 0600). Local only, never exported with
/// the settings.
@MainActor @Observable
final class SnippetStore {
    private(set) var snippets: [Snippet] = []
    @ObservationIgnored let url: URL?

    init(url: URL?) {
        self.url = url
        load()
    }

    /// Recently used first, then newest.
    var ordered: [Snippet] {
        snippets.sorted { ($0.usedAt ?? $0.updatedAt) > ($1.usedAt ?? $1.updatedAt) }
    }

    func snippet(_ id: UUID) -> Snippet? { snippets.first { $0.id == id } }

    @discardableResult
    func add(name: String, body: String) -> Snippet {
        let s = Snippet(name: Self.cleanName(name, body: body), body: body)
        snippets.append(s)
        save()
        return s
    }

    func update(_ id: UUID, name: String? = nil, body: String? = nil) {
        guard let i = snippets.firstIndex(where: { $0.id == id }) else { return }
        if let name { snippets[i].name = Self.cleanName(name, body: body ?? snippets[i].body) }
        if let body { snippets[i].body = body }
        snippets[i].updatedAt = .now
        save()
    }

    func remove(_ id: UUID) -> Snippet? {
        guard let i = snippets.firstIndex(where: { $0.id == id }) else { return nil }
        let s = snippets.remove(at: i)
        save()
        return s
    }

    func restore(_ s: Snippet) {
        guard !snippets.contains(where: { $0.id == s.id }) else { return }
        snippets.append(s)
        save()
    }

    func markUsed(_ id: UUID, at: Date = .now) {
        guard let i = snippets.firstIndex(where: { $0.id == id }) else { return }
        snippets[i].usedAt = at
        snippets[i].useCount += 1
        save()
    }

    /// Name + body search (every word somewhere).
    func matching(_ query: String) -> [Snippet] {
        let words = query.split(whereSeparator: \.isWhitespace)
        guard !words.isEmpty else { return ordered }
        return ordered.filter { s in
            let hay = s.name + "\n" + s.body
            return words.allSatisfy { hay.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
        }
    }

    static func cleanName(_ name: String, body: String) -> String {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !n.isEmpty { return String(n.prefix(80)) }
        let first = body.split(whereSeparator: \.isNewline).first.map(String.init) ?? "Snippet"
        return String(first.trimmingCharacters(in: .whitespaces).prefix(40))
    }

    private struct File: Codable {
        var version = 1
        var snippets: [Snippet]
    }

    private func load() {
        guard let url, let data = try? Data(contentsOf: url), let f = try? JSONDecoder.iris.decode(File.self, from: data) else { return }
        snippets = f.snippets
    }

    private func save() {
        guard let url else { return }
        ClipFiles.write(File(snippets: snippets), to: url)
    }
}

/// Private JSON files next to the history: folder 0700, file 0600, atomic.
enum ClipFiles {
    static func write<T: Encodable>(_ value: T, to url: URL) {
        let fm = FileManager.default
        do {
            let dir = url.deletingLastPathComponent()
            try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try JSONEncoder.iris.encode(value).write(to: url, options: [.atomic])
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        } catch {
            DebugLog.write("clipboard: couldn't save \(url.lastPathComponent): \(error.localizedDescription)")
        }
    }
}
