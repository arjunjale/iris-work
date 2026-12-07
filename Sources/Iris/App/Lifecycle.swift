import AppKit
import Observation

/// Sleep, wake, lock (WP-B). Work edition: there is no backend to reconnect to, so this only
/// rests the pollers while nobody can see the screen: the AX pill sampler (0.4 s), the wings
/// (0.2 s) and the clipboard (0.5 s) pause while the display sleeps, the screen is locked, the
/// Mac sleeps or another user has the session; they resume when it's back.
///
/// Everything OS-facing is injected (notification centers), so tests drive it with plain
/// notifications.
@MainActor
@Observable
final class Lifecycle {
    static let shared = Lifecycle(workspace: NSWorkspace.shared.notificationCenter,
                                  distributed: DistributedNotificationCenter.default())

    // MARK: Observable state

    private(set) var systemAsleep = false
    private(set) var displayAsleep = false
    private(set) var locked = false
    private(set) var sessionInactive = false
    /// When the Mac last woke.
    private(set) var wokeAt: Date?

    /// Nobody can see the screen: pollers rest.
    var isAway: Bool { systemAsleep || displayAsleep || locked || sessionInactive }

    struct Poller {
        let name: String
        let pause: @MainActor () -> Void
        let resume: @MainActor () -> Void
    }

    @ObservationIgnored var now: () -> Date = { .now }
    @ObservationIgnored private(set) var pollers: [Poller] = []
    @ObservationIgnored private(set) var pollersPaused = false
    @ObservationIgnored private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    @ObservationIgnored private let workspace: NotificationCenter
    @ObservationIgnored private let distributed: NotificationCenter
    @ObservationIgnored private var started = false

    static let screenLocked = Notification.Name("com.apple.screenIsLocked")
    static let screenUnlocked = Notification.Name("com.apple.screenIsUnlocked")

    init(workspace: NotificationCenter, distributed: NotificationCenter) {
        self.workspace = workspace
        self.distributed = distributed
    }

    /// Starts listening. `lockedNow`: the session's current lock state (unknown → false).
    func start(lockedNow: Bool = false) {
        guard !started else { return }
        started = true
        locked = lockedNow
        let ws: [(Notification.Name, @MainActor (Lifecycle) -> Void)] = [
            (NSWorkspace.willSleepNotification, { $0.willSleep() }),
            (NSWorkspace.didWakeNotification, { $0.didWake() }),
            (NSWorkspace.screensDidSleepNotification, { $0.set(display: true) }),
            (NSWorkspace.screensDidWakeNotification, { $0.set(display: false) }),
            (NSWorkspace.sessionDidResignActiveNotification, { $0.set(session: true) }),
            (NSWorkspace.sessionDidBecomeActiveNotification, { $0.set(session: false) }),
        ]
        for (name, act) in ws { observe(workspace, name, act) }
        observe(distributed, Self.screenLocked) { $0.set(locked: true) }
        observe(distributed, Self.screenUnlocked) { $0.set(locked: false) }
        applyPollers() // launched behind the lock screen: pollers rest
    }

    func stop() {
        for (center, o) in observers { center.removeObserver(o) }
        observers.removeAll()
        started = false
    }

    private func observe(_ center: NotificationCenter, _ name: Notification.Name, _ act: @escaping @MainActor (Lifecycle) -> Void) {
        let o = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if let self { act(self) } }
        }
        observers.append((center, o))
    }

    // MARK: Pollers

    /// Registers a poller that rests while away. Paused at once if already away.
    func addPoller(_ name: String, pause: @escaping @MainActor () -> Void, resume: @escaping @MainActor () -> Void) {
        pollers.append(Poller(name: name, pause: pause, resume: resume))
        if pollersPaused { pause() }
    }

    private func applyPollers() {
        let shouldPause = isAway
        guard shouldPause != pollersPaused else { return }
        pollersPaused = shouldPause
        DebugLog.write("lifecycle: pollers \(shouldPause ? "paused" : "resumed") (\(pollers.map(\.name).joined(separator: ", ")))")
        for p in pollers { shouldPause ? p.pause() : p.resume() }
    }

    // MARK: Signals

    func willSleep() {
        DebugLog.write("lifecycle: will sleep")
        systemAsleep = true
        applyPollers()
    }

    func didWake() {
        systemAsleep = false
        wokeAt = now()
        DebugLog.write("lifecycle: woke")
        applyPollers()
    }

    func set(display asleep: Bool) { guard displayAsleep != asleep else { return }; displayAsleep = asleep; applyPollers() }
    func set(locked l: Bool) { guard locked != l else { return }; locked = l; applyPollers() }
    func set(session inactive: Bool) { guard sessionInactive != inactive else { return }; sessionInactive = inactive; applyPollers() }
}
