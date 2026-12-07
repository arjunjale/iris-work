import AppKit
import Carbon.HIToolbox
import Foundation
import Testing
@testable import Iris

/// Settings (I-70…I-77): the registry covers every key, Reset / Export / Import, the
/// shortcut recorder's conflict rules, search, and the clipboard policy. Temp suites only.
@MainActor
@Suite struct SettingsRegistryTests {
    static let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Sources/Iris")

    /// Every UserDefaults key string in Sources (except the registry itself): `forKey: "…"`,
    /// `static let …Key… = "…"`, the members of `enum Key { … }` blocks (prefixes from `"x.\(`).
    static func keyStringsInSources() throws -> Set<String> {
        var keys: Set<String> = []
        let fm = FileManager.default
        let files = fm.enumerator(at: sources, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL }
            .filter { $0.pathExtension == "swift" && $0.lastPathComponent != "IrisPrefs.swift" } ?? []
        #expect(files.count > 50)
        let literal = #/"([A-Za-z][A-Za-z0-9_]*(?:\.[A-Za-z0-9_]+)*\.?)(\\\(|")/#
        for file in files {
            let text = try String(contentsOf: file, encoding: .utf8)
            guard text.contains("UserDefaults") || text.contains("forKey:") else { continue }
            var depth = 0
            var inKeyEnum = false
            for raw in text.split(separator: "\n", omittingEmptySubsequences: false) {
                let line = String(raw)
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if trimmed.hasPrefix("//") || trimmed.hasPrefix("///") { continue }
                if trimmed.hasPrefix("enum Key") && trimmed.hasSuffix("{") { inKeyEnum = true; depth = 0 }
                let isKeyLine = inKeyEnum
                    || (line.contains("forKey: \"") && !line.contains("setValue("))
                    || line.contains(#/static let \w*[Kk]ey\w* = "/#)
                if isKeyLine {
                    for m in line.matches(of: literal) {
                        let s = String(m.output.1)
                        if inKeyEnum && !(line.contains("static let") || line.contains("static func")) { continue }
                        keys.insert(s)
                    }
                }
                if inKeyEnum {
                    depth += line.filter { $0 == "{" }.count - line.filter { $0 == "}" }.count
                    if depth <= 0 && line.contains("}") { inKeyEnum = false }
                }
            }
        }
        return keys
    }

    @Test func everyKeyInSourcesIsInTheRegistry() throws {
        let keys = try Self.keyStringsInSources()
        // Sanity: the scan sees the old and the new keys.
        for k in ["hotEdgeEnabled", "actions.instant.enabled", "tools.saveToShelf", "sidebar.collapsedSections.v3",
                  "islandRememberSeconds", "actions.modifier.", "tools.values."] {
            #expect(keys.contains(k), "scan missed \(k)")
        }
        // Other apps' domains Iris only reads (screenshot folder, macOS's own shortcuts).
        let foreign: Set<String> = ["com.apple.screencapture", "location", "AppleSymbolicHotKeys"]
        let missing = keys.subtracting(foreign).filter { IrisPrefs.entry(for: $0) == nil }.sorted()
        #expect(missing.isEmpty, "not in App/IrisPrefs.swift: \(missing)")
    }

    @Test func everyKeyTheObjectsWriteIsInTheRegistry() {
        let suite = "iris-settings-\(UUID().uuidString)"
        let d = UserDefaults(suiteName: suite)!
        defer { TestDefaults.remove(suite) }
        let s = IrisSettings(defaults: d)
        s.hotEdgeEnabled = false; s.topEdgeStripEnabled = false
        s.wingTop = 9; s.wingHeight = 41
        s.offerLaunchAtLoginOnce(bundlePath: "/Applications/Iris.app", register: {})
        let a = ActionPrefs(defaults: d)
        a.instantEnabled = false; a.automationPaused = true
        a.rules = [WatchRule(name: "t", folder: "/tmp", action: .shelf)]
        for m in ActionModifier.allCases { a.setAction(.airdrop, for: m) }
        for k in ToolFileKind.allCases { a.setConvertPreset(nil, for: k) }
        let i = IslandPrefs(defaults: d)
        i.rememberSeconds = 5; i.shelfKeepsOpenDuringDrags = false
        let t = ToolEngine(defaults: d)
        t.saveToShelf = true
        if let tool = ToolRegistry.all.first(where: { !$0.options.isEmpty }) { t.remember(t.values(for: tool), for: tool) }
        SidebarLayout(defaults: d).toggle(.outcomes)
        let stored = IrisPrefs.storedKeys(d, domain: suite)
        #expect(stored.count >= 20)
        let missing = stored.filter { IrisPrefs.entry(for: $0) == nil }
        #expect(missing.isEmpty, "\(missing)")
    }

    @Test func registryIsConsistent() {
        var seen: Set<String> = []
        for e in IrisPrefs.all {
            #expect(seen.insert(e.key).inserted, "duplicate \(e.key)")
            #expect(!e.label.isEmpty)
            switch (e.type, e.defaultValue) {
            case (.bool, .bool), (.int, .int), (.double, .double), (.string, .string), (.strings, .strings), (_, .none): break
            default: Issue.record("\(e.key): default doesn't match \(e.type)")
            }
        }
        // Every pane but Permissions has settings to reset or search.
        for p in SettingsPane.allCases where p != .permissions {
            #expect(!IrisPrefs.entries(in: p).isEmpty || SettingsSearch.extras.contains { $0.pane == p }, "\(p)")
        }
        // Reads fall back to the registry default without register(defaults:).
        let d = UserDefaults(suiteName: "iris-empty-\(UUID().uuidString)")!
        #expect(IrisPrefs.int(IrisPrefs.Key.shelfMaxItems, d) == 500)
        #expect(IrisPrefs.double(IrisPrefs.Key.noticeFailure, d) == 5)
        #expect(IrisPrefs.bool(IrisPrefs.Key.clipEnabled, d) == false) // opt-in at work (plan §6)
        #expect(IrisPrefs.string(IrisPrefs.Key.hotKeyIsland, d) == "49:\(optionKey)")
        d.set(99_999, forKey: IrisPrefs.Key.shelfMaxItems)
        #expect(IrisPrefs.int(IrisPrefs.Key.shelfMaxItems, d) == 5_000) // clamped
    }
}

@MainActor
@Suite struct SettingsBackupTests {
    func suite() -> (UserDefaults, String) {
        let name = "iris-settings-\(UUID().uuidString)"
        return (UserDefaults(suiteName: name)!, name)
    }

