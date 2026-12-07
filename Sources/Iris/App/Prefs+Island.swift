import Foundation
import Observation

/// The island's own options (stacks, remember-where-we-were), kept apart
/// from `IrisSettings`. The island's timing, default page and notice lengths are registry-only
/// settings (IrisPrefs.Key, read through `LivePrefs`). UserDefaults
/// (`com.example.iris.work`), read live. Every key and its default:
///
/// | Key | Default | What |
/// |---|---|---|
/// | `islandRememberSeconds` | 60 | Reopened within this many seconds, the island comes back where it was (page, stack, scroll, selection, Clipboard search + clip, Tools subject + tool). 0 = never: always fresh on the Shelf. |
/// | `shelfKeepsOpenDuringDrags` | true | A drag that starts while the island is open on the Shelf leaves it open (tiles and stacks are drop targets) instead of melting it into the droplet (I-37). |
@MainActor
@Observable
final class IslandPrefs {
    static let shared = IslandPrefs()

    enum Key {
        static let rememberSeconds = "islandRememberSeconds"
        static let shelfKeepsOpenDuringDrags = "shelfKeepsOpenDuringDrags"
    }

    static let defaults: [String: Any] = [
        Key.rememberSeconds: 60.0,
        Key.shelfKeepsOpenDuringDrags: true,
    ]

    @ObservationIgnored private let store: UserDefaults
    /// While `reload()` reads the store back, nothing is written (a reset stays a reset).
    @ObservationIgnored private var loading = false

    /// Seconds the island remembers where it was after it closes (0 = never).
    var rememberSeconds: Double { didSet { save(max(0, rememberSeconds), Key.rememberSeconds) } }
    var shelfKeepsOpenDuringDrags: Bool { didSet { save(shelfKeepsOpenDuringDrags, Key.shelfKeepsOpenDuringDrags) } }

    init(defaults: UserDefaults = .standard) {
        store = defaults
        defaults.register(defaults: Self.defaults)
        rememberSeconds = max(0, defaults.double(forKey: Key.rememberSeconds))
        shelfKeepsOpenDuringDrags = defaults.bool(forKey: Key.shelfKeepsOpenDuringDrags)
    }

    /// Reads every value back from the store (after Settings › Reset or Import).
    func reload() {
        loading = true
        defer { loading = false }
        rememberSeconds = max(0, store.double(forKey: Key.rememberSeconds))
        shelfKeepsOpenDuringDrags = store.bool(forKey: Key.shelfKeepsOpenDuringDrags)
    }

    private func save(_ value: Any, _ key: String) {
        guard !loading else { return }
        store.set(value, forKey: key)
    }
}
