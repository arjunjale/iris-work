import AppKit
import Observation

/// Quiet modes, Pause, and where the island lives (DECISIONS I-90…I-93). UserDefaults
/// (`com.example.iris.work`), read live. For the Settings team (General pane), every key and default:
///
/// | Key | Default | What |
/// |---|---|---|
/// | `island.displayMode` | `pointer` | `IslandPrefs.displayMode`: `builtInOnly` / `pointer` / `all` (I-90). |
/// | `quiet.fullScreen` | true | Hold notices while the frontmost app is full screen (I-92). |
/// | `quiet.sharing` | true | Hold notices while the screen is likely shared or recorded (a call app + the mic in use, or macOS's recorder). |
/// | `quiet.focus` | true | Hold notices while a Focus is on. Not detectable in this build (needs the Communication Notifications entitlement): the switch is kept for when it is. |
/// | `quiet.hideFromRecordings` | false | Iris's windows use `sharingType = .none` (best effort: ScreenCaptureKit apps may still capture them). |
/// | `pause.until` | absent | Pause Iris until this date (`distantFuture` = until resumed). Survives relaunch. |
@MainActor
@Observable
final class QuietPrefs {
    static let shared = QuietPrefs()

    enum Key {
        static let fullScreen = "quiet.fullScreen"
        static let sharing = "quiet.sharing"
        static let focus = "quiet.focus"
        static let hideFromRecordings = "quiet.hideFromRecordings"
        static let pauseUntil = "pause.until"
        static let displayMode = "island.displayMode"
    }

    static let defaults: [String: Any] = [
        Key.fullScreen: true, Key.sharing: true, Key.focus: true, Key.hideFromRecordings: false,
        Key.displayMode: IslandDisplayMode.pointer.rawValue,
    ]
    /// Posted when where the island lives changes (display mode, the fake-notchless override).
    static let displaysChanged = Notification.Name("com.example.iris.work.displaysChanged")

    @ObservationIgnored let store: UserDefaults

    /// `reload()` is assigning what the store already holds: no write-back (a reset stays a reset).
    @ObservationIgnored private var reloading = false
    var quietInFullScreen: Bool { didSet { if !reloading { store.set(quietInFullScreen, forKey: Key.fullScreen) } } }
    var quietWhenSharing: Bool { didSet { if !reloading { store.set(quietWhenSharing, forKey: Key.sharing) } } }
    var quietInFocus: Bool { didSet { if !reloading { store.set(quietInFocus, forKey: Key.focus) } } }
    var hideFromRecordings: Bool {
        didSet {
            if !reloading { store.set(hideFromRecordings, forKey: Key.hideFromRecordings) }
            if self === QuietPrefs.shared { QuietPrefs.applyWindowSharing() }
        }
    }
    var displayMode: IslandDisplayMode {
        didSet {
            if !reloading { store.set(displayMode.rawValue, forKey: Key.displayMode) }
            if displayMode != oldValue { NotificationCenter.default.post(name: Self.displaysChanged, object: nil) }
        }
    }
    /// Debug only (`iris-ctl island-fake-notchless on`): every display counts as notchless, so the
    /// floating pill shows on the built-in display. Never persisted.
    @ObservationIgnored var fakeNotchless = false {
        didSet { if fakeNotchless != oldValue { NotificationCenter.default.post(name: Self.displaysChanged, object: nil) } }
    }

    init(defaults: UserDefaults = .standard) {
        store = defaults
        defaults.register(defaults: Self.defaults)
        quietInFullScreen = defaults.bool(forKey: Key.fullScreen)
        quietWhenSharing = defaults.bool(forKey: Key.sharing)
        quietInFocus = defaults.bool(forKey: Key.focus)
        hideFromRecordings = defaults.bool(forKey: Key.hideFromRecordings)
        displayMode = IslandDisplayMode(rawValue: defaults.string(forKey: Key.displayMode) ?? "") ?? .pointer
    }

    /// Re-reads the store after Settings › Reset or Import (B-155): the switches and the live
    /// behaviour (window sharing, where the island lives) follow at once, not after a relaunch.
    /// Only changed values are assigned, so nothing is written back.
    func reload() {
        let full = store.bool(forKey: Key.fullScreen), sharing = store.bool(forKey: Key.sharing)
        let focus = store.bool(forKey: Key.focus), hide = store.bool(forKey: Key.hideFromRecordings)
        let mode = IslandDisplayMode(rawValue: store.string(forKey: Key.displayMode) ?? "") ?? .pointer
        reloading = true
        defer { reloading = false }
        if quietInFullScreen != full { quietInFullScreen = full }
        if quietWhenSharing != sharing { quietWhenSharing = sharing }
        if quietInFocus != focus { quietInFocus = focus }
        if hideFromRecordings != hide { hideFromRecordings = hide }
        if displayMode != mode { displayMode = mode }
    }

