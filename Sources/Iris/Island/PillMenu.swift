import AppKit

/// The pill's right-click (or ⌃-click) menu (DECISIONS I-93): open Iris or a page, quick
/// capture, Pause Iris, where the island lives, Settings…, Quit. While Iris is paused a plain
/// click on the pill opens this menu too (so Resume is one click away).
@MainActor
enum PillMenu {
    private static var current: NSMenu?

    /// Pops the menu under the pill. `autoCancel` (tests): closes itself after that many seconds.
    static func show(for c: IslandController, autoCancel: TimeInterval? = nil) {
        guard current == nil else { return }
        if c.model.phase != .collapsed, c.model.phase != .droplet { c.collapse() }
        let menu = build(for: c)
        current = menu
        // Anchored under the pill, its left edge at the pill's left (like a menu-bar menu);
        // screen coordinates (`in: nil`), kept inside the display.
        let pill = c.islandScreenRect
        let frame = NSScreen.islandScreen?.visibleFrame ?? .zero
        let anchor = NSPoint(x: min(pill.minX, frame.maxX - 260), y: min(pill.minY - 6, frame.maxY - 4))
        DebugLog.write("pill menu: show (\(menu.items.count) items)")
        if let autoCancel {
            let t = Timer(timeInterval: autoCancel, repeats: false) { _ in
                MainActor.assumeIsolated {
                    logMenuWindow(except: [c.panel.windowNumber, c.hitPanel.windowNumber])
                    menu.cancelTracking()
                }
            }
            // Menus track in the event-tracking run-loop mode.
            RunLoop.main.add(t, forMode: .common)
            let peek = Timer(timeInterval: min(1, autoCancel / 2), repeats: false) { _ in MainActor.assumeIsolated { logMenuWindow(except: [c.panel.windowNumber, c.hitPanel.windowNumber]) } }
            RunLoop.main.add(peek, forMode: .common)
        }
        menu.popUp(positioning: nil, at: anchor, in: nil)
        current = nil
        DebugLog.write("pill menu: closed")
    }

    /// The menu's window id (tests capture only Iris's own windows: `screencapture -l`).
    private static func logMenuWindow(except: Set<Int>) {
        let me = ProcessInfo.processInfo.processIdentifier
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        let ids = list.filter { ($0[kCGWindowOwnerPID as String] as? pid_t) == me }
            .compactMap { $0[kCGWindowNumber as String] as? Int }.filter { !except.contains($0) }
        DebugLog.write("pill menu: windows \(ids)")
    }

    static func build(for c: IslandController) -> NSMenu {
        let menu = NSMenu(title: "Iris")
        menu.appearance = NSAppearance(named: .darkAqua)  // matches the black island, whatever the system appearance
        menu.autoenablesItems = false
        let paused = IrisPause.shared.isPaused

        if paused {
            let label = NSMenuItem(title: IrisPause.shared.label, action: nil, keyEquivalent: "")
            label.isEnabled = false
            menu.addItem(label)
            menu.addItem(item("Resume Iris", symbol: "play.fill") { IrisPause.shared.resume() })
            menu.addItem(.separator())
        }
        menu.addItem(item("Open Iris", symbol: "capsule.tophalf.filled", key: " ", mods: .option) { c.open() })
        for (page, title, symbol, digit) in [(IslandPage.shelf, "Shelf", "tray.full", "1"),
                                             (.tools, "Tools", "wand.and.stars", "2"),
                                             (.clipboard, "Clipboard", "list.clipboard", "3")] {
            let i = item(title, symbol: symbol, key: digit, mods: .command) { c.open(page: page) }
            i.indentationLevel = 1
            menu.addItem(i)
        }
        menu.addItem(CaptureMenu.item()) // Capture ▸ Area / Window / Screen / Scrolling (I-110)
        menu.addItem(.separator())

        if !paused {
            let pause = NSMenuItem(title: "Pause Iris", action: nil, keyEquivalent: "")
            pause.image = NSImage(systemSymbolName: "pause.circle", accessibilityDescription: nil)
            let sub = NSMenu(title: "Pause Iris")
            for length in IrisPause.Length.allCases {
                sub.addItem(item(length.title) { IrisPause.shared.pause(length) })
            }
            pause.submenu = sub
            menu.addItem(pause)
        }
        let where_ = NSMenuItem(title: "Island On", action: nil, keyEquivalent: "")
        where_.image = NSImage(systemSymbolName: "display.2", accessibilityDescription: nil)
        let sub = NSMenu(title: "Island On")
        for mode in IslandDisplayMode.allCases {
            let i = item(mode.title) { QuietPrefs.shared.displayMode = mode }
            i.state = QuietPrefs.shared.displayMode == mode ? .on : .off
            sub.addItem(i)
        }
        where_.submenu = sub
        menu.addItem(where_)
        menu.addItem(.separator())
        menu.addItem(item("Settings…", symbol: "gearshape", key: ",", mods: .command) { openSettings() })
        menu.addItem(item("Quit Iris", key: "q", mods: .command) { NSApp.terminate(nil) })
        return menu
    }

    /// Settings (the Settings window, I-70), optionally on a pane.
    static func openSettings(pane: SettingsPane? = nil) { SettingsWindow.show(pane: pane) }

    private static func item(_ title: String, symbol: String? = nil, key: String = "", mods: NSEvent.ModifierFlags = [],
                             _ action: @escaping @MainActor () -> Void) -> NSMenuItem {
        let i = ClosureMenuItem(title: title, action: action)
        i.keyEquivalent = key
        i.keyEquivalentModifierMask = mods
        if let symbol { i.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
        return i
    }
}

/// An NSMenuItem that runs a closure (deferred a turn, after the menu has closed).
final class ClosureMenuItem: NSMenuItem {
    private let run: @MainActor () -> Void

    init(title: String, action: @escaping @MainActor () -> Void) {
        run = action
        super.init(title: title, action: #selector(fire), keyEquivalent: "")
        target = self
    }
    required init(coder: NSCoder) { fatalError() }

    @objc private func fire() {
        let run = self.run
        DispatchQueue.main.async { MainActor.assumeIsolated { run() } }
    }
}
