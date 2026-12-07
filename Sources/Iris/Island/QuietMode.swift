import AppKit
import ApplicationServices
import CoreAudio
import SwiftUI

// Quiet modes (DECISIONS I-92): notices (alerts, approvals, results; clipboard prompts are
// dropped) are held while Iris is paused, the frontmost app is full screen, the screen is
// likely shared or recorded, or a Focus is on; when that ends they come back as ONE compact
// capsule ("3 while you were busy") that opens the sidebar. Decisions are pure (tests feed
// fake signals); the probes read the system only when asked (no idle polling: a 3 s check
// runs only while something is held).

enum QuietReason: String, CaseIterable, Comparable, Sendable {
    case paused, fullScreen, sharing, focus
    static func < (a: Self, b: Self) -> Bool { allCases.firstIndex(of: a)! < allCases.firstIndex(of: b)! }
}

/// What the probes saw (or a test / `iris-ctl island-quiet-fake` says).
struct QuietSignals: Equatable, Sendable {
    var paused = false
    /// The display whose frontmost app is full screen, nil = none.
    var fullScreenDisplay: UInt32?
    /// Why the screen is probably shared/recorded ("call in zoom.us", "macOS screen recording"), nil = not.
    var sharing: String?
    /// nil = unknown (not detectable in this build).
    var focus: Bool?
}

struct QuietSwitches: Equatable, Sendable {
    var fullScreen = true, sharing = true, focus = true
    @MainActor static var current: QuietSwitches {
        let p = QuietPrefs.shared
        return QuietSwitches(fullScreen: p.quietInFullScreen, sharing: p.quietWhenSharing, focus: p.quietInFocus)
    }
}

enum HeldKind: String, Sendable { case alert, approval, result, clip }

enum QuietPolicy {
    enum Disposition: Equatable { case show, hold, drop }

    static func reasons(_ s: QuietSignals, _ on: QuietSwitches) -> [QuietReason] {
        var r: [QuietReason] = []
        if s.paused { r.append(.paused) }
        if on.fullScreen, s.fullScreenDisplay != nil { r.append(.fullScreen) }
        if on.sharing, s.sharing != nil { r.append(.sharing) }
        if on.focus, s.focus == true { r.append(.focus) }
        return r
    }

    /// What happens to a notice now. `interacting`: the owner is using Iris itself (an Iris
    /// window is key), so the result of what they just did still shows, except while sharing
    /// (it may name files) or paused.
    static func disposition(_ kind: HeldKind, reasons: [QuietReason], interacting: Bool) -> Disposition {
        guard !reasons.isEmpty else { return .show }
        // A clipboard prompt is an offer about the copy just made (stale in a minute) and shows
        // the clip: never on screen while quiet, never replayed.
        if kind == .clip { return .drop }
        if kind == .result, interacting, !reasons.contains(.sharing), !reasons.contains(.paused) { return .show }
        return .hold
    }
}

/// What the capsule says.
struct HeldSummary: Equatable, Sendable {
    var count: Int
    var detail: String

    var title: String { "while you were busy" }
}

/// Notices held while quiet. Pure; the controller replays it.
struct HeldNotices: Equatable {
    struct Item: Equatable { var kind: HeldKind; var phase: IslandModel.Phase; var at: Date }
    private(set) var items: [Item] = []
    /// Kept this long for the replay (alerts are not in the sidebar, so they replay themselves).
    static let alertFresh: TimeInterval = 10 * 60

    var isEmpty: Bool { items.isEmpty }
    var count: Int { items.count }

    mutating func add(_ kind: HeldKind, _ phase: IslandModel.Phase, at: Date = .now) {
        // The same approval or alert twice counts once.
        if items.contains(where: { $0.phase == phase && kind != .result }) { return }
        items.append(Item(kind: kind, phase: phase, at: at))
    }

    mutating func clear() { items.removeAll() }

    var summary: HeldSummary? {
        guard !items.isEmpty else { return nil }
        let order: [(HeldKind, String, String)] = [(.approval, "approval", "approvals"), (.alert, "alert", "alerts"),
                                                    (.result, "result", "results")]
        let parts = order.compactMap { kind, one, many -> String? in
            let n = items.filter { $0.kind == kind }.count
            return n == 0 ? nil : "\(n) \(n == 1 ? one : many)"
        }
        return HeldSummary(count: items.count, detail: parts.joined(separator: " · "))
    }

