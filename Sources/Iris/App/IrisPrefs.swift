import Foundation

/// The one list of every UserDefaults key Iris uses (`com.example.iris.work`): its type, default,
/// Settings pane, label and whether it's exported. DECISIONS I-70.
///
/// - Reset (per pane and all), Export / Import and the Settings search are driven from here.
/// - Key names are the ones already in use: nothing is renamed, nothing is lost.
/// - `swift test` checks that every key string in `Sources/` is in this list
///   (`SettingsRegistryTests`), so a new pref without an entry fails the build's tests.
/// - Reads here fall back to the entry's default when the key is missing or the wrong type,
///   so they never depend on `register(defaults:)` having run (services, tests).
enum SettingsPane: String, CaseIterable, Identifiable, Codable, Sendable {
    case general, shortcuts, island, drop, shelf, capture, clipboard, automation, permissions, advanced
    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: "General"
        case .shortcuts: "Shortcuts"
        case .island: "Island"
        case .drop: "Drop & Actions"
        case .shelf: "Shelf & Tools"
        case .capture: "Capture"
        case .clipboard: "Clipboard"
        case .automation: "Automation"
        case .permissions: "Permissions"
        case .advanced: "Advanced"
        }
    }

    var subtitle: String {
        switch self {
        case .general: "Startup, how Iris opens, and quiet modes."
        case .shortcuts: "System-wide keys. Iris checks each one before it takes it."
        case .island: "Where the island opens, how long it remembers, and how long notices stay."
        case .drop: "What a held modifier does when you drop on the droplet."
        case .shelf: "How much the Shelf keeps and where tool results go."
        case .capture: "Screenshots of an area, a window, the screen or a scrolling page."
        case .clipboard: "History (off until you turn it on) and what Iris never reads."
        case .automation: "Watched folders: a folder, a filter and an action."
        case .permissions: "What macOS lets Iris do. Grants take effect without a relaunch."
        case .advanced: "The debug log and backups of these settings."
        }
    }

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .shortcuts: "command"
        case .island: "capsule.tophalf.filled"
        case .drop: "drop"
        case .shelf: "tray.full"
        case .capture: "camera.viewfinder"
        case .clipboard: "list.clipboard"
        case .automation: "folder.badge.gearshape"
        case .permissions: "hand.raised"
        case .advanced: "wrench.and.screwdriver"
        }
    }

    /// `iris://settings/<pane>`: the raw value, or a friendlier alias.
    init?(path: String) {
        let p = path.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        if let pane = SettingsPane(rawValue: p) ?? SettingsPane.allCases.first(where: { $0.rawValue.lowercased() == p }) {
            self = pane; return
        }
        switch p {
        case "keys", "hotkeys", "keyboard": self = .shortcuts
        case "actions", "drop-actions", "dropactions", "instant": self = .drop
        case "tools", "shelf-tools": self = .shelf
        case "screenshot", "screenshots", "capture", "captures", "markup": self = .capture
        case "clip", "clips": self = .clipboard
        case "rules", "folders", "watched": self = .automation
        case "privacy", "permission": self = .permissions
        case "about", "debug", "backup": self = .advanced
        default: return nil
        }
    }
}

/// How a value is stored.
enum PrefType: String, Sendable {
    case bool, int, double, string
    /// `[String]`
    case strings
    /// `[String: String]`
    case dict
    /// A JSON document stored as a string (instant actions, convert presets, rules).
    case json
}

/// A default (`.none`: no value until set, e.g. an optional Space id).
enum PrefDefault: Equatable, Sendable {
    case bool(Bool), int(Int), double(Double), string(String), strings([String]), none

    var any: Any? {
        switch self {
        case .bool(let v): v
        case .int(let v): v
        case .double(let v): v
        case .string(let v): v
        case .strings(let v): v
        case .none: nil
        }
    }
}

struct PrefEntry: Identifiable, Sendable {
    enum Scope: String, Sendable {
        /// A setting: shown, searchable, reset with its pane, exported.
        case setting
        /// Remembered UI state (last tool, collapsed sections, one-time flags): reset only by
        /// Reset all, never exported.
        case state
        /// A key Iris no longer reads (left by an older build): Reset all removes it.
        case obsolete
        /// Never exported, never imported (credentials-like). None today; kept for the rule.
        case secret
    }

