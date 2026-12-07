import AppKit
import ApplicationServices
import Observation
import ServiceManagement
import Speech
import SwiftUI

/// Every permission Iris uses, in one observable model (WP-B; DECISIONS I-81). The onboarding
/// card and Settings › Permissions both show `items`:
///
///     Permissions.shared.items              // [PermissionItem], refreshed live while watched
///     Permissions.shared.request(.accessibility)
///     Permissions.shared.openSettings(.automation(bundleId: "com.apple.finder"))
///     view.permissionsLive()                // polls (1.5 s) only while that view is on screen
///
/// What Iris uses, and why (checked 2026-12-07 against the code):
///   - **Accessibility**: reading macOS's live-activity pill (SystemIsland, I-7: Iris steps
///     aside) and ⌘↩ paste from the Clipboard page (a CGEvent ⌘V). Without it both quietly
///     degrade (Iris opens over a live activity; paste becomes copy).
///   - **Automation**, per app, only for apps that are installed: Finder (selection),
///     Safari / Chrome / Arc / Brave / Edge / Vivaldi (the tab's URL), Music and Spotify
///     (controls, artwork). Checked with `AEDeterminePermissionToAutomateTarget` without asking;
///     asked on demand (the app must be running: macOS only asks about a running target).
///   - **Speech recognition**: Tools › Transcribe (on-device SpeechTranscriber).
///   - **Launch at login**: SMAppService.mainApp (a toggle, never turned on silently).
///   - **Screen Recording**: Capture (I-110). Asked once, on the first capture, never from a
///     list or at launch (I-116); after that, the row opens System Settings.
///   - Not used, so not listed: Notifications
///     (Iris's own notices are the island), Camera, Microphone, Full Disk Access.
@MainActor
@Observable
final class Permissions {
    static let shared = Permissions(system: .live)

    enum Kind: Hashable, Sendable {
        case accessibility
        case automation(bundleId: String)
        case speech
        case loginItem
        case screenRecording
    }

    enum Status: Equatable, Sendable {
        case granted
        case denied
        /// Never asked (Accessibility: not in the list yet or off — macOS doesn't tell those apart).
        case notDetermined
        /// Login item registered but waiting for approval in System Settings.
        case needsApproval
        /// Automation: the app isn't running, so macOS can't say (or ask) yet.
        case appNotRunning
        case unknown

        var isGranted: Bool { self == .granted }
    }

    private(set) var items: [PermissionItem] = []
    /// Set while a request is in flight (the row shows a spinner-free "Asking…").
    private(set) var asking: Set<Kind> = []
    /// What the last refresh found, for `Permissions.status(_:)` and tests.
    var accessibilityGranted: Bool { status(.accessibility) == .granted }

    @ObservationIgnored let system: PermissionSystem
    @ObservationIgnored private var watchers = 0
    @ObservationIgnored private var poll: Task<Void, Never>?
    @ObservationIgnored private var promptedAccessibility = false
    /// Last status seen per automation target while it was running (kept when it quits).
    @ObservationIgnored private var lastAutomation: [String: Status] = [:]

    init(system: PermissionSystem) {
        self.system = system
        items = build(automation: [:])
    }

    func status(_ kind: Kind) -> Status { items.first { $0.kind == kind }?.status ?? .unknown }
    func item(_ kind: Kind) -> PermissionItem? { items.first { $0.kind == kind } }

    // MARK: Refresh

    /// Re-reads every status (cheap; Automation checks run off the main thread).
    func refresh() async {
        var automation: [String: Status] = [:]
        for target in installedTargets() {
            let s = await system.automationStatus(target.bundleId, false)
            automation[target.bundleId] = s
        }
        let fresh = build(automation: automation)
        if fresh != items { items = fresh }
    }

    /// Synchronous part only (Accessibility, Speech, login item): for a quick re-check.
    func refreshLocal() {
        var automation: [String: Status] = [:]
        for i in items { if case .automation(let id) = i.kind { automation[id] = i.status } }
        let fresh = build(automation: automation)
        if fresh != items { items = fresh }
    }