    /// Alerts still worth showing after the capsule (the sidebar doesn't list alerts).
    func replayableAlerts(now: Date = .now) -> [IslandModel.Phase] {
        items.filter { $0.kind == .alert && now.timeIntervalSince($0.at) < Self.alertFresh }.map(\.phase)
    }
}

// MARK: - Probes

@MainActor
protocol QuietProbe {
    func fullScreenDisplay() -> UInt32?
    func sharing() -> String?
    func focus() -> Bool?
}

/// The real system. Limits (documented in I-92):
/// - Full screen: the frontmost app's focused window's `AXFullScreen` (Accessibility); without
///   it, a window of that app covering a whole display (or all of it below the camera housing).
/// - Sharing: a call/recording app running AND the microphone in use by someone, or macOS's own
///   recorder UI (`screencaptureui`) on screen. A browser call (Meet) or a silent share isn't seen.
/// - Focus: not readable here (INFocusStatusCenter needs the Communication Notifications
///   entitlement; the DoNotDisturb store is TCC-protected; macOS 26 doesn't expose its menu
///   extras through AX). Returns nil.
@MainActor
struct SystemQuietProbe: QuietProbe {
    static let callApps: [String: String] = [
        "us.zoom.xos": "Zoom", "com.microsoft.teams2": "Teams", "com.microsoft.teams": "Teams",
        "com.apple.FaceTime": "FaceTime", "com.cisco.webexmeetingsapp": "Webex", "Cisco-Systems.Spark": "Webex",
        "com.tinyspeck.slackmacgap": "Slack", "com.hnc.Discord": "Discord", "com.loom.desktop": "Loom",
        "com.obsproject.obs-studio": "OBS", "com.skype.skype": "Skype", "com.webex.meetingmanager": "Webex",
    ]

    func fullScreenDisplay() -> UInt32? {
        guard let app = NSWorkspace.shared.frontmostApplication,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return nil }
        let pid = app.processIdentifier
        if AXIsProcessTrusted() {
            let ax = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(ax, 0.05)
            var w: CFTypeRef?
            if AXUIElementCopyAttributeValue(ax, kAXFocusedWindowAttribute as CFString, &w) == .success, let w {
                let win = w as! AXUIElement
                var fs: CFTypeRef?
                if AXUIElementCopyAttributeValue(win, "AXFullScreen" as CFString, &fs) == .success {
                    guard (fs as? Bool) == true else { return nil }
                    return Self.display(of: Self.axFrame(win)) ?? CGMainDisplayID()
                }
            }
        }
        return Self.coveringDisplay(pid: pid)
    }

    func sharing() -> String? {
        let running = NSWorkspace.shared.runningApplications.compactMap { $0.bundleIdentifier.flatMap { Self.callApps[$0] } }
        if let app = running.first, Self.micInUse() { return "call in \(app)" }
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        if list.contains(where: { ($0[kCGWindowOwnerName as String] as? String) == "screencaptureui" }) { return "macOS screen recording" }
        return nil
    }

    func focus() -> Bool? { nil }

    // MARK: Helpers

    static func micInUse() -> Bool {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultInputDevice,
                                              mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var device = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &device) == noErr,
              device != 0 else { return false }
        addr.mSelector = kAudioDevicePropertyDeviceIsRunningSomewhere
        var running: UInt32 = 0
        size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(device, &addr, 0, nil, &size, &running) == noErr else { return false }
        return running != 0
    }

    private static func axFrame(_ el: AXUIElement) -> CGRect? {
        var p: CFTypeRef?, s: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXPositionAttribute as CFString, &p) == .success,
              AXUIElementCopyAttributeValue(el, kAXSizeAttribute as CFString, &s) == .success else { return nil }
        var point = CGPoint.zero, size = CGSize.zero
        AXValueGetValue(p as! AXValue, .cgPoint, &point)
        AXValueGetValue(s as! AXValue, .cgSize, &size)
        return CGRect(origin: point, size: size)
    }

    /// The display (CG, top-left coordinates) holding a rect's centre.
    static func display(of r: CGRect?) -> UInt32? {
        guard let r else { return nil }
        return activeDisplays().first { CGDisplayBounds($0).contains(CGPoint(x: r.midX, y: r.midY)) }
    }

    static func activeDisplays() -> [CGDirectDisplayID] {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        var n: UInt32 = 0
        guard CGGetActiveDisplayList(16, &ids, &n) == .success else { return [] }
        return Array(ids.prefix(Int(n)))
    }

    /// Without Accessibility: a layer-0 window of `pid` that covers a whole display, or all of it
    /// below the camera housing (how macOS places full-screen windows on notched Macs).
    static func coveringDisplay(pid: pid_t) -> UInt32? {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        let safeTops = Dictionary(NSScreen.screens.map { ($0.displayID, $0.safeAreaInsets.top) }, uniquingKeysWith: { a, _ in a })
        for w in list where (w[kCGWindowOwnerPID as String] as? pid_t) == pid && (w[kCGWindowLayer as String] as? Int) == 0 {
            guard let b = w[kCGWindowBounds as String] as? [String: CGFloat] else { continue }
            let r = CGRect(x: b["X"] ?? 0, y: b["Y"] ?? 0, width: b["Width"] ?? 0, height: b["Height"] ?? 0)
            for d in activeDisplays() {
                let f = CGDisplayBounds(d)
                if covers(window: r, display: f, safeTop: safeTops[d] ?? 0) { return d }
            }
        }
        return nil
    }

    nonisolated static func covers(window r: CGRect, display f: CGRect, safeTop: CGFloat) -> Bool {
        guard abs(r.minX - f.minX) < 1, abs(r.width - f.width) < 1, abs(r.maxY - f.maxY) < 1 else { return false }
        return abs(r.minY - f.minY) < 1 || (safeTop > 0 && abs(r.minY - (f.minY + safeTop)) < 1.5)
    }
}

