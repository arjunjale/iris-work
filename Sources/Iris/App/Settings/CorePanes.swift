import AppKit
import Carbon.HIToolbox
import SwiftUI

// General, Shortcuts, Island.

struct GeneralPane: View {
    @Bindable var settings: IrisSettings
    let core: IrisCore
    @Environment(SettingsNav.self) private var nav
    private let store = PrefStore.shared
    private let hotKeys = HotKeyCenter.shared

    init(core: IrisCore) {
        self.core = core
        settings = core.settings
    }

    var body: some View {
        SettingsPage(pane: .general) {
            SettingsSection(title: "Startup") {
                SettingsRow("action.launchAtLogin", label: "Launch at login", help: settings.loginItemMessage) {
                    Toggle("", isOn: $settings.launchAtLogin).labelsHidden().toggleStyle(GoldSwitch())
                }
                SettingsRow("action.showWelcome", label: "Welcome", help: "The first-run card: how to open Iris and permissions.") {
                    RowButton("Show Again") { IrisRouter.showWelcome() }
                }
            }
            SettingsSection(title: "Opening Iris", footer: "Pushing up and the right edge wait a beat first; tune the delays in Island.") {
                SettingsToggle(id: IrisPrefs.Key.pillClick, isOn: store.boolBinding(IrisPrefs.Key.pillClick))
                SettingsToggle(id: IrisSettings.Key.topEdgeStrip, isOn: $settings.topEdgeStripEnabled)
                SettingsToggle(id: IrisSettings.Key.hotEdge, isOn: $settings.hotEdgeEnabled)
            }
            QuietSection()
            SettingsSection(title: "At a glance") {
                SettingsRow("action.shortcutsSummary", label: "Shortcuts", help: "Click to change them.") {
                    Button { nav.go(.shortcuts) } label: { HStack(spacing: 8) {
                        ForEach(HotKeyCenter.Action.allCases) { a in
                            if let s = hotKeys.shortcut(a) {
                                KeyCap(text: s.display).help(a.title)
                            }
                        }
                        Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.tertiary)
                    } }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}

/// A shortcut drawn as a small key cap.
struct KeyCap: View {
    let text: String
    var body: some View {
        Text(text).font(.system(size: 11.5, weight: .medium)).foregroundStyle(Theme.primary.opacity(0.9))
            .lineLimit(1).fixedSize()
            .padding(.horizontal, 7).padding(.vertical, 3)
            .background(RoundedRectangle(cornerRadius: 5).fill(SettingsStyle.field))
            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(SettingsStyle.cardEdge, lineWidth: 1))
    }
}

struct ShortcutsPane: View {
    private let center = HotKeyCenter.shared

    var body: some View {
        SettingsPage(pane: .shortcuts) {
            SettingsSection(title: "System-wide",
                            footer: "A gold dot means Iris holds the key. Iris refuses a shortcut another app holds, one macOS uses, or one that would stop a key typing.") {
                ForEach(HotKeyCenter.Action.general) { a in
                    SettingsRow(a.key) {
                        ShortcutRecorder(current: center.shortcut(a), status: center.status[a]) { center.set($0, for: a) }
                    }
                }
                CaptureShortcutsLink() // Capture's keys live in Settings › Capture (I-110)
            }
            SettingsSection(title: "Inside the island", footer: "These work while the island has the keyboard (opened with the shortcut or a click).") {
                SettingsRow("action.islandKeys", label: "Pages", help: "⌃Tab / ⌃⇧Tab from anywhere. ← → also switch pages on Clipboard.") { keys(["⌃Tab", "⌘1", "…", "⌘3"]) }
                SettingsRow("action.islandKeys.grid", label: "Move through the Shelf and Tools grids", help: "⇧ extends the Shelf selection.") { keys(["←", "→", "↑", "↓"]) }
                SettingsRow("action.islandKeys.return", label: "Open · run · send the focused item") { keys(["↩"]) }
                SettingsRow("action.islandKeys.ql", label: "Quick Look the Shelf selection") { keys(["Space"]) }
                SettingsRow("action.islandKeys.remove", label: "Remove from the Shelf · delete a clip") { keys(["⌘⌫"]) }
                SettingsRow("action.islandKeys.undo", label: "Undo the last removal, clear or rename", help: "Also in the sidebar, for a minute after.") { keys(["⌘Z"]) }
                SettingsRow("action.islandKeys.paste", label: "Paste onto the Shelf") { keys(["⌘V"]) }
                SettingsRow("action.islandKeys.stack", label: "Stack · unstack") { keys(["⌘G", "⌘⇧G"]) }
                SettingsRow("action.islandKeys.pin", label: "Pin · AirDrop") { keys(["⌘P", "⌘⇧A"]) }
                SettingsRow("action.islandKeys.settings", label: "Settings") { keys(["⌘,"]) }
                SettingsRow("action.islandKeys.close", label: "Close") { keys(["Esc"]) }
            }
            Button("Restore the default shortcuts") {
                HotKeyCenter.Action.allCases.forEach { center.reset($0) }
            }
            .buttonStyle(.borderless).font(.system(size: 12)).foregroundStyle(Theme.secondary)
        }
    }

    private func keys(_ k: [String]) -> some View {
        HStack(spacing: 5) { ForEach(k, id: \.self) { $0 == "…" ? AnyView(Text("…").foregroundStyle(Theme.tertiary)) : AnyView(KeyCap(text: $0)) } }
    }
}

struct IslandPane: View {
    @Bindable private var settings = IrisSettings.shared
    @Bindable private var island = IslandPrefs.shared
    private let store = PrefStore.shared
    private typealias K = IrisPrefs.Key

    static let rememberChoices: [(Double, String)] = [(0, "Never"), (15, "15 seconds"), (30, "30 seconds"), (60, "1 minute"),
                                                      (120, "2 minutes"), (300, "5 minutes"), (900, "15 minutes")]

    var body: some View {
        SettingsPage(pane: .island) {
            SettingsSection(title: "Displays", footer: "On a display without a camera, Iris draws its own pill in the middle of the menu bar.") {
                SettingsMenu(id: QuietPrefs.Key.displayMode, selection: Binding(
                    get: { QuietPrefs.shared.displayMode.rawValue },
                    set: { QuietPrefs.shared.displayMode = IslandDisplayMode(rawValue: $0) ?? .pointer }),
                             options: IslandDisplayMode.allCases.map { ($0.rawValue, $0.title) })
            }
            SettingsSection(title: "Opening") {
                SettingsMenu(id: K.defaultPage, selection: store.stringBinding(K.defaultPage),
                             options: IslandPage.allCases.map { ($0.rawValue, $0.title) })
                SettingsMenu(id: "islandRememberSeconds", selection: rememberBinding, options: rememberOptions)
            }
            SettingsSection(title: "Timing") {
                SettingsSlider(id: K.pillDwell, value: store.doubleBinding(K.pillDwell), range: 0...0.6, step: 0.01,
                               format: { String(format: "%.2f s", $0) })
                SettingsSlider(id: K.edgeDwell, value: store.doubleBinding(K.edgeDwell), range: 0...0.6, step: 0.01,
                               format: { String(format: "%.2f s", $0) })
                SettingsSlider(id: K.leaveMargin, value: store.doubleBinding(K.leaveMargin), range: 20...240, step: 5,
                               format: { "\(Int($0)) pt" })
            }
            SettingsSection(title: "Notices stay for", footer: "A notice under the pointer stays a little longer.") {
                SettingsSlider(id: K.noticeSuccess, value: store.doubleBinding(K.noticeSuccess), range: 1...10)
                SettingsSlider(id: K.noticeFailure, value: store.doubleBinding(K.noticeFailure), range: 2...20)
            }
            SettingsSection(title: "Fit", footer: "Match Iris's pill to macOS's by eye. The pill previews while you drag.") {
                SettingsSlider(id: IrisSettings.Key.wingTop, value: $settings.wingTop, range: 0...14, format: { String(format: "%.1f pt", $0) })
                SettingsSlider(id: IrisSettings.Key.wingHeight, value: $settings.wingHeight, range: 32...60, format: { String(format: "%.1f pt", $0) })
            }
        }
    }

    private var rememberBinding: Binding<Double> {
        Binding(get: { island.rememberSeconds }, set: { island.rememberSeconds = $0 })
    }

    /// The presets, plus the current value when it's something else (set by hand).
    private var rememberOptions: [(Double, String)] {
        let v = island.rememberSeconds
        return Self.rememberChoices.contains { $0.0 == v } ? Self.rememberChoices : Self.rememberChoices + [(v, "\(Int(v)) seconds")]
    }
}

/// General › Quiet (I-92, I-93): when notices wait, hiding from recordings, and Pause.
struct QuietSection: View {
    @Bindable private var quiet = QuietPrefs.shared
    private let pause = IrisPause.shared

    var body: some View {
        SettingsSection(title: "Quiet", footer: "Held notices come back as one capsule when you're done; click it for the sidebar.") {
            SettingsToggle(id: QuietPrefs.Key.fullScreen, isOn: $quiet.quietInFullScreen)
            SettingsToggle(id: QuietPrefs.Key.sharing, isOn: $quiet.quietWhenSharing)
            SettingsToggle(id: QuietPrefs.Key.focus, isOn: $quiet.quietInFocus)
            SettingsToggle(id: QuietPrefs.Key.hideFromRecordings, isOn: $quiet.hideFromRecordings)
            SettingsRow("action.pause", label: "Pause Iris", help: pause.isPaused ? pause.label : "Also in the pill's right-click menu.") {
                if pause.isPaused {
                    RowButton("Resume") { pause.resume() }
                } else {
                    RowButton("Pause for 1 hour") { pause.pause(.hour) }
                }
            }
        }
    }
}