    /// Live updates while a Permissions view is visible (counted: several views can watch).
    func beginWatching() {
        watchers += 1
        guard poll == nil, !watchSuspended else { return }
        poll = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refresh()
                try? await Task.sleep(for: .seconds(1.5))
            }
        }
    }

    func endWatching() {
        watchers = max(0, watchers - 1)
        guard watchers == 0 else { return }
        poll?.cancel()
        poll = nil
    }

    var isWatching: Bool { watchers > 0 }

    /// Lifecycle (B-182): the 1.5 s poll rests while nobody can see the screen, and picks up
    /// again (if anything still watches) when someone can.
    @ObservationIgnored private var watchSuspended = false
    func suspendWatching() {
        watchSuspended = true
        poll?.cancel()
        poll = nil
    }
    func resumeWatching() {
        watchSuspended = false
        guard watchers > 0 else { return }
        watchers -= 1
        beginWatching()
    }
    var isPolling: Bool { poll != nil }

    // MARK: Actions

    /// Asks for `kind` where macOS still can; otherwise opens the right System Settings pane.
    func request(_ kind: Kind) {
        let current = status(kind)
        switch kind {
        case .accessibility:
            guard current != .granted else { return }
            // The system prompt only appears once per launch (and never after a refusal); after
            // that, the pane is the only way.
            if !promptedAccessibility {
                promptedAccessibility = true
                system.promptAccessibility()
            } else {
                openSettings(kind)
            }
            refreshLocal()
        case .automation(let id):
            switch current {
            case .granted: return
            case .denied: openSettings(kind)
            case .appNotRunning, .unknown: return // macOS can only ask about a running app
            case .notDetermined, .needsApproval:
                asking.insert(kind)
                Task {
                    let s = await system.automationStatus(id, true)
                    asking.remove(kind)
                    lastAutomation[id] = s
                    await refresh()
                    DebugLog.write("permissions: automation \(id) → \(s)")
                }
            }
        case .speech:
            switch current {
            case .granted: return
            case .notDetermined:
                asking.insert(kind)
                Task {
                    _ = await system.requestSpeech()
                    asking.remove(kind)
                    refreshLocal()
                }
            default: openSettings(kind)
            }
        case .loginItem:
            setLoginItem(current != .granted && current != .needsApproval)
        case .screenRecording:
            guard current != .granted else { return }
            if !requestScreenRecordingOnce() { openSettings(kind) }
        }
    }

    /// Screen Recording's one prompt (Capture's first capture, I-116): shown only if Iris never
    /// asked before. True when it was shown now; false = asked before (open Settings instead).
    @discardableResult
    func requestScreenRecordingOnce() -> Bool {
        guard !system.screenRecordingGranted(), !system.screenRecordingAsked() else { return false }
        system.markScreenRecordingAsked()
        system.requestScreenRecording()
        DebugLog.write("permissions: screen recording asked (once)")
        refreshLocal()
        return true
    }

    /// Launch at login on/off (the onboarding toggle; Settings › General binds the same).
    func setLoginItem(_ on: Bool) {
        do { try system.setLoginItem(on) } catch {
            DebugLog.write("permissions: login item \(on ? "register" : "unregister") failed: \(error.localizedDescription)")
        }
        refreshLocal()
        if on, status(.loginItem) == .needsApproval { openSettings(.loginItem) }
    }

    /// Deep link into System Settings for `kind`.
    func openSettings(_ kind: Kind) {
        system.open(Self.settingsURL(kind))
    }

    nonisolated static func settingsURL(_ kind: Kind) -> URL {
        let base = "x-apple.systempreferences:com.apple.preference.security?"
        let s = switch kind {
        case .accessibility: base + "Privacy_Accessibility"
        case .automation: base + "Privacy_Automation"
        case .speech: base + "Privacy_SpeechRecognition"
        case .loginItem: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension"
        case .screenRecording: base + "Privacy_ScreenCapture"
        }
        return URL(string: s)!
    }

    // MARK: The list

    struct Target: Equatable, Sendable {
        let bundleId: String
        let name: String
        let why: String
    }

    /// Every app Iris may script, in the order shown. Only installed ones are listed. The work
    /// edition scripts no app (no browser / Finder actions, no Now Playing): none.
    nonisolated static let automationTargets: [Target] = []

    func installedTargets() -> [Target] { Self.automationTargets.filter { system.isInstalled($0.bundleId) } }

    private func build(automation: [String: Status]) -> [PermissionItem] {
        var out: [PermissionItem] = [
            PermissionItem(kind: .accessibility, title: "Accessibility",
                           detail: "Lets Iris step aside for live activities and paste for you.",
                           status: system.accessibilityTrusted() ? .granted : .notDetermined, recommended: true),
        ]
        for t in installedTargets() {
            var s = automation[t.bundleId] ?? lastAutomation[t.bundleId] ?? .appNotRunning
            if s == .appNotRunning, let known = lastAutomation[t.bundleId] { s = known }
            if s != .appNotRunning, s != .unknown { lastAutomation[t.bundleId] = s }
            out.append(PermissionItem(kind: .automation(bundleId: t.bundleId), title: t.name, detail: t.why,
                                      status: s, recommended: false, group: .automation))
        }
        out.append(PermissionItem(kind: .speech, title: "Speech recognition",
                                  detail: "Transcribe audio and video on this Mac (Tools).",
                                  status: system.speechStatus(), recommended: false))
        out.append(PermissionItem(kind: .screenRecording, title: "Screen Recording",
                                  detail: "Captures: an area, a window, the screen, a scrolling page.",
                                  status: system.screenRecordingGranted() ? .granted : system.screenRecordingAsked() ? .denied : .notDetermined,
                                  recommended: false))
        out.append(PermissionItem(kind: .loginItem, title: "Launch at login",
                                  detail: "Iris is there after a restart.",
                                  status: system.loginItemStatus(), recommended: false))
        return out
    }
}

