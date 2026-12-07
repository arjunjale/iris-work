import CoreServices
import Foundation
import Observation

/// Watched folders (DECISIONS I-47). Rules live in ActionPrefs (`automation.rules`); this
/// watches their folders with one FSEvents stream, waits until a matching file is done
/// being written (size + date still for the rule's settle time; partial / temporary names
/// skipped), runs the rule's action once per file (remembered by file identity, so a
/// rename doesn't run it again), and records the result: per rule here (Settings ›
/// Automation) and in the sidebar's Outcomes (ActionRunner, failures too).
///
/// Idle cost: none. No enabled rule (the default) or paused = no stream at all; with
/// rules, the kernel wakes Iris only when something changes in those folders. Iris's own
/// writes are ignored (no loops), and so are files it made.
///
/// The model the Settings pass binds to: `rules`, `add` / `update` / `remove` /
/// `setEnabled`, `paused`, `presets` + `isPresetEnabled` / `setPreset`, `lastRun(for:)`,
/// `runs(for:)`, `history`, `watching`, `pendingCount`.
@Observable @MainActor
final class AutomationEngine {
    static let shared = AutomationEngine()

    /// Newest first, capped (`historyLimit`).
    private(set) var history: [AutomationRun] = []
    /// Folders being watched right now (canonical paths).
    private(set) var watching: [String] = []
    /// Files waiting to settle or to run.
    private(set) var pendingCount = 0

    @ObservationIgnored let prefs: ActionPrefs
    @ObservationIgnored let stateURL: URL?
    /// Runs one rule's action on one file (ActionRunner in the app; a fake in tests).
    @ObservationIgnored var runner: @MainActor (IrisActionSpec, DropPayload, String) async -> ActionRunResult = { spec, payload, label in
        await ActionRunner.shared.run(spec, on: payload, label: label)
    }
    @ObservationIgnored var now: () -> Date = { .now }
    @ObservationIgnored var ignoreOwnWrites = true
    @ObservationIgnored var latency: CFTimeInterval = 0.5
    @ObservationIgnored var historyLimit = 200
    /// Per rule, how many file identities are remembered (oldest forgotten first).
    @ObservationIgnored var processedLimit = 5_000

    @ObservationIgnored private var stream: FolderEventStream?
    @ObservationIgnored private var started = false
    @ObservationIgnored private var tracker = SettleTracker()
    /// Path → the rules waiting on it.
    @ObservationIgnored private var waiting: [String: Set<UUID>] = [:]
    @ObservationIgnored private var checks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var queue: [(UUID, String)] = []
    @ObservationIgnored private var draining = false
    @ObservationIgnored private var processed: [UUID: [String]] = [:]
    @ObservationIgnored private var produced: [String] = []

    /// `stateURL: nil` = memory only (tests).
    init(prefs: ActionPrefs? = nil,
         stateURL: URL? = IrisPaths.support.appendingPathComponent("automation.json")) {
        self.prefs = prefs ?? .shared
        self.stateURL = stateURL
        load()
    }

    // MARK: Rules (CRUD for Settings)

    var rules: [WatchRule] { prefs.rules }

    func rule(_ id: UUID) -> WatchRule? { prefs.rules.first { $0.id == id } }

    func add(_ rule: WatchRule) {
        var r = rule
        if r.enabled { r.since = now() }
        prefs.rules.append(r)
        rulesChanged(scan: r.enabled ? [r.id] : [])
    }

    /// Replaces the rule with the same id (enabling it starts "new files" from now).
    func update(_ rule: WatchRule) {
        guard let i = prefs.rules.firstIndex(where: { $0.id == rule.id }) else { return }
        var r = rule
        let wasEnabled = prefs.rules[i].enabled
        if r.enabled && !wasEnabled { r.since = now() }
        prefs.rules[i] = r
        rulesChanged(scan: r.enabled ? [r.id] : [])
    }

