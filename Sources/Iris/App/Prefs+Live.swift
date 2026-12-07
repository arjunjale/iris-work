import AppKit
import Foundation
import Observation

/// The settings that used to be hard-coded (I-71), bound live: Settings writes through
/// `PrefStore`, services read through `IrisPrefs` at the moment they need the value
/// (no caches to go stale), and the few values that live on objects (Shelf caps, the
/// clipboard limit, outcomes) are pushed by `LivePrefs.apply`.
@MainActor
@Observable
final class PrefStore {
    static let shared = PrefStore()

    @ObservationIgnored let defaults: UserDefaults
    /// Bumped on every write (and on outside changes): views that read through the store re-render.
    private(set) var version = 0
    @ObservationIgnored var onChange: (String) -> Void = { LivePrefs.changed($0) }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func bool(_ key: String) -> Bool { _ = version; return IrisPrefs.bool(key, defaults) }
    func double(_ key: String) -> Double { _ = version; return IrisPrefs.double(key, defaults) }
    func int(_ key: String) -> Int { _ = version; return IrisPrefs.int(key, defaults) }
    func string(_ key: String) -> String { _ = version; return IrisPrefs.string(key, defaults) }
    func strings(_ key: String) -> [String] { _ = version; return IrisPrefs.strings(key, defaults) }

    func set(_ value: Any?, _ key: String) {
        if let value { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) }
        version += 1
        onChange(key)
    }

    /// After a reset or import: everything may have changed.
    func touch() { version += 1 }
}

/// Clipboard policy, read by `ClipboardWatcher` at each copy.
struct ClipboardPolicy: Equatable, Sendable {
    var enabled = true
    var maxAgeDays = 0
    var excludedApps: Set<String> = []
    /// Clipboard 2 (I-125, I-126): likely secrets, and Pause history.
    var secrets: ClipSecretPolicy = .skip
    var pausedUntil: Date? = nil

    static func current(_ d: UserDefaults = .standard) -> ClipboardPolicy {
        typealias K = IrisPrefs.Key
        return ClipboardPolicy(enabled: IrisPrefs.bool(K.clipEnabled, d), maxAgeDays: IrisPrefs.int(K.clipMaxAgeDays, d),
                               excludedApps: Set(IrisPrefs.strings(K.clipExcludedApps, d)),
                               secrets: ClipboardPrefs.secretPolicy(d), pausedUntil: ClipboardPrefs.pausedUntil(d))
    }

    /// Unpinned clips older than the age limit (oldest last). Pure: tested.
    static func expired(_ history: [ClipItem], maxAgeDays: Int, now: Date = .now) -> [UUID] {
        guard maxAgeDays > 0 else { return [] }
        let cutoff = now.addingTimeInterval(-Double(maxAgeDays) * 86_400)
        return history.filter { !$0.isPinned && $0.copiedAt < cutoff }.map(\.id)
    }
}

/// Runs `apply` once a value has stopped changing for `delay` (a held stepper writes many
/// times a second). Each `poke` restarts the wait.
@MainActor
final class SettleTimer {
    let delay: TimeInterval
    private let apply: @MainActor () -> Void
    private var pending: Task<Void, Never>?

    init(delay: TimeInterval, apply: @escaping @MainActor () -> Void) {
        self.delay = delay
        self.apply = apply
    }

    func poke() {
        pending?.cancel()
        let delay = delay
        pending = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self else { return }
            self.pending = nil
            self.apply()
        }
    }

    /// Applies now if a change is waiting (quit, tests).
    func flush() {
        guard pending != nil else { return }
        pending?.cancel()
        pending = nil
        apply()
    }
}

/// Values the services read at use time (one line each at the call site).
enum LivePrefs {
    /// The Shelf's "Keep" caps, applied once the stepper settles (B-161).
    @MainActor static let shelfCapSettle = SettleTimer(delay: 1.5) {
        apply(to: .shared)
        IrisServices.shared.shelf.prune()
    }

    typealias K = IrisPrefs.Key

    static var pillDwell: TimeInterval { IrisPrefs.double(K.pillDwell) }
    static var edgeDwell: TimeInterval { IrisPrefs.double(K.edgeDwell) }
    static var leaveMargin: CGFloat { CGFloat(IrisPrefs.double(K.leaveMargin)) }
    static var pillClickOpens: Bool { IrisPrefs.bool(K.pillClick) }

    /// The island's page when it isn't resuming.
    @MainActor static func defaultPage() -> IslandPage {
        IslandPage(rawValue: IrisPrefs.string(K.defaultPage)) ?? .shelf
    }

    /// How long a notice stays (the island's `scheduleNoticeEnd`).
    static func noticeSeconds(success: Bool) -> TimeInterval { IrisPrefs.double(success ? K.noticeSuccess : K.noticeFailure) }

    static var debugLogEnabled: Bool { IrisPrefs.bool(K.debugLog) }

    /// Pushes the caps that live on service objects (IrisServices.init, and after every change).
    @MainActor static func apply(to s: IrisServices, defaults d: UserDefaults = .standard) {
        s.shelf.maxItems = IrisPrefs.int(K.shelfMaxItems, d)
        s.shelf.maxBytes = Int64(IrisPrefs.double(K.shelfMaxGB, d) * 1_073_741_824)
        s.clipboard.limit = IrisPrefs.int(K.clipLimit, d)
        s.clipboard.maxBytes = ClipboardPrefs.maxBytes(d)
        s.outcomes.limit = IrisPrefs.int(K.outcomesLimit, d)
    }

    /// Side effects of a change made in Settings (`PrefStore.set`).
    @MainActor static func changed(_ key: String) {
        switch key {
        case K.shelfMaxItems, K.shelfMaxGB:
            // Not on every stepper tick: stepping 500 → 20 and back removed 480 items for good
            // (B-161). The cap applies once the value has settled; pinned items never go.
            shelfCapSettle.poke()
        case K.clipLimit, K.clipMaxAgeDays, K.clipEnabled, ClipboardPrefs.Key.maxMB:
            // A stepper writes on every step: trim only once it settles (B-130), never mid-way.
            ClipTrimDebounce.shared.schedule { apply(to: .shared); IrisServices.shared.clipboard.applyPolicy() }
        case K.outcomesLimit:
            apply(to: .shared)
        case K.hotKeyIsland, K.hotKeySidebar, K.hotKeyClipboard,
             ClipboardPrefs.Key.hotKeyCollect, ClipboardPrefs.Key.hotKeyPasteNext, ClipboardPrefs.Key.hotKeySnippets:
            HotKeyCenter.shared.applyAll()
        default: break
        }
    }
}