    let key: String
    /// `key` is a prefix (`tools.values.`): every key that starts with it.
    var isPrefix = false
    let type: PrefType
    let defaultValue: PrefDefault
    let pane: SettingsPane
    let label: String
    var help: String = ""
    var scope: Scope = .setting
    /// Numbers are clamped to this when read and imported.
    var range: ClosedRange<Double>?
    /// Extra words for the Settings search.
    var keywords: String = ""

    var id: String { key }

    func matches(_ k: String) -> Bool { isPrefix ? k.hasPrefix(key) : k == key }
}

enum IrisPrefs {
    /// The domain the app writes (`defaults read com.example.iris.work`).
    static let domain = "com.example.iris.work"
    static let exportFormat = "com.example.iris.work.settings"
    static let exportVersion = 1

    // MARK: New keys (hard-coded values that became settings, I-71)

    enum Key {
        // Shortcuts ("keyCode:carbonModifiers", "" = off)
        static let hotKeyIsland = "hotkey.island"
        static let hotKeySidebar = "hotkey.sidebar"
        static let hotKeyClipboard = "hotkey.clipboard"
        // Triggers and timing
        static let pillClick = "triggers.pillClick"
        static let pillDwell = "edges.pillDwell"
        static let edgeDwell = "edges.sidebarDwell"
        static let leaveMargin = "edges.leaveMargin"
        // Island
        static let defaultPage = "island.defaultPage"
        static let noticeSuccess = "notice.successSeconds"
        static let noticeFailure = "notice.failureSeconds"
        // Clipboard
        static let clipEnabled = "clipboard.enabled"
        static let clipLimit = "clipboard.limit"
        static let clipMaxAgeDays = "clipboard.maxAgeDays"
        static let clipExcludedApps = "clipboard.excludedApps"
        // Shelf, outcomes
        static let shelfMaxItems = "shelf.maxItems"
        static let shelfMaxGB = "shelf.maxGB"
        static let outcomesLimit = "outcomes.limit"
        // Advanced
        static let debugLog = "debug.log"
    }

    /// Every key. Order = display order within a pane (search results follow it).
    static let all: [PrefEntry] = general + shortcuts + island + drop + shelf + capture + clipboard
        + automation + advanced + state

    private static let general: [PrefEntry] = [
        PrefEntry(key: Key.pillClick, type: .bool, defaultValue: .bool(true), pane: .general,
                  label: "Click the pill to open the island", help: "Off: only the shortcut or pushing up opens it.",
                  keywords: "camera notch trigger"),
        PrefEntry(key: "topEdgeStripEnabled", type: .bool, defaultValue: .bool(true), pane: .general,
                  label: "Push up at the top edge to open the island", keywords: "strip trigger hover"),
        PrefEntry(key: "hotEdgeEnabled", type: .bool, defaultValue: .bool(true), pane: .general,
                  label: "Right screen edge opens the sidebar", keywords: "hot edge trigger"),
        // Quiet modes (I-92, App/Prefs+Quiet.swift)
        PrefEntry(key: "quiet.fullScreen", type: .bool, defaultValue: .bool(true), pane: .general,
                  label: "Quiet while an app is full screen", help: "Notices wait, then come back as one capsule.",
                  keywords: "full screen video keynote hold notices"),
        PrefEntry(key: "quiet.sharing", type: .bool, defaultValue: .bool(true), pane: .general,
                  label: "Quiet while sharing or recording the screen",
                  help: "A call app with the microphone in use, or macOS's screen recorder. Browser calls aren't seen.",
                  keywords: "zoom teams facetime meet screen share record presentation"),
        PrefEntry(key: "quiet.focus", type: .bool, defaultValue: .bool(true), pane: .general,
                  label: "Quiet during a Focus", help: "macOS doesn't tell Iris about Focus yet, so this has no effect for now.",
                  keywords: "do not disturb dnd"),
        PrefEntry(key: "quiet.hideFromRecordings", type: .bool, defaultValue: .bool(false), pane: .general,
                  label: "Hide Iris from screen recordings", help: "Best effort: some recording apps still capture it.",
                  keywords: "privacy screenshot capture share"),
    ]

