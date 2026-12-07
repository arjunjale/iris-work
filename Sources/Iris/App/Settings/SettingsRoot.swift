import AppKit
import SwiftUI

/// What the search can find: every setting in the registry plus the rows that aren't keys
/// (actions, status, permissions). Pure: tested.
struct SettingsSearchItem: Identifiable, Hashable, Sendable {
    let id: String
    let pane: SettingsPane
    let label: String
    var detail: String = ""
    var keywords: String = ""
}

enum SettingsSearch {
    /// Rows that aren't registry keys. Their ids are the rows' ids in the panes.
    static let extras: [SettingsSearchItem] = [
        .init(id: "action.launchAtLogin", pane: .general, label: "Launch at login", keywords: "startup login item boot"),
        .init(id: "action.showWelcome", pane: .general, label: "Show the welcome again", keywords: "onboarding tour intro first run"),
        .init(id: "action.shortcutsSummary", pane: .general, label: "Shortcuts at a glance", keywords: "keys"),
        .init(id: "action.islandKeys", pane: .shortcuts, label: "Keys inside the island", keywords: "⌘1 ⌃tab tabs pages arrows grid quick look paste undo ⌘z"),
        .init(id: "action.resetModifiers", pane: .drop, label: "Reset modifier actions", keywords: "instant droplet"),
        .init(id: "action.shelfUsage", pane: .shelf, label: "Shelf usage", keywords: "items size storage"),
        .init(id: "action.shelfFolder", pane: .shelf, label: "Show Iris's folder in Finder", keywords: "reveal files"),
        .init(id: "action.shelfClear", pane: .shelf, label: "Clear unpinned Shelf items", keywords: "empty remove"),
        .init(id: "action.forgetTools", pane: .shelf, label: "Forget remembered tool options", keywords: "reset presets"),
        .init(id: "action.askModelStatus", pane: .shelf, label: "Apple Intelligence for Ask", keywords: "ask ai model status"),
        .init(id: "action.captureScreenRecording", pane: .capture, label: "Screen Recording", keywords: "permission privacy screenshot"),
        .init(id: "action.captureFolder", pane: .capture, label: "Show the captures folder", keywords: "finder reveal screenshots"),
        .init(id: "action.captureShortcuts", pane: .shortcuts, label: "Capture shortcuts", keywords: "screenshot area window screen scrolling"),
        .init(id: "action.clipClear", pane: .clipboard, label: "Clear clipboard history", keywords: "erase delete"),
        .init(id: "action.passwordManagers", pane: .clipboard, label: "Password managers", keywords: "1password bitwarden concealed"),
        .init(id: "action.presets", pane: .automation, label: "Presets", keywords: "screenshots heic jpeg"),
        .init(id: "action.addRule", pane: .automation, label: "Add a rule", keywords: "new watched folder"),
        .init(id: "action.automationHistory", pane: .automation, label: "Recent activity", keywords: "history runs log"),
        .init(id: "perm.accessibility", pane: .permissions, label: "Accessibility", keywords: "ax live activity paste privacy"),
        .init(id: "perm.automation", pane: .permissions, label: "Automation (Apple Events)", keywords: "finder privacy"),
        .init(id: "perm.speech", pane: .permissions, label: "Speech recognition", keywords: "transcribe privacy"),
        .init(id: "perm.login", pane: .permissions, label: "Login item", keywords: "launch at login background"),
        .init(id: "action.export", pane: .advanced, label: "Export settings…", keywords: "backup json save"),
        .init(id: "action.import", pane: .advanced, label: "Import settings…", keywords: "restore json load"),
        .init(id: "action.resetAll", pane: .advanced, label: "Reset all settings…", keywords: "defaults factory"),
        .init(id: "action.about", pane: .advanced, label: "About Iris", keywords: "version build commit"),
        .init(id: "action.logFile", pane: .advanced, label: "Show the debug log", keywords: "iris.log finder"),
    ]

