import AppKit
import Carbon.HIToolbox
import Observation

/// System-wide shortcuts through Carbon's RegisterEventHotKey: no Accessibility
/// permission needed, and the key press is consumed (the front app never sees it).
///
/// Several instances can coexist (the app's ⌥Space set, Quick Look's temporary Space/Esc/←/→):
/// ids are unique across all of them, and each instance's handler passes on ids it doesn't
/// own, so one instance never swallows another's key.
final class HotKeys {
    private var handlers: [UInt32: () -> Void] = [:]
    private var refs: [UInt32: EventHotKeyRef] = [:]
    private var handlerRef: EventHandlerRef?
    nonisolated(unsafe) private static var nextID: UInt32 = 1

    init() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, userData in
            guard let event, let userData else { return OSStatus(eventNotHandledErr) }
            var hotKey = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                              nil, MemoryLayout<EventHotKeyID>.size, nil, &hotKey)
            let me = Unmanaged<HotKeys>.fromOpaque(userData).takeUnretainedValue()
            // Carbon calls this on the main thread (the app's event target).
            guard hotKey.signature == HotKeys.signature, let handler = me.handlers[hotKey.id] else {
                return OSStatus(eventNotHandledErr)
            }
            DispatchQueue.main.async { handler() }
            return noErr
        }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), &handlerRef)
    }

    deinit {
        refs.values.forEach { UnregisterEventHotKey($0) }
        if let handlerRef { RemoveEventHandler(handlerRef) }
    }

    static let signature = OSType(0x4952_4953) // 'IRIS'

    /// Registers a shortcut; returns its id (for `unregister`), nil when another app holds it.
    @discardableResult
    func register(keyCode: Int, modifiers: Int, _ handler: @escaping () -> Void) -> UInt32? {
        let id = Self.nextID
        Self.nextID += 1
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(UInt32(keyCode), UInt32(modifiers), EventHotKeyID(signature: Self.signature, id: id),
                                         GetApplicationEventTarget(), 0, &ref)
        guard status == noErr, let ref else {
            NSLog("Iris: hot key \(keyCode)/\(modifiers) is taken (\(status))")
            return nil
        }
        refs[id] = ref
        handlers[id] = handler
        return id
    }

    func unregister(_ id: UInt32) {
        if let ref = refs.removeValue(forKey: id) { UnregisterEventHotKey(ref) }
        handlers[id] = nil
    }

    func unregisterAll() { refs.keys.forEach(unregister) }

    var registeredCount: Int { refs.count }

    /// Whether the system would give us this shortcut now: registers it under a throwaway id
    /// and lets it go at once. False = another app (or this one) holds it.
    static func isFree(_ s: Shortcut) -> Bool {
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(UInt32(s.keyCode), UInt32(s.modifiers), EventHotKeyID(signature: OSType(0x4952_5350), id: 1),
                                         GetApplicationEventTarget(), 0, &ref)
        guard status == noErr, let ref else { return false }
        UnregisterEventHotKey(ref)
        return true
    }
}

// MARK: - Shortcut

/// A key + Carbon modifier mask (`cmdKey`, `optionKey`, `controlKey`, `shiftKey`), stored as
/// `"keyCode:modifiers"` ("" = no shortcut).
struct Shortcut: Hashable, Codable, Sendable {
    var keyCode: Int
    var modifiers: Int

    static let carbonMask = cmdKey | optionKey | controlKey | shiftKey

    init(keyCode: Int, modifiers: Int) {
        self.keyCode = keyCode
        self.modifiers = modifiers & Self.carbonMask
    }

    init?(stored: String) {
        let parts = stored.split(separator: ":").compactMap { Int($0) }
        guard parts.count == 2, parts[0] >= 0, parts[0] < 0x80 else { return nil }
        self.init(keyCode: parts[0], modifiers: parts[1])
    }

    var stored: String { "\(keyCode):\(modifiers)" }

    /// From a key-down event (Cocoa flags → Carbon mask).
    init(event: NSEvent) {
        self.init(keyCode: Int(event.keyCode), modifiers: Self.carbon(event.modifierFlags))
    }