    private static let shortcuts: [PrefEntry] = [
        PrefEntry(key: Key.hotKeyIsland, type: .string, defaultValue: .string("49:2048"), pane: .shortcuts,
                  label: "Open the island", help: "Pages with the keyboard.", keywords: "hot key option space"),
        PrefEntry(key: Key.hotKeySidebar, type: .string, defaultValue: .string("49:6144"), pane: .shortcuts,
                  label: "Show the sidebar", keywords: "hot key control option space"),
        PrefEntry(key: Key.hotKeyClipboard, type: .string, defaultValue: .string(""), pane: .shortcuts,
                  label: "Open Clipboard history", help: "Off until you set one.", keywords: "hot key paste"),
        // Clipboard 2 (I-120, I-122): off until set, like every new system-wide key (I-72).
        PrefEntry(key: ClipboardPrefs.Key.hotKeyCollect, type: .string, defaultValue: .string(""), pane: .shortcuts,
                  label: "Collect copies (paste stack)", help: "Every copy joins the stack until you press it again.",
                  keywords: "hot key paste stack queue collect"),
        PrefEntry(key: ClipboardPrefs.Key.hotKeyPasteNext, type: .string, defaultValue: .string(""), pane: .shortcuts,
                  label: "Paste the next stacked copy", help: "Into the app you're in, in the order you copied.",
                  keywords: "hot key paste stack queue next"),
        PrefEntry(key: ClipboardPrefs.Key.hotKeySnippets, type: .string, defaultValue: .string(""), pane: .shortcuts,
                  label: "Snippets", help: "Type to find one; Return pastes it.", keywords: "hot key template text expansion"),
    ]

    private static let island: [PrefEntry] = [
        PrefEntry(key: "island.displayMode", type: .string, defaultValue: .string("pointer"), pane: .island,
                  label: "Island on", help: "Displays without a camera get Iris's own pill in the menu bar.",
                  keywords: "external monitor display clamshell notch screen"),
        PrefEntry(key: Key.defaultPage, type: .string, defaultValue: .string("shelf"), pane: .island,
                  label: "Opens on", help: "When it isn't coming back to where you were.", keywords: "default page tab start"),
        PrefEntry(key: "islandRememberSeconds", type: .double, defaultValue: .double(60), pane: .island,
                  label: "Remember where I was", help: "Reopened within this time, the island comes back to the same page, stack, selection and search.",
                  range: 0...3_600, keywords: "resume restore"),
        PrefEntry(key: Key.pillDwell, type: .double, defaultValue: .double(0.15), pane: .island,
                  label: "Push-up delay", help: "How long the pointer rests in the strip before the island opens.",
                  range: 0...1, keywords: "dwell hover timing"),
        PrefEntry(key: Key.edgeDwell, type: .double, defaultValue: .double(0.12), pane: .island,
                  label: "Right-edge delay", help: "How long the pointer holds at the edge before the sidebar comes.",
                  range: 0...1, keywords: "dwell sidebar timing"),
        PrefEntry(key: Key.leaveMargin, type: .double, defaultValue: .double(70), pane: .island,
                  label: "Sidebar leave distance", help: "Move this far left of the sidebar and it slides away (unless pinned).",
                  range: 10...400, keywords: "margin hide"),
        PrefEntry(key: Key.noticeSuccess, type: .double, defaultValue: .double(2), pane: .island,
                  label: "Done", help: "The small check after a drop or action.", range: 1...30, keywords: "notice duration result"),
        PrefEntry(key: Key.noticeFailure, type: .double, defaultValue: .double(5), pane: .island,
                  label: "Failed", range: 1...60, keywords: "notice duration error"),
        PrefEntry(key: "islandWingTop", type: .double, defaultValue: .double(8.5), pane: .island,
                  label: "Pill top", help: "Match Iris's pill to the real one by eye; it previews while you drag.",
                  range: 0...14, keywords: "fit wings calibrate"),
        PrefEntry(key: "islandWingHeight", type: .double, defaultValue: .double(40), pane: .island,
                  label: "Pill height", range: 32...60, keywords: "fit wings calibrate"),
    ]