// MARK: - The center

/// Decides, holds and replays (one per app; the island wires `onReplay` / `onChange`).
@MainActor
final class QuietCenter {
    static let shared = QuietCenter()

    var probe: QuietProbe = SystemQuietProbe()
    var switches: () -> QuietSwitches = { .current }
    var paused: () -> Bool = { IrisPause.shared.isPaused }
    /// `iris-ctl island-quiet-fake <fullscreen|sharing|focus|off>`: pretend signals (tests, captures).
    var fake: QuietSignals?
    var interacting: () -> Bool = { NSApp?.keyWindow != nil }

    private(set) var held = HeldNotices()
    private(set) var lastReasons: [QuietReason] = []
    private(set) var lastSignals = QuietSignals()
    /// The quiet spell ended with items held: show the capsule (the island decides when).
    var onReplay: (HeldNotices) -> Void = { _ in }
    /// Full screen came or went (the floating pill hides over a full-screen app).
    var onChange: () -> Void = {}
    /// The capsule was clicked (the island opens the sidebar).
    var onCapsuleTap: () -> Void = {}
    private var timer: Timer?
    private var observers: [NSObjectProtocol] = []

    func signals() -> QuietSignals {
        if var f = fake { f.paused = f.paused || paused(); return f }
        let on = switches()
        return QuietSignals(paused: paused(),
                            fullScreenDisplay: probe.fullScreenDisplay(),
                            sharing: on.sharing ? probe.sharing() : nil,
                            focus: on.focus ? probe.focus() : nil)
    }

    /// Fresh reasons (reads the system).
    @discardableResult func evaluate() -> [QuietReason] {
        lastSignals = signals()
        let r = QuietPolicy.reasons(lastSignals, switches())
        let was = lastReasons
        lastReasons = r
        if r != was { DebugLog.write("quiet: \(r.isEmpty ? "off" : r.map(\.rawValue).joined(separator: ","))\(lastSignals.sharing.map { " (\($0))" } ?? "")") }
        return r
    }

    /// A notice arrives: show it, or hold / drop it (then false).
    func admit(_ kind: HeldKind, _ phase: IslandModel.Phase) -> Bool {
        let r = evaluate()
        switch QuietPolicy.disposition(kind, reasons: r, interacting: interacting()) {
        case .show: return true
        case .drop:
            DebugLog.write("quiet: dropped a \(kind.rawValue) notice (\(r.map(\.rawValue).joined(separator: ",")))")
            return false
        case .hold:
            held.add(kind, phase)
            DebugLog.write("quiet: held a \(kind.rawValue) notice (\(held.count) held)")
            if Self.needsPolling(r) { startPolling() }
            return false
        }
    }