    static func carbon(_ f: NSEvent.ModifierFlags) -> Int {
        var m = 0
        if f.contains(.command) { m |= cmdKey }
        if f.contains(.option) { m |= optionKey }
        if f.contains(.control) { m |= controlKey }
        if f.contains(.shift) { m |= shiftKey }
        return m
    }

    /// Cocoa raw flags (as in `com.apple.symbolichotkeys`) → Carbon mask.
    static func carbon(cocoaRaw raw: Int) -> Int { carbon(NSEvent.ModifierFlags(rawValue: UInt(raw))) }

    var modifierSymbols: String {
        var s = ""
        if modifiers & controlKey != 0 { s += "⌃" }
        if modifiers & optionKey != 0 { s += "⌥" }
        if modifiers & shiftKey != 0 { s += "⇧" }
        if modifiers & cmdKey != 0 { s += "⌘" }
        return s
    }

    var keyName: String { KeyNames.name(keyCode) }

    /// "⌥Space", "⌃⌥⌘K".
    var display: String { modifierSymbols + keyName }

    var isFunctionKey: Bool { KeyNames.functionKeys.contains(keyCode) }
    /// Space and the keys that type nothing (arrows, Return, Delete, F-keys…).
    var isNonPrinting: Bool { keyCode == kVK_Space || KeyNames.special[keyCode] != nil }
}

enum KeyNames {
    static let functionKeys: Set<Int> = [kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10,
                                         kVK_F11, kVK_F12, kVK_F13, kVK_F14, kVK_F15, kVK_F16, kVK_F17, kVK_F18, kVK_F19, kVK_F20]

    static let special: [Int: String] = [
        kVK_Return: "↩", kVK_Tab: "⇥", kVK_Delete: "⌫", kVK_ForwardDelete: "⌦", kVK_Escape: "⎋",
        kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓",
        kVK_Home: "↖", kVK_End: "↘", kVK_PageUp: "⇞", kVK_PageDown: "⇟", kVK_Help: "Help", kVK_ANSI_KeypadEnter: "⌤",
        kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6", kVK_F7: "F7", kVK_F8: "F8",
        kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12", kVK_F13: "F13", kVK_F14: "F14", kVK_F15: "F15",
        kVK_F16: "F16", kVK_F17: "F17", kVK_F18: "F18", kVK_F19: "F19", kVK_F20: "F20",
    ]

    /// US layout names for the printing keys (what the key caps say).
    static let ansi: [Int: String] = [
        kVK_ANSI_A: "A", kVK_ANSI_B: "B", kVK_ANSI_C: "C", kVK_ANSI_D: "D", kVK_ANSI_E: "E", kVK_ANSI_F: "F", kVK_ANSI_G: "G",
        kVK_ANSI_H: "H", kVK_ANSI_I: "I", kVK_ANSI_J: "J", kVK_ANSI_K: "K", kVK_ANSI_L: "L", kVK_ANSI_M: "M", kVK_ANSI_N: "N",
        kVK_ANSI_O: "O", kVK_ANSI_P: "P", kVK_ANSI_Q: "Q", kVK_ANSI_R: "R", kVK_ANSI_S: "S", kVK_ANSI_T: "T", kVK_ANSI_U: "U",
        kVK_ANSI_V: "V", kVK_ANSI_W: "W", kVK_ANSI_X: "X", kVK_ANSI_Y: "Y", kVK_ANSI_Z: "Z",
        kVK_ANSI_0: "0", kVK_ANSI_1: "1", kVK_ANSI_2: "2", kVK_ANSI_3: "3", kVK_ANSI_4: "4", kVK_ANSI_5: "5",
        kVK_ANSI_6: "6", kVK_ANSI_7: "7", kVK_ANSI_8: "8", kVK_ANSI_9: "9",
        kVK_ANSI_Minus: "-", kVK_ANSI_Equal: "=", kVK_ANSI_LeftBracket: "[", kVK_ANSI_RightBracket: "]",
        kVK_ANSI_Semicolon: ";", kVK_ANSI_Quote: "'", kVK_ANSI_Comma: ",", kVK_ANSI_Period: ".", kVK_ANSI_Slash: "/",
        kVK_ANSI_Backslash: "\\", kVK_ANSI_Grave: "`",
    ]