    private static let drop: [PrefEntry] = [
        PrefEntry(key: "actions.instant.enabled", type: .bool, defaultValue: .bool(true), pane: .drop,
                  label: "Instant actions", help: "Hold a modifier while you drop on the droplet.", keywords: "modifier droplet"),
        PrefEntry(key: "actions.modifier.", isPrefix: true, type: .json, defaultValue: .none, pane: .drop,
                  label: "Modifier actions", help: "⌘ ⌥ ⇧ ⌃", keywords: "command option shift control"),
        PrefEntry(key: "actions.convert.", isPrefix: true, type: .json, defaultValue: .none, pane: .drop,
                  label: "Convert presets", help: "What ⌥ Convert does per kind of file.", keywords: "compress jpeg video pdf"),
        PrefEntry(key: "shelfKeepsOpenDuringDrags", type: .bool, defaultValue: .bool(true), pane: .drop,
                  label: "Shelf stays open during drags", help: "A drag that starts on the open Shelf doesn't melt the island.",
                  keywords: "stacks tiles"),
    ]

    private static let shelf: [PrefEntry] = [
        PrefEntry(key: "tools.saveToShelf", type: .bool, defaultValue: .bool(false), pane: .shelf,
                  label: "Tool results go", help: "Next to the original (never over anything), or Iris's folder + the Shelf.",
                  keywords: "output next to original"),
        PrefEntry(key: Key.shelfMaxItems, type: .int, defaultValue: .int(500), pane: .shelf,
                  label: "Keep up to", help: "Oldest unpinned items go first.", range: 20...5_000, keywords: "items cap limit"),
        PrefEntry(key: Key.shelfMaxGB, type: .double, defaultValue: .double(10), pane: .shelf,
                  label: "Iris's files", help: "Files Iris made or copied (tool results, images).", range: 1...200,
                  keywords: "size cap gigabytes storage"),
        PrefEntry(key: Key.outcomesLimit, type: .int, defaultValue: .int(300), pane: .shelf,
                  label: "Outcomes kept", help: "The sidebar's history of what Iris did.", range: 20...5_000, keywords: "history log"),
        PrefEntry(key: "tools.ask.useModel", type: .bool, defaultValue: .bool(true), pane: .shelf,
                  label: "Ask uses Apple Intelligence", help: "On-device. Off: Ask matches your words to tools by keywords.",
                  keywords: "ask ai plan natural language foundation models"),
        PrefEntry(key: "tools.values.", isPrefix: true, type: .dict, defaultValue: .none, pane: .shelf,
                  label: "Remembered tool options", help: "Each tool remembers the options you last used (never a password).",
                  keywords: "presets tools"),
    ]

