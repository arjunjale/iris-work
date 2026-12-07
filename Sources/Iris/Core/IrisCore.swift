import CryptoKit
import Foundation
import Observation

/// What the island, the sidebar and the services share in the work edition: the
/// settings, which features exist (`Capabilities`), and where stores keep their data
/// (`IrisPersistence`). There is no backend and no network: everything is on this Mac.
///
///     let core = IrisCore.shared
///     if core.capabilities.clipboardHistory { … }
///     try core.persistence.save(items, key: "outcomes")
@MainActor
@Observable
final class IrisCore {
    static let shared = IrisCore(settings: .shared)

    let settings: IrisSettings
    let capabilities: Capabilities
    @ObservationIgnored let persistence: IrisPersistence

    init(settings: IrisSettings, capabilities: Capabilities = .workEdition,
         persistence: IrisPersistence = IrisStorage.current) {
        self.settings = settings
        self.capabilities = capabilities
        self.persistence = persistence
    }

    /// AppDelegate, at launch. Nothing to connect to in this edition.
    func start() {}
}

/// Which features this build has. The UI asks this instead of `#if` so a page, a Settings
/// pane or an action that can't work is never shown (plan §3.1). The work edition is the
/// only value today; keep it a value so tests can flip features.
struct Capabilities: Hashable, Sendable {
    /// The Clipboard page + history. Plan §6: OFF by default at work (owner turns it on
    /// in Settings › Clipboard if the employer's policy allows).
    var clipboardHistory = true
    /// AirDrop from the Shelf / Tools / the ⌃ instant action.
    var airDrop = true
    /// Watched folders (FSEvents rules running local actions).
    var watchedFolders = true

    static let workEdition = Capabilities()
}

// MARK: - JSON

enum IrisJSON {
    static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .custom { decoder in
            let c = try decoder.singleValueContainer()
            if let s = try? c.decode(String.self) {
                if let date = parseDate(s) { return date }
                throw DecodingError.dataCorruptedError(in: c, debugDescription: "not an RFC 3339 date: \(s)")
            }
            return Date(timeIntervalSinceReferenceDate: try c.decode(Double.self))
        }
        return d
    }()

    static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.sortedKeys]
        return e
    }()

    /// RFC 3339 with or without fractional seconds (any precision).
    static func parseDate(_ s: String) -> Date? {
        if let d = try? Date(s, strategy: .iso8601) { return d }
        let fractional = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        if let d = try? fractional.parse(s) { return d }
        if let dot = s.firstIndex(of: "."),
           let end = s[dot...].firstIndex(where: { $0 == "Z" || $0 == "+" || $0 == "-" }) {
            let digits = s[s.index(after: dot)..<end]
            let trimmed = String(s[..<dot]) + "." + String(digits.prefix(3)).padding(toLength: 3, withPad: "0", startingAt: 0) + String(s[end...])
            return try? fractional.parse(trimmed)
        }
        return nil
    }
}

/// Every http(s) or magnet link in a piece of text, in order, once each.
enum LinkScan {
    static func links(in text: String) -> [String] {
        var out: [String] = []
        for token in text.split(whereSeparator: { $0.isWhitespace || $0 == "\"" || $0 == "<" || $0 == ">" }) {
            let t = String(token)
            let lower = t.lowercased()
            guard lower.hasPrefix("https://") || lower.hasPrefix("http://") || lower.hasPrefix("magnet:?") else { continue }
            if !out.contains(t) { out.append(t) }
        }
        return out
    }
}

// MARK: - Hashing (CryptoKit, streamed)

enum FileHash {
    static func hex(_ digest: some Sequence<UInt8>) -> String {
        digest.map { String(format: "%02x", $0) }.joined()
    }

    static func sha256(_ data: Data) -> String { hex(SHA256.hash(data: data)) }

    /// SHA-256 of a whole file, read in 4 MiB pieces off the main actor.
    static func sha256(of url: URL) async throws -> String {
        try await Task.detached(priority: .utility) {
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            var hasher = SHA256()
            while true {
                try Task.checkCancellation()
                guard let piece = try handle.read(upToCount: 4 << 20), !piece.isEmpty else { break }
                hasher.update(data: piece)
            }
            return hex(hasher.finalize())
        }.value
    }
}