    static func name(_ code: Int) -> String {
        if code == kVK_Space { return "Space" }
        return special[code] ?? ansi[code] ?? "Key \(code)"
    }
}

// MARK: - Conflicts

enum ShortcutConflict: Equatable, Sendable {
    /// Would eat typing or app shortcuts (no ⌃/⌥, ⌘ alone, ⌥ with a letter…).
    case unsafe(String)
    /// Iris already uses it for something else.
    case iris(String)
    /// A macOS shortcut that's switched on (Spotlight, screenshots, input sources…).
    case system(String)
    /// RegisterEventHotKey refused it: another app holds it.
    case taken

    var message: String {
        switch self {
        case .unsafe(let why): why
        case .iris(let what): "Iris already uses this for \(what)."
        case .system(let what): "macOS uses this for \(what). Turn that off in System Settings › Keyboard › Keyboard Shortcuts first."
        case .taken: "Another app already holds this shortcut (Raycast, ChatGPT, Alfred…)."
        }
    }
}

enum ShortcutRules {
    /// Pure: what's wrong with `s` for `owner` (nil = fine). `iris`: Iris's other shortcuts
    /// (owner → shortcut); `system`: switched-on macOS shortcuts; `isFree`: the registration probe.
    static func conflict(for s: Shortcut, owner: String, iris: [String: Shortcut], current: Shortcut?,
                         system: [Shortcut: String], isFree: (Shortcut) -> Bool) -> ShortcutConflict? {
        if s == current { return nil }
        if let why = unsafeReason(s) { return .unsafe(why) }
        if let other = iris.first(where: { $0.key != owner && $0.value == s }) { return .iris(other.key) }
        if let name = system[s] { return .system(name) }
        return isFree(s) ? nil : .taken
    }

    static func unsafeReason(_ s: Shortcut) -> String? {
        let m = s.modifiers
        if s.isFunctionKey { return nil }
        if m & (cmdKey | optionKey | controlKey) == 0 { return "Add ⌃, ⌥ or ⌘: a key alone (or with ⇧) would stop it typing everywhere." }
        if m & (optionKey | controlKey) == 0 && !s.isNonPrinting { return "Apps use ⌘ with letters; add ⌃ or ⌥." }
        if m & (cmdKey | controlKey) == 0 && !s.isNonPrinting && s.keyCode != kVK_Space {
            return "⌥ with a letter types characters (é, ©); add ⌃ or ⌘."
        }
        return nil
    }
}

/// macOS's own shortcuts that are switched on: `com.apple.symbolichotkeys` over the
/// system defaults (a missing entry = the default applies), plus a few fixed ones.
enum SystemShortcuts {
    private static func s(_ k: Int, _ m: Int) -> Shortcut { Shortcut(keyCode: k, modifiers: m) }

    /// Symbolic hot key id → name and default.
    static let symbolic: [Int: (String, Shortcut)] = [
        64: ("Spotlight", s(kVK_Space, cmdKey)),
        65: ("Finder search", s(kVK_Space, cmdKey | optionKey)),
        60: ("the previous input source", s(kVK_Space, controlKey)),
        61: ("the next input source", s(kVK_Space, controlKey | optionKey)),
        28: ("a screenshot", s(kVK_ANSI_3, cmdKey | shiftKey)),
        29: ("a screenshot to the clipboard", s(kVK_ANSI_3, cmdKey | shiftKey | controlKey)),
        30: ("a screenshot of an area", s(kVK_ANSI_4, cmdKey | shiftKey)),
        31: ("a screenshot of an area to the clipboard", s(kVK_ANSI_4, cmdKey | shiftKey | controlKey)),
        184: ("Screenshot options", s(kVK_ANSI_5, cmdKey | shiftKey)),
        32: ("Mission Control", s(kVK_UpArrow, controlKey)),
        33: ("App windows", s(kVK_DownArrow, controlKey)),
        36: ("Show Desktop", s(kVK_F11, 0)),
        79: ("moving a Space left", s(kVK_LeftArrow, controlKey)),
        81: ("moving a Space right", s(kVK_RightArrow, controlKey)),
        52: ("Dock hiding", s(kVK_ANSI_D, cmdKey | optionKey)),
    ]

