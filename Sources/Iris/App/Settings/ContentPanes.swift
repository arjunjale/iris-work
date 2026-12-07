import AppKit
import SwiftUI
import UniformTypeIdentifiers

// Drop & Actions, Shelf & Tools, Clipboard.

struct DropPane: View {
    @Bindable private var prefs = ActionPrefs.shared
    @Bindable private var island = IslandPrefs.shared

    var body: some View {
        SettingsPage(pane: .drop) {
            SettingsSection(title: "Instant actions", footer: "Hold one key while you let go on the droplet; the droplet names the action as you hold it. Several held: ⌘ wins, then ⌥, ⇧, ⌃.") {
                SettingsToggle(id: ActionPrefs.Key.instantEnabled, isOn: $prefs.instantEnabled)
                ForEach(ActionModifier.allCases) { m in
                    SettingsRow(m == .command ? "actions.modifier." : "actions.modifier.\(m.rawValue)",
                                label: "\(m.symbol)  \(m.title)", help: "") {
                        Picker("", selection: binding(m)) {
                            ForEach(ActionPrefs.actionChoices, id: \.self) { Text($0.title).tag($0) }
                        }
                        .labelsHidden().pickerStyle(.menu).controlSize(.small).frame(width: 210)
                        .disabled(!prefs.instantEnabled)
                    }
                }
                SettingsRow("action.resetModifiers", label: "Defaults", help: "⌘ zip · ⌥ convert · ⇧ remove metadata · ⌃ AirDrop") {
                    RowButton("Reset") { prefs.resetModifierActions() }
                }
            }
            SettingsSection(title: "⌥ Convert does", footer: "Results go next to the original, under a free name. Never over anything.") {
                ForEach(ToolFileKind.allCases.filter { !Self.tools(for: $0).isEmpty }, id: \.self) { kind in
                    ConvertPresetRow(kind: kind, prefs: prefs)
                }
            }
            SettingsSection(title: "Drags") {
                SettingsToggle(id: IslandPrefs.Key.shelfKeepsOpenDuringDrags, isOn: $island.shelfKeepsOpenDuringDrags)
            }
        }
    }

    private func binding(_ m: ActionModifier) -> Binding<IrisActionSpec> {
        Binding(get: { prefs.action(for: m) }, set: { prefs.setAction($0, for: m) })
    }

    /// Tools that convert one file of this kind into another (nothing in place).
    static func tools(for kind: ToolFileKind) -> [IrisTool] {
        ToolRegistry.all.filter {
            !$0.inPlace && $0.accepts.kinds.contains(kind) && $0.accepts.minFiles <= 1
                && $0.accepts.kinds.count < ToolFileKind.allCases.count // not the "any file" tools (zip, checksums…)
        }
    }

    static func kindTitle(_ k: ToolFileKind) -> String {
        switch k {
        case .image: "Images"
        case .raw: "RAW photos"
        case .video: "Video"
        case .audio: "Audio"
        case .pdf: "PDFs"
        case .document: "Documents"
        case .archive: "Archives"
        case .folder: "Folders"
        case .other: "Other files"
        }
    }
}

/// One kind: which tool, and that tool's choice options right under it.
struct ConvertPresetRow: View {
    let kind: ToolFileKind
    @Bindable var prefs: ActionPrefs