    static var items: [SettingsSearchItem] {
        let keys = IrisPrefs.all.filter { $0.scope == .setting }.map {
            SettingsSearchItem(id: $0.key, pane: $0.pane, label: $0.label, detail: $0.help, keywords: $0.keywords)
        }
        return keys + extras
    }

    /// Every word must appear somewhere (label, help, keywords, pane), ignoring case and accents.
    static func results(_ query: String, in items: [SettingsSearchItem] = items) -> [SettingsSearchItem] {
        let words = query.split(whereSeparator: \.isWhitespace).map { fold(String($0)) }
        guard !words.isEmpty else { return [] }
        let scored: [(SettingsSearchItem, Int)] = items.compactMap { item in
            let label = fold(item.label)
            let hay = [label, fold(item.detail), fold(item.keywords), fold(item.pane.title), fold(item.id)].joined(separator: " ")
            guard words.allSatisfy({ hay.contains($0) }) else { return nil }
            let score = words.allSatisfy { label.contains($0) } ? (label.hasPrefix(words[0]) ? 0 : 1) : 2
            return (item, score)
        }
        return scored.enumerated().sorted { ($0.element.1, $0.offset) < ($1.element.1, $1.offset) }.map(\.element.0)
    }

    private static func fold(_ s: String) -> String { s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil) }
}

/// Sidebar (search + panes) and the selected pane.
struct SettingsRoot: View {
    @Bindable var nav: SettingsNav
    let core: IrisCore

    var body: some View {
        HStack(spacing: 0) {
            SettingsSidebar(nav: nav, core: core)
                .frame(width: 216)
                .background(SettingsStyle.sidebar)
            Rectangle().fill(SettingsStyle.divider).frame(width: 1)
            detail
        }
        .background(SettingsStyle.window)
        .environment(nav)
        .environment(\.colorScheme, .dark)
        .tint(SettingsStyle.gold)
        .ignoresSafeArea()
    }

