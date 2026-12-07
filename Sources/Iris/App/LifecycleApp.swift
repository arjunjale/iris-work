import AppKit
import CoreGraphics
import Foundation

/// Wires Lifecycle, graceful terminate, the update capsule and the onboarding into the
/// running app (AppDelegate calls `install` once at launch). Kept out
/// of AppDelegate so the lifecycle work stays in its own files.
@MainActor
final class LifecycleApp {
    private var watches: [AnyObject] = []
    private var controlObserver: NSObjectProtocol?

    func install(core: IrisCore, island: IslandController) {
        let services = IrisServices.shared, lifecycle = Lifecycle.shared, terminate = TerminationCoordinator.shared
        // 2. Pollers that rest while nobody can see the screen.
        lifecycle.addPoller("ax", pause: { SystemIsland.pause() }, resume: { SystemIsland.resume() })
        lifecycle.addPoller("wings", pause: { [weak island] in island?.features.wingsTimer?.fireDate = .distantFuture },
                            resume: { [weak island] in island?.features.wingsTimer?.fireDate = Date() })
        lifecycle.addPoller("clipboard", pause: { services.clipboard.stop() },
                            resume: { services.clipboard.check(); services.clipboard.start() })
        // B-182: quiet mode's held-notice poll and the permissions poll rest too.
        lifecycle.addPoller("quiet", pause: { QuietCenter.shared.suspendPolling() }, resume: { QuietCenter.shared.resumePolling() })
        lifecycle.addPoller("permissions", pause: { Permissions.shared.suspendWatching() },
                            resume: { Permissions.shared.resumeWatching() })
        lifecycle.start(lockedNow: Self.screenIsLocked())

        // 2b. Taken shortcuts (Settings › Shortcuts owns them; HotKeyCenter knows which are taken):
        // mirrored into HotKeyHealth for the onboarding and the sidebar line (I-86).
        let center = HotKeyCenter.shared
        let mirror = {
            for a in HotKeyCenter.Action.allCases {
                guard let s = center.shortcut(a), let st = center.status[a], st != .off else { continue }
                HotKeyHealth.shared.report(.init(id: a.rawValue, title: a.title, display: s.display, ok: st != .taken))
            }
        }
        watches.append(IslandWatch({ center.status }) { _ in mirror() })
        mirror()

        // 5. Graceful terminate: Tools jobs are waited for.
        terminate.addBusy {
            let n = ToolEngine.shared.jobs.filter { $0.state == .running }.count
            return n == 0 ? nil : .toolJobs(n)
        }
        terminate.onWaiting = { [weak island] text in
            island?.showResult(ActionResult(id: UUID(), title: text, detail: nil, symbol: "hourglass", undoUntil: nil, link: nil))
        }
        terminate.commitPending = {
            // Only entries that send something on commit delay the quit (a Shelf remove has
            // nothing to send, B-175); what they send is then waited for below.
            let n = UndoCenter.shared.entries.filter(\.hasCommit).count
            UndoCenter.shared.commitAll()
            return n
        }
        terminate.onGiveUp = {
            for job in ToolEngine.shared.jobs where job.state == .running { ToolEngine.shared.cancel(job) }
        }
        // 6. "Updated to build N", once per new build.
        let restored = terminate.restoreDrafts()
        let update = UpdateNotice.check()
        if let update {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak island] in
                island?.showResult(ActionResult(id: UUID(), title: update,
                                                detail: restored.isEmpty ? nil : "Your unsent draft is kept",
                                                symbol: "arrow.down.circle", undoUntil: nil, link: nil))
            }
            DebugLog.write("launch: \(update)")
        }

        // 7. The welcome card, first run only (after the capsule).
        IrisRouter.showWelcome = { OnboardingController.shared.show(preview: false) }
        DispatchQueue.main.asyncAfter(deadline: .now() + (update == nil ? 1.0 : 3.4)) {
            OnboardingController.shared.showIfNeeded()
        }

        installControl(lifecycle: lifecycle, terminate: terminate)
    }

    /// The session's lock state at launch (Iris may start behind the lock screen at login).
    static func screenIsLocked() -> Bool {
        guard let d = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        if let b = d["CGSSessionScreenIsLocked"] as? Bool { return b }
        return ((d["CGSSessionScreenIsLocked"] as? Int) ?? 0) != 0
    }

    // MARK: iris-ctl (privileged: the launch token; SECURITY.md S-A1)

    ///   onboarding-preview [1-4]   the welcome card, inert, never recorded as done
    ///   onboarding-close
    ///   lifecycle-sim sleep|wake|lock|unlock|display-off|display-on
    ///   lifecycle-banner hotkey|none   a fixed banner (captures)
    ///   onboarding-snapshot <new.png> · lifecycle-snapshot <window#> <new.png>   in-app pixels (no Screen Recording)
    ///   lifecycle-state            one line → iris.log (away, pollers, busy)
    private func installControl(lifecycle: Lifecycle, terminate: TerminationCoordinator) {
        controlObserver = DistributedNotificationCenter.default().addObserver(
            forName: IrisControl.name, object: nil, queue: .main
        ) { note in
            MainActor.assumeIsolated {
                // Cheap pre-check so other commands aren't logged twice as refused.
                guard let raw = note.object as? String,
                      raw.hasPrefix("onboarding-") || raw.hasPrefix("lifecycle-"),
                      let (command, args) = IrisControl.accept(note) else { return }
                Self.handle(command, args, lifecycle: lifecycle, terminate: terminate)
            }
        }
    }

    private static func handle(_ command: String, _ args: [String], lifecycle: Lifecycle, terminate: TerminationCoordinator) {
        switch command {
        case "onboarding-preview":
            let n = Int(args.first ?? "1") ?? 1
            let step = OnboardingModel.Step(rawValue: max(0, min(3, n - 1))) ?? .open
            OnboardingController.shared.show(preview: true, step: step)
        case "onboarding-close":
            OnboardingController.shared.close(markDone: false)
        case "lifecycle-sim":
            switch args.first {
            case "sleep": lifecycle.willSleep()
            case "wake": lifecycle.didWake()
            case "lock": lifecycle.set(locked: true)
            case "unlock": lifecycle.set(locked: false)
            case "display-off": lifecycle.set(display: true)
            case "display-on": lifecycle.set(display: false)
            default: break
            }
        case "lifecycle-banner":
            switch args.first {
            case "hotkey":
                HotKeyHealth.shared.report(.init(id: "preview", title: "Preview", display: "⌃⌥⌘P", ok: false))
            default:
                if let e = HotKeyHealth.shared.entry("preview") { HotKeyHealth.shared.dismiss(e) }
            }
        case "onboarding-snapshot", "lifecycle-snapshot":
            // An Iris window's own pixels (no Screen Recording needed; works behind the lock screen):
            // onboarding-snapshot <new.png> · lifecycle-snapshot <window number> <new.png>. Never over a file.
            let number = command == "onboarding-snapshot" ? OnboardingController.shared.windowNumber : args.first.flatMap(Int.init)
            guard let path = args.last, path.hasSuffix(".png"), !FileManager.default.fileExists(atPath: path),
                  let window = NSApp.windows.first(where: { $0.windowNumber == number && $0.isVisible }),
                  let view = window.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
                DebugLog.write("lifecycle: snapshot refused"); return
            }
            view.cacheDisplay(in: view.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
            DebugLog.write("lifecycle: snapshot \((path as NSString).lastPathComponent)")
        case "lifecycle-state":
            let busy = terminate.busyReasons().map(\.phrase).joined(separator: ", ")
            DebugLog.write("lifecycle-state: away=\(lifecycle.isAway) pollersPaused=\(lifecycle.pollersPaused) ax=\(SystemIsland.isWatching) busy=[\(busy)] onboarding=\(OnboardingController.shared.isShown ? "shown #\(OnboardingController.shared.windowNumber ?? 0)" : "hidden") done=\(!OnboardingState.shouldShow())")
        default: break
        }
    }
}