    var body: some View {
        let preset = prefs.convertPreset(for: kind)
        let tools = DropPane.tools(for: kind)
        SettingsRow("actions.convert.\(kind.rawValue)", label: DropPane.kindTitle(kind), help: "") {
            VStack(alignment: .trailing, spacing: 6) {
                Picker("", selection: Binding(get: { preset?.toolId ?? "" }, set: { id in
                    prefs.setConvertPreset(id.isEmpty ? nil : ToolPreset(toolId: id), for: kind)
                })) {
                    Text("Don't convert").tag("")
                    Divider()
                    ForEach(tools) { Text($0.title).tag($0.id) }
                }
                .labelsHidden().pickerStyle(.menu).controlSize(.small).fixedSize()
                if let preset, let tool = preset.tool {
                    let values = preset.resolvedValues(for: tool)
                    let options = tool.options.filter { o in
                        if case .choice = o.kind { return o.visible?(values) ?? true }
                        return false
                    }
                    if !options.isEmpty {
                        // One option per line, so a tool with three options never widens the pane.
                        VStack(alignment: .trailing, spacing: 4) {
                            ForEach(options) { o in
                                if case .choice(let choices) = o.kind {
                                    Picker(o.title, selection: Binding(get: { values[o.id] }, set: { v in
                                        var p = preset
                                        p.values[o.id] = v
                                        prefs.setConvertPreset(p, for: kind)
                                    })) {
                                        ForEach(choices) { Text($0.title).tag($0.id) }
                                    }
                                    .pickerStyle(.menu).controlSize(.small).fixedSize()
                                    .font(.system(size: 11))
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}

struct ShelfPane: View {
    @Bindable private var tools = ToolEngine.shared
    private let store = PrefStore.shared
    private let shelf = IrisServices.shared.shelf
    @State private var confirmClear = false
    @State private var confirmForget = false
    private typealias K = IrisPrefs.Key

    var body: some View {
        SettingsPage(pane: .shelf) {
            SettingsSection(title: "Tools") {
                SettingsMenu(id: ToolEngine.saveToShelfKey, selection: $tools.saveToShelf,
                             options: [(false, "Next to the original"), (true, "Iris's folder + the Shelf")])
                SettingsToggle(id: AskModel.useModelKey, isOn: store.boolBinding(AskModel.useModelKey))
                SettingsRow("action.askModelStatus", label: "Apple Intelligence", help: "Ask plans with the on-device model; without it, by keywords.") {
                    Text(TextTools.languageModelProblem ?? "Ready on this Mac").font(.system(size: 12))
                        .foregroundStyle(TextTools.languageModelProblem == nil ? Theme.secondary : Theme.overdue)
                        .lineLimit(2).multilineTextAlignment(.trailing).frame(maxWidth: 260, alignment: .trailing)
                }
                SettingsRow("tools.values.", label: "Remembered tool options", help: "\(rememberedCount) tools remember what you last chose (never a password).") {
                    RowButton("Forget…") { confirmForget = true }
                        .disabled(rememberedCount == 0)
                        .confirmationDialog("Forget the options every tool remembers?", isPresented: $confirmForget) {
                            Button("Forget", role: .destructive) { forgetToolOptions() }
                        }
                }
            }
            SettingsSection(title: "Shelf", footer: "Pinned items never count and never go. Files you dropped stay where they are: the Shelf only points at them.") {
                SettingsStepper(id: K.shelfMaxItems, value: store.intBinding(K.shelfMaxItems), range: 20...5_000, step: 20,
                                format: { "\($0) items" })
                SettingsStepper(id: K.shelfMaxGB, value: Binding(get: { store.int(K.shelfMaxGB) }, set: { store.set(Double($0), K.shelfMaxGB) }),
                                range: 1...200, format: { "\($0) GB" })
                SettingsRow("action.shelfUsage", label: "Now", help: nil) {
                    Text("\(shelf.items.count) items · \(SidebarFormat.bytes(shelf.totalBytes)) of Iris's files")
                        .font(.system(size: 12)).foregroundStyle(Theme.secondary).monospacedDigit()
                }
                SettingsRow("action.shelfFolder", label: "Iris's folder", help: "Tool results and copied images.") {
                    RowButton("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([shelf.directory]) }
                }
                SettingsRow("action.shelfClear", label: "Clear unpinned items", help: "Copies Iris made go to the Trash.") {
                    RowButton("Clear…", role: .destructive) { confirmClear = true }
                        .confirmationDialog("Clear every unpinned Shelf item?", isPresented: $confirmClear) {
                            Button("Clear", role: .destructive) { for i in shelf.items where !i.isPinned { _ = shelf.remove(i.id) } }
                        } message: { Text("Pinned items stay. Iris's own copies go to the Trash.") }
                }
            }
            SettingsSection(title: "Sidebar") {
                SettingsStepper(id: K.outcomesLimit, value: store.intBinding(K.outcomesLimit), range: 20...5_000, step: 20,
                                format: { "\($0) outcomes" })
            }
        }
    }

    private var rememberedCount: Int {
        _ = store.version
        return IrisPrefs.storedKeys(.standard, domain: IrisPrefs.domain).filter { $0.hasPrefix("tools.values.") }.count
    }

    private func forgetToolOptions() {
        for k in IrisPrefs.storedKeys(.standard, domain: IrisPrefs.domain) where k.hasPrefix("tools.values.") {
            UserDefaults.standard.removeObject(forKey: k)
        }
        store.touch()
    }
}

// ClipboardPane: App/Settings/ClipboardPane.swift (clipboard 2, I-120…I-127).

/// Apps whose copies Iris never reads: a chip per app, + picks an app from /Applications.
struct ExcludedAppsRow: View {
    let store: PrefStore
    private let key = IrisPrefs.Key.clipExcludedApps

    var body: some View {
        let ids = store.strings(key)
        SettingsRow(key, stacked: true) {
            FlowChips(ids: ids, remove: { id in store.set(ids.filter { $0 != id }, key) }) {
                RowButton("Add App…") { pick(ids) }
            }
        }
    }

    private func pick(_ ids: [String]) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowsMultipleSelection = true
        panel.prompt = "Exclude"
        guard panel.runModal() == .OK else { return }
        let new = panel.urls.compactMap { Bundle(url: $0)?.bundleIdentifier }.filter { !ids.contains($0) }
        if !new.isEmpty { store.set(ids + new, key) }
    }
}

/// Bundle ids as removable chips (icon + name).
struct FlowChips<Trailing: View>: View {
    let ids: [String]
    let remove: (String) -> Void
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if ids.isEmpty {
                Text("None yet.").font(.system(size: 12)).foregroundStyle(Theme.tertiary)
            }
            ForEach(ids, id: \.self) { id in
                HStack(spacing: 8) {
                    if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
                        Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().frame(width: 16, height: 16)
                        Text(FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: ""))
                            .font(.system(size: 12))
                    } else {
                        Text(id).font(.system(size: 12))
                    }
                    Text(id).font(.system(size: 10.5)).foregroundStyle(Theme.tertiary)
                    Spacer()
                    Button { remove(id) } label: { Image(systemName: "minus.circle.fill").foregroundStyle(Theme.tertiary) }
                        .buttonStyle(.plain).help("Read copies from this app again")
                }
            }
            trailing()
        }
    }
}
