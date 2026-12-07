import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Watched folders (I-47): pause, presets, the rules (inline editor), recent activity.
struct AutomationPane: View {
    private let engine = AutomationEngine.shared
    @Bindable private var prefs = ActionPrefs.shared
    @State private var open: UUID?
    @State private var confirmClear = false

    var body: some View {
        SettingsPage(pane: .automation) {
            SettingsSection {
                SettingsRow("automation.paused") {
                    HStack(spacing: 12) {
                        if prefs.automationPaused { StatusBadge(text: "Paused", tone: .neutral) }
                        else if !engine.watching.isEmpty { StatusBadge(text: "Watching \(engine.watching.count) folder\(engine.watching.count == 1 ? "" : "s")", tone: .good) }
                        Toggle("", isOn: Binding(get: { engine.paused }, set: { engine.paused = $0 }))
                            .labelsHidden().toggleStyle(GoldSwitch())
                    }
                }
            }
            SettingsSection(title: "Presets", footer: "None is on until you switch it on. Turning one off keeps its rule, switched off.") {
                ForEach(engine.presets) { p in
                    SettingsRow(p.id == engine.presets.first?.id ? "action.presets" : "preset.\(p.id)", label: p.title, help: p.summary) {
                        Toggle("", isOn: Binding(get: { engine.isPresetEnabled(p.id) }, set: { engine.setPreset(p.id, enabled: $0) }))
                            .labelsHidden().toggleStyle(GoldSwitch())
                    }
                }
            }
            SettingsSection(title: "Rules", footer: "A file runs once, after it stops changing. Partial downloads, hidden files and Iris's own results are ignored.") {
                ForEach(prefs.rules) { rule in
                    RuleRow(rule: rule, expanded: open == rule.id) { open = open == rule.id ? nil : rule.id }
                }
                SettingsRow(prefs.rules.isEmpty ? "automation.rules" : "action.addRule",
                            label: prefs.rules.isEmpty ? "No rules yet" : "New rule",
                            help: prefs.rules.isEmpty ? "Pick a folder, what to match, and what to do." : nil) {
                    RowButton("Add Rule") { addRule() }
                }
            }
            SettingsSection(title: "Recent activity") {
                if engine.history.isEmpty {
                    SettingsRow("action.automationHistory", label: "Nothing has run yet") { EmptyView() }
                } else {
                    ForEach(engine.history.prefix(8)) { run in RunRow(run: run) }
                    SettingsRow("action.automationHistory", label: "\(engine.history.count) runs kept") {
                        RowButton("Clear") { engine.clearHistory() }
                    }
                }
            }
        }
    }

    private func addRule() {
        let r = WatchRule(name: "New rule", folder: "~/Downloads", action: .shelf)
        engine.add(r)
        open = r.id
    }
}

private struct RunRow: View {
    let run: AutomationRun
    var body: some View {
        HStack(spacing: 10) {
            Circle().fill(run.ok ? SettingsStyle.gold : SettingsStyle.problem).frame(width: 6, height: 6)
            VStack(alignment: .leading, spacing: 1) {
                Text((run.file as NSString).lastPathComponent).font(.system(size: 12)).lineLimit(1).truncationMode(.middle)
                Text("\(run.ruleName) · \(run.message)").font(.system(size: 11)).foregroundStyle(Theme.secondary).lineLimit(1)
            }
            Spacer()
            Text(run.at, style: .relative).font(.system(size: 11)).foregroundStyle(Theme.tertiary).monospacedDigit()
        }
        .padding(.horizontal, SettingsStyle.rowPadH).padding(.vertical, 7)
    }
}

