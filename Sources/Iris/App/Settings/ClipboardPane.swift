import AppKit
import Observation
import SwiftUI
import UniformTypeIdentifiers

/// Settings › Clipboard (I-32, I-71; clipboard 2, I-120…I-127): history and its caps, privacy
/// (excluded apps, password managers, likely secrets, pause), the paste stack, pinboards
/// (rename, colour, order, delete, export) and snippets (edit with a placeholder guide).
struct ClipboardPane: View {
    private let store = PrefStore.shared
    private let clipboard = IrisServices.shared.clipboard
    @State private var confirmClear = false
    @State private var shortcutMessage: String?
    private typealias K = IrisPrefs.Key
    private typealias C = ClipboardPrefs.Key

    /// The snippet the editor shows (the island's "Edit" opens it here).
    static var editing: UUID? {
        get { ClipboardPaneNav.shared.editing }
        set { ClipboardPaneNav.shared.editing = newValue }
    }

    static let ageChoices: [(Int, String)] = [(0, "Never"), (1, "1 day"), (7, "7 days"), (30, "30 days"), (90, "90 days"), (365, "1 year")]
    static let sizeChoices: [(Int, String)] = [(100, "100 MB"), (250, "250 MB"), (500, "500 MB"), (1_000, "1 GB"), (2_000, "2 GB"), (5_000, "5 GB")]

    var body: some View {
        SettingsPage(pane: .clipboard) {
            SettingsSection(title: "History", footer: "Changes to Keep, Forget after and the size apply a second after you stop changing them, and never remove pinned clips.") {
                SettingsToggle(id: K.clipEnabled, isOn: store.boolBinding(K.clipEnabled))
                SettingsStepper(id: K.clipLimit, value: store.intBinding(K.clipLimit), range: 10...5_000, step: 50,
                                format: { "\($0) clips" })
                SettingsMenu(id: K.clipMaxAgeDays, selection: store.intBinding(K.clipMaxAgeDays), options: Self.ageChoices)
                SettingsMenu(id: C.maxMB, selection: store.intBinding(C.maxMB), options: Self.sizeChoices)
                SettingsToggle(id: C.ocr, isOn: store.boolBinding(C.ocr))
                SettingsRow("action.clipClear", label: "Clear history", help: "\(clipboard.history.count) clips, \(clipboard.history.filter(\.isPinned).count) pinned.") {
                    RowButton("Clear…", role: .destructive) { confirmClear = true }
                        .confirmationDialog("Clear clipboard history?", isPresented: $confirmClear) {
                            Button("Clear Unpinned", role: .destructive) { clipboard.clearUnpinned() }
                            Button("Clear Everything", role: .destructive) { clipboard.clear() }
                        }
                }
            }
            SettingsSection(title: "Privacy", footer: "Copies marked concealed or transient (how password managers mark theirs) are never read, whatever app they come from. Nothing in the history leaves this Mac unless you act on it.") {
                ExcludedAppsRow(store: store)
                SettingsRow("action.passwordManagers", label: "Password managers", help: "1Password, Bitwarden, Passwords, Keychain Access, KeePassXC, LastPass, Dashlane, Enpass, Strongbox, Proton Pass.") {
                    StatusBadge(text: "Always skipped", tone: .good)
                }
                SettingsMenu(id: C.secrets, help: secretsHelp, selection: store.stringBinding(C.secrets),
                             options: ClipSecretPolicy.allCases.map { ($0.rawValue, $0.title) })
                pauseRow
            }
            SettingsSection(title: "Paste stack", footer: "Collect, then copy several things; Paste next puts them into any app in the order you copied. Set the keys under Shortcuts, or use the suggested ones.") {
                SettingsMenu(id: C.stackSeparator, selection: store.stringBinding(C.stackSeparator),
                             options: ClipStackSeparator.allCases.map { ($0.rawValue, $0.title) })
                SettingsToggle(id: C.restoreAfterPaste, isOn: store.boolBinding(C.restoreAfterPaste))
                SettingsRow("action.clipShortcuts", label: "Shortcuts", help: shortcutMessage ?? shortcutSummary) {
                    RowButton("Use ⌃⌥C · ⌃⌥V · ⌃⌥S") { useSuggested() }
                }
            }
            PinboardsSection(clipboard: clipboard)
            SnippetsSection(store: clipboard.snippets)
        }
    }