    @Test func exportImportRoundTrip() throws {
        let (a, an) = suite(), (b, bn) = suite()
        defer { TestDefaults.remove(an); TestDefaults.remove(bn) }
        let rules = [WatchRule(name: "on", enabled: true, folder: "~/Downloads", action: .convert),
                     WatchRule(name: "off", folder: "~/Desktop", action: .shelf)]
        let rulesJSON = String(data: try JSONEncoder.iris.encode(rules), encoding: .utf8)!
        a.set(false, forKey: "hotEdgeEnabled")
        a.set(true, forKey: IrisPrefs.Key.clipEnabled)
        a.set(1200, forKey: IrisPrefs.Key.clipLimit)
        a.set(3.5, forKey: IrisPrefs.Key.noticeFailure)
        a.set("40:\(controlKey | optionKey)", forKey: IrisPrefs.Key.hotKeyClipboard)
        a.set(["com.example.secretapp"], forKey: IrisPrefs.Key.clipExcludedApps)
        a.set(["format": "png", "password": "hunter2"], forKey: "tools.values.pdf.protect")
        a.set(rulesJSON, forKey: "automation.rules")
        a.set("image.resize", forKey: "tools.lastTool")             // state: not exported
        a.set(["inbox"], forKey: "sidebar.collapsedSections.v2")   // obsolete: not exported
        a.set("x", forKey: "someone.elses.key")                     // unknown: not exported
        a.set("abc", forKey: "capture.apiToken")                    // secret-looking: never

        let data = try IrisPrefs.exportData(from: a, domain: an, app: ["version": "0.1"])
        let text = String(data: data, encoding: .utf8)!
        #expect(!text.contains("hunter2") && !text.contains("tools.lastTool") && !text.contains("someone.elses")
                && !text.contains("collapsedSections") && !text.contains("apiToken"))
        let e = try IrisPrefs.decodeExport(data)
        #expect(e.format == IrisPrefs.exportFormat && e.version == 1 && e.settings.count == 8)