    /// Capture (I-110…I-117; Services/Capture/CapturePrefs.swift).
    private static let capture: [PrefEntry] = {
        typealias K = CapturePrefs.Key
        return [
            PrefEntry(key: K.hotKeyArea, type: .string, defaultValue: .string(CapturePrefs.defaultAreaShortcut), pane: .capture,
                      label: "Capture an area", help: "Drag, or click a window. ⇧ keeps the shape, Space moves it, Esc cancels.",
                      keywords: "hot key shortcut screenshot region selection"),
            PrefEntry(key: K.hotKeyWindow, type: .string, defaultValue: .string(""), pane: .capture,
                      label: "Capture a window", help: "Click the window. Off until you set one.", keywords: "hot key shortcut screenshot"),
            PrefEntry(key: K.hotKeyScreen, type: .string, defaultValue: .string(""), pane: .capture,
                      label: "Capture the screen", help: "The display with the pointer. Off until you set one.",
                      keywords: "hot key shortcut screenshot full display"),
            PrefEntry(key: K.hotKeyScroll, type: .string, defaultValue: .string(""), pane: .capture,
                      label: "Scrolling capture (beta)", help: "Pick an area; Iris scrolls it and stitches one tall image. Off until you set one.",
                      keywords: "hot key shortcut screenshot long page stitch"),
            PrefEntry(key: K.autoCopy, type: .bool, defaultValue: .bool(true), pane: .capture,
                      label: "Copy every capture", help: "The picture goes to the clipboard at once.", keywords: "clipboard paste"),
            PrefEntry(key: K.autoSave, type: .bool, defaultValue: .bool(false), pane: .capture,
                      label: "Save every capture", help: "Off: Save on the card. Unsaved captures stay in Iris's own folder for 7 days.",
                      keywords: "file folder disk"),
            PrefEntry(key: K.autoShelf, type: .bool, defaultValue: .bool(false), pane: .capture,
                      label: "Put every capture on the Shelf", keywords: "shelf island"),
            PrefEntry(key: K.cardSeconds, type: .double, defaultValue: .double(8), pane: .capture,
                      label: "Card stays for", help: "Untouched; the pointer over it keeps it. 0 = until you close it.",
                      range: 0...60, keywords: "result card dismiss timeout duration"),
            PrefEntry(key: K.showText, type: .bool, defaultValue: .bool(true), pane: .capture,
                      label: "Show the text Text reads", help: "It's copied either way. Read on this Mac.", keywords: "ocr text recognize"),
            PrefEntry(key: K.folder, type: .string, defaultValue: .string(""), pane: .capture,
                      label: "Save to", help: "Pictures › Iris Captures unless you pick a folder.", keywords: "folder location directory path"),
            PrefEntry(key: K.format, type: .string, defaultValue: .string("png"), pane: .capture,
                      label: "Format", help: "PNG keeps every pixel and window transparency.", keywords: "png jpeg jpg heic file type"),
            PrefEntry(key: K.scale, type: .string, defaultValue: .string("native"), pane: .capture,
                      label: "Resolution", help: "Retina keeps every pixel; 1× is half the size on a Retina display.",
                      keywords: "retina scale 2x 1x pixels size"),
            PrefEntry(key: K.cursor, type: .bool, defaultValue: .bool(false), pane: .capture,
                      label: "Include the pointer", help: "Area and screen captures.", keywords: "cursor mouse"),
            PrefEntry(key: K.windowShadow, type: .bool, defaultValue: .bool(false), pane: .capture,
                      label: "Window shadow", help: "Off: windows come out shadow-free with transparent corners.",
                      keywords: "transparent background window"),
            PrefEntry(key: K.sound, type: .bool, defaultValue: .bool(false), pane: .capture,
                      label: "Shutter sound", keywords: "sound audio click"),
            PrefEntry(key: K.scrollMaxPixels, type: .int, defaultValue: .int(20_000), pane: .capture,
                      label: "Scrolling capture stops at", help: "Pixels tall.", range: 2_000...60_000,
                      keywords: "long page limit height"),
            PrefEntry(key: K.askedScreenRecording, type: .bool, defaultValue: .bool(false), pane: .capture,
                      label: "Screen Recording asked once", scope: .state),
        ]
    }()

    private static let clipboard: [PrefEntry] = [
        PrefEntry(key: Key.clipEnabled, type: .bool, defaultValue: .bool(false), pane: .clipboard,
                  label: "Keep clipboard history", help: "Off by default at work: check your employer's policy first. Local only; nothing leaves this Mac.",
                  keywords: "copy paste history"),
        PrefEntry(key: Key.clipLimit, type: .int, defaultValue: .int(200), pane: .clipboard,
                  label: "Keep", help: "Pinned clips don't count and never fall off.", range: 10...5_000, keywords: "items limit"),
        PrefEntry(key: Key.clipMaxAgeDays, type: .int, defaultValue: .int(0), pane: .clipboard,
                  label: "Forget after", help: "Unpinned clips older than this go.", range: 0...365, keywords: "age days expire"),
        PrefEntry(key: Key.clipExcludedApps, type: .strings, defaultValue: .strings([]), pane: .clipboard,
                  label: "Never read copies from", help: "Password managers are always skipped.", keywords: "exclude apps privacy ignore"),
        // Clipboard 2 (I-120…I-126)
        PrefEntry(key: ClipboardPrefs.Key.maxMB, type: .int, defaultValue: .int(500), pane: .clipboard,
                  label: "Images and formatting up to", help: "On this Mac. The oldest unpinned clips go first.",
                  range: 50...20_000, keywords: "size cap megabytes storage images disk"),
        PrefEntry(key: ClipboardPrefs.Key.secrets, type: .string, defaultValue: .string("skip"), pane: .clipboard,
                  label: "Likely secrets", help: "API keys, tokens, private keys, passwords in a URL. The copy still works.",
                  keywords: "secret token api key password mask privacy"),
        PrefEntry(key: ClipboardPrefs.Key.ocr, type: .bool, defaultValue: .bool(true), pane: .clipboard,
                  label: "Search the text in images", help: "Read on this Mac (Vision), once per image, at low priority.",
                  keywords: "ocr vision screenshot recognize"),
        PrefEntry(key: ClipboardPrefs.Key.stackSeparator, type: .string, defaultValue: .string("newline"), pane: .clipboard,
                  label: "Paste all joins with", keywords: "paste stack separator queue"),
        PrefEntry(key: ClipboardPrefs.Key.restoreAfterPaste, type: .bool, defaultValue: .bool(true), pane: .clipboard,
                  label: "Put the clipboard back after pasting", help: "After the stack or a snippet pastes, what you had copied comes back.",
                  keywords: "restore paste stack snippet"),
        PrefEntry(key: ClipboardPrefs.Key.pausedUntil, type: .double, defaultValue: .none, pane: .clipboard,
                  label: "History paused until", scope: .state),
    ]

