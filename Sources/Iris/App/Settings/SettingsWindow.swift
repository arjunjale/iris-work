import AppKit
import SwiftUI

/// Where Settings is, what it shows, what the search found. One per app.
@MainActor
@Observable
final class SettingsNav {
    var pane: SettingsPane = .general
    var query = ""
    /// The row a search result pointed at: scrolled to and outlined in gold for a moment.
    var highlight: String?
    /// Bumped on every jump, so picking the same result twice scrolls again.
    var jump = 0
    /// ⌘F: the search field takes the keyboard.
    var focusSearch = 0

    /// Scrolls to a row without marking it (iris-ctl settings-scroll, for captures).
    var scrollTarget: String?

    func scroll(to id: String) {
        highlight = nil
        scrollTarget = id
        jump += 1
    }

    func go(_ pane: SettingsPane, highlight id: String? = nil) {
        self.pane = pane
        scrollTarget = nil
        highlight = id
        jump += 1
        if let id {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) { [weak self] in
                if self?.highlight == id { self?.highlight = nil }
            }
        }
    }
}

/// The Settings window: ⌘, in the island, the sidebar's gear, the pill's menu
/// (`SettingsWindow.show(pane:)`), `iris://settings/<pane>`, `iris-ctl settings[-pane]`.
@MainActor
enum SettingsWindow {
    static var core: IrisCore?
    static let nav = SettingsNav()
    private static var window: NSWindow?
    private static var observer: NSObjectProtocol?

    static let size = NSSize(width: 760, height: 560)

    /// Opens Settings (on `pane`, else where it was) and brings it forward.
    static func show(pane: SettingsPane? = nil) {
        installControlHooks()
        if window == nil { window = makeWindow() }
        if let pane { nav.go(pane) }
        // Iris is an accessory app that's never active: macOS 26 refuses a plain
        // activate() then, and the window opened behind the app in front
        // (iris-ctl settings, 2026-12-06). Bring it forward regardless.
        NSApp.activate()
        window?.orderFrontRegardless()
        window?.makeKey()
        DebugLog.write("settings: show \(nav.pane.rawValue)")
    }

    /// `iris://settings`, `iris://settings/shortcuts`, `iris://settings/server?q=alerts`.
    static func show(url: URL) {
        let parts = url.pathComponents.filter { $0 != "/" }
        let pane = parts.first.flatMap(SettingsPane.init(path:))
        show(pane: pane)
        if let q = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "q" })?.value {
            nav.query = q
        }
    }

    static func close() { window?.close() }

    static var isVisible: Bool { window?.isVisible ?? false }

    /// The window's number, for `screencapture -l` (iris-ctl settings-state logs it).
    static var windowNumber: Int? { window?.windowNumber }

    private static func makeWindow() -> NSWindow {
        let w = SettingsPanel(contentRect: NSRect(origin: .zero, size: size),
                         styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                         backing: .buffered, defer: false)
        w.title = "Iris Settings"
        w.titlebarAppearsTransparent = true
        w.titleVisibility = .hidden
        w.isMovableByWindowBackground = false
        w.appearance = NSAppearance(named: .darkAqua)
        w.backgroundColor = NSColor(white: 0.035, alpha: 1)
        w.isReleasedWhenClosed = false
        w.minSize = NSSize(width: 720, height: 480)
        w.tabbingMode = .disallowed
        w.setFrameAutosaveName("IrisSettings")
        let host = NSHostingView(rootView: SettingsRoot(nav: nav, core: core ?? .shared))
        host.sizingOptions = [] // the window keeps its size; SwiftUI's ideal size doesn't shrink it
        w.contentView = host
        if !w.setFrameUsingName("IrisSettings") { w.center() }
        return w
    }

    // MARK: iris-ctl settings-pane / settings-search / settings-state / settings-snapshot

    /// Privileged `settings-*` hooks (they read or move nothing outside the window, but
    /// stay behind the launch token like every non-visual command): through IrisControl.accept.
    private static func installControlHooks() {
        guard observer == nil else { return }
        observer = DistributedNotificationCenter.default().addObserver(forName: IrisControl.name, object: nil, queue: .main) { note in
            MainActor.assumeIsolated {
                guard let cmd = note.object as? String, ["settings-pane", "settings-search", "settings-state", "settings-snapshot", "settings-scroll"].contains(cmd),
                      let (command, args) = IrisControl.accept(note) else { return }
                switch command {
                case "settings-pane":
                    show(pane: args.first.flatMap(SettingsPane.init(path:)) ?? .general)
                    nav.query = ""
                case "settings-search":
                    show()
                    nav.query = args.joined(separator: " ")
                    // As Return does: the first hit, scrolled to and marked.
                    if let first = SettingsSearch.results(nav.query).first { nav.go(first.pane, highlight: first.id) }
                case "settings-scroll":
                    if let id = args.first { nav.scroll(to: id) }
                case "settings-snapshot":
                    // The window's own pixels (no Screen Recording needed): a new .png only, never over a file.
                    guard let path = args.first, path.hasSuffix(".png"), !FileManager.default.fileExists(atPath: path),
                          let view = window?.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
                        DebugLog.write("settings: snapshot refused"); return
                    }
                    view.cacheDisplay(in: view.bounds, to: rep)
                    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
                    DebugLog.write("settings: snapshot \((path as NSString).lastPathComponent)")
                default:
                    DebugLog.write("settings: state pane=\(nav.pane.rawValue) query=\(nav.query.isEmpty ? "-" : nav.query) window=\(windowNumber ?? 0) visible=\(isVisible)")
                }
            }
        }
    }

    /// Install early so `iris-ctl settings-pane` works before Settings was ever opened.
    static func installHooksAtLaunch() { installControlHooks() }
}