    /// `sharingType` for every Iris window (and new OverlayPanels read it at init).
    static func applyWindowSharing() {
        let type: NSWindow.SharingType = shared.hideFromRecordings ? .none : .readOnly
        for w in NSApp?.windows ?? [] where w.sharingType != type { w.sharingType = type }
    }
}

extension IslandPrefs {
    /// Where the island lives (I-90). Stored by QuietPrefs (`island.displayMode`), exposed here
    /// for the Settings window's "Island on" picker.
    var displayMode: IslandDisplayMode {
        get { QuietPrefs.shared.displayMode }
        set { QuietPrefs.shared.displayMode = newValue }
    }
}

/// Pause Iris (pill menu; I-93): no hover, strip, hot edge, droplet, wings or notices until it
/// ends. Hot keys and the pill's menu still work. A pause until a date ends by itself.
@MainActor
@Observable
final class IrisPause {
    static let shared = IrisPause()

    enum Length: String, CaseIterable, Sendable {
        case hour, tomorrow, indefinitely
        var title: String {
            switch self {
            case .hour: "For 1 Hour"
            case .tomorrow: "Until Tomorrow"
            case .indefinitely: "Until I Resume"
            }
        }
    }

    @ObservationIgnored private let store: UserDefaults
    @ObservationIgnored var now: () -> Date = { .now }
    @ObservationIgnored private var timer: Timer?
    /// Called when Iris pauses or resumes (the island re-draws its wings, replays held notices).
    @ObservationIgnored var onChange: [(Bool) -> Void] = []

    /// nil = not paused; `distantFuture` = until resumed.
    private(set) var until: Date?

    init(defaults: UserDefaults = .standard) {
        store = defaults
        let t = defaults.object(forKey: QuietPrefs.Key.pauseUntil) as? Date
        until = t
        if let t, t <= .now { until = nil; defaults.removeObject(forKey: QuietPrefs.Key.pauseUntil) }
    }

    var isPaused: Bool {
        guard let until else { return false }
        return until > now()
    }

    /// When a pause of `length` started at `now` ends. Tomorrow = 8:00 the next morning.
    static func end(of length: Length, from now: Date, calendar: Calendar = .current) -> Date {
        switch length {
        case .hour: return now.addingTimeInterval(3600)
        case .tomorrow:
            let start = calendar.startOfDay(for: now)
            let next = calendar.date(byAdding: .day, value: 1, to: start) ?? now.addingTimeInterval(86_400)
            return calendar.date(bySettingHour: 8, minute: 0, second: 0, of: next) ?? next
        case .indefinitely: return .distantFuture
        }
    }

    func pause(_ length: Length) { pause(until: Self.end(of: length, from: now())) }

    func pause(until date: Date) {
        until = date
        store.set(date, forKey: QuietPrefs.Key.pauseUntil)
        DebugLog.write("pause: until \(date == .distantFuture ? "resumed" : date.formatted(.iso8601))")
        arm()
        onChange.forEach { $0(true) }
    }

    func resume() {
        guard until != nil else { return }
        until = nil
        timer?.invalidate(); timer = nil
        store.removeObject(forKey: QuietPrefs.Key.pauseUntil)
        DebugLog.write("pause: resumed")
        onChange.forEach { $0(false) }
    }

    /// Re-reads `pause.until` after Settings › Reset all or Import (B-155): a cleared pause
    /// resumes now instead of after the next relaunch; an imported one starts.
    func reload() {
        let stored = store.object(forKey: QuietPrefs.Key.pauseUntil) as? Date
        guard stored != until else { return }
        if let stored, stored > now() { pause(until: stored) } else { resume() }
    }

    /// Start the end timer (call at launch too: a pause survives a relaunch).
    func arm() {
        timer?.invalidate(); timer = nil
        guard let until, until != .distantFuture else { return }
        let left = until.timeIntervalSince(now())
        if left <= 0 { resume(); return }
        let t = Timer(fire: until, interval: 0, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.resume() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    /// "Paused until 9:41 AM" / "Paused until tomorrow 8:00 AM" / "Paused".
    var label: String {
        guard let until, isPaused else { return "Not paused" }
        if until == .distantFuture { return "Paused until you resume" }
        let sameDay = Calendar.current.isDate(until, inSameDayAs: now())
        return "Paused until \(sameDay ? "" : "tomorrow ")\(until.formatted(date: .omitted, time: .shortened))"
    }
}
