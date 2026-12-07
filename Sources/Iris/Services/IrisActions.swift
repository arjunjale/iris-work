import AppKit
import Foundation
import Observation

/// The one place a drop (island target, sidebar row, droplet) becomes work. Work edition:
/// local targets only.
///
/// | Target   | Does                                                           | Undo (10 s)          |
/// |----------|----------------------------------------------------------------|----------------------|
/// | shelf    | ShelfStore.add (references, never copies: I-26)                | remove the items     |
/// | convert  | a QuickConvert / the kind's default, run by ToolEngine → Shelf (I-100) | cancel the job(s) |
@MainActor @Observable
final class IrisActions {
    /// The latest result (the island shows it with Undo while `undoUntil` is ahead).
    private(set) var latest: ActionResult?
    /// Added (island v2): the last few results, newest first (the Drop page lists them).
    private(set) var recent: [ActionResult] = []

    /// Wired by IrisServices.
    @ObservationIgnored var shelf: ShelfStore?
    @ObservationIgnored var transfers: TransferQueue?
    /// Conversions run through the Tools engine (one vocabulary, I-100).
    @ObservationIgnored var tools: @MainActor () -> ToolEngine = { ToolEngine.shared }
    @ObservationIgnored var actionPrefs: @MainActor () -> ActionPrefs = { ActionPrefs.shared }
    /// Failures are logged here (long conversions are logged by TransferQueue when they finish).
    @ObservationIgnored var outcomes: OutcomeLog?
    @ObservationIgnored var openURL: (URL) -> Void = { NSWorkspace.shared.open($0) }
    @ObservationIgnored var copyToClipboard: (String) -> Void = { IrisPasteboard.copy($0) }
    @ObservationIgnored var undoWindow: TimeInterval = 10
    @ObservationIgnored private var undos: [UUID: @MainActor () async -> Void] = [:]
    @ObservationIgnored private var undoDeadlines: [UUID: Date] = [:]

    /// - Parameter convert: for `.convert`, which quick convert (nil = each kind's default, what
    ///   ⌥ does on the droplet). Always on this Mac (⌥ means Convert everywhere, I-102).
    /// - Parameter announce: false for instant actions and watched folders (I-46/I-47): the
    ///   result isn't `latest` (no result notice; the droplet / Outcomes show it instead).
    @discardableResult
    func perform(_ payload: DropPayload, on target: DropTarget,
                 convert: QuickConvert? = nil, announce: Bool = true) async -> ActionResult {
        expireUndos()
        var result: ActionResult
        var undo: (@MainActor () async -> Void)?
        do {
            (result, undo) = try await route(payload, target, convert: convert)
        } catch {
            result = ActionResult(id: UUID(), title: "\(target.label) didn't work", detail: PlainError.describe(error),
                                  symbol: "exclamationmark.triangle.fill", failed: true)
        }
        finish(&result, undo: undo, target: target, announce: announce)
        return result
    }

    private func finish(_ result: inout ActionResult, undo: (@MainActor () async -> Void)?, target: DropTarget,
                        announce: Bool = true) {
        if let undo {
            result.undoUntil = .now.addingTimeInterval(undoWindow)
            undos[result.id] = undo
            undoDeadlines[result.id] = result.undoUntil
        }
        logOutcome(result, target: target)
        if announce { latest = result }
        recent.insert(result, at: 0)
        if recent.count > 6 { recent.removeLast(recent.count - 6) }
    }

    /// Failures of any target are worth a look later. Long jobs log themselves when they finish.
    private func logOutcome(_ r: ActionResult, target: DropTarget) {
        guard let outcomes else { return }
        let kind: Outcome.Kind = target == .convert ? .convert : .other
        guard r.failed else { return }
        outcomes.record(Outcome(id: UUID(), key: r.id.uuidString, kind: kind, state: r.failed ? .failed : .done,
                                title: r.title, detail: r.detail, path: nil, link: r.link, transferId: nil, at: .now))
    }

    func undo(_ id: UUID) async {
        defer { if latest?.id == id { latest = nil } }
        guard let deadline = undoDeadlines[id], deadline > .now, let action = undos.removeValue(forKey: id) else { return }
        undoDeadlines[id] = nil
        outcomes?.remove(key: id.uuidString)
        recent.removeAll { $0.id == id }
        await action()
    }

    /// Added: clears the island's result (dismiss).
    func dismiss() { latest = nil }

    /// Shows a finished result as the island's notice.
    func announce(_ r: ActionResult) { latest = r; recent.insert(r, at: 0); if recent.count > 6 { recent.removeLast(recent.count - 6) } }