    func start() {
        guard observers.isEmpty else { return }
        let ws = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.activeSpaceDidChangeNotification, NSWorkspace.didActivateApplicationNotification] {
            observers.append(ws.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                // A space switch lands a beat before the full-screen window reports itself.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { MainActor.assumeIsolated { self?.recheck() } }
            })
        }
        IrisPause.shared.onChange.append { [weak self] _ in self?.recheck() }
        evaluate()
    }

    /// Re-read; when nothing keeps Iris quiet any more, hand the held notices back.
    func recheck() {
        let fullBefore = lastSignals.fullScreenDisplay
        let r = evaluate()
        if lastSignals.fullScreenDisplay != fullBefore { onChange() }
        if !held.isEmpty, !r.isEmpty {
            // Still quiet: poll only for what no notification will announce (B-182).
            if Self.needsPolling(r) { startPolling() } else { stopPolling() }
        }
        guard r.isEmpty, !held.isEmpty else { return }
        stopPolling()
        let h = held
        held.clear()
        DebugLog.write("quiet: replay \(h.count) held")
        onReplay(h)
    }

    func discardHeld() { held.clear(); stopPolling() }

    /// Only what no notification announces needs the 3 s poll: a Pause ends through
    /// `IrisPause.onChange`, full screen through Space / app switches. An indefinite Pause no
    /// longer polls AX, the window list and CoreAudio forever (B-182).
    nonisolated static func needsPolling(_ reasons: [QuietReason]) -> Bool {
        reasons.contains { $0 != .paused }
    }

    /// Lifecycle (B-182): nobody can see the screen (asleep, locked): the poll rests.
    private var pollSuspended = false
    func suspendPolling() { pollSuspended = true; timer?.fireDate = .distantFuture }
    func resumePolling() {
        pollSuspended = false
        guard timer != nil else { return }
        recheck()
        timer?.fireDate = Date().addingTimeInterval(3)
    }
    var isPolling: Bool { timer != nil && !pollSuspended }

    private func startPolling() {
        guard timer == nil else { return }
        let t = Timer(timeInterval: 3, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.recheck() } }
        RunLoop.main.add(t, forMode: .common)
        timer = t
        if pollSuspended { t.fireDate = .distantFuture }
    }

    private func stopPolling() { timer?.invalidate(); timer = nil }

    /// One state line (`iris-ctl island-display-state`).
    var stateLine: String {
        let s = lastSignals
        return "quiet=\(lastReasons.isEmpty ? "off" : lastReasons.map(\.rawValue).joined(separator: ",")) "
            + "fullScreenDisplay=\(s.fullScreenDisplay.map(String.init) ?? "none") sharing=\(s.sharing ?? "no") "
            + "focus=\(s.focus.map { $0 ? "on" : "off" } ?? "unknown") held=\(held.count) fake=\(fake != nil) "
            + "hideFromRecordings=\(QuietPrefs.shared.hideFromRecordings)"
    }
}

// MARK: - The capsule

/// "3 while you were busy": the count in a flat gold disc on the left of the camera, the words
/// on the right. A click opens the sidebar (approvals and outcomes live there).
struct HeldCapsule: View {
    let summary: HeldSummary
    let cameraGap: CGFloat
    var onTap: () -> Void = {}

    var body: some View {
        HStack(spacing: 0) {
            HStack(spacing: 8) {
                ZStack {
                    Circle().fill(Theme.gold).frame(width: 22, height: 22)
                    Text("\(min(summary.count, 99))")
                        .font(.system(size: 11.5, weight: .heavy, design: .rounded).monospacedDigit())
                        .foregroundStyle(.black)
                }
                Text(summary.detail).font(.system(size: 11, weight: .medium)).foregroundStyle(Theme.secondary)
                    .lineLimit(1).truncationMode(.tail)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Color.clear.frame(width: cameraGap)
            Text(summary.title)
                .font(.system(size: 12.5, weight: .semibold)).foregroundStyle(.white)
                .lineLimit(1).fixedSize()
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(.horizontal, 14)
        .frame(maxHeight: .infinity)
        .contentShape(Rectangle())
        .onTapGesture(perform: onTap)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(summary.count) \(summary.title): \(summary.detail). Opens the sidebar.")
        .accessibilityAddTraits(.isButton)
    }
}
