import AppKit
import Carbon.HIToolbox
import Quartz

/// Space on the Shelf page: Quick Look, like Finder. Previews the selected items (files,
/// images, PDFs, folders — Quick Look shows a folder's info); links and text get a small
/// stand-in file (a .webloc / .txt in Iris's cache) so Quick Look has something to show.
///
/// Keys (DECISIONS I-30): Iris is a non-activating accessory app, so Quick Look's panel can
/// never be the KEY window of the active app — a second Space used to land in Finder (or
/// whatever was underneath) and open ITS Quick Look. So while the panel is up, Iris holds
/// Space, Esc, ← and → as Carbon hot keys (consumed: nothing underneath sees them) and
/// releases them the moment it closes (a 0.25 s watchdog releases them too if the panel
/// vanished some other way). The island keeps the keyboard for everything else. A click in
/// another app or another app coming forward closes it (as Finder's does when you leave
/// Finder), so a held Space never eats a space you type somewhere else.
@MainActor
final class ShelfQuickLook: NSObject, QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    static let shared = ShelfQuickLook()
    private(set) var urls: [URL] = []
    private let keys = HotKeys()
    private var keyIDs: [UInt32] = []
    private var watchdog: Timer?
    private var clickMonitor: Any?
    private var activationObserver: NSObjectProtocol?
    private var showing = false
    /// The island panel's level (IslandController sets it); Quick Look sits one above it.
    static var islandLevel: NSWindow.Level = .popUpMenu
    static var level: NSWindow.Level { NSWindow.Level(rawValue: islandLevel.rawValue + 1) }
    /// Called when the panel closes (the island takes the keyboard back).
    var onClose: () -> Void = {}

    enum Key: String, CaseIterable { case space, esc, left, right }

    static var isVisible: Bool {
        QLPreviewPanel.sharedPreviewPanelExists() && (QLPreviewPanel.shared()?.isVisible ?? false)
    }

    /// The hot keys Quick Look holds right now (0 when closed). Tests and `ql-state` read it.
    var heldKeys: Int { keyIDs.count }

    /// Show `items` (or close, if Quick Look is already up).
    func toggle(_ items: [ShelfItem], shelf: ShelfStore) {
        if Self.isVisible { close(); return }
        show(items.compactMap { Self.previewURL(for: $0, shelf: shelf) })
    }

    func show(_ urls: [URL]) {
        guard !urls.isEmpty, let panel = QLPreviewPanel.shared() else { return }
        self.urls = urls
        panel.dataSource = self
        panel.delegate = self
        panel.reloadData()
        panel.currentPreviewItemIndex = 0
        panel.collectionBehavior.insert([.canJoinAllSpaces, .fullScreenAuxiliary])
        panel.hidesOnDeactivate = false
        // Ordered in, not made key: it can't be key for real (Iris never activates), and
        // taking key from the island only sent the keyboard to the app underneath.
        panel.level = Self.level
        panel.orderFront(nil)
        // Quick Look resets its level when it orders itself in: set it again once it's up.
        applyLevel()
        DispatchQueue.main.async { self.applyLevel() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { self.applyLevel() }
        showing = true
        holdKeys()
        DebugLog.write("quick look: \(urls.count) item(s), level \(Self.level.rawValue), \(keyIDs.count) keys held")
    }

    private func applyLevel() {
        guard Self.isVisible, let panel = QLPreviewPanel.shared(), panel.level != Self.level else { return }
        panel.level = Self.level
    }

    func close() {
        if Self.isVisible { QLPreviewPanel.shared()?.orderOut(nil) }
        finished()
    }

    /// What each held key does (the hot keys call it; so does `iris-ctl ql-key`).
    func handle(_ key: Key) {
        guard showing else { return }
        DebugLog.write("quick look: key \(key.rawValue)")
        switch key {
        case .space, .esc: close()
        case .left: step(-1)
        case .right: step(1)
        }
    }

    /// ←/→ between the items, like Finder (no wrapping).
    private func step(_ d: Int) {
        guard let panel = QLPreviewPanel.shared(), !urls.isEmpty else { return }
        let next = Self.stepped(panel.currentPreviewItemIndex, by: d, count: urls.count)
        if next != panel.currentPreviewItemIndex { panel.currentPreviewItemIndex = next }
    }

    nonisolated static func stepped(_ index: Int, by d: Int, count: Int) -> Int {
        guard count > 0 else { return 0 }
        return min(count - 1, max(0, index + d))
    }

    private func holdKeys() {
        guard keyIDs.isEmpty else { return }
        let map: [(Int, Key)] = [(kVK_Space, .space), (kVK_Escape, .esc), (kVK_LeftArrow, .left), (kVK_RightArrow, .right)]
        keyIDs = map.compactMap { code, key in
            keys.register(keyCode: code, modifiers: 0) { [weak self] in
                MainActor.assumeIsolated { self?.handle(key) }
            }
        }
        watchdog?.invalidate()
        let t = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !Self.isVisible else { return }
                DebugLog.write("quick look: gone without a close, releasing keys")
                self.finished()
            }
        }
        RunLoop.main.add(t, forMode: .common)
        watchdog = t
        // Clicks in Iris's own windows (Quick Look, the island) don't reach a global monitor.
        clickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated {
                DebugLog.write("quick look: click in another app, closing")
                self?.close()
            }
        }
        activationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                DebugLog.write("quick look: another app came forward, closing")
                self?.close()
            }
        }
    }

    private func releaseKeys() {
        keyIDs.forEach(keys.unregister)
        keyIDs = []
        watchdog?.invalidate()
        watchdog = nil
        if let m = clickMonitor { NSEvent.removeMonitor(m); clickMonitor = nil }
        if let o = activationObserver { NSWorkspace.shared.notificationCenter.removeObserver(o); activationObserver = nil }
    }

    private func finished() {
        releaseKeys()
        guard showing else { return }
        showing = false
        // The stand-ins (maybe clipboard text) live only as long as the preview (B-170).
        for u in urls where u.deletingLastPathComponent().standardizedFileURL == Self.standInDirectory.standardizedFileURL {
            try? FileManager.default.removeItem(at: u)
        }
        urls = []
        onClose()
    }

    /// Where links and text get their stand-in files.
    nonisolated static var standInDirectory: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("iris-quicklook", isDirectory: true)
    }

    /// An item left the Shelf: its stand-ins go too (B-170).
    nonisolated static func removeStandIns(for id: UUID) {
        for ext in ["txt", "webloc"] {
            try? FileManager.default.removeItem(at: standInDirectory.appendingPathComponent("\(id.uuidString).\(ext)"))
        }
    }

    nonisolated func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        MainActor.assumeIsolated { urls.count }
    }

    nonisolated func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        MainActor.assumeIsolated { urls.indices.contains(index) ? urls[index] as NSURL : nil }
    }

    /// Should Quick Look ever get a key event itself: Space closes it (as in Finder).
    nonisolated func previewPanel(_ panel: QLPreviewPanel!, handle event: NSEvent!) -> Bool {
        guard let event, event.type == .keyDown, event.keyCode == 49 else { return false }
        MainActor.assumeIsolated { close() }
        return true
    }

    nonisolated func windowWillClose(_ notification: Notification) {
        MainActor.assumeIsolated { finished() }
    }

    /// The file Quick Look shows for an item.
    static func previewURL(for item: ShelfItem, shelf: ShelfStore) -> URL? {
        if item.fileURL != nil { return shelf.openURL(for: item.id) }
        let dir = standInDirectory
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let link = item.link {
            let url = dir.appendingPathComponent("\(item.id.uuidString).webloc")
            let plist: [String: Any] = ["URL": link]
            if let data = try? PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0) {
                try? data.write(to: url)
                return url
            }
            return nil
        }
        let url = dir.appendingPathComponent("\(item.id.uuidString).txt")
        try? Data((item.text ?? item.title).utf8).write(to: url)
        return url
    }

    /// `iris-ctl ql-state`: one line in iris.log (and the Finder check reads windows itself).
    func stateLine() -> String {
        let panel = QLPreviewPanel.sharedPreviewPanelExists() ? QLPreviewPanel.shared() : nil
        return "quick look: visible=\(Self.isVisible) showing=\(showing) held=\(keyIDs.count) items=\(urls.count) "
            + "index=\(panel?.currentPreviewItemIndex ?? -1) level=\(panel?.level.rawValue ?? -1) want=\(Self.level.rawValue) "
            + "islandKey=\(NSApp.windows.contains { $0.isKeyWindow && $0 is OverlayPanel }) "
            + "key=\(NSApp.keyWindow.map { "\(type(of: $0)) #\($0.windowNumber) level \($0.level.rawValue)" } ?? "none") "
            + "secureInput=\(IsSecureEventInputEnabled())"
    }
}