    private static let automation: [PrefEntry] = [
        PrefEntry(key: "automation.paused", type: .bool, defaultValue: .bool(false), pane: .automation,
                  label: "Pause all rules", help: "Files that arrive while paused are skipped.", keywords: "stop watched folders"),
        PrefEntry(key: "automation.rules", type: .json, defaultValue: .none, pane: .automation,
                  label: "Rules", help: "Imported rules arrive switched off.", keywords: "watched folders"),
    ]

    private static let advanced: [PrefEntry] = [
        PrefEntry(key: Key.debugLog, type: .bool, defaultValue: .bool(true), pane: .advanced,
                  label: "Debug log", help: "~/Library/Logs/iris.log: events and names, never clipboard text or tokens.",
                  keywords: "diagnostics logging"),
    ]

    private static let state: [PrefEntry] = [
        PrefEntry(key: "didOfferLoginItem", type: .bool, defaultValue: .bool(false), pane: .general,
                  label: "Launch at login offered", scope: .state),
        PrefEntry(key: "tools.lastTool", type: .string, defaultValue: .none, pane: .shelf, label: "Last tool", scope: .state),
        PrefEntry(key: "pause.until", type: .double, defaultValue: .none, pane: .general, label: "Paused until", scope: .state),
        PrefEntry(key: "onboarding.completedVersion", type: .int, defaultValue: .int(0), pane: .general,
                  label: "Welcome seen (version)", scope: .state),
        PrefEntry(key: "lifecycle.lastSeenBuild", type: .string, defaultValue: .none, pane: .advanced,
                  label: "Last build seen (for “Updated to build N”)", scope: .state),
        PrefEntry(key: "sidebar.collapsedSections.v3", type: .strings, defaultValue: .none, pane: .general,
                  label: "Collapsed sidebar sections", scope: .state),
        PrefEntry(key: "sidebar.collapsedSections.v2", type: .strings, defaultValue: .none, pane: .general,
                  label: "Collapsed sidebar sections (old)", scope: .obsolete),
    ]

    // MARK: Lookup