        let report = try IrisPrefs.importData(data, into: b)
        #expect(report.applied.count == 8 && report.skipped.isEmpty && report.rulesSwitchedOff == 1)
        #expect(!b.bool(forKey: "hotEdgeEnabled") && b.bool(forKey: IrisPrefs.Key.clipEnabled))
        #expect(b.integer(forKey: IrisPrefs.Key.clipLimit) == 1200 && b.double(forKey: IrisPrefs.Key.noticeFailure) == 3.5)
        #expect(b.string(forKey: IrisPrefs.Key.hotKeyClipboard) == "40:\(controlKey | optionKey)")
        #expect(b.stringArray(forKey: IrisPrefs.Key.clipExcludedApps) == ["com.example.secretapp"])
        #expect(b.dictionary(forKey: "tools.values.pdf.protect") as? [String: String] == ["format": "png"])
        #expect(b.object(forKey: "tools.lastTool") == nil)
        let imported = try JSONDecoder.iris.decode([WatchRule].self, from: Data(b.string(forKey: "automation.rules")!.utf8))
        #expect(imported.map(\.name) == ["on", "off"] && imported.allSatisfy { !$0.enabled })

        // A second export of b equals a's (but for the rules switched off): a stable round trip.
        let again = try IrisPrefs.decodeExport(IrisPrefs.exportData(from: b, domain: bn))
        #expect(Set(again.settings.keys) == Set(e.settings.keys))
        for (k, v) in e.settings where k != "automation.rules" { #expect(again.settings[k] == v, "\(k)") }
        // And the live objects read what was imported.
        #expect(!IrisSettings(defaults: b).hotEdgeEnabled && ActionPrefs(defaults: b).rules.count == 2)
    }