    /// Not in symbolichotkeys, always on.
    static let fixed: [Shortcut: String] = [
        s(kVK_Tab, cmdKey): "the app switcher",
        s(kVK_ANSI_Grave, cmdKey): "window switching",
        s(kVK_Escape, cmdKey | optionKey): "Force Quit",
        s(kVK_ANSI_Q, cmdKey | controlKey): "Lock Screen",
        s(kVK_Space, cmdKey | controlKey): "Emoji & Symbols",
        s(kVK_ANSI_F, cmdKey | controlKey): "full screen",
    ]

    /// The switched-on set, from `defaults` (`com.apple.symbolichotkeys`, injectable for tests).
    static func current(_ stored: [String: Any]? = UserDefaults(suiteName: "com.apple.symbolichotkeys")?
        .dictionary(forKey: "AppleSymbolicHotKeys")) -> [Shortcut: String] {
        var out = fixed
        for (id, (name, def)) in symbolic {
            var shortcut: Shortcut? = def
            if let e = stored?[String(id)] as? [String: Any] {
                if let on = e["enabled"] as? Bool, !on { shortcut = nil }
                if let v = e["value"] as? [String: Any], let p = v["parameters"] as? [Int], p.count == 3,
                   p[1] != 65535, shortcut != nil {
                    shortcut = Shortcut(keyCode: p[1], modifiers: Shortcut.carbon(cocoaRaw: p[2]))
                }
            }
            if let shortcut { out[shortcut] = name }
        }
        return out
    }
}

// MARK: - The app's shortcuts

/// Iris's system-wide shortcuts (Settings › Shortcuts): reads them from the registry,
/// registers them, re-registers on every change, and says which ones another app holds.
/// AppDelegate hands it the handlers once (`install`).
@MainActor
@Observable
final class HotKeyCenter {
    static let shared = HotKeyCenter()

    enum Action: String, CaseIterable, Identifiable, Sendable {
        case island, sidebar, clipboard
        // Clipboard 2 (I-120, I-122): handlers come from ClipboardFeature.install (`setHandler`).
        case clipCollect, clipPasteNext, snippets
        /// Capture (I-110): Settings › Capture records them; only area has a default (⌃⌥⇧4).
        case captureArea, captureWindow, captureScreen, captureScroll
        var id: String { rawValue }

        /// Settings › Shortcuts lists these; the capture keys live in Settings › Capture.
        static let general: [Action] = [.island, .sidebar, .clipboard, .clipCollect, .clipPasteNext, .snippets]
        static let capture: [Action] = [.captureArea, .captureWindow, .captureScreen, .captureScroll]

        var key: String {
            switch self {
            case .island: IrisPrefs.Key.hotKeyIsland
            case .sidebar: IrisPrefs.Key.hotKeySidebar
            case .clipboard: IrisPrefs.Key.hotKeyClipboard
            case .clipCollect: ClipboardPrefs.Key.hotKeyCollect
            case .clipPasteNext: ClipboardPrefs.Key.hotKeyPasteNext
            case .snippets: ClipboardPrefs.Key.hotKeySnippets
            case .captureArea: CapturePrefs.Key.hotKeyArea
            case .captureWindow: CapturePrefs.Key.hotKeyWindow
            case .captureScreen: CapturePrefs.Key.hotKeyScreen
            case .captureScroll: CapturePrefs.Key.hotKeyScroll
            }
        }