    private static let exact: [String: PrefEntry] = Dictionary(all.filter { !$0.isPrefix }.map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a })
    private static let prefixes: [PrefEntry] = all.filter(\.isPrefix)

    static func entry(for key: String) -> PrefEntry? {
        exact[key] ?? prefixes.first { key.hasPrefix($0.key) }
    }

    static func entries(in pane: SettingsPane) -> [PrefEntry] { all.filter { $0.pane == pane } }

    // MARK: Typed reads (registry default when missing; numbers clamped)

    static func bool(_ key: String, _ d: UserDefaults = .standard) -> Bool {
        if let v = d.object(forKey: key) as? Bool { return v }
        if case .bool(let v)? = entry(for: key)?.defaultValue { return v }
        return false
    }

    static func double(_ key: String, _ d: UserDefaults = .standard) -> Double {
        let e = entry(for: key)
        var v: Double
        if let n = d.object(forKey: key) as? NSNumber { v = n.doubleValue }
        else if case .double(let x)? = e?.defaultValue { v = x }
        else if case .int(let x)? = e?.defaultValue { v = Double(x) }
        else { v = 0 }
        if let r = e?.range { v = min(max(v, r.lowerBound), r.upperBound) }
        return v
    }

    static func int(_ key: String, _ d: UserDefaults = .standard) -> Int { Int(double(key, d).rounded()) }

    static func string(_ key: String, _ d: UserDefaults = .standard) -> String {
        if let v = d.string(forKey: key) { return v }
        if case .string(let v)? = entry(for: key)?.defaultValue { return v }
        return ""
    }

    static func strings(_ key: String, _ d: UserDefaults = .standard) -> [String] {
        if let v = d.stringArray(forKey: key) { return v }
        if case .strings(let v)? = entry(for: key)?.defaultValue { return v }
        return []
    }

    // MARK: Keys present

    /// The keys this domain actually holds (not registered defaults, not the global domain).
    static func storedKeys(_ d: UserDefaults, domain: String) -> [String] {
        Array((d.persistentDomain(forName: domain) ?? [:]).keys).sorted()
    }

    // MARK: Reset

    /// Removes a pane's settings (their defaults come back). Returns the keys removed.
    @discardableResult
    static func reset(pane: SettingsPane, in d: UserDefaults, domain: String) -> [String] {
        let keys = storedKeys(d, domain: domain).filter { k in
            guard let e = entry(for: k) else { return false }
            return e.pane == pane && e.scope == .setting
        }
        keys.forEach { d.removeObject(forKey: $0) }
        return keys
    }

    /// Every key Iris knows (settings, remembered state, obsolete keys). Unknown keys
    /// (another component's, a newer build's) are left alone.
    /// One-way migration marks: Reset all keeps them (clearing one re-ran the migration, B-156).
    static let oneWayFlags: Set<String> = []

    @discardableResult
    static func resetAll(in d: UserDefaults, domain: String) -> [String] {
        let keys = storedKeys(d, domain: domain).filter { entry(for: $0) != nil && !oneWayFlags.contains($0) }
        keys.forEach { d.removeObject(forKey: $0) }
        return keys
    }

    // MARK: Export / Import

    struct Export: Codable, Equatable {
        var format: String
        var version: Int
        var exportedAt: Date
        var app: [String: String]
        var settings: [String: JSONValue]
    }

    struct ImportReport: Equatable {
        var applied: [String] = []
        /// Key → why it was skipped.
        var skipped: [String: String] = [:]
        var rulesSwitchedOff = 0
    }

    enum ImportError: LocalizedError, Equatable {
        case notIrisSettings
        case newerVersion(Int)
        case unreadable(String)

        var errorDescription: String? {
            switch self {
            case .notIrisSettings: "That file isn't an Iris settings export."
            case .newerVersion(let v): "That file comes from a newer Iris (format \(v)). Update Iris first."
            case .unreadable(let why): "Couldn't read it: \(why)"
            }
        }
    }

    /// Words that never leave the Mac in an export, whatever key they're under.
    static func looksSecret(_ key: String) -> Bool {
        let k = key.lowercased()
        return ["password", "passphrase", "secret", "token", "apikey", "api_key", "credential", "cookie"].contains { k.contains($0) }
    }

    /// Settings only (no state, no obsolete keys, nothing secret), as stored. Versioned JSON.
    static func export(from d: UserDefaults, domain: String, app: [String: String] = [:], now: Date = .now) -> Export {
        var out: [String: JSONValue] = [:]
        for k in storedKeys(d, domain: domain) {
            guard let e = entry(for: k), e.scope == .setting, !looksSecret(k), let raw = d.object(forKey: k),
                  var v = JSONValue(defaultsValue: raw, type: e.type) else { continue }
            if e.type == .dict, case .object(let o) = v { v = .object(o.filter { !looksSecret($0.key) }) }
            out[k] = v
        }
        return Export(format: exportFormat, version: exportVersion, exportedAt: now, app: app, settings: out)
    }

    static func exportData(from d: UserDefaults, domain: String, app: [String: String] = [:], now: Date = .now) throws -> Data {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        enc.dateEncodingStrategy = .iso8601
        return try enc.encode(export(from: d, domain: domain, app: app, now: now))
    }

    static func decodeExport(_ data: Data) throws -> Export {
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        let e: Export
        do { e = try dec.decode(Export.self, from: data) } catch { throw ImportError.unreadable(error.localizedDescription) }
        guard e.format == exportFormat else { throw ImportError.notIrisSettings }
        guard e.version <= exportVersion else { throw ImportError.newerVersion(e.version) }
        return e
    }

    /// Applies an export: known settings only, type-checked, numbers clamped, watched-folder
    /// rules switched off (a settings file must never start moving files by itself).
    @discardableResult
    static func importData(_ data: Data, into d: UserDefaults) throws -> ImportReport {
        let e = try decodeExport(data)
        var report = ImportReport()
        for (k, v) in e.settings.sorted(by: { $0.key < $1.key }) {
            guard let entry = entry(for: k) else { report.skipped[k] = "unknown"; continue }
            guard entry.scope == .setting, !looksSecret(k) else { report.skipped[k] = "not a setting"; continue }
            guard var value = v.defaultsValue(for: entry.type) else { report.skipped[k] = "wrong type"; continue }
            if let r = entry.range, let n = value as? NSNumber {
                let c = min(max(n.doubleValue, r.lowerBound), r.upperBound)
                value = entry.type == .int ? Int(c.rounded()) : c
            }
            if entry.type == .dict, let dict = value as? [String: String] { value = dict.filter { !looksSecret($0.key) } }
            if k == "automation.rules" {
                guard let s = value as? String, let (off, n) = switchedOffRules(s) else { report.skipped[k] = "unreadable rules"; continue }
                value = off
                report.rulesSwitchedOff = n
            }
            d.set(value, forKey: k)
            report.applied.append(k)
        }
        return report
    }

    /// The rules JSON with every rule disabled; nil when it doesn't decode.
    private static func switchedOffRules(_ json: String) -> (String, Int)? {
        guard let data = json.data(using: .utf8),
              var rules = try? JSONDecoder.iris.decode([WatchRule].self, from: data) else { return nil }
        let n = rules.filter(\.enabled).count
        for i in rules.indices { rules[i].enabled = false }
        guard let out = try? JSONEncoder.iris.encode(rules), let s = String(data: out, encoding: .utf8) else { return nil }
        return (s, n)
    }
}

