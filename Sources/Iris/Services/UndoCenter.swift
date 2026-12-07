import Foundation
import Observation

/// The one undo for everything destructive Iris does (DECISIONS I-101): Shelf remove /
/// unstack, Clipboard delete / clear, Outcomes clear, inbox dismiss, watched-folder rule
/// delete, the Tools page's in-place tools (batch rename, new folder). Each action
/// registers how to put itself back; ⌘Z (island and sidebar) undoes the newest, and the
/// surfaces show a compact "Undo" capsule for `capsuleSeconds` after each one.
///
/// - Entries stay undoable by ⌘Z for `keepSeconds` (the capsule is only the reminder).
/// - `scope`: a newer entry in the same scope replaces the older one (the clipboard's
///   history can only undo its last removal).
/// - `commit`: work that runs when the entry can no longer be undone (an inbox dismiss is
///   held back until then, so Undo never has to call the backend twice). Commits also run
///   when a newer entry in the same scope replaces it, and on `commitAll()` (quit).
/// Pure bookkeeping on the main actor; the clock is injectable (tests).
@MainActor @Observable
final class UndoCenter {
    static let shared = UndoCenter()

    struct Entry: Identifiable {
        let id = UUID()
        /// What happened, for the capsule and VoiceOver: "Removed 2 from the Shelf".
        let title: String
        /// Where it happened ("shelf", "clipboard", "outcomes", "inbox", "rules", "tools").
        let scope: String
        let at: Date
        /// After this it can't be undone (its commit runs).
        let until: Date
        fileprivate let undo: @MainActor () -> Void
        fileprivate let commit: (@MainActor () -> Void)?
        /// Committing it sends something (an inbox dismissal); quitting waits for those (B-175).
        var hasCommit: Bool { commit != nil }
    }

    /// Newest last.
    private(set) var entries: [Entry] = []
    /// The capsule shows this one (the newest, for `capsuleSeconds`).
    private(set) var capsule: Entry?
    /// The last thing undone ("Restored 2 to the Shelf"), shown briefly in the capsule.
    private(set) var undoneTitle: String?

    @ObservationIgnored var capsuleSeconds: TimeInterval = 5
    @ObservationIgnored var keepSeconds: TimeInterval = 60
    @ObservationIgnored var now: () -> Date = { .now }
    /// Called with a line for VoiceOver (IrisA11y.announce in the app).
    @ObservationIgnored var announce: (String) -> Void = { IrisA11y.announce($0) }
    @ObservationIgnored private var capsuleWork: DispatchWorkItem?
    @ObservationIgnored private var undoneWork: DispatchWorkItem?

    init() {}

    /// Registers an undoable action; returns its id.
    @discardableResult
    func register(_ title: String, scope: String, keep: TimeInterval? = nil, commit: (@MainActor () -> Void)? = nil,
                  undo: @escaping @MainActor () -> Void) -> UUID {
        expire()
        // Same scope: the older one can no longer be undone (its commit runs now).
        for e in entries where e.scope == scope && Self.exclusiveScopes.contains(scope) { e.commit?() }
        if Self.exclusiveScopes.contains(scope) { entries.removeAll { $0.scope == scope } }
        let t = now()
        let e = Entry(title: title, scope: scope, at: t, until: t.addingTimeInterval(keep ?? keepSeconds), undo: undo, commit: commit)
        entries.append(e)
        if entries.count > Self.maxEntries {
            let old = entries.removeFirst()
            old.commit?()
        }
        showCapsule(e)
        announce("\(title). Command Z undoes.")
        scheduleExpiry(after: keep ?? keepSeconds)
        DebugLog.write("undo: registered \(scope) “\(title)” (\(entries.count) undoable)")
        return e.id
    }

    /// Scopes where only the newest entry can be undone.
    static let exclusiveScopes: Set<String> = ["clipboard"]
    static let maxEntries = 20

    /// ⌘Z: undoes the newest entry still in time (optionally only from `scopes`). False = nothing to undo.
    @discardableResult
    func undoLatest(in scopes: Set<String>? = nil) -> Bool {
        expire()
        guard let i = entries.lastIndex(where: { scopes == nil || scopes!.contains($0.scope) }) else { return false }
        return perform(entries[i].id)
    }

    /// The capsule's Undo (or a specific entry).
    @discardableResult
    func undo(_ id: UUID) -> Bool {
        expire()
        return perform(id)
    }

    private func perform(_ id: UUID) -> Bool {
        guard let i = entries.firstIndex(where: { $0.id == id }) else { return false }
        let e = entries.remove(at: i)
        e.undo()
        if capsule?.id == e.id { capsule = nil }
        capsuleWork?.cancel()
        undoneTitle = "Undone: \(e.title)"
        undoneWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.undoneTitle = nil }
        undoneWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6, execute: work)
        announce("Undone: \(e.title)")
        DebugLog.write("undo: undid \(e.scope) “\(e.title)”")
        return true
    }

    /// Whether ⌘Z has something to do.
    var canUndo: Bool { entries.contains { now() < $0.until } }

    func hasEntry(_ id: UUID) -> Bool { entries.contains { $0.id == id } }

    /// Hides the capsule now (the entry stays undoable by ⌘Z).
    func dismissCapsule() {
        capsuleWork?.cancel()
        capsule = nil
    }

    /// Drops entries past their time (running their commits).
    func expire() {
        let t = now()
        let old = entries.filter { t >= $0.until }
        guard !old.isEmpty else { return }
        entries.removeAll { t >= $0.until }
        for e in old { e.commit?() }
        if let c = capsule, old.contains(where: { $0.id == c.id }) { capsule = nil }
    }

    /// Runs every pending commit (quit, tests). Nothing stays undoable.
    func commitAll() {
        let all = entries
        entries = []
        capsule = nil
        for e in all { e.commit?() }
    }

    private func showCapsule(_ e: Entry) {
        undoneTitle = nil
        capsule = e
        capsuleWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.capsule?.id == e.id else { return }
            self.capsule = nil
        }
        capsuleWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + capsuleSeconds, execute: work)
    }

    private func scheduleExpiry(after seconds: TimeInterval) {
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds + 0.1) { [weak self] in self?.expire() }
    }
}

extension ShelfStore {
    /// Removes these items (Iris's own files to the Trash, originals untouched) and registers
    /// the undo. Settings › "Clear unpinned" and any other surface use this too (I-101).
    @discardableResult
    func removeUndoably(_ ids: [UUID], center: UndoCenter = .shared,
                        selecting: @escaping @MainActor ([UUID]) -> Void = { _ in }) -> Int {
        let removed = ids.compactMap { remove($0) }
        guard !removed.isEmpty else { return 0 }
        let trashed = removed.contains { $0.trashed != nil }
        let n = removed.count
        center.register("Removed \(n) from the Shelf" + (trashed ? " · Iris's copies in the Trash" : ""), scope: "shelf") { [weak self] in
            guard let self else { return }
            let back = removed.filter { self.restore($0) }.map(\.item.id)
            selecting(back)
        }
        return n
    }
}