struct PermissionItem: Identifiable, Equatable, Sendable {
    enum Group: Sendable { case main, automation }
    let kind: Permissions.Kind
    let title: String
    let detail: String
    let status: Permissions.Status
    /// Iris is noticeably worse without it (shown first, gold when missing).
    let recommended: Bool
    var group: Group = .main
    var id: Permissions.Kind { kind }

    /// The row's short status ("On", "Off", "Not asked"…).
    var statusText: String {
        switch (kind, status) {
        case (.loginItem, .granted): "On"
        case (.loginItem, _): status == .needsApproval ? "Needs approval" : "Off"
        case (_, .granted): "Allowed"
        case (_, .denied): "Denied"
        case (.accessibility, .notDetermined): "Off"
        case (.screenRecording, .notDetermined): "Asks on first capture"
        case (_, .notDetermined): "Not asked yet"
        case (_, .needsApproval): "Needs approval"
        case (_, .appNotRunning): "Asks on first use"
        case (_, .unknown): "Unknown"
        }
    }

    /// The row's button ("Grant", "Ask", "Open Settings"), nil when there's nothing to do.
    var actionTitle: String? {
        switch (kind, status) {
        case (.loginItem, _): nil // a toggle
        case (_, .granted), (_, .appNotRunning), (_, .unknown): nil
        case (.accessibility, _): "Grant"
        case (.screenRecording, .notDetermined): nil // asked by the first capture, never from a list
        case (.screenRecording, _): "Open Settings"
        case (_, .denied), (_, .needsApproval): "Open Settings"
        case (_, .notDetermined): "Ask"
        }
    }
}

/// The OS calls behind `Permissions` (a fake in tests: nothing is ever prompted there).
struct PermissionSystem: Sendable {
    var accessibilityTrusted: @MainActor @Sendable () -> Bool
    var promptAccessibility: @MainActor @Sendable () -> Void
    /// (bundle id, ask) → status. Runs off the main thread in `live` (it can block).
    var automationStatus: @Sendable (String, Bool) async -> Permissions.Status
    var isInstalled: @MainActor @Sendable (String) -> Bool
    var speechStatus: @MainActor @Sendable () -> Permissions.Status
    var requestSpeech: @Sendable () async -> Permissions.Status
    var loginItemStatus: @MainActor @Sendable () -> Permissions.Status
    var setLoginItem: @MainActor @Sendable (Bool) throws -> Void
    var open: @MainActor @Sendable (URL) -> Void
    /// Screen Recording (Capture). Defaults are the live calls; tests replace them.
    var screenRecordingGranted: @MainActor @Sendable () -> Bool = { CGPreflightScreenCaptureAccess() }
    var requestScreenRecording: @MainActor @Sendable () -> Void = { _ = CGRequestScreenCaptureAccess() }
    var screenRecordingAsked: @MainActor @Sendable () -> Bool = { IrisPrefs.bool(CapturePrefs.Key.askedScreenRecording) }
    var markScreenRecordingAsked: @MainActor @Sendable () -> Void = {
        UserDefaults.standard.set(true, forKey: CapturePrefs.Key.askedScreenRecording)
    }