/// A JSON value for the export file.
enum JSONValue: Codable, Equatable, Sendable {
    case bool(Bool), int(Int), double(Double), string(String), array([JSONValue]), object([String: JSONValue])

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let v = try? c.decode(Bool.self) { self = .bool(v) }
        else if let v = try? c.decode(Int.self) { self = .int(v) }
        else if let v = try? c.decode(Double.self) { self = .double(v) }
        else if let v = try? c.decode(String.self) { self = .string(v) }
        else if let v = try? c.decode([JSONValue].self) { self = .array(v) }
        else { self = .object(try c.decode([String: JSONValue].self)) }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .bool(let v): try c.encode(v)
        case .int(let v): try c.encode(v)
        case .double(let v): try c.encode(v)
        case .string(let v): try c.encode(v)
        case .array(let v): try c.encode(v)
        case .object(let v): try c.encode(v)
        }
    }

    /// From what UserDefaults holds, by the registry's type (nil when it doesn't fit).
    init?(defaultsValue raw: Any, type: PrefType) {
        switch type {
        case .bool: guard let v = raw as? Bool else { return nil }; self = .bool(v)
        case .int: guard let n = raw as? NSNumber else { return nil }; self = .int(n.intValue)
        case .double: guard let n = raw as? NSNumber else { return nil }; self = .double(n.doubleValue)
        case .string, .json: guard let v = raw as? String else { return nil }; self = .string(v)
        case .strings: guard let v = raw as? [String] else { return nil }; self = .array(v.map { .string($0) })
        case .dict:
            guard let v = raw as? [String: Any] else { return nil }
            self = .object(v.compactMapValues { ($0 as? String).map { .string($0) } })
        }
    }

    /// What to store in UserDefaults for `type` (nil when it doesn't fit).
    func defaultsValue(for type: PrefType) -> Any? {
        switch (type, self) {
        case (.bool, .bool(let v)): return v
        case (.int, .int(let v)): return v
        case (.int, .double(let v)) where v.rounded() == v: return Int(v)
        case (.double, .double(let v)): return v
        case (.double, .int(let v)): return Double(v)
        case (.string, .string(let v)): return v
        case (.json, .string(let v)): return (v.data(using: .utf8).flatMap { try? JSONSerialization.jsonObject(with: $0, options: [.fragmentsAllowed]) }) != nil ? v : nil
        case (.strings, .array(let a)):
            let s = a.compactMap { if case .string(let x) = $0 { x } else { nil } }
            return s.count == a.count ? s : nil
        case (.dict, .object(let o)):
            let s = o.compactMapValues { if case .string(let x) = $0 { x } else { nil } }
            return s.count == o.count ? s : nil
        default: return nil
        }
    }
}
