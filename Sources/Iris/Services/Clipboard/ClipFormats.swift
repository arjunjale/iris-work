import AppKit
import Foundation

/// "Paste as…" / "Copy as…" (DECISIONS I-124). Pure: tested.
enum ClipPasteAs: String, CaseIterable, Identifiable, Sendable {
    /// The text without its formatting.
    case plain
    /// `[title](url)` — the page title the browser put on the clipboard, else the domain.
    case markdownLink
    /// Every line prefixed with `> ` (a reply / Markdown quote).
    case quoted
    /// `hello-world`: lower case, ASCII, words joined by hyphens.
    case slug
    /// The text as the inside of a JSON string (quotes, backslashes, control characters escaped).
    case jsonEscaped
    var id: String { rawValue }

    var title: String {
        switch self {
        case .plain: "Plain Text"
        case .markdownLink: "Markdown Link"
        case .quoted: "Quoted"
        case .slug: "Slug"
        case .jsonEscaped: "JSON-Escaped"
        }
    }

    var symbol: String {
        switch self {
        case .plain: "textformat"
        case .markdownLink: "link.badge.plus"
        case .quoted: "text.quote"
        case .slug: "minus"
        case .jsonEscaped: "curlybraces"
        }
    }

    /// The text to paste; nil when it doesn't apply (a Markdown link needs a link).
    func apply(_ s: String, title: String? = nil) -> String? {
        switch self {
        case .plain: return s
        case .markdownLink:
            let url = s.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !url.contains(where: \.isWhitespace), let u = URL(string: url), u.scheme != nil else { return nil }
            let label = (title?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
                ?? ClipDetect.domain(of: url) ?? url
            let escaped = label.replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "[", with: "\\[").replacingOccurrences(of: "]", with: "\\]")
            let target = url.replacingOccurrences(of: "(", with: "%28").replacingOccurrences(of: ")", with: "%29")
            return "[\(escaped)](\(target))"
        case .quoted:
            return s.split(separator: "\n", omittingEmptySubsequences: false)
                .map { $0.isEmpty ? ">" : "> " + $0 }.joined(separator: "\n")
        case .slug: return Self.slug(s)
        case .jsonEscaped:
            guard let data = try? JSONSerialization.data(withJSONObject: [s], options: [.withoutEscapingSlashes]),
                  let arr = String(data: data, encoding: .utf8), arr.count >= 4 else { return nil }
            return String(arr.dropFirst(2).dropLast(2)) // ["…"] → …
        }
    }

    /// The choices that make sense for a clip (text-like kinds; Markdown link only for a link).
    static func available(for kind: ClipItem.Kind) -> [ClipPasteAs] {
        switch kind {
        case .link, .videoPage: allCases
        case .magnet: [.plain, .quoted, .jsonEscaped]
        case .text, .address: allCases.filter { $0 != .markdownLink }
        case .image, .file: []
        }
    }

    static func slug(_ s: String) -> String? {
        let folded = s.folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .lowercased()
        var out = ""
        var dash = false
        for u in folded.unicodeScalars {
            if (u >= "a" && u <= "z") || (u >= "0" && u <= "9") {
                out.unicodeScalars.append(u)
                dash = false
            } else if !out.isEmpty, !dash {
                out.append("-")
                dash = true
            }
            if out.count >= 120 { break }
        }
        while out.hasSuffix("-") { out.removeLast() }
        return out.isEmpty ? nil : out
    }
}

/// The page title a browser puts next to a copied link (Safari's `WebURLsWithTitlesPboardType`,
/// `public.url-name`, or a lone `<a>` in the HTML). Nothing is fetched (I-32): only what came with
/// the copy.
enum ClipLinkTitle {
    static func from(_ pb: NSPasteboard, link: String) -> String? {
        let types = Set((pb.types ?? []).map(\.rawValue))
        if types.contains("public.url-name"), let t = pb.string(forType: .init("public.url-name")) { return clean(t) }
        if types.contains("WebURLsWithTitlesPboardType"),
           let list = pb.propertyList(forType: .init("WebURLsWithTitlesPboardType")) as? [[String]],
           list.count == 2, let title = list[1].first { return clean(title) }
        if let html = pb.string(forType: .html) { return fromHTML(html, link: link) }
        return nil
    }

    /// A single anchor whose href is the link: its text.
    static func fromHTML(_ html: String, link: String) -> String? {
        guard html.count < 20_000,
              let re = try? NSRegularExpression(pattern: #"<a\s[^>]*href\s*=\s*["']([^"']+)["'][^>]*>(.*?)</a>"#, options: [.caseInsensitive, .dotMatchesLineSeparators])
        else { return nil }
        let ns = html as NSString
        let matches = re.matches(in: html, range: NSRange(location: 0, length: ns.length))
        guard matches.count == 1, let m = matches.first else { return nil }
        let href = ns.substring(with: m.range(at: 1)).replacingOccurrences(of: "&amp;", with: "&")
        guard href == link.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
        let inner = ns.substring(with: m.range(at: 2)).replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
        return clean(decodeEntities(inner))
    }

    private static func decodeEntities(_ s: String) -> String {
        [("&amp;", "&"), ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&nbsp;", " ")]
            .reduce(s) { $0.replacingOccurrences(of: $1.0, with: $1.1) }
    }

    static func clean(_ t: String) -> String? {
        let one = t.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        guard !one.isEmpty, one.count <= 300, !one.hasPrefix("http://"), !one.hasPrefix("https://") else { return nil }
        return one
    }
}