    // MARK: - Routing

    private typealias Routed = (ActionResult, (@MainActor () async -> Void)?)

    private func route(_ payload: DropPayload, _ target: DropTarget, convert quick: QuickConvert?) async throws -> Routed {
        switch target {
        case .shelf: return try shelve(payload, group: nil, title: nil)
        case .convert: return try convert(payload, quick: quick)
        }
    }

    private func result(_ title: String, _ detail: String? = nil, _ target: DropTarget, link: String? = nil) -> ActionResult {
        ActionResult(id: UUID(), title: title, detail: detail, symbol: target.symbol, link: link)
    }

    private func shelve(_ payload: DropPayload, group: String?, title: String?) throws -> Routed {
        guard let shelf else { throw ActionError.unavailable }
        guard !payload.isEmpty else { throw ActionError.nothing("Nothing to keep") }
        let added = shelf.add(payload, group: group)
        let ids = added.map(\.id)
        let t = title ?? (added.count == 1 ? "On the Shelf" : "\(added.count) items on the Shelf")
        return (result(t, added.first?.title, .shelf), { [weak shelf] in ids.forEach { shelf?.remove($0) } })
    }

    /// Which preset converts which files: the chosen quick convert for all of them, or each
    /// kind's default (ActionPrefs). Pure: tested.
    static func convertGroups(_ files: [URL], quick: QuickConvert?, prefs: ActionPrefs) -> [(ToolPreset, [URL])] {
        if let preset = quick?.preset { return [(preset, files)] }
        let subject = ToolSubjectInfo(files: files)
        var groups: [(ToolPreset, [URL])] = []
        for (url, kind) in Swift.zip(subject.files, subject.kinds) {
            guard let p = prefs.convertPreset(for: kind) else { continue }
            if let i = groups.firstIndex(where: { $0.0 == p }) { groups[i].1.append(url) } else { groups.append((p, [url])) }
        }
        return groups
    }

    private func convert(_ payload: DropPayload, quick: QuickConvert?) throws -> Routed {
        guard !payload.fileURLs.isEmpty else { throw ActionError.nothing("Drop files to convert them") }
        let files = payload.fileURLs
        let groups = Self.convertGroups(files, quick: quick, prefs: actionPrefs())
        let engine = tools()
        var jobs: [ToolJob] = []
        var names: [String] = []
        for (preset, group) in groups {
            guard let tool = preset.tool else { continue }
            let subject = ToolSubjectInfo(files: group)
            guard tool.accepts.applies(to: subject) else { continue }
            let values = preset.resolvedValues(for: tool)
            names.append(tool.title)
            jobs.append(engine.run(tool, on: subject, values: values, remember: false, toShelf: true))
        }
        guard !jobs.isEmpty else {
            throw ActionError.nothing(quick.map { "\($0.label) can't use these files. Try the Tools page." }
                                      ?? "Nothing here has a quick conversion. Try the Tools page.")
        }
        // Short jobs never get a Transfers row (which logs its own outcome): log them here.
        let log = outcomes
        Task { @MainActor in
            for job in jobs {
                await job.task?.value
                guard job.rowId == nil, job.state == .done || job.state == .failed else { continue }
                let made = job.outputs.map(\.url)
                log?.record(Outcome(id: UUID(), key: "convert-\(job.id.uuidString)", kind: .convert,
                                    state: job.state == .done ? .done : .failed, title: job.title,
                                    detail: job.state == .done ? (made.count == 1 ? made[0].lastPathComponent : "\(made.count) files on the Shelf")
                                                               : job.error,
                                    path: made.first?.path, link: nil, transferId: nil, at: .now))
            }
        }
        let what = files.count == 1 ? files[0].lastPathComponent : "\(files.count) files"
        let name = quick?.preset == nil ? (names.count == 1 ? names[0] : "Convert") : (quick?.label ?? "Convert")
        return (result("\(name) · \(what)", "On this Mac · lands on the Shelf", .convert),
                { for j in jobs { engine.cancel(j) } })
    }

    // MARK: - Helpers

    private func expireUndos() {
        let now = Date.now
        for (id, d) in undoDeadlines where d <= now {
            undoDeadlines[id] = nil
            undos[id] = nil
        }
    }

    enum ActionError: LocalizedError {
        case unavailable
        case nothing(String)
        var errorDescription: String? {
            switch self {
            case .unavailable: "Iris isn't ready yet."
            case .nothing(let m): m
            }
        }
    }
}