    /// Deletes a rule. Undoable (UndoCenter: the capsule, ⌘Z) with its memory of what it already
    /// ran on, so an undo never re-runs it on old files (I-101).
    func remove(_ id: UUID, undo center: UndoCenter? = .shared) {
        guard let i = prefs.rules.firstIndex(where: { $0.id == id }) else { return }
        let rule = prefs.rules[i]
        let seen = processed[id]
        prefs.rules.removeAll { $0.id == id }
        processed[id] = nil
        for (p, ids) in waiting { waiting[p] = ids.subtracting([id]) }
        rulesChanged(scan: [])
        save()
        center?.register("Deleted the rule “\(rule.name)”", scope: "rules") { [weak self] in
            self?.restore(rule, at: i, processed: seen)
        }
    }

    /// Undo of `remove`: the rule back in its place, as it was (its `since` kept).
    func restore(_ rule: WatchRule, at index: Int, processed seen: [String]?) {
        guard self.rule(rule.id) == nil else { return }
        prefs.rules.insert(rule, at: min(index, prefs.rules.count))
        processed[rule.id] = seen
        rulesChanged(scan: [])
        save()
    }

    func setEnabled(_ id: UUID, _ on: Bool) {
        guard var r = rule(id), r.enabled != on else { return }
        r.enabled = on
        update(r)
    }

    /// The global pause. Resuming starts "new files" from now (what arrived meanwhile is skipped).
    var paused: Bool {
        get { prefs.automationPaused }
        set {
            guard newValue != prefs.automationPaused else { return }
            prefs.automationPaused = newValue
            if newValue {
                cancelPending()
            } else {
                let t = now()
                prefs.rules = prefs.rules.map { var r = $0; if r.enabled { r.since = t }; return r }
            }
            rulesChanged(scan: newValue ? [] : prefs.rules.filter(\.enabled).map(\.id))
            DebugLog.write("automation: \(newValue ? "paused" : "resumed")")
        }
    }

    // MARK: Presets

    var presets: [AutomationPreset] { AutomationPresets.all }

    func isPresetEnabled(_ id: String) -> Bool { prefs.rules.contains { $0.presetId == id && $0.enabled } }

    /// Turns a preset on (adding its rule the first time) or off (the rule stays, disabled).
    func setPreset(_ id: String, enabled: Bool) {
        if let r = prefs.rules.first(where: { $0.presetId == id }) {
            setEnabled(r.id, enabled)
        } else if enabled, let p = AutomationPresets.preset(id) {
            var r = p.makeRule()
            r.enabled = true
            add(r)
        }
    }

    // MARK: Results

    func lastRun(for ruleId: UUID) -> AutomationRun? { history.first { $0.ruleId == ruleId } }

    func runs(for ruleId: UUID, limit: Int = 20) -> [AutomationRun] {
        Array(history.lazy.filter { $0.ruleId == ruleId }.prefix(limit))
    }

    func clearHistory(for ruleId: UUID? = nil) {
        history.removeAll { ruleId == nil || $0.ruleId == ruleId }
        save()
    }

    // MARK: Lifecycle

    func start() {
        guard !started else { return }
        started = true
        rulesChanged(scan: prefs.rules.filter(\.enabled).map(\.id))
    }

    /// The rules were replaced from outside (Settings › Import / Reset): watch what they say now.
    func rulesReloaded() { if started { rulesChanged(scan: []) } }

    func stop() {
        started = false
        stream?.stop()
        stream = nil
        watching = []
        cancelPending()
    }

    private var active: [WatchRule] { paused ? [] : prefs.rules.filter(\.enabled) }

