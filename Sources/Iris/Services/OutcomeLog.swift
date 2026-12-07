import Foundation
import Observation

/// One thing Iris did for the owner, kept for review in the sidebar's Outcomes
/// (DECISIONS I-18): a conversion (show it on the Shelf), a move, an action that failed.
struct Outcome: Identifiable, Hashable, Codable, Sendable {
    enum Kind: String, Hashable, Codable, Sendable { case convert, other }
    enum State: String, Hashable, Codable, Sendable { case done, failed }

    let id: UUID
    /// Dedupe key: the job row id (`cv-…`) or the action result id.
    var key: String
    var kind: Kind
    var state: State
    var title: String
    var detail: String?
    /// A local path (convert outputs, moved files).
    var path: String?
    var link: String?
    /// The job row to retry (failed conversions).
    var transferId: String?
    var at: Date
    /// Recorded in demo mode (synthetic). Unused in the work edition (kept so the
    /// record shape matches the upstream one).
    var demo: Bool? = nil

    var symbol: String {
        if state == .failed { return "exclamationmark.circle.fill" }
        switch kind {
        case .convert: return "wand.and.stars"
        case .other: return "checkmark.circle.fill"
        }
    }

    var canRetry: Bool { state == .failed && transferId != nil }
    var showsOnShelf: Bool { kind == .convert && state == .done }

    /// A finished transfer row → its outcome (nil for cancelled / still active).
    static func from(_ t: Transfer, at: Date = .now) -> Outcome? {
        let state: State
        switch t.state {
        case .done: state = .done
        case .failed: state = .failed
        default: return nil
        }
        let kind: Kind = .convert
        let verb: String = state == .done ? "Converted" : "Conversion failed"
        var detail: String?
        if state == .failed { detail = t.detail.isEmpty ? nil : t.detail }
        else if let d = t.destination { detail = d }
        return Outcome(id: UUID(), key: t.id, kind: kind, state: state, title: "\(verb) \(t.title)", detail: detail,
                       path: t.resultPath, link: t.link, transferId: state == .failed ? t.id : nil, at: at)
    }
}

/// The outcome history, newest first, persisted through `IrisPersistence` (key
/// `outcomes`; the JSON store writes `~/Library/Application Support/Iris/outcomes.json`,
/// 0600). Capped at 300.
@MainActor @Observable
final class OutcomeLog {
    private(set) var items: [Outcome] = []
    @ObservationIgnored let persistence: IrisPersistence?
    @ObservationIgnored var limit = 300
    /// Whether what's recorded now is synthetic (IrisServices: Settings › Demo mode).
    @ObservationIgnored var isDemo: () -> Bool = { false }

    /// What the sidebar shows: the current mode's outcomes only.
    var visible: [Outcome] {
        let demo = isDemo()
        return items.filter { ($0.demo ?? false) == demo }
    }

    static let storageKey = "outcomes"

    /// `persistence: nil` = memory only (tests, snapshots).
    init(persistence: IrisPersistence? = IrisStorage.current) {
        self.persistence = persistence
        load()
    }

    /// A JSON file at `fileURL` (tests); nil = memory only.
    convenience init(fileURL: URL?) {
        self.init(persistence: fileURL.map { JSONFilePersistence(directory: $0.deletingLastPathComponent(),
                                                                  fileNames: [Self.storageKey: $0.lastPathComponent]) })
    }

    /// Adds one at the top. The same key replaces the older entry (a retried download
    /// that now finished replaces its failure).
    func record(_ outcome: Outcome) {
        var outcome = outcome
        if isDemo() { outcome.demo = true }
        items.removeAll { $0.key == outcome.key }
        items.insert(outcome, at: 0)
        if items.count > limit { items.removeLast(items.count - limit) }
        save()
    }

    func record(transfer t: Transfer) {
        guard let o = Outcome.from(t) else { return }
        record(o)
    }

    func remove(_ id: UUID) {
        items.removeAll { $0.id == id }
        save()
    }

    /// Removes the outcome recorded under `key` (an undone share).
    func remove(key: String) {
        guard items.contains(where: { $0.key == key }) else { return }
        items.removeAll { $0.key == key }
        save()
    }

    /// Clears what's showing (the current mode's outcomes); returns them for Undo.
    @discardableResult
    func clear() -> [Outcome] {
        let demo = isDemo()
        let removed = items.filter { ($0.demo ?? false) == demo }
        items.removeAll { ($0.demo ?? false) == demo }
        save()
        return removed
    }

    /// Undo of `clear()`: puts them back (newest first, nothing recorded since is lost).
    func restore(_ outcomes: [Outcome]) {
        let keys = Set(items.map(\.key))
        items = (items + outcomes.filter { !keys.contains($0.key) }).sorted { $0.at > $1.at }
        if items.count > limit { items.removeLast(items.count - limit) }
        save()
    }

    /// Demo mode ended: its synthetic outcomes go.
    func purgeDemo() {
        guard items.contains(where: { $0.demo == true }) else { return }
        items.removeAll { $0.demo == true }
        save()
    }

    /// Failures in the last day (the sidebar header's "to act on").
    func failedCount(now: Date = .now) -> Int {
        visible.filter { $0.state == .failed && now.timeIntervalSince($0.at) < 86_400 }.count
    }

    private func load() {
        guard let persistence, let saved = try? persistence.load([Outcome].self, key: Self.storageKey) else { return }
        items = saved.sorted { $0.at > $1.at }
    }

    private func save() {
        guard let persistence else { return }
        do {
            try persistence.save(items, key: Self.storageKey)
        } catch {
            DebugLog.write("outcomes: save failed: \(error.localizedDescription)")
        }
    }
}