/// Reset / Export / Import for the whole app: the registry does the store, this reloads
/// every live object (prefs classes, hot keys, services, rules) afterwards.
@MainActor
enum SettingsActions {
    static var defaults: UserDefaults { .standard }

    static func reloadLive() {
        IrisSettings.shared.reload()
        ActionPrefs.shared.reload()
        IslandPrefs.shared.reload()
        let saveToShelf = defaults.bool(forKey: ToolEngine.saveToShelfKey)
        if ToolEngine.shared.saveToShelf != saveToShelf { ToolEngine.shared.saveToShelf = saveToShelf }
        QuietPrefs.shared.reload()   // B-155: quiet switches, hide from recordings, island display
        IrisPause.shared.reload()
        PrefStore.shared.touch()
        LivePrefs.apply(to: .shared)
        IrisServices.shared.clipboard.applyPolicy()
        HotKeyCenter.shared.applyAll()
        AutomationEngine.shared.rulesReloaded()
        NotificationCenter.default.post(name: IrisSettings.wingGeometryChanged, object: nil)
    }

    static func reset(_ pane: SettingsPane) {
        let keys = IrisPrefs.reset(pane: pane, in: defaults, domain: IrisPrefs.domain)
        reloadLive()
        DebugLog.write("settings: reset \(pane.rawValue) (\(keys.count) keys)")
    }

    static func resetAll() {
        let keys = IrisPrefs.resetAll(in: defaults, domain: IrisPrefs.domain)
        reloadLive()
        DebugLog.write("settings: reset all (\(keys.count) keys)")
    }

    static var appInfo: [String: String] {
        let i = Bundle.main.infoDictionary ?? [:]
        return ["version": i["CFBundleShortVersionString"] as? String ?? "?", "build": i["CFBundleVersion"] as? String ?? "?",
                "commit": i["IrisCommit"] as? String ?? "?"]
    }

    static func exportData() throws -> Data {
        try IrisPrefs.exportData(from: defaults, domain: IrisPrefs.domain, app: appInfo)
    }

    static func importData(_ data: Data) throws -> IrisPrefs.ImportReport {
        let r = try IrisPrefs.importData(data, into: defaults)
        reloadLive()
        DebugLog.write("settings: imported \(r.applied.count) keys, skipped \(r.skipped.count), \(r.rulesSwitchedOff) rules switched off")
        return r
    }
}

/// The window. Iris has no menu bar, so the edit keys (⌘X/C/V/A/Z) never reach a text field
/// through a menu: they're sent down the responder chain from here; ⌘W closes, ⌘F searches.
final class SettingsPanel: NSWindow {
    override func performKeyEquivalent(with e: NSEvent) -> Bool {
        let mods = e.modifierFlags.intersection([.command, .shift, .option, .control])
        guard e.type == .keyDown, mods == .command || mods == [.command, .shift],
              let c = e.charactersIgnoringModifiers?.lowercased() else { return super.performKeyEquivalent(with: e) }
        let shift = mods.contains(.shift)
        switch c {
        case "w": close(); return true
        case "f":
            MainActor.assumeIsolated { SettingsWindow.nav.focusSearch += 1 }
            return true
        default: break
        }
        let sel: Selector? = switch c {
        case "x": #selector(NSText.cut(_:))
        case "c": #selector(NSText.copy(_:))
        case "v": #selector(NSText.paste(_:))
        case "a": #selector(NSText.selectAll(_:))
        case "z": shift ? Selector(("redo:")) : Selector(("undo:"))
        default: nil
        }
        if let sel, NSApp.sendAction(sel, to: nil, from: self) { return true }
        return super.performKeyEquivalent(with: e)
    }
}
