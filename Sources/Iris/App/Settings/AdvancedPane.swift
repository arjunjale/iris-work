import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct AdvancedPane: View {
    let core: IrisCore
    @Bindable var settings: IrisSettings
    private let store = PrefStore.shared
    @State private var confirmResetAll = false
    @State private var note: String?
    @State private var noteIsError = false

    init(core: IrisCore) {
        self.core = core
        settings = core.settings
    }

    var body: some View {
        SettingsPage(pane: .advanced, resettable: false) {
            SettingsSection(title: "Diagnostics") {
                SettingsToggle(id: IrisPrefs.Key.debugLog, isOn: store.boolBinding(IrisPrefs.Key.debugLog))
                SettingsRow("action.logFile", label: "Log file", help: logSize) {
                    RowButton("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([DebugLog.url]) }
                }
            }
            SettingsSection(title: "These settings",
                            footer: "Exports are JSON (format \(IrisPrefs.exportVersion)): settings only, never history or anything secret. Imported watched-folder rules arrive switched off.") {
                SettingsRow("action.export", label: "Export…", help: "Save every setting you changed to a file.") {
                    RowButton("Export…") { export() }
                }
                SettingsRow("action.import", label: "Import…", help: "Apply a file exported from this or another Mac.") {
                    RowButton("Import…") { importFile() }
                }
                SettingsRow("action.resetAll", label: "Reset all", help: "Every setting back to its default. Your Shelf, clipboard history and outcomes stay.") {
                    RowButton("Reset All…", role: .destructive) { confirmResetAll = true }
                        .confirmationDialog("Reset every Iris setting?", isPresented: $confirmResetAll) {
                            Button("Reset All", role: .destructive) {
                                SettingsActions.resetAll()
                                show("Every setting is back to its default.")
                            }
                        } message: { Text("Shortcuts, rules, presets and options go back to the defaults. Launch at login is left as it is.") }
                }
            }
            if let note {
                Text(note).font(.system(size: 12)).foregroundStyle(noteIsError ? SettingsStyle.problem : SettingsStyle.gold)
                    .padding(.horizontal, 4).transition(.opacity)
            }
            SettingsSection(title: "About") {
                SettingsRow("action.about", label: "Iris", help: "The overlay above every window: island, Shelf, Tools, Clipboard.") {
                    VStack(alignment: .trailing, spacing: 2) {
                        let i = SettingsActions.appInfo
                        Text("Version \(i["version"] ?? "?") · build \(i["build"] ?? "?")").font(.system(size: 12)).monospacedDigit()
                        Text("commit \(i["commit"] ?? "?") · macOS \(ProcessInfo.processInfo.operatingSystemVersionString)")
                            .font(.system(size: 11)).foregroundStyle(Theme.tertiary).textSelection(.enabled)
                    }
                }
                SettingsRow("action.about.path", label: "Installed at") {
                    Text((Bundle.main.bundlePath as NSString).abbreviatingWithTildeInPath).font(.system(size: 11.5))
                        .foregroundStyle(Theme.secondary).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                }
            }
        }
    }

    private var logSize: String {
        let bytes = (try? FileManager.default.attributesOfItem(atPath: DebugLog.url.path)[.size] as? Int64) ?? 0
        return "~/Library/Logs/iris.log · \(SidebarFormat.bytes(bytes)), rotates at 5 MB."
    }

    private func show(_ text: String, error: Bool = false) {
        withAnimation { note = text; noteIsError = error }
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { withAnimation { if note == text { note = nil } } }
    }

    private func export() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "Iris Settings \(Date.now.formatted(.iso8601.year().month().day())).json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try SettingsActions.exportData().write(to: url, options: .atomic)
            show("Exported to \(url.lastPathComponent).")
        } catch {
            show("Couldn't export: \(error.localizedDescription)", error: true)
        }
    }

    private func importFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let r = try SettingsActions.importData(try Data(contentsOf: url))
            var s = "Imported \(r.applied.count) setting\(r.applied.count == 1 ? "" : "s")."
            if !r.skipped.isEmpty { s += " Skipped \(r.skipped.count)." }
            if r.rulesSwitchedOff > 0 { s += " \(r.rulesSwitchedOff) rule\(r.rulesSwitchedOff == 1 ? "" : "s") arrived switched off." }
            show(s)
        } catch {
            show(error.localizedDescription, error: true)
        }
    }
}