/// A rule: summary line (switch, name, folder → action, last run); expanded, its editor.
private struct RuleRow: View {
    let rule: WatchRule
    let expanded: Bool
    let toggleExpanded: () -> Void
    private let engine = AutomationEngine.shared
    @State private var confirmDelete = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Button(action: toggleExpanded) {
                    HStack(spacing: 10) {
                        Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold))
                            .rotationEffect(.degrees(expanded ? 90 : 0)).foregroundStyle(Theme.tertiary).frame(width: 10)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(rule.name).font(.system(size: 13))
                            Text(summary).font(.system(size: 11)).foregroundStyle(Theme.secondary).lineLimit(1).truncationMode(.middle)
                        }
                        Spacer(minLength: 8)
                        if let last = engine.lastRun(for: rule.id) {
                            Text(last.ok ? "ran" : "failed").font(.system(size: 11))
                                .foregroundStyle(last.ok ? Theme.tertiary : SettingsStyle.problem)
                            Text(last.at, style: .relative).font(.system(size: 11)).foregroundStyle(Theme.tertiary).monospacedDigit()
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                Toggle("", isOn: Binding(get: { rule.enabled }, set: { engine.setEnabled(rule.id, $0) }))
                    .labelsHidden().toggleStyle(GoldSwitch())
            }
            .padding(.horizontal, SettingsStyle.rowPadH).padding(.vertical, SettingsStyle.rowPadV)
            if expanded { editor.padding(.horizontal, SettingsStyle.rowPadH + 20).padding(.bottom, 12) }
        }
        .id("rule.\(rule.id)")
    }

    private var summary: String {
        let folder = (rule.folder as NSString).abbreviatingWithTildeInPath
        return "\(folder) · \(RuleFilterKind.describe(rule.filter)) → \(rule.action.title)"
    }

    private func update(_ change: (inout WatchRule) -> Void) {
        var r = engine.rule(rule.id) ?? rule
        change(&r)
        engine.update(r)
    }

    private var editor: some View {
        VStack(alignment: .leading, spacing: 10) {
            field("Name") {
                TextField("", text: Binding(get: { rule.name }, set: { v in update { $0.name = v } }))
                    .textFieldStyle(.roundedBorder).controlSize(.small).frame(width: 260)
            }
            field("Folder") {
                HStack(spacing: 8) {
                    Text((rule.folder as NSString).abbreviatingWithTildeInPath).font(.system(size: 12)).lineLimit(1).truncationMode(.middle)
                        .frame(maxWidth: 220, alignment: .leading)
                    RowButton("Choose…") { chooseFolder() }
                }
            }
            field("Match") {
                Picker("", selection: Binding(get: { RuleFilterKind.of(rule.filter) }, set: { k in if k != .other { update { $0.filter.types = k.types } } })) {
                    ForEach(RuleFilterKind.allCases.filter { $0 != .other || RuleFilterKind.of(rule.filter) == .other }, id: \.self) { Text($0.title).tag($0) }
                }
                .labelsHidden().pickerStyle(.menu).controlSize(.small).frame(width: 150)
            }
            field("Extensions") {
                TextField("stl, 3mf (any)", text: Binding(get: { rule.filter.extensions.joined(separator: ", ") }, set: { v in
                    update { $0.filter.extensions = v.split(separator: ",").map { $0.trimmingCharacters(in: CharacterSet(charactersIn: ". ")) }.filter { !$0.isEmpty } }
                }))
                .textFieldStyle(.roundedBorder).controlSize(.small).frame(width: 200)
            }
            field("Name matches") {
                TextField("Screenshot* (any)", text: Binding(get: { rule.filter.nameGlob ?? "" }, set: { v in update { $0.filter.nameGlob = v.isEmpty ? nil : v } }))
                    .textFieldStyle(.roundedBorder).controlSize(.small).frame(width: 200)
            }
            field("") {
                HStack(spacing: 16) {
                    Toggle("Subfolders too", isOn: Binding(get: { rule.filter.includeSubfolders }, set: { v in update { $0.filter.includeSubfolders = v } }))
                    Toggle("Only new files", isOn: Binding(get: { rule.onlyNewFiles }, set: { v in update { $0.onlyNewFiles = v } }))
                }
                .toggleStyle(.checkbox).controlSize(.small).font(.system(size: 12))
            }
            field("Then") {
                HStack(spacing: 10) {
                    Picker("", selection: Binding(get: { rule.action }, set: { v in update { $0.action = v } })) {
                        ForEach(actionChoices, id: \.self) { Text($0.title).tag($0) }
                    }
                    .labelsHidden().pickerStyle(.menu).controlSize(.small).frame(width: 220)
                    if rule.action.kind == .tool || rule.action.kind == .convert {
                        Toggle("Results to Shelf", isOn: Binding(get: { rule.action.resultsToShelf == true }, set: { v in
                            update { $0.action.resultsToShelf = v ? true : nil }
                        }))
                        .toggleStyle(.checkbox).controlSize(.small).font(.system(size: 12))
                    }
                    if rule.action.kind == .move {
                        RowButton("To…") { chooseMoveFolder() }
                    }
                }
            }
            field("Wait") {
                Stepper(value: Binding(get: { rule.settleSeconds }, set: { v in update { $0.settleSeconds = v } }), in: 1...60, step: 1) {
                    Text("\(Int(rule.settleSeconds)) s after the file stops changing").font(.system(size: 12)).foregroundStyle(Theme.secondary)
                }
                .controlSize(.small)
            }
            let runs = engine.runs(for: rule.id, limit: 3)
            if !runs.isEmpty {
                field("Last runs") {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(runs) { r in
                            Text("\(r.ok ? "✓" : "✕") \((r.file as NSString).lastPathComponent) · \(r.message)")
                                .font(.system(size: 11)).foregroundStyle(r.ok ? Theme.secondary : SettingsStyle.problem).lineLimit(1)
                        }
                    }
                }
            }
            HStack {
                Spacer()
                RowButton("Delete Rule…", role: .destructive) { confirmDelete = true }
                    .confirmationDialog("Delete “\(rule.name)”?", isPresented: $confirmDelete) {
                        Button("Delete", role: .destructive) { engine.remove(rule.id) }
                    } message: { Text("Files it already handled stay where they are.") }
            }
        }
    }

    private var actionChoices: [IrisActionSpec] {
        var c = ActionPrefs.actionChoices.filter { $0.kind != .none && $0.kind != .airdrop } // AirDrop needs you there
        if rule.action.kind == .move || !c.contains(rule.action) { c.insert(rule.action, at: 0) }
        if !c.contains(where: { $0.kind == .move }) { c.append(.move(to: "~/Documents")) }
        return c
    }

    private func field<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(title).font(.system(size: 12)).foregroundStyle(Theme.secondary).frame(width: 92, alignment: .trailing)
            content()
            Spacer(minLength: 0)
        }
    }

    private func pickFolder(start: String) -> String? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = URL(fileURLWithPath: (start as NSString).expandingTildeInPath)
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        return (url.path as NSString).abbreviatingWithTildeInPath
    }

    private func chooseFolder() {
        if let f = pickFolder(start: rule.folder) { update { $0.folder = f } }
    }

    private func chooseMoveFolder() {
        if let f = pickFolder(start: rule.action.folder ?? "~") { update { $0.action = .move(to: f) } }
    }
}