    private var secretsHelp: String {
        let n = clipboard.skippedSecrets
        return "API keys, tokens, private keys, passwords in a URL. The copy still works." + (n > 0 ? " \(n) not kept since Iris started." : "")
    }

    @ViewBuilder private var pauseRow: some View {
        let _ = store.version
        SettingsRow("action.clipPause", label: "Pause history", help: ClipboardPrefs.pausedUntil().map { until in
            until == .distantFuture ? "Paused until you resume." : "Paused until \(until.formatted(date: .omitted, time: .shortened))."
        } ?? "Nothing you copy is kept while paused.") {
            if ClipboardPrefs.pausedUntil() != nil {
                RowButton("Resume") { ClipboardPrefs.pause(for: nil); store.touch() }
            } else {
                HStack(spacing: 6) {
                    RowButton("10 Minutes") { ClipboardPrefs.pause(for: 600); store.touch() }
                    RowButton("1 Hour") { ClipboardPrefs.pause(for: 3600); store.touch() }
                }
            }
        }
    }

    private var shortcutSummary: String {
        let c = HotKeyCenter.shared
        let parts: [(HotKeyCenter.Action, String)] = [(.clipCollect, "Collect"), (.clipPasteNext, "Paste next"), (.snippets, "Snippets")]
        return parts.map { a, name in "\(name): \(c.shortcut(a)?.display ?? "off")" }.joined(separator: " · ")
    }

    private func useSuggested() {
        var refused: [String] = []
        for (a, s) in ClipboardPrefs.suggested where HotKeyCenter.shared.shortcut(a) == nil {
            if let c = HotKeyCenter.shared.set(s, for: a) { refused.append("\(s.display): \(c.message)") }
        }
        shortcutMessage = refused.isEmpty ? nil : refused.joined(separator: " ")
        store.touch()
    }
}

@MainActor @Observable
final class ClipboardPaneNav {
    static let shared = ClipboardPaneNav()
    var editing: UUID?
}

// MARK: - Pinboards

struct PinboardsSection: View {
    let clipboard: ClipboardWatcher
    @State private var confirmDelete: Pinboard?

    var body: some View {
        let boards = clipboard.boards.boards
        SettingsSection(title: "Pinboards", footer: "A clip on a pinboard is pinned: it never falls off the history. Deleting a pinboard unpins clips that aren't on another one. Drag a clip onto a pinboard's chip on the Clipboard page, or press ⌘P.") {
            if boards.isEmpty {
                SettingsRow("action.pinboards", label: "No pinboards yet", help: "Pin a clip (⌘P on the Clipboard page) and the first one is made.") {
                    RowButton("New Pinboard") { clipboard.boards.create(name: "Pinboard") }
                }
            }
            ForEach(Array(boards.enumerated()), id: \.element.id) { i, b in
                SettingsRow("action.pinboard.\(b.id)", label: b.name, help: "\(b.clips.count) clip\(b.clips.count == 1 ? "" : "s")") {
                    HStack(spacing: 6) {
                        TextField("Name", text: Binding(get: { b.name }, set: { clipboard.boards.rename(b.id, to: $0) }))
                            .textFieldStyle(.roundedBorder).controlSize(.small).frame(width: 130)
                        Menu {
                            ForEach(PinboardPalette.colors.indices, id: \.self) { c in
                                Button(PinboardPalette.colors[c].name + (b.color == c ? " ✓" : "")) { clipboard.boards.recolor(b.id, to: c) }
                            }
                        } label: { Circle().fill(ClipBoardDot.color(b.color)).frame(width: 14, height: 14) }
                            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("Colour")
                        Button { clipboard.boards.move(b.id, by: -1) } label: { Image(systemName: "chevron.up") }
                            .buttonStyle(.borderless).disabled(i == 0).help("Move up")
                        Button { clipboard.boards.move(b.id, by: 1) } label: { Image(systemName: "chevron.down") }
                            .buttonStyle(.borderless).disabled(i == boards.count - 1).help("Move down")
                        Menu("Export") {
                            Button("Text File…") { export(b, .text) }
                            Button("JSON File…") { export(b, .json) }
                        }
                        .menuStyle(.borderlessButton).fixedSize()
                        Button { confirmDelete = b } label: { Image(systemName: "trash") }
                            .buttonStyle(.borderless).help("Delete pinboard")
                    }
                }
            }
            if !boards.isEmpty {
                SettingsRow("action.pinboardNew", label: "Add a pinboard") {
                    RowButton("New Pinboard") { clipboard.boards.create(name: "Pinboard") }
                }
            }
        }
        .confirmationDialog("Delete “\(confirmDelete?.name ?? "")”?", isPresented: Binding(get: { confirmDelete != nil }, set: { if !$0 { confirmDelete = nil } })) {
            Button("Delete Pinboard", role: .destructive) {
                if let b = confirmDelete, let (board, i, unpinned) = clipboard.deleteBoard(b.id) {
                    UndoCenter.shared.register("Deleted the pinboard “\(board.name)”", scope: "pinboards") {
                        clipboard.restoreBoard(board, at: i, unpinned: unpinned)
                    }
                }
                confirmDelete = nil
            }
        } message: {
            Text("Its clips stay in the history; those on no other pinboard are unpinned.")
        }
    }

