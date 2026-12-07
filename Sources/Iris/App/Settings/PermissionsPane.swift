import AppKit
import SwiftUI

/// Settings › Permissions: the same live model as the onboarding (`Permissions.shared`,
/// App/Permissions.swift, I-81), polled only while this pane shows.
extension Permissions.Status {
    var tone: StatusBadge.Tone {
        switch self {
        case .granted: .good
        case .denied, .needsApproval: .problem
        case .notDetermined, .appNotRunning, .unknown: .neutral
        }
    }
}

extension Permissions {
    /// Accessibility missing (the live-activity check and ⌘↩ paste need it): the sidebar's red dot.
    var needsAttention: Int { status(.accessibility) == .granted ? 0 : 1 }
}

struct PermissionsPane: View {
    private let perms = Permissions.shared

    var body: some View {
        SettingsPage(pane: .permissions, resettable: false) {
            SettingsSection(title: "Required for the island",
                            footer: "Without it the island can't see macOS's own live activities, and ⌘↩ on the Clipboard page copies instead of pasting.") {
                SettingsRow("perm.accessibility", label: "Accessibility", help: "Reads the menu bar's live-activity pill; pastes into the app you were in.") {
                    HStack(spacing: 12) {
                        let ax = perms.item(.accessibility)
                        StatusBadge(text: ax?.statusText ?? "Unknown", tone: ax?.status.tone ?? .neutral)
                        if ax?.status != .granted { RowButton("Grant…") { perms.request(.accessibility) } }
                    }
                }
            }
            SettingsSection(title: "Automation (Apple Events)",
                            footer: "Each app asks once, the first time Iris needs it. Iris never sends keystrokes or changes anything in these apps except play/pause/skip in Music and Spotify.") {
                let apps = perms.items.filter { $0.group == .automation }
                ForEach(apps) { item in
                    SettingsRow(item.id == apps.first?.id ? "perm.automation" : "perm.automation.\(item.title)",
                                label: item.title, help: item.detail) {
                        HStack(spacing: 12) {
                            StatusBadge(text: item.statusText, tone: item.status.tone)
                            if item.status == .notDetermined { RowButton("Ask Now") { perms.request(item.kind) } }
                            else if item.status == .denied { RowButton("Open Settings…") { perms.openSettings(item.kind) } }
                        }
                    }
                }
            }
            SettingsSection(title: "Optional") {
                SettingsRow("perm.speech", label: "Speech recognition", help: "Tools › Transcribe, on this Mac.") {
                    HStack(spacing: 12) {
                        let sp = perms.item(.speech)
                        StatusBadge(text: sp?.statusText ?? "Unknown", tone: sp?.status.tone ?? .neutral)
                        if sp?.status != .granted { RowButton(sp?.status == .notDetermined ? "Ask Now" : "Open Settings…") { perms.request(.speech) } }
                    }
                }
                SettingsRow("perm.login", label: "Login item", help: "Starts Iris when you log in (General › Launch at login).") {
                    HStack(spacing: 12) {
                        let li = perms.status(.loginItem)
                        StatusBadge(text: perms.item(.loginItem)?.statusText ?? "Unknown", tone: li == .granted ? .good : li == .needsApproval ? .problem : .neutral)
                        if li == .needsApproval { RowButton("Approve…") { perms.openSettings(.loginItem) } }
                    }
                }
            }
            Text("Iris doesn't use the camera, microphone, screen recording, contacts or location.")
                .font(.system(size: 11)).foregroundStyle(Theme.tertiary).padding(.horizontal, 4)
        }
        .permissionsLive()
    }
}