    static let live = PermissionSystem(
        accessibilityTrusted: { AXIsProcessTrusted() },
        promptAccessibility: {
            let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(options)
        },
        automationStatus: { id, ask in
            await Task.detached(priority: .utility) { PermissionSystem.determineAutomation(id, ask: ask) }.value
        },
        isInstalled: { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) != nil },
        speechStatus: { PermissionSystem.speech(SFSpeechRecognizer.authorizationStatus()) },
        requestSpeech: {
            await withCheckedContinuation { c in
                SFSpeechRecognizer.requestAuthorization { c.resume(returning: PermissionSystem.speech($0)) }
            }
        },
        loginItemStatus: {
            switch SMAppService.mainApp.status {
            case .enabled: .granted
            case .requiresApproval: .needsApproval
            case .notRegistered, .notFound: .denied
            @unknown default: .unknown
            }
        },
        setLoginItem: { on in
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        },
        open: { NSWorkspace.shared.open($0) })

    /// `AEDeterminePermissionToAutomateTarget`: noErr granted, -1743 denied, -1744 would ask,
    /// -600 not running. Never call with `ask` for an app the owner didn't just ask about.
    nonisolated static func determineAutomation(_ bundleId: String, ask: Bool) -> Permissions.Status {
        guard NSRunningApplication.runningApplications(withBundleIdentifier: bundleId).first != nil else {
            return .appNotRunning
        }
        let target = NSAppleEventDescriptor(bundleIdentifier: bundleId)
        guard let desc = target.aeDesc else { return .unknown }
        return automation(AEDeterminePermissionToAutomateTarget(desc, typeWildCard, typeWildCard, ask))
    }

    nonisolated static func automation(_ status: OSStatus) -> Permissions.Status {
        switch status {
        case noErr: .granted
        case OSStatus(errAEEventNotPermitted): .denied
        case -1744: .notDetermined // errAEEventWouldRequireUserConsent
        case OSStatus(procNotFound): .appNotRunning
        default: .unknown
        }
    }

    nonisolated static func speech(_ s: SFSpeechRecognizerAuthorizationStatus) -> Permissions.Status {
        switch s {
        case .authorized: .granted
        case .denied, .restricted: .denied
        case .notDetermined: .notDetermined
        @unknown default: .unknown
        }
    }
}

// MARK: - Views (onboarding uses them; Settings › Permissions may too)

extension View {
    /// Keeps `Permissions.shared` polling while this view is on screen.
    @MainActor func permissionsLive(_ permissions: Permissions? = nil) -> some View {
        let p = permissions ?? .shared
        return onAppear { p.beginWatching() }
            .onDisappear { p.endWatching() }
    }
}

/// A compact permission list: Accessibility, Automation (one row, an app chip each),
/// Speech, Launch at login. Flat on black.
struct PermissionsList: View {
    var permissions: Permissions = .shared
    /// Leave Launch at login out (the onboarding shows it as its own toggle).
    var includeLoginItem = true

    var body: some View {
        let items = permissions.items
        VStack(spacing: 6) {
            ForEach(items.filter { $0.group == .main && (includeLoginItem || $0.kind != .loginItem) }) { item in
                if item.kind == .loginItem {
                    LoginItemRow(permissions: permissions, item: item)
                } else {
                    PermissionRow(permissions: permissions, item: item)
                }
                if item.kind == .accessibility { automationRow(items.filter { $0.group == .automation }) }
            }
        }
    }

    @ViewBuilder private func automationRow(_ apps: [PermissionItem]) -> some View {
        if !apps.isEmpty {
            HStack(alignment: .center, spacing: 10) {
                PermissionGlyph(symbol: "applescript", granted: apps.allSatisfy { $0.status != .denied })
                VStack(alignment: .leading, spacing: 2) {
                    Text("Automation").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.primary)
                    Text("Asked per app, the first time you use it.").font(.system(size: 11.5)).foregroundStyle(Theme.secondary)
                }
                Spacer(minLength: 6)
                HStack(spacing: 4) {
                    ForEach(apps) { AppChip(permissions: permissions, item: $0) }
                }
            }
            .modifier(PermissionRowSurface())
        }
    }
}

struct PermissionRow: View {
    let permissions: Permissions
    let item: PermissionItem

