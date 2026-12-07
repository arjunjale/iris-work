import AppKit
import Foundation

// MARK: - Graceful terminate (WP-B; I-87)

/// What may keep Iris from quitting at once.
enum BusyReason: Equatable, Sendable {
    case toolJobs(Int)
    /// Anything another surface registers (e.g. "quick capture sending").
    case other(String)

    var phrase: String {
        switch self {
        case .toolJobs(let n): n == 1 ? "1 tool job" : "\(n) tool jobs"
        case .other(let s): s
        }
    }
}

/// `applicationShouldTerminate`: quit now when nothing's running; otherwise wait (up to
/// `maxWait`) for Tools jobs to finish, with a capsule saying so. Drafts are saved either way
/// and come back after the relaunch. At the deadline, running Tools jobs are cancelled (their
/// temp folders are removed; nothing half-written is left next to the original).
///
/// Other surfaces plug in with one line each:
///
///     TerminationCoordinator.shared.addBusy { jobs.isEmpty ? nil : .other("1 capture sending") }
///     TerminationCoordinator.shared.addDraft("quick-capture", save: { draftData }, restore: { data in … })
@MainActor
final class TerminationCoordinator {
    static let shared = TerminationCoordinator(drafts: DraftStore(url: IrisPaths.support.appendingPathComponent("drafts.json")))

    var maxWait: TimeInterval = 20
    var pollInterval: TimeInterval = 0.25
    /// Commits what's held for undo (UndoCenter.commitAll: a delete) and
    /// returns how many; those sends get `commitGrace` to leave before Iris quits.
    var commitPending: @MainActor () -> Int = { 0 }
    var commitGrace: TimeInterval = 1.5
    /// Shown while waiting ("Quitting after 1 tool job…").
    var onWaiting: @MainActor (String) -> Void = { _ in }
    /// The deadline passed with work still running.
    var onGiveUp: @MainActor () -> Void = {}
    private(set) var isWaiting = false

    let drafts: DraftStore
    private var busy: [@MainActor () -> BusyReason?] = []
    private var draftSavers: [(name: String, save: @MainActor () -> Data?)] = []
    private var draftRestorers: [String: @MainActor (Data) -> Void] = [:]

    init(drafts: DraftStore) { self.drafts = drafts }

    func addBusy(_ reason: @escaping @MainActor () -> BusyReason?) { busy.append(reason) }

    /// `save` returns the draft (nil = nothing unsent). `restore` gets it back once, at the
    /// next launch (`restoreDrafts()`), and the saved copy is removed.
    func addDraft(_ name: String, save: @escaping @MainActor () -> Data?, restore: @escaping @MainActor (Data) -> Void) {
        draftSavers.append((name, save))
        draftRestorers[name] = restore
    }

    func busyReasons() -> [BusyReason] { busy.compactMap { $0() } }

    /// Pure: wait only for work that would be lost or cut (drafts are saved, not waited for).
    nonisolated static func decide(_ reasons: [BusyReason]) -> NSApplication.TerminateReply {
        reasons.isEmpty ? .terminateNow : .terminateLater
    }

    /// "Quitting after 2 tool jobs…"
    nonisolated static func waitingText(_ reasons: [BusyReason]) -> String {
        let p = reasons.map(\.phrase)
        let list = p.count <= 1 ? (p.first ?? "") : p.dropLast().joined(separator: ", ") + " and " + p.last!
        return "Quitting after \(list)…"
    }

    func saveDrafts() {
        var saved: [String: Data] = [:]
        for d in draftSavers { if let data = d.save() { saved[d.name] = data } }
        drafts.write(saved)
        if !saved.isEmpty { DebugLog.write("terminate: saved drafts \(saved.keys.sorted().joined(separator: ", "))") }
    }

    /// Hands every saved draft to its restorer (once) and clears the file. Returns the names.
    @discardableResult
    func restoreDrafts() -> [String] {
        let saved = drafts.read()
        guard !saved.isEmpty else { return [] }
        drafts.write([:])
        var restored: [String] = []
        for (name, data) in saved.sorted(by: { $0.key < $1.key }) {
            guard let r = draftRestorers[name] else { continue }
            r(data)
            restored.append(name)
        }
        if !restored.isEmpty { DebugLog.write("launch: restored drafts \(restored.joined(separator: ", "))") }
        return restored
    }

    /// AppDelegate's `applicationShouldTerminate`. `reply` = `NSApp.reply(toApplicationShouldTerminate:)`.
    func shouldTerminate(reply: @escaping @MainActor (Bool) -> Void) -> NSApplication.TerminateReply {
        saveDrafts()
        if isWaiting { return .terminateLater }
        // Anything held for undo is final now (else e.g. an inbox dismissal is never sent).
        let committed = commitPending()
        let reasons = busyReasons()
        guard Self.decide(reasons) == .terminateLater || committed > 0 else {
            DebugLog.write("terminate: now")
            return .terminateNow
        }
        isWaiting = true
        if !reasons.isEmpty {
            let text = Self.waitingText(reasons)
            DebugLog.write("terminate: later — \(text)")
            onWaiting(text)
        } else {
            DebugLog.write("terminate: later — \(committed) undoable action(s) committed, sending")
        }
        let deadline = Date.now.addingTimeInterval(maxWait)
        let grace = Date.now.addingTimeInterval(committed > 0 ? commitGrace : 0)
        Task { @MainActor in
            while (!self.busyReasons().isEmpty && Date.now < deadline) || Date.now < grace {
                try? await Task.sleep(for: .seconds(self.pollInterval))
            }
            let left = self.busyReasons()
            if !left.isEmpty {
                DebugLog.write("terminate: gave up waiting on \(left.map(\.phrase).joined(separator: ", "))")
                self.onGiveUp()
                try? await Task.sleep(for: .seconds(0.4))
            } else {
                DebugLog.write("terminate: work finished, quitting")
            }
            self.saveDrafts()
            self.isWaiting = false
            reply(true)
        }
        return .terminateLater
    }
}

/// Unsent drafts across a quit: `drafts.json` in Iris's support folder (0600), name → bytes.
struct DraftStore: Sendable {
    let url: URL

    func read() -> [String: Data] {
        guard let data = try? Data(contentsOf: url) else { return [:] }
        return (try? JSONDecoder().decode([String: Data].self, from: data)) ?? [:]
    }

    func write(_ drafts: [String: Data]) {
        let fm = FileManager.default
        if drafts.isEmpty { try? fm.removeItem(at: url); return }
        do {
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(drafts).write(to: url, options: [.atomic])
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        } catch {
            DebugLog.write("drafts: save failed: \(error.localizedDescription)")
        }
    }
}

// MARK: - "Updated to build N"

/// Once per new build: an updated Iris says so once after its relaunch (I-87).
enum UpdateNotice {
    static let lastSeenKey = "lifecycle.lastSeenBuild"

    /// The capsule's text, or nil (first run, same build, or an older one: a rollback or a
    /// local build.sh install, whose CFBundleVersion is 1). Pure: tested.
    static func message(current: String, lastSeen: String?) -> String? {
        guard let lastSeen, let now = Int(current), let before = Int(lastSeen), now > before else { return nil }
        return "Updated to build \(now)"
    }

    /// Reads and records the bundle's build; returns the message to show, if any.
    static func check(defaults: UserDefaults = .standard, bundle: Bundle = .main) -> String? {
        let current = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0"
        let lastSeen = defaults.string(forKey: lastSeenKey)
        defaults.set(current, forKey: lastSeenKey)
        return message(current: current, lastSeen: lastSeen)
    }
}