    @Test func importRefusesAndClamps() throws {
        let (d, n) = suite()
        defer { TestDefaults.remove(n) }
        #expect(throws: IrisPrefs.ImportError.notIrisSettings) {
            try IrisPrefs.importData(Data(#"{"format":"other","version":1,"exportedAt":"2026-12-07T00:00:00Z","app":{},"settings":{}}"#.utf8), into: d)
        }
        #expect(throws: IrisPrefs.ImportError.newerVersion(9)) {
            try IrisPrefs.importData(Data(#"{"format":"com.example.iris.work.settings","version":9,"exportedAt":"2026-12-07T00:00:00Z","app":{},"settings":{}}"#.utf8), into: d)
        }
        #expect(throws: (any Error).self) { try IrisPrefs.importData(Data("not json".utf8), into: d) }
        let json = #"{"format":"com.example.iris.work.settings","version":1,"exportedAt":"2026-12-07T00:00:00Z","app":{},"settings":{"shelf.maxItems":50000,"hotEdgeEnabled":"yes","tools.lastTool":"x","nope":1,"automation.rules":"[garbage"}}"#
        let r = try IrisPrefs.importData(Data(json.utf8), into: d)
        #expect(r.applied == ["shelf.maxItems"])
        #expect(r.skipped["hotEdgeEnabled"] == "wrong type" && r.skipped["tools.lastTool"] == "not a setting" && r.skipped["nope"] == "unknown")
        #expect(r.skipped["automation.rules"] != nil)
        #expect(d.integer(forKey: "shelf.maxItems") == 5_000)
    }

    @Test func resetPaneAndAll() {
        let (d, n) = suite()
        defer { TestDefaults.remove(n) }
        d.set(false, forKey: IrisPrefs.Key.clipEnabled)
        d.set(50, forKey: IrisPrefs.Key.clipLimit)
        d.set(4.0, forKey: IrisPrefs.Key.noticeFailure)
        d.set("t", forKey: "tools.lastTool")
        d.set("x", forKey: "someone.elses.key")
        let removed = IrisPrefs.reset(pane: .clipboard, in: d, domain: n)
        #expect(Set(removed) == [IrisPrefs.Key.clipEnabled, IrisPrefs.Key.clipLimit])
        #expect(!IrisPrefs.bool(IrisPrefs.Key.clipEnabled, d) && IrisPrefs.int(IrisPrefs.Key.clipLimit, d) == 200)
        #expect(d.double(forKey: IrisPrefs.Key.noticeFailure) == 4) // another pane's
        IrisPrefs.resetAll(in: d, domain: n)
        #expect(IrisPrefs.storedKeys(d, domain: n) == ["someone.elses.key"])
    }

    @Test func reloadDoesNotWriteBack() {
        let (d, n) = suite()
        defer { TestDefaults.remove(n) }
        let s = IrisSettings(defaults: d)
        let i = IslandPrefs(defaults: d)
        let a = ActionPrefs(defaults: d)
        s.hotEdgeEnabled = false; i.shelfKeepsOpenDuringDrags = false; a.instantEnabled = false
        a.setAction(.shelf, for: .command)
        IrisPrefs.resetAll(in: d, domain: n)
        s.reload(); i.reload(); a.reload()
        #expect(s.hotEdgeEnabled && i.shelfKeepsOpenDuringDrags && a.instantEnabled && a.action(for: .command) == .tool("files.zip"))
        #expect(IrisPrefs.storedKeys(d, domain: n).isEmpty) // a reset stays a reset
    }

}

@MainActor
@Suite struct ShortcutRecorderTests {
    let island = Shortcut(keyCode: kVK_Space, modifiers: optionKey)

    @Test func storedFormAndDisplay() {
        #expect(Shortcut(stored: "49:2048") == island && island.stored == "49:2048" && island.display == "⌥Space")
        #expect(Shortcut(stored: "") == nil && Shortcut(stored: "x:y") == nil)
        #expect(Shortcut(keyCode: kVK_ANSI_K, modifiers: controlKey | optionKey | cmdKey).display == "⌃⌥⌘K")
        #expect(Shortcut(keyCode: kVK_ANSI_K, modifiers: Shortcut.carbon(cocoaRaw: 1_048_576 | 524_288)).modifiers == cmdKey | optionKey)
    }

    @Test func conflicts() {
        let iris = ["Open the island": island, "Show the sidebar": Shortcut(keyCode: kVK_Space, modifiers: optionKey | controlKey)]
        let spotlight = Shortcut(keyCode: kVK_Space, modifiers: cmdKey)
        let system = [spotlight: "Spotlight"]
        func c(_ s: Shortcut, owner: String = "Open Clipboard history", free: Bool = true) -> ShortcutConflict? {
            ShortcutRules.conflict(for: s, owner: owner, iris: iris, current: nil, system: system, isFree: { _ in free })
        }
        #expect(c(island) == .iris("Open the island"))
        #expect(c(island, owner: "Open the island") == nil)             // its own key
        #expect(c(spotlight) == .system("Spotlight"))
        let free = Shortcut(keyCode: kVK_ANSI_V, modifiers: controlKey | optionKey)
        #expect(c(free) == nil)
        #expect(c(free, free: false) == .taken)                          // registration failed = taken
        if case .unsafe = c(Shortcut(keyCode: kVK_ANSI_V, modifiers: 0)) {} else { Issue.record("bare key") }
        if case .unsafe = c(Shortcut(keyCode: kVK_ANSI_V, modifiers: cmdKey)) {} else { Issue.record("⌘V") }
        if case .unsafe = c(Shortcut(keyCode: kVK_ANSI_E, modifiers: optionKey)) {} else { Issue.record("⌥E types é") }
        #expect(c(Shortcut(keyCode: kVK_F13, modifiers: 0)) == nil)       // a function key alone is fine
        // Re-recording what it already holds never conflicts.
        #expect(ShortcutRules.conflict(for: island, owner: "x", iris: iris, current: island, system: system, isFree: { _ in false }) == nil)
    }

    @Test func systemShortcutsFollowTheUsersChoices() {
        // Nothing stored: the defaults are on (⌘Space Spotlight, ⌃⌥Space next input source).
        let defaults = SystemShortcuts.current([:])
        #expect(defaults[Shortcut(keyCode: kVK_Space, modifiers: cmdKey)] == "Spotlight")
        #expect(defaults[Shortcut(keyCode: kVK_Space, modifiers: controlKey | optionKey)] != nil)
        #expect(defaults[Shortcut(keyCode: kVK_Space, modifiers: controlKey | cmdKey)] == "Emoji & Symbols")
        // Switched off, or moved to another key.
        let stored: [String: Any] = [
            "64": ["enabled": false],
            "61": ["enabled": false, "value": ["parameters": [32, 49, 786_432], "type": "standard"]],
            "28": ["enabled": true, "value": ["parameters": [65535, 18, 1_179_648], "type": "standard"]],
        ]
        let mine = SystemShortcuts.current(stored)
        #expect(mine[Shortcut(keyCode: kVK_Space, modifiers: cmdKey)] == nil)
        #expect(mine[Shortcut(keyCode: kVK_Space, modifiers: controlKey | optionKey)] == nil)
        #expect(mine[Shortcut(keyCode: kVK_ANSI_1, modifiers: shiftKey | cmdKey)] == "a screenshot")
    }

    @Test func registrationProbeSeesAHeldKey() {
        // A combination nobody uses, held for an instant by this test process only.
        let odd = Shortcut(keyCode: kVK_F19, modifiers: controlKey | optionKey | shiftKey | cmdKey)
        let keys = HotKeys()
        guard HotKeys.isFree(odd) else { return } // somebody really has it: nothing to learn here
        let id = keys.register(keyCode: odd.keyCode, modifiers: odd.modifiers) {}
        #expect(id != nil)
        #expect(!HotKeys.isFree(odd))
        if let id { keys.unregister(id) }
        #expect(HotKeys.isFree(odd))
    }

    @Test func centerRefusesAConflictAndKeepsTheOldKey() {
        let name = "iris-hotkeys-\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        defer { TestDefaults.remove(name) }
        let store = PrefStore(defaults: d)
        store.onChange = { _ in }
        let center = HotKeyCenter(defaults: d)
        center.others = { [:] }
        #expect(center.shortcut(.island) == island && center.shortcut(.clipboard) == nil)
        // The sidebar's key for the clipboard: refused, nothing stored.
        let c = center.set(center.shortcut(.sidebar), for: .clipboard, store: store)
        #expect(c == .iris(HotKeyCenter.Action.sidebar.title) && d.object(forKey: IrisPrefs.Key.hotKeyClipboard) == nil)
        // Clearing is always allowed.
        #expect(center.set(nil, for: .island, store: store) == nil && center.shortcut(.island) == nil)
        center.reset(.island, store: store)
        #expect(center.shortcut(.island) == island)
    }
}

@MainActor
@Suite struct SettingsSearchTests {
    @Test func findsAcrossPanes() {
        #expect(SettingsSearch.results("zoom").contains { $0.pane == .general })
        #expect(SettingsSearch.results("password").contains { $0.pane == .clipboard })
        #expect(SettingsSearch.results("hot key").contains { $0.id == IrisPrefs.Key.hotKeyIsland })
        #expect(SettingsSearch.results("EXPORT").first?.id == "action.export")
        #expect(SettingsSearch.results("keep clipboard history").first?.id == IrisPrefs.Key.clipEnabled)
        #expect(SettingsSearch.results("zzzz").isEmpty && SettingsSearch.results("  ").isEmpty)
        // Every setting can be found by its own label.
        for e in IrisPrefs.all where e.scope == .setting {
            #expect(SettingsSearch.results(e.label).contains { $0.id == e.key }, "\(e.key)")
        }
    }

    @Test func paneLinks() {
        #expect(SettingsPane(path: "/shortcuts") == .shortcuts && SettingsPane(path: "keys") == .shortcuts)
        #expect(SettingsPane(path: "about") == .advanced && SettingsPane(path: "rules") == .automation)
        #expect(SettingsPane(path: "nope") == nil && SettingsPane(path: "server") == nil)
    }
}

@MainActor
@Suite struct ClipboardPolicyTests {
    @Test func ageAndExcludedApps() throws {
        let now = Date.now
        let old = ClipItem(id: UUID(), kind: .text, preview: "a", copiedAt: now.addingTimeInterval(-10 * 86_400))
        var pinnedOld = ClipItem(id: UUID(), kind: .text, preview: "b", copiedAt: now.addingTimeInterval(-10 * 86_400))
        pinnedOld.pinnedAt = now
        let fresh = ClipItem(id: UUID(), kind: .text, preview: "c", copiedAt: now)
        #expect(ClipboardPolicy.expired([old, pinnedOld, fresh], maxAgeDays: 7, now: now) == [old.id])
        #expect(ClipboardPolicy.expired([old], maxAgeDays: 0, now: now).isEmpty)

        let pb = NSPasteboard(name: .init("iris-test-policy-\(UUID().uuidString)"))
        defer { pb.releaseGlobally() }
        let w = ClipboardWatcher(pasteboard: pb, directory: scratchDir())
        w.policy = { ClipboardPolicy(enabled: true) } // history is opt-in at work
        var app = "com.example.editor"
        w.frontmostApp = { (app, "App") }
        var policy = ClipboardPolicy(excludedApps: ["com.example.vault"])
        w.policy = { policy }
        func copy(_ s: String) { pb.clearContents(); pb.setString(s, forType: .string); w.check() }
        copy("magnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567")
        #expect(w.history.count == 1)
        copy("magnet:?xt=urn:btih:89abcdef0123456789abcdef0123456789abcdef")
        app = "com.example.vault"
        copy("from the excluded app")
        #expect(w.history.count == 2)                                       // not read
        app = "com.example.editor"
        policy.enabled = false
        copy("history off")
        #expect(w.history.count == 2)
    }
}
