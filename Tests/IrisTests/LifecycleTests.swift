import AppKit
import Foundation
import SwiftUI
import Testing
@testable import Iris

// WP-B: permissions, onboarding, lifecycle resilience, graceful terminate (DECISIONS I-80…I-87).

// MARK: - Permissions (fakes only: nothing is ever prompted)

@MainActor
final class FakePermissionOS: @unchecked Sendable {
    var trusted = false
    var prompts = 0
    var opened: [URL] = []
    var installed: Set<String> = ["com.apple.finder", "com.apple.Safari", "com.apple.Music"]
    var automation: [String: Permissions.Status] = [:]
    var asked: [String] = []
    var speech: Permissions.Status = .notDetermined
    var speechRequests = 0
    var login: Permissions.Status = .denied
    var approvalNeeded = false

    var system: PermissionSystem {
        PermissionSystem(
            accessibilityTrusted: { self.trusted },
            promptAccessibility: { self.prompts += 1 },
            automationStatus: { id, ask in
                await MainActor.run {
                    if ask {
                        self.asked.append(id)
                        if self.automation[id] == .notDetermined { self.automation[id] = .granted }
                    }
                    return self.automation[id] ?? .appNotRunning
                }
            },
            isInstalled: { self.installed.contains($0) },
            speechStatus: { self.speech },
            requestSpeech: { await MainActor.run { self.speechRequests += 1; self.speech = .granted; return .granted } },
            loginItemStatus: { self.login },
            setLoginItem: { on in self.login = on ? (self.approvalNeeded ? .needsApproval : .granted) : .denied },
            open: { self.opened.append($0) })
    }
}

@MainActor
@Suite struct PermissionsTests {
    @Test func listsWhatIrisUsesOnlyForInstalledApps() async {
        let os = FakePermissionOS()
        os.automation = ["com.apple.finder": .granted, "com.apple.Safari": .denied]
        let p = Permissions(system: os.system)
        await p.refresh()
        let kinds = p.items.map(\.kind)
        #expect(kinds.first == .accessibility)
        // The work edition scripts no app: no Automation rows at all.
        #expect(!kinds.contains { if case .automation = $0 { true } else { false } })
        #expect(kinds.contains(.speech) && kinds.contains(.loginItem))
        #expect(p.item(.accessibility)?.actionTitle == "Grant")
        #expect(os.asked.isEmpty) // a refresh never asks
    }

    @Test func accessibilityPromptsOnceThenOpensSettingsAndGoesLive() async {
        let os = FakePermissionOS()
        let p = Permissions(system: os.system)
        p.request(.accessibility)
        #expect(os.prompts == 1 && os.opened.isEmpty)
        p.request(.accessibility)
        #expect(os.prompts == 1 && os.opened == [Permissions.settingsURL(.accessibility)])
        #expect(os.opened.first?.absoluteString.hasSuffix("Privacy_Accessibility") == true)
        os.trusted = true // granted in System Settings: no relaunch needed
        p.refreshLocal()
        #expect(p.accessibilityGranted)
        p.request(.accessibility)
        #expect(os.prompts == 1 && os.opened.count == 1)
    }

    @Test func speechAndLoginItem() async {
        let os = FakePermissionOS()
        let p = Permissions(system: os.system)
        p.request(.speech)
        #expect(await waitUntil { p.status(.speech) == .granted } && os.speechRequests == 1)
        #expect(p.status(.loginItem) == .denied && p.item(.loginItem)?.statusText == "Off")
        p.setLoginItem(true)
        #expect(p.status(.loginItem) == .granted && p.item(.loginItem)?.statusText == "On")
        p.setLoginItem(false)
        os.approvalNeeded = true
        p.setLoginItem(true)
        #expect(os.opened.last == Permissions.settingsURL(.loginItem))
    }

    @Test func pollsOnlyWhileWatched() async {
        let os = FakePermissionOS()
        let p = Permissions(system: os.system)
        p.beginWatching(); p.beginWatching()
        p.endWatching()
        #expect(p.isWatching)
        os.trusted = true
        #expect(await waitUntil { p.accessibilityGranted })
        p.endWatching()
        #expect(!p.isWatching)
    }

    @Test func aeStatusMapping() {
        #expect(PermissionSystem.automation(noErr) == .granted)
        #expect(PermissionSystem.automation(-1743) == .denied)
        #expect(PermissionSystem.automation(-1744) == .notDetermined)
        #expect(PermissionSystem.automation(-600) == .appNotRunning)
    }
}