/// The "Match" menu: a kind of file (UTType), or any.
enum RuleFilterKind: String, CaseIterable, Sendable {
    case any, images, movies, audio, pdfs, documents, archives, other

    var title: String {
        switch self {
        case .any: "Any file"
        case .images: "Images"
        case .movies: "Videos"
        case .audio: "Audio"
        case .pdfs: "PDFs"
        case .documents: "Text & documents"
        case .archives: "Archives"
        case .other: "Custom types"
        }
    }

    var types: [String] {
        switch self {
        case .any, .other: []
        case .images: [UTType.image.identifier]
        case .movies: [UTType.movie.identifier]
        case .audio: [UTType.audio.identifier]
        case .pdfs: [UTType.pdf.identifier]
        case .documents: [UTType.text.identifier, UTType.rtf.identifier]
        case .archives: [UTType.archive.identifier]
        }
    }

    static func of(_ f: WatchFilter) -> RuleFilterKind {
        if f.types.isEmpty { return .any }
        return allCases.first { $0 != .any && $0 != .other && Set($0.types) == Set(f.types) } ?? .other
    }

    static func describe(_ f: WatchFilter) -> String {
        var parts: [String] = []
        let k = of(f)
        if k != .any { parts.append(k.title.lowercased()) }
        if !f.extensions.isEmpty { parts.append(f.extensions.map { ".\($0)" }.joined(separator: " ")) }
        if let g = f.nameGlob, !g.isEmpty { parts.append("“\(g)”") }
        return parts.isEmpty ? "any file" : parts.joined(separator: " · ")
    }
}