    private func export(_ b: Pinboard, _ format: PinboardExportFormat) {
        guard let text = clipboard.export(board: b.id, as: format) else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(b.name).\(format.fileExtension)"
        panel.allowedContentTypes = [format == .json ? .json : .plainText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try text.write(to: url, atomically: true, encoding: .utf8)
        } catch {
            NSSound.beep()
        }
    }
}

// MARK: - Snippets

struct SnippetsSection: View {
    let store: SnippetStore
    @Bindable private var nav = ClipboardPaneNav.shared

    var body: some View {
        let list = store.ordered
        SettingsSection(title: "Snippets", footer: "Placeholders: {clipboard} · {date} · {date:yyyy-MM-dd} · {time} · {uuid} · {cursor} (where the caret ends) · {input:Name} (asked before pasting). {{ and }} are plain braces. Typing a keyword to expand a snippet anywhere isn't offered: it needs a key logger watching every app (see DECISIONS I-122).") {
            SettingsRow("action.snippets", label: "\(list.count) snippet\(list.count == 1 ? "" : "s")",
                        help: "Paste one from the Clipboard page's Snippets, or with the Snippets shortcut.") {
                RowButton("New Snippet") { nav.editing = store.add(name: "New snippet", body: "Hello {input:Name},\n{cursor}").id }
            }
            ForEach(list) { s in
                if nav.editing == s.id {
                    SnippetEditor(store: store, snippet: s) { nav.editing = nil }
                } else {
                    SettingsRow("action.snippet.\(s.id)", label: s.name, help: s.body.split(whereSeparator: \.isNewline).first.map(String.init)) {
                        HStack(spacing: 8) {
                            RowButton("Edit") { nav.editing = s.id }
                            Button { _ = store.remove(s.id) } label: { Image(systemName: "trash") }.buttonStyle(.borderless).help("Delete")
                        }
                    }
                }
            }
        }
    }
}

struct SnippetEditor: View {
    let store: SnippetStore
    let snippet: Snippet
    let done: () -> Void
    @State private var name = ""
    @State private var text = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("Name", text: $name).textFieldStyle(.roundedBorder)
            TextEditor(text: $text)
                .font(.system(size: 12.5, design: .monospaced))
                .frame(minHeight: 110)
                .scrollContentBackground(.hidden)
                .padding(6)
                .background(RoundedRectangle(cornerRadius: 6).fill(SettingsStyle.field))
            HStack {
                let preview = SnippetExpander.expand(text, .init(clipboard: "‹clipboard›", inputs: Dictionary(uniqueKeysWithValues: SnippetExpander.inputNames(text).map { ($0, "‹\($0)›") })))
                Text("Pastes: " + preview.text.split(whereSeparator: \.isNewline).joined(separator: " ⏎ "))
                    .font(.system(size: 11)).foregroundStyle(Theme.secondary).lineLimit(2)
                Spacer()
                Button("Cancel") { done() }
                Button("Save") { store.update(snippet.id, name: name, body: text); done() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(.horizontal, SettingsStyle.rowPadH)
        .padding(.vertical, SettingsStyle.rowPadV)
        .onAppear { name = snippet.name; text = snippet.body }
        .containerValue(\.settingsRowID, "action.snippet.\(snippet.id)")
    }
}