    var body: some View {
        HStack(spacing: 10) {
            PermissionGlyph(symbol: symbol, granted: item.status.isGranted, warn: item.recommended && !item.status.isGranted)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.primary)
                Text(item.detail).font(.system(size: 11.5)).foregroundStyle(Theme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 6)
            if let action = item.actionTitle {
                Button(permissions.asking.contains(item.kind) ? "Asking…" : action) { permissions.request(item.kind) }
                    .buttonStyle(FlatCapsuleButton(prominent: item.recommended))
            } else {
                StatusText(item: item)
            }
        }
        .modifier(PermissionRowSurface())
    }

    private var symbol: String {
        switch item.kind {
        case .accessibility: "accessibility"
        case .speech: "waveform"
        case .loginItem: "power"
        case .automation: "applescript"
        case .screenRecording: "rectangle.dashed.badge.record"
        }
    }
}

private struct LoginItemRow: View {
    let permissions: Permissions
    let item: PermissionItem

    var body: some View {
        HStack(spacing: 10) {
            PermissionGlyph(symbol: "power", granted: item.status.isGranted)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.primary)
                Text(item.status == .needsApproval ? "Approve Iris in System Settings › Login Items." : item.detail)
                    .font(.system(size: 11.5)).foregroundStyle(Theme.secondary)
            }
            Spacer(minLength: 6)
            Toggle("", isOn: Binding(get: { item.status == .granted || item.status == .needsApproval },
                                     set: { permissions.setLoginItem($0) }))
                .toggleStyle(.switch).controlSize(.small).labelsHidden().tint(Theme.gold)
        }
        .modifier(PermissionRowSurface())
    }
}

/// One app in the Automation row: its icon, a status dot; click asks (running, not asked)
/// or opens Settings (denied).
private struct AppChip: View {
    let permissions: Permissions
    let item: PermissionItem

    var body: some View {
        Button { permissions.request(item.kind) } label: {
            ZStack(alignment: .bottomTrailing) {
                Image(nsImage: icon).resizable().interpolation(.high).frame(width: 22, height: 22)
                    .opacity(item.status == .appNotRunning ? 0.55 : 1)
                Circle().fill(dot).frame(width: 7, height: 7)
                    .overlay(Circle().strokeBorder(Color.black, lineWidth: 1.5))
                    .offset(x: 2, y: 2)
            }
            .frame(width: 26, height: 26)
        }
        .buttonStyle(.plain)
        .help("\(item.title): \(item.statusText). \(item.detail).")
        .accessibilityLabel("\(item.title) automation, \(item.statusText)")
    }

    private var dot: Color {
        switch item.status {
        case .granted: PermissionColors.on
        case .denied: Theme.overdue
        case .notDetermined, .needsApproval: Theme.gold
        default: Color.white.opacity(0.3)
        }
    }

    private var icon: NSImage {
        guard case .automation(let id) = item.kind,
              let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else {
            return NSImage(systemSymbolName: "app", accessibilityDescription: nil) ?? NSImage()
        }
        return NSWorkspace.shared.icon(forFile: url.path)
    }
}

enum PermissionColors {
    static let on = Color(red: 0.30, green: 0.82, blue: 0.52)
}

private struct StatusText: View {
    let item: PermissionItem
    var body: some View {
        HStack(spacing: 5) {
            Circle().fill(item.status.isGranted ? PermissionColors.on : item.status == .denied ? Theme.overdue : Color.white.opacity(0.3))
                .frame(width: 6, height: 6)
            Text(item.statusText).font(.system(size: 11.5, weight: .medium)).foregroundStyle(Theme.secondary)
        }
    }
}

struct PermissionGlyph: View {
    let symbol: String
    let granted: Bool
    var warn = false

    var body: some View {
        RoundedRectangle(cornerRadius: 8, style: .continuous)
            .fill(Color.white.opacity(0.08))
            .frame(width: 30, height: 30)
            .overlay(Image(systemName: symbol).font(.system(size: 13, weight: .semibold))
                .foregroundStyle(granted ? PermissionColors.on : warn ? Theme.gold : Theme.secondary))
    }
}

struct PermissionRowSurface: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 10).padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white.opacity(0.05)))
    }
}

/// Gold capsule (prominent) or a quiet one: flat, no glow.
struct FlatCapsuleButton: ButtonStyle {
    var prominent = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(prominent ? Color.black : Theme.primary)
            .padding(.horizontal, 12).frame(height: 26)
            .background(Capsule().fill(prominent ? Theme.gold : Color.white.opacity(0.12)))
            .opacity(configuration.isPressed ? 0.75 : 1)
            .contentShape(Capsule())
    }
}