        var title: String { IrisPrefs.entry(for: key)?.label ?? rawValue }
    }

    enum Status: Equatable, Sendable { case off, registered, taken }

    private(set) var status: [Action: Status] = [:]
    @ObservationIgnored private var hotKeys: HotKeys?
    @ObservationIgnored private var handlers: [Action: () -> Void] = [:]
    @ObservationIgnored private var ids: [Action: UInt32] = [:]
    @ObservationIgnored let defaults: UserDefaults
    /// Iris's shortcuts that live elsewhere, for the conflict check (none in the work edition).
    @ObservationIgnored var others: () -> [String: Shortcut] = { [:] }

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    /// The HotKeys every shortcut goes through.
    var keys: HotKeys? { hotKeys }

    func install(on hotKeys: HotKeys, island: @escaping () -> Void, clipboard: @escaping () -> Void,
                 sidebar: @escaping () -> Void) {
        self.hotKeys = hotKeys
        handlers.merge([.island: island, .sidebar: sidebar, .clipboard: clipboard]) { _, new in new }
        applyAll()
        SettingsWindow.installHooksAtLaunch() // iris-ctl settings-pane/-search/-state from launch on
    }

    /// A feature's own shortcut handler (Capture I-110, Clipboard I-120); registers it at once when installed.
    func setHandler(_ a: Action, _ handler: @escaping () -> Void) {
        handlers[a] = handler
        if hotKeys != nil { apply(a) }
    }

    /// While a recorder listens, Iris's own keys are let go (else ⌥Space would open the
    /// island instead of being recorded); `resume` takes them back.
    func suspend() {
        for (a, id) in ids { hotKeys?.unregister(id); status[a] = .off }
        ids = [:]
    }

    func resume() { applyAll() }

    func shortcut(_ a: Action) -> Shortcut? { Shortcut(stored: IrisPrefs.string(a.key, defaults)) }

    /// Every Iris shortcut by what it does (for conflicts and the General pane).
    func all() -> [String: Shortcut] {
        var out = others()
        for a in Action.allCases { if let s = shortcut(a) { out[a.title] = s } }
        return out
    }

    func applyAll() { Action.allCases.forEach(apply) }

    func apply(_ a: Action) {
        if let id = ids.removeValue(forKey: a) { hotKeys?.unregister(id) }
        guard let hotKeys, let s = shortcut(a), let handler = handlers[a] else { status[a] = .off; return }
        if let id = hotKeys.register(keyCode: s.keyCode, modifiers: s.modifiers, handler) {
            ids[a] = id
            status[a] = .registered
        } else {
            status[a] = .taken
        }
        DebugLog.write("shortcuts: \(a.rawValue) = \(s.display) (\(status[a] == .registered ? "registered" : "taken by another app"))")
    }

    /// What's wrong with giving `s` to `owner` (nil = fine). `current` is what it holds now.
    func conflict(_ s: Shortcut, owner: String, current: Shortcut?) -> ShortcutConflict? {
        // Release the owner's own key for the probe, so re-recording the same app's key isn't "taken".
        ShortcutRules.conflict(for: s, owner: owner, iris: all(), current: current,
                               system: SystemShortcuts.current(), isFree: HotKeys.isFree)
    }

    /// Records a new shortcut (nil = off). Refused with the reason when it conflicts.
    @discardableResult
    func set(_ s: Shortcut?, for a: Action, store: PrefStore? = nil) -> ShortcutConflict? {
        let store = store ?? .shared
        if let s, let c = conflict(s, owner: a.title, current: shortcut(a)) { return c }
        store.set(s?.stored ?? "", a.key)
        apply(a)
        return nil
    }

    func reset(_ a: Action, store: PrefStore? = nil) {
        let store = store ?? .shared
        store.set(nil, a.key)
        apply(a)
    }
}

extension IslandController {
    /// A page's shortcut: opens the island there, or closes it when it's already showing that page.
    func togglePage(_ page: IslandPage) {
        if model.phase == .open, model.page == page { collapse() } else { open(page: page) }
    }
}