// MARK: - Onboarding

@MainActor
@Suite struct OnboardingTests {
    @Test func shownOnceAndOffersTheLoginItem() {
        let suite = "iris-tests-\(UUID().uuidString)"
        let d = UserDefaults(suiteName: suite)!
        defer { TestDefaults.remove(suite) }
        #expect(OnboardingState.shouldShow(defaults: d))
        // A fresh install: nothing registered at login yet.
        #expect(!d.bool(forKey: IrisSettings.Key.didOfferLoginItem))
        OnboardingState.markDone(defaults: d)
        #expect(!OnboardingState.shouldShow(defaults: d))
        #expect(d.bool(forKey: IrisSettings.Key.didOfferLoginItem)) // the silent offer never runs after this
    }

    @Test func stepsAndFinish() {
        let m = OnboardingModel(preview: true)
        var finished = 0, changes = 0
        m.onFinish = { finished += 1 }
        m.onStepChange = { changes += 1 }
        m.back()
        #expect(m.step == .open && changes == 0)
        m.next(); m.next(); m.next()
        #expect(m.step == .privacy && m.isLast && finished == 0)
        m.next()
        #expect(finished == 1)
        m.back()
        #expect(m.step == .permissions && changes == 4)
    }

    /// B-100: the card's panel came out 0×0 (fittingSize with no sizing options). No window here.
    @Test func cardHasARealSize() {
        for step in OnboardingModel.Step.allCases {
            let h = NSHostingView(rootView: OnboardingCard(model: OnboardingModel(preview: true, step: step)))
            h.sizingOptions = [.intrinsicContentSize]
            h.layoutSubtreeIfNeeded()
            let size = h.intrinsicContentSize
            #expect(size.width == OnboardingCard.width && size.height > 200 && size.height < 700, "\(step): \(size)")
        }
    }

    @Test func shortcutText() {
        #expect(ShortcutText.describe(keyCode: 49, carbonModifiers: 2048) == "⌥Space")
        #expect(ShortcutText.describe(keyCode: 49, carbonModifiers: 2048 | 4096) == "⌃⌥Space")
        #expect(ShortcutText.describe(keyCode: 0, carbonModifiers: 256 | 512) == "⇧⌘A")
        let h = HotKeyHealth()
        h.report(id: "island", title: "Island", keyCode: 49, modifiers: 2048, ok: false)
        #expect(h.failures.map(\.display) == ["⌥Space"])
        h.dismiss(h.failures[0])
        #expect(h.failures.isEmpty && h.entry("island")?.ok == false)
    }
}

// MARK: - Failure classification + upload retries

// MARK: - Graceful terminate

