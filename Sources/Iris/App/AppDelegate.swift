import AppKit
import ApplicationServices
import Carbon.HIToolbox

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Settings, capabilities, persistence — see Core/IrisCore.swift.
    let core = IrisCore.shared
    private lazy var settingsWindow = SettingsWindowController(core: core)
    private var sidebar: SidebarController!
    private var island: IslandController!
    private var edges: HotEdges!
    private let hotKeys = HotKeys()
    /// Sleep/wake/network, terminate, drafts, the update capsule, onboarding (App/Lifecycle*.swift).
    private let lifecycle = LifecycleApp()

    func applicationDidFinishLaunching(_ notification: Notification) {
        sidebar = SidebarController(onSettings: { [weak self] in self?.openSettings() })
        island = IslandController()
        IrisRouter.showShelf = { [weak self] ids in self?.island.showOnShelf(ids) }
        IrisRouter.showSidebar = { [weak self] in self?.sidebar.toggle(pinned: true) }
        IrisRouter.showIslandPage = { [weak self] page in self?.island.open(page: page) } // Recent copies → Clipboard
        edges = HotEdges(sidebar: sidebar, island: island)
        edges.start()
        SystemIsland.startWatching()
        core.start()
        IrisServices.shared.start()
        // Launch at login is offered by the onboarding (a toggle), no longer turned on silently (I-82).
        NotificationCenter.default.addObserver(forName: IrisSettings.wingGeometryChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.island.applyWingGeometry() }
        }

        // Shortcuts: Settings › Shortcuts (⌥Space island, ⌃⌥Space sidebar by default); re-registered on change.
        // A taken one shows in the onboarding and the sidebar too (LifecycleApp → HotKeyHealth, I-86).
        HotKeyCenter.shared.install(on: hotKeys, island: { [weak self] in self?.island.togglePages() },
                                    clipboard: { [weak self] in self?.island.togglePage(.clipboard) }) { [weak self] in
            self?.sidebar.toggle(pinned: true)
        }

        ClipboardFeature.install(island: island) // Collect / Paste next / Snippets keys, the paste engine (I-120, I-122)
        CaptureCenter.shared.collapseIsland = { [weak self] in self?.island.collapse() }
        CaptureCenter.shared.install() // ⌃⌥⇧4 area capture + the other modes, capture-* hooks (I-110…I-117)

        lifecycle.install(core: core, island: island)

        // `iris-ctl` (App/ControlChannel.swift; privileged commands need the launch token).
        ControlChannel.install(.init(
            open: { [weak self] in self?.island.open() },
            close: { [weak self] in self?.island.collapse() },
            sidebar: { [weak self] in self?.sidebar.toggle(pinned: true) },
            settings: { [weak self] in self?.settingsWindow.show() },
            settingsClose: { [weak self] in self?.settingsWindow.close() },
            probe: { [weak self] in
                guard let self else { return "" }
                return "\(Date.now.formatted(.iso8601)) trusted=\(AXIsProcessTrusted()) live=\(String(describing: SystemIsland.liveActivityRect())) island=\(self.island.islandScreenRect)\n"
            }))

        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.island.layout()
                self?.sidebar.layout()
            }
        }
    }

    /// `iris://settings[/<pane>]`.
    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            if url.scheme?.lowercased() == "iris", url.host() == "settings" { SettingsWindow.show(url: url) } // iris://settings/<pane>
        }
    }

    func openSettings() { settingsWindow.show() }

    /// A Tools job running: wait for it (up to 20 s);
    /// drafts are saved either way (I-87).
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        TerminationCoordinator.shared.shouldTerminate { NSApp.reply(toApplicationShouldTerminate: $0) }
    }
}

/// Cross-surface navigation (the sidebar's "Show on Shelf" opens the island);
/// AppDelegate wires it at launch.
@MainActor
enum IrisRouter {
    static var showShelf: ([UUID]) -> Void = { _ in }
    static var showSidebar: () -> Void = {}
    /// Settings › General › "Show welcome" (the onboarding card again).
    static var showWelcome: () -> Void = {}
}