    /// Rebuilds the stream for the enabled rules' folders and scans the given rules' folders
    /// (files that arrived while Iris wasn't running, or everything when "only new" is off).
    private func rulesChanged(scan: [UUID]) {
        guard started else { return }
        var folders: [String] = []
        for r in active {
            let f = FileFacts.canonicalFolder(r.folderURL.path)
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: f, isDirectory: &isDir), isDir.boolValue else { continue }
            if !folders.contains(f) { folders.append(f) }
        }
        if folders != watching || (stream == nil && !folders.isEmpty) {
            stream?.stop()
            stream = nil
            if !folders.isEmpty {
                stream = FolderEventStream(paths: folders, latency: latency, ignoreSelf: ignoreOwnWrites) { [weak self] paths, flags in
                    MainActor.assumeIsolated { self?.events(paths, flags) }
                }
            }
            watching = stream == nil ? [] : folders
            DebugLog.write("automation: watching \(watching.count) folder(s)")
        }
        for id in scan { if let r = rule(id) { self.scan(r) } }
    }

    // MARK: Events

    private func events(_ paths: [String], _ flags: [FSEventStreamEventFlags]) {
        guard !paused else { return }
        var rescanned = false
        for (p, f) in zip(paths, flags) {
            if FolderEventStream.needsRescan(f) {
                if !rescanned { active.forEach(scan) }
                rescanned = true
                continue
            }
            consider(p)
        }
    }

    /// Feeds one path through the rules (FSEvents calls this; so do scans and tests).
    func consider(_ rawPath: String, only ruleId: UUID? = nil) {
        guard !paused else { return }
        let path = FileFacts.canonical(rawPath)
        let name = (path as NSString).lastPathComponent
        guard !PartialFiles.isPartial(name), !isInsidePartial(path) else { return }
        // A symlink is never acted on: a link named "x.stl" that a downloaded archive drops
        // into a watched folder must not upload what it points at (SECURITY.md S-A7).
        guard !FileFacts.isSymlink(path) else { return }
        guard let snap = FileFacts.snapshot(path) else { return }
        let id = FileFacts.identity(path)
        if let id, produced.contains(id) { return }
        var matched: Set<UUID> = []
        for r in active where ruleId == nil || r.id == ruleId {
            guard Self.contains(folder: FileFacts.canonicalFolder(r.folderURL.path), path: path, deep: r.filter.includeSubfolders),
                  r.filter.matches(name: name, isDirectory: snap.isDirectory) else { continue }
            if let id, processed[r.id]?.contains(id) == true { continue }
            if r.onlyNewFiles, let added = FileFacts.addedDate(URL(fileURLWithPath: path)), added < r.since.addingTimeInterval(-1) { continue }
            matched.insert(r.id)
        }
        guard !matched.isEmpty else { return }
        waiting[path, default: []].formUnion(matched)
        _ = tracker.observe(path, snap, now: now(), settle: settle(for: path))
        scheduleCheck(path)
    }

    /// Is `path` in `folder` (directly, or anywhere below when deep)?
    nonisolated static func contains(folder: String, path: String, deep: Bool) -> Bool {
        let parent = (path as NSString).deletingLastPathComponent
        if parent == folder { return true }
        return deep && path.hasPrefix(folder.hasSuffix("/") ? folder : folder + "/")
    }

    /// Inside a `.download` bundle or another partial folder (Safari writes into one).
    private func isInsidePartial(_ path: String) -> Bool {
        (path as NSString).pathComponents.dropLast().contains { PartialFiles.extensions.contains(($0 as NSString).pathExtension.lowercased()) }
    }

    private func settle(for path: String) -> TimeInterval {
        let ids = waiting[path] ?? []
        return prefs.rules.filter { ids.contains($0.id) }.map(\.settleSeconds).max() ?? 2
    }

    private func scan(_ r: WatchRule) {
        let fm = FileManager.default
        let folder = r.folderURL
        var urls: [URL] = []
        if r.filter.includeSubfolders {
            let e = fm.enumerator(at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles, .skipsPackageDescendants])
            while let u = e?.nextObject() as? URL, urls.count < 20_000 { urls.append(u) }
        } else {
            urls = (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        }
        for u in urls { consider(u.path, only: r.id) }
    }

    // MARK: Settling

    private func scheduleCheck(_ path: String) {
        checks[path]?.cancel()
        let wait = settle(for: path)
        checks[path] = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(wait + 0.05))
            guard !Task.isCancelled, let self else { return }
            self.check(path)
        }
        updatePending()
    }

    private func check(_ path: String) {
        checks[path] = nil
        guard !paused, let ids = waiting[path], !ids.isEmpty else {
            waiting[path] = nil; tracker.forget(path); updatePending(); return
        }
        let snap = FileFacts.snapshot(path)
        guard snap != nil else {
            // Gone (moved away or deleted before it settled).
            waiting[path] = nil; tracker.forget(path); updatePending(); return
        }
        if tracker.observe(path, snap, now: now(), settle: settle(for: path)) {
            waiting[path] = nil
            for id in ids { queue.append((id, path)) }
            updatePending()
            drain()
        } else {
            scheduleCheck(path)
        }
    }

    private func cancelPending() {
        checks.values.forEach { $0.cancel() }
        checks = [:]
        waiting = [:]
        queue = []
        tracker.reset()
        updatePending()
    }

    private func updatePending() {
        let n = Set(waiting.filter { !$0.value.isEmpty }.keys).union(queue.map(\.1)).count
        if n != pendingCount { pendingCount = n }
    }

    // MARK: Running (one at a time)

    private func drain() {
        guard !draining else { return }
        draining = true
        Task { @MainActor [weak self] in
            while let self, !self.queue.isEmpty {
                let (ruleId, path) = self.queue.removeFirst()
                self.updatePending()
                await self.runOne(ruleId, path)
            }
            self?.draining = false
        }
    }

    private func runOne(_ ruleId: UUID, _ path: String) async {
        guard !paused, let r = rule(ruleId), r.enabled, let id = FileFacts.identity(path) else { return }
        // Once per file, even if it fails (the failure is in Outcomes; re-adding it is a new file).
        guard processed[ruleId]?.contains(id) != true else { return }
        remember(id, for: ruleId)
        let url = URL(fileURLWithPath: path)
        let result = await runner(r.action, DropPayload.files([url]), r.name)
        for o in result.outputs {
            if let oid = FileFacts.identity(o.path) { produced.append(oid) }
        }
        if produced.count > processedLimit { produced.removeFirst(produced.count - processedLimit) }
        let run = AutomationRun(ruleId: r.id, ruleName: r.name, file: path, ok: result.ok, message: result.caption,
                                outputs: result.outputs.map(\.path), at: now())
        history.insert(run, at: 0)
        if history.count > historyLimit { history.removeLast(history.count - historyLimit) }
        DebugLog.write("automation: \(r.name) ← \(url.lastPathComponent): ok=\(result.ok) \(result.caption)")
        save()
    }

    private func remember(_ id: String, for ruleId: UUID) {
        var list = processed[ruleId] ?? []
        list.append(id)
        if list.count > processedLimit { list.removeFirst(list.count - processedLimit) }
        processed[ruleId] = list
    }

    /// Has this rule handled the file at `path` (tests, Settings)?
    func hasProcessed(_ path: String, rule ruleId: UUID) -> Bool {
        guard let id = FileFacts.identity(FileFacts.canonical(path)) else { return false }
        return processed[ruleId]?.contains(id) == true
    }

    // MARK: State (`automation.json`, 0600)

    private struct State: Codable {
        var processed: [String: [String]] = [:]
        var produced: [String] = []
        var history: [AutomationRun] = []
    }

    private func load() {
        guard let stateURL, let data = try? Data(contentsOf: stateURL),
              let s = try? JSONDecoder.iris.decode(State.self, from: data) else { return }
        for (k, v) in s.processed { if let id = UUID(uuidString: k) { processed[id] = v } }
        produced = s.produced
        history = s.history
    }

    private func save() {
        guard let stateURL else { return }
        let s = State(processed: Dictionary(uniqueKeysWithValues: processed.map { ($0.key.uuidString, $0.value) }),
                      produced: produced, history: history)
        do {
            try FileManager.default.createDirectory(at: stateURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder.iris.encode(s).write(to: stateURL, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: stateURL.path)
        } catch {
            DebugLog.write("automation: save failed: \(error.localizedDescription)")
        }
    }
}