@MainActor
@Suite struct TerminateTests {
    @Test func decision() {
        #expect(TerminationCoordinator.decide([]) == .terminateNow)
        #expect(TerminationCoordinator.decide([.toolJobs(1)]) == .terminateLater)
        #expect(TerminationCoordinator.waitingText([.toolJobs(1)]) == "Quitting after 1 tool job…")
        #expect(TerminationCoordinator.waitingText([.toolJobs(2), .other("saving a draft")])
                == "Quitting after 2 tool jobs and saving a draft…")
    }

    private func coordinator() -> TerminationCoordinator {
        TerminationCoordinator(drafts: DraftStore(url: scratchDir().appendingPathComponent("drafts.json")))
    }

    @Test func idleQuitsNowAndKeepsDrafts() {
        let t = coordinator()
        var draft: String? = "iris-test draft"
        t.addDraft("capture", save: { draft.map { Data($0.utf8) } }, restore: { draft = String(decoding: $0, as: UTF8.self) })
        #expect(t.shouldTerminate { _ in Issue.record("no reply expected") } == .terminateNow)
        draft = nil
        #expect(t.restoreDrafts() == ["capture"] && draft == "iris-test draft")
        #expect(t.restoreDrafts().isEmpty) // once
    }

    @Test func busyWaitsThenReplies() async {
        let t = coordinator()
        t.pollInterval = 0.01
        var running = true
        var shown: [String] = []
        t.addBusy { running ? .toolJobs(1) : nil }
        t.onWaiting = { shown.append($0) }
        var replies: [Bool] = []
        #expect(t.shouldTerminate { replies.append($0) } == .terminateLater)
        #expect(shown == ["Quitting after 1 tool job…"] && replies.isEmpty && t.isWaiting)
        #expect(t.shouldTerminate { replies.append($0) } == .terminateLater) // a second quit doesn't double up
        running = false
        #expect(await waitUntil { replies == [true] })
        #expect(!t.isWaiting)
    }

    @Test func undoableActionsAreCommittedBeforeQuitting() async {
        let t = coordinator()
        t.pollInterval = 0.01
        t.commitGrace = 0.1
        var commits = 0
        t.commitPending = { commits += 1; return 1 } // e.g. an inbox dismissal held for undo
        var replies: [Bool] = []
        #expect(t.shouldTerminate { replies.append($0) } == .terminateLater)
        #expect(commits == 1)
        #expect(await waitUntil { replies == [true] })
        // Nothing held and nothing running: quit at once.
        let idle = coordinator()
        idle.commitPending = { 0 }
        #expect(idle.shouldTerminate { _ in } == .terminateNow)
    }

    @Test func givesUpAtTheDeadline() async {
        let t = coordinator()
        t.pollInterval = 0.01
        t.maxWait = 0.1
        var cancelled = 0
        t.addBusy { .toolJobs(2) }
        t.onGiveUp = { cancelled += 1 }
        var replies: [Bool] = []
        _ = t.shouldTerminate { replies.append($0) }
        #expect(await waitUntil { replies == [true] })
        #expect(cancelled == 1)
    }

    @Test func updateNotice() {
        #expect(UpdateNotice.message(current: "58", lastSeen: "57") == "Updated to build 58")
        #expect(UpdateNotice.message(current: "58", lastSeen: nil) == nil)  // first run
        #expect(UpdateNotice.message(current: "58", lastSeen: "58") == nil)
        #expect(UpdateNotice.message(current: "1", lastSeen: "58") == nil)  // build.sh / rollback
        let suite = "iris-tests-\(UUID().uuidString)"
        let d = UserDefaults(suiteName: suite)!
        defer { TestDefaults.remove(suite) }
        d.set("10", forKey: UpdateNotice.lastSeenKey)
        #expect(UpdateNotice.check(defaults: d, bundle: .main) == nil || d.string(forKey: UpdateNotice.lastSeenKey) != "10")
    }
}

// MARK: - Sleep, wake, lock, network

@MainActor
@Suite struct LifecycleTests {
    struct Rig {
        let ws = NotificationCenter()
        let dist = NotificationCenter()
        let lifecycle: Lifecycle
        var log: [String] { box.log }
        let box = Box()
        final class Box { var log: [String] = [] }

        @MainActor init() {
            lifecycle = Lifecycle(workspace: ws, distributed: dist)
            let box = self.box
            lifecycle.addPoller("p", pause: { box.log.append("pause") }, resume: { box.log.append("resume") })
            lifecycle.start()
        }

        func post(_ name: Notification.Name, distributed: Bool = false) {
            (distributed ? dist : ws).post(name: name, object: nil)
        }
    }

    @Test func sleepAndWakeRestThePollers() {
        let r = Rig()
        r.post(NSWorkspace.willSleepNotification)
        #expect(r.log == ["pause"])
        r.post(NSWorkspace.didWakeNotification)
        #expect(r.log == ["pause", "resume"] && r.lifecycle.wokeAt != nil)
    }

    @Test func pollersRestWhileDisplaySleepsOrLocked() {
        let r = Rig()
        r.post(NSWorkspace.screensDidSleepNotification)
        r.post(Lifecycle.screenLocked, distributed: true)
        #expect(r.log == ["pause"] && r.lifecycle.pollersPaused)
        r.post(NSWorkspace.screensDidWakeNotification)
        #expect(r.log == ["pause"]) // still locked
        r.post(Lifecycle.screenUnlocked, distributed: true)
        #expect(r.log == ["pause", "resume"] && !r.lifecycle.pollersPaused)
        r.post(NSWorkspace.sessionDidResignActiveNotification)
        r.post(NSWorkspace.sessionDidBecomeActiveNotification)
        #expect(r.log == ["pause", "resume", "pause", "resume"])
        // A poller added while away starts paused.
        r.post(Lifecycle.screenLocked, distributed: true)
        var late: [String] = []
        r.lifecycle.addPoller("late", pause: { late.append("pause") }, resume: { late.append("resume") })
        #expect(late == ["pause"])
        r.post(Lifecycle.screenUnlocked, distributed: true)
        #expect(late == ["pause", "resume"])
    }

}

// MARK: - Connection banner + events auth

