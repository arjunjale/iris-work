import AppKit
import SwiftUI

/// Settings › Capture (I-110…I-117): the four shortcuts, what happens after a capture, the files,
/// and Screen Recording's status. Everything is registry-only (read when a capture runs).
struct CapturePane: View {
    private let center = HotKeyCenter.shared
    private let store = PrefStore.shared
    private let perms = Permissions.shared
    private typealias K = CapturePrefs.Key

    var body: some View {
        SettingsPage(pane: .capture) {
            SettingsSection(title: "Shortcuts", footer: "Also in the pill's right-click menu and on the Drop page. Scrolling capture is beta: documents and lists stitch well, pages with moving parts may not.") {
                ForEach(HotKeyCenter.Action.capture) { a in
                    SettingsRow(a.key) {
                        ShortcutRecorder(current: center.shortcut(a), status: center.status[a]) { center.set($0, for: a) }
                    }
                }
            }
            SettingsSection(title: "After a capture", footer: "The card under the island has Copy, Save, Shelf, Markup, Text, QR and AirDrop. ⌘Z deletes the capture. Nothing leaves this Mac.") {
                SettingsToggle(id: K.autoCopy, isOn: store.boolBinding(K.autoCopy))
                SettingsToggle(id: K.autoSave, isOn: store.boolBinding(K.autoSave))
                SettingsToggle(id: K.autoShelf, isOn: store.boolBinding(K.autoShelf))
                SettingsSlider(id: K.cardSeconds, value: store.doubleBinding(K.cardSeconds), range: 0...30, step: 1,
                               format: { $0 == 0 ? "Stays" : "\(Int($0)) s" })
                SettingsToggle(id: K.showText, isOn: store.boolBinding(K.showText))
            }
            SettingsSection(title: "Files") {
                SettingsRow(K.folder) {
                    HStack(spacing: 8) {
                        Text(folderName).font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.primary.opacity(0.9))
                            .lineLimit(1).truncationMode(.middle).frame(maxWidth: 180, alignment: .trailing)
                        RowButton("Choose…") { choose() }
                        if !store.string(K.folder).isEmpty { RowButton("Default") { store.set(nil, K.folder) } }
                    }
                }
                SettingsMenu(id: K.format, selection: store.stringBinding(K.format),
                             options: CaptureFormat.allCases.map { ($0.rawValue, $0.title) })
                SettingsMenu(id: K.scale, selection: store.stringBinding(K.scale),
                             options: [("native", "Retina (every pixel)"), ("1x", "1× (one pixel per point)")])
            }
            SettingsSection(title: "Picture") {
                SettingsToggle(id: K.cursor, isOn: store.boolBinding(K.cursor))
                SettingsToggle(id: K.windowShadow, isOn: store.boolBinding(K.windowShadow))
                SettingsToggle(id: K.sound, isOn: store.boolBinding(K.sound))
                SettingsStepper(id: K.scrollMaxPixels, value: store.intBinding(K.scrollMaxPixels), range: 2_000...60_000, step: 2_000,
                                format: { "\($0.formatted()) px" })
            }
            SettingsSection(title: "Privacy", footer: "Iris's own windows never appear in a capture unless you pick one in window mode. macOS asks for Screen Recording once, on your first capture; Iris never asks again.") {
                SettingsRow("action.captureScreenRecording", label: "Screen Recording", help: perms.item(.screenRecording)?.detail) {
                    HStack(spacing: 10) {
                        if let item = perms.item(.screenRecording) {
                            StatusBadge(text: item.statusText, tone: item.status.isGranted ? .good : item.status == .denied ? .problem : .neutral)
                            if !item.status.isGranted, item.status != .notDetermined {
                                RowButton("Open Settings") { perms.openSettings(.screenRecording) }
                            }
                        }
                    }
                }
                SettingsRow("action.captureFolder", label: "Show the captures folder", help: "Saved captures. Unsaved ones stay in Iris's own folder for 7 days.") {
                    RowButton("Show in Finder") {
                        let f = CaptureSettings.current().folder
                        if FileManager.default.fileExists(atPath: f.path) { NSWorkspace.shared.activateFileViewerSelecting([f]) }
                        else { NSWorkspace.shared.open(f.deletingLastPathComponent()) }
                    }
                }
            }
        }
        .permissionsLive()
    }

    private var folderName: String {
        let s = store.string(K.folder)
        return s.isEmpty ? "Pictures › Iris Captures" : (s as NSString).abbreviatingWithTildeInPath
    }

    private func choose() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.canCreateDirectories = true
        p.prompt = "Save Captures Here"
        p.directoryURL = CaptureSettings.current().folder
        if p.runModal() == .OK, let u = p.url { store.set(u.path, K.folder) }
    }
}

/// One row in Settings › Shortcuts pointing at the capture keys (which live in the Capture pane).
struct CaptureShortcutsLink: View {
    @Environment(SettingsNav.self) private var nav
    private let center = HotKeyCenter.shared

    var body: some View {
        SettingsRow("action.captureShortcuts", label: "Capture", help: "Area, window, screen, scrolling: in Settings › Capture.") {
            Button { nav.go(.capture) } label: {
                HStack(spacing: 6) {
                    ForEach(HotKeyCenter.Action.capture) { a in
                        if let s = center.shortcut(a) { KeyCap(text: s.display).help(a.title) }
                    }
                    Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.tertiary)
                }
            }
            .buttonStyle(.plain)
        }
    }
}