    private var detail: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Color.clear.frame(height: 1).id("top")
                    pane
                        .padding(.horizontal, 30)
                        .padding(.top, 40)
                        .padding(.bottom, 30)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollIndicators(.automatic)
            .onChange(of: nav.jump) {
                if let id = nav.highlight ?? nav.scrollTarget {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                        withAnimation(.easeOut(duration: 0.25)) { proxy.scrollTo(id, anchor: .center) }
                    }
                } else {
                    proxy.scrollTo("top", anchor: .top)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder private var pane: some View {
        switch nav.pane {
        case .general: GeneralPane(core: core)
        case .shortcuts: ShortcutsPane()
        case .island: IslandPane()
        case .drop: DropPane()
        case .shelf: ShelfPane()
        case .capture: CapturePane()
        case .clipboard: ClipboardPane()
        case .automation: AutomationPane()
        case .permissions: PermissionsPane()
        case .advanced: AdvancedPane(core: core)
        }
    }
}

struct SettingsSidebar: View {
    @Bindable var nav: SettingsNav
    let core: IrisCore
    @FocusState private var searchFocused: Bool
    @State private var hovered: String?
    private let hotKeys = HotKeyCenter.shared
    private let perms = Permissions.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Color.clear.frame(height: 30) // traffic lights
            search
            ScrollView {
                VStack(alignment: .leading, spacing: 1) {
                    if nav.query.trimmingCharacters(in: .whitespaces).isEmpty {
                        ForEach(SettingsPane.allCases) { paneRow($0) }
                    } else {
                        results
                    }
                }
                .padding(.horizontal, 8)
            }
            .scrollIndicators(.never)
            footer
        }
        .onChange(of: nav.focusSearch) { searchFocused = true }
    }

    private var search: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").font(.system(size: 11, weight: .medium)).foregroundStyle(Theme.tertiary)
            TextField("Search", text: $nav.query)
                .textFieldStyle(.plain).font(.system(size: 12.5))
                .focused($searchFocused)
                .onSubmit { if let first = SettingsSearch.results(nav.query).first { nav.go(first.pane, highlight: first.id) } }
                .onKeyPress(.escape) { nav.query = ""; return .handled }
            if !nav.query.isEmpty {
                Button { nav.query = "" } label: {
                    Image(systemName: "xmark.circle.fill").font(.system(size: 11)).foregroundStyle(Theme.tertiary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 8).frame(height: 28)
        .background(RoundedRectangle(cornerRadius: 7).fill(SettingsStyle.field))
        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(searchFocused ? SettingsStyle.gold.opacity(0.6) : .clear, lineWidth: 1))
        .padding(.horizontal, 12)
    }

    private func paneRow(_ p: SettingsPane) -> some View {
        let selected = nav.pane == p
        return Button { nav.go(p) } label: {
            HStack(spacing: 10) {
                Image(systemName: p.symbol).font(.system(size: 12.5, weight: .medium)).frame(width: 18)
                    .foregroundStyle(selected ? Theme.primary : Theme.secondary)
                Text(p.title).font(.system(size: 13)).foregroundStyle(selected ? Theme.primary : Theme.primary.opacity(0.82))
                Spacer(minLength: 4)
                badge(p)
            }
            .padding(.horizontal, 10).frame(height: 30)
            .background(RoundedRectangle(cornerRadius: 7).fill(selected ? SettingsStyle.selected : hovered == p.id ? SettingsStyle.hover : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 ? p.id : (hovered == p.id ? nil : hovered) }
    }

    /// Red = needs you; gold = something on (active rules); nothing otherwise.
    @ViewBuilder private func badge(_ p: SettingsPane) -> some View {
        switch p {
        case .permissions where perms.needsAttention > 0:
            Circle().fill(SettingsStyle.problem).frame(width: 7, height: 7).help("Something needs a grant")
        case .shortcuts where hotKeys.status.values.contains(.taken):
            Circle().fill(SettingsStyle.problem).frame(width: 7, height: 7).help("A shortcut is taken by another app")
        case .automation:
            let n = ActionPrefs.shared.rules.filter(\.enabled).count
            if n > 0 {
                Text("\(n)").font(.system(size: 11, weight: .semibold)).monospacedDigit()
                    .foregroundStyle(ActionPrefs.shared.automationPaused ? Theme.tertiary : SettingsStyle.gold)
                    .help(ActionPrefs.shared.automationPaused ? "Paused" : "\(n) active")
            }
        default: EmptyView()
        }
    }

    @ViewBuilder private var results: some View {
        let hits = SettingsSearch.results(nav.query)
        if hits.isEmpty {
            Text("No settings match “\(nav.query)”.").font(.system(size: 12)).foregroundStyle(Theme.tertiary)
                .padding(.horizontal, 10).padding(.top, 6)
        }
        ForEach(hits) { hit in
            Button { nav.go(hit.pane, highlight: hit.id) } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(hit.label).font(.system(size: 12.5)).foregroundStyle(Theme.primary).lineLimit(1)
                    Text(hit.pane.title).font(.system(size: 10.5)).foregroundStyle(Theme.tertiary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 10).padding(.vertical, 5)
                .background(RoundedRectangle(cornerRadius: 7).fill(nav.highlight == hit.id ? SettingsStyle.selected : hovered == hit.id ? SettingsStyle.hover : .clear))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hovered = $0 ? hit.id : (hovered == hit.id ? nil : hovered) }
        }
    }

    private var footer: some View {
        let info = SettingsActions.appInfo
        return Text("Iris \(info["version"] ?? "") (\(info["build"] ?? ""))")
            .font(.system(size: 10.5)).foregroundStyle(Theme.tertiary)
            .padding(.horizontal, 20).padding(.bottom, 12)
    }
}
