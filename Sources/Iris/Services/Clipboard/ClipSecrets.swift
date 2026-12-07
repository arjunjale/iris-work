import Foundation

/// What the history does with a copy that looks like a secret (Settings › Clipboard › Privacy,
/// `clipboard.secrets`; DECISIONS I-125). Default: skip — the copy works as usual, Iris just
/// doesn't keep it.
enum ClipSecretPolicy: String, CaseIterable, Identifiable, Sendable {
    /// Never stored (default).
    case skip
    /// Stored (0600, like every clip) but shown as `•••• abcd` until revealed, and left out of
    /// search and the paste stack's previews.
    case masked
    /// Treated like any other copy.
    case keep
    var id: String { rawValue }

    var title: String {
        switch self {
        case .skip: "Don't keep them"
        case .masked: "Keep them hidden"
        case .keep: "Keep them like any copy"
        }
    }
}

/// Likely secrets in copied text (pure, tested: ClipboardPlusTests). Conservative: vendor
/// token shapes, private-key blocks, JWTs, `key = value` assignments with a long value, and a
/// lone long random-looking token. Hashes, UUIDs, words, URLs and Base64 that decodes to
/// readable text don't count.
enum ClipSecrets {
    struct Finding: Equatable, Sendable {
        /// "GitHub token", "Private key"…
        let kind: String
    }

    // Compiled once.
    private static let patterns: [(String, NSRegularExpression)] = [
        ("Private key", #"-----BEGIN (?:RSA |EC |DSA |OPENSSH |PGP |ENCRYPTED )?PRIVATE KEY(?: BLOCK)?-----"#),
        ("AWS access key", #"\b(?:AKIA|ASIA)[0-9A-Z]{16}\b"#),
        ("GitHub token", #"\b(?:gh[pousr]_[A-Za-z0-9]{36,}|github_pat_[A-Za-z0-9_]{60,})\b"#),
        ("GitLab token", #"\bglpat-[A-Za-z0-9_\-]{20,}\b"#),
        ("Slack token", #"\bxox[abposr]-[A-Za-z0-9\-]{10,}"#),
        ("Slack webhook", #"hooks\.slack\.com/services/T[A-Z0-9]+/B[A-Z0-9]+/[A-Za-z0-9]{20,}"#),
        ("Stripe key", #"\b(?:sk|rk)_(?:live|test)_[A-Za-z0-9]{20,}\b"#),
        ("Google API key", #"\bAIza[0-9A-Za-z\-_]{35}\b"#),
        ("Anthropic key", #"\bsk-ant-[A-Za-z0-9_\-]{20,}"#),
        ("OpenAI key", #"\bsk-(?:proj-|svcacct-)?[A-Za-z0-9_\-]{32,}"#),
        ("npm token", #"\bnpm_[A-Za-z0-9]{36}\b"#),
        ("Twilio key", #"\bSK[0-9a-f]{32}\b"#),
        ("SendGrid key", #"\bSG\.[A-Za-z0-9_\-]{16,}\.[A-Za-z0-9_\-]{16,}"#),
        ("JSON Web Token", #"\beyJ[A-Za-z0-9_\-]{8,}\.eyJ[A-Za-z0-9_\-]{8,}\.[A-Za-z0-9_\-]{8,}"#),
        ("Password in a URL", #"[a-z][a-z0-9+.\-]*://[^\s/:@]+:[^\s/@]{6,}@"#),
        ("Secret assignment",
         #"(?i)\b(?:api[_\-]?key|secret(?:[_\-]?key)?|access[_\-]?token|auth[_\-]?token|client[_\-]?secret|password|passwd|private[_\-]?key|bearer)\b["']?\s*[:=]\s*["']?[A-Za-z0-9/+_\-.~]{12,}"#),
        ("Bearer token", #"(?i)\bauthorization:\s*bearer\s+[A-Za-z0-9_\-.~+/=]{20,}"#),
    ].compactMap { name, p in (try? NSRegularExpression(pattern: p)).map { (name, $0) } }

    /// The first likely secret in `s`, or nil.
    static func detect(_ s: String) -> Finding? {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.count >= 16, t.count <= 100_000 else { return nil }
        let range = NSRange(location: 0, length: (t as NSString).length)
        for (name, re) in patterns where re.firstMatch(in: t, range: range) != nil { return Finding(kind: name) }
        if looksLikeRandomToken(t) { return Finding(kind: "Token") }
        return nil
    }

    /// One word, 32–512 characters of token alphabet, upper + lower + digits, high entropy, and
    /// not Base64 of readable text. Hex hashes (16 symbols, ≤ 4 bits) and UUIDs fall short.
    static func looksLikeRandomToken(_ t: String) -> Bool {
        guard t.count >= 32, t.count <= 512, !t.contains(where: \.isWhitespace), !t.contains("://") else { return false }
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/_-=.~")
        guard t.unicodeScalars.allSatisfy(allowed.contains) else { return false }
        guard t.contains(where: \.isUppercase), t.contains(where: \.isLowercase), t.contains(where: \.isNumber) else { return false }
        // A dotted name (com.example.thing), a path or a version isn't a token.
        if t.split(separator: ".").count > 2 || t.hasPrefix("/") { return false }
        guard entropy(t) >= 4.5 else { return false }
        if ClipTransform.base64Decode.apply(t) != nil { return false } // Base64 of readable text
        return true
    }

    /// Shannon entropy in bits per character.
    static func entropy(_ s: String) -> Double {
        var counts: [Character: Int] = [:]
        for c in s { counts[c, default: 0] += 1 }
        let n = Double(s.count)
        return counts.values.reduce(0) { acc, c in
            let p = Double(c) / n
            return acc - p * log2(p)
        }
    }

    /// What the list shows for a hidden clip: the kind and the last four characters.
    static func masked(_ s: String, kind: String) -> String {
        let tail = s.trimmingCharacters(in: .whitespacesAndNewlines).suffix(4)
        return "\(kind) •••• \(tail)"
    }
}
