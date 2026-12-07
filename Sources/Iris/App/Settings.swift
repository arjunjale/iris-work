import AppKit
import ServiceManagement
import SwiftUI

/// Iris's core preferences (UserDefaults, `com.example.iris.work`). Read them live: the hot edge
/// and the top-edge strip check theirs on every pointer move. Every key is in the
/// registry (App/IrisPrefs.swift), which drives Reset / Export / Import.
@MainActor
@Observable
final class IrisSettings {
    static let shared = IrisSettings()

    enum Key {
        static let hotEdge = "hotEdgeEnabled"
        static let topEdgeStrip = "topEdgeStripEnabled"
        static let didOfferLoginItem = "didOfferLoginItem"
        static let wingTop = "islandWingTop"
        static let wingHeight = "islandWingHeight"
    }
    static let defaultWingTop: Double = 8.5
    static let defaultWingHeight: Double = 40
    /// Posted when the island fit changes (the island re-lays out and previews the wings).
    static let wingGeometryChanged = Notification.Name("com.example.iris.work.wingGeometryChanged")

    @ObservationIgnored private let defaults: UserDefaults
    /// While `reload()` reads the store back, nothing is written (a reset stays a reset).
    @ObservationIgnored private var loading = false

    /// Right screen edge opens the sidebar.
    var hotEdgeEnabled: Bool { didSet { save(hotEdgeEnabled, Key.hotEdge) } }
    /// Pushing the pointer into the strip above the pill opens the island.
    var topEdgeStripEnabled: Bool { didSet { save(topEdgeStripEnabled, Key.topEdgeStrip) } }

    /// Island fit: where Iris's own live-activity pill sits (pt from the top of the
    /// screen) and how tall it is. The real pill on the OLED is taller than what
    /// screenshots and Accessibility report, so the owner matches it by eye
    /// (Settings › Island › Fit, live preview).
    var wingTop: Double {
        didSet { save(wingTop, Key.wingTop); NotificationCenter.default.post(name: Self.wingGeometryChanged, object: nil) }
    }
    var wingHeight: Double {
        didSet { save(wingHeight, Key.wingHeight); NotificationCenter.default.post(name: Self.wingGeometryChanged, object: nil) }
    }

    /// Last login-item error, for the Settings window.
    var loginItemMessage: String?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        defaults.register(defaults: [Key.hotEdge: true, Key.topEdgeStrip: true,
                                     Key.wingTop: Self.defaultWingTop, Key.wingHeight: Self.defaultWingHeight])
        hotEdgeEnabled = defaults.bool(forKey: Key.hotEdge)
        topEdgeStripEnabled = defaults.bool(forKey: Key.topEdgeStrip)
        wingTop = defaults.double(forKey: Key.wingTop)
        wingHeight = defaults.double(forKey: Key.wingHeight)
    }

    /// Reads every value back from the store (after Settings › Reset or Import).
    func reload() {
        loading = true
        defer { loading = false }
        hotEdgeEnabled = defaults.bool(forKey: Key.hotEdge)
        topEdgeStripEnabled = defaults.bool(forKey: Key.topEdgeStrip)
        wingTop = defaults.double(forKey: Key.wingTop)
        wingHeight = defaults.double(forKey: Key.wingHeight)
    }

    private func save(_ value: Any, _ key: String) {
        guard !loading else { return }
        defaults.set(value, forKey: key)
    }

    // MARK: Launch at login (SMAppService.mainApp — the app in /Applications)

    var launchAtLogin: Bool {
        get { access(keyPath: \.loginItemMessage); return SMAppService.mainApp.status == .enabled }
        set {
            do {
                if newValue { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                loginItemMessage = SMAppService.mainApp.status == .requiresApproval
                    ? "Approve Iris in System Settings › General › Login Items." : nil
            } catch {
                loginItemMessage = error.localizedDescription
            }
        }
    }

    /// The first launch from /Applications turns Launch at login on, once. The flag is set
    /// whatever happens, so turning it off later (here or in System Settings) sticks. A copy
    /// run from anywhere else (.build/, a test install) neither registers nor uses up the offer.
    func offerLaunchAtLoginOnce(bundlePath: String = Bundle.main.bundlePath,
                                register: (() -> Void)? = nil) {
        guard Self.shouldOfferLoginItem(didOffer: defaults.bool(forKey: Key.didOfferLoginItem),
                                        bundlePath: bundlePath) else { return }
        defaults.set(true, forKey: Key.didOfferLoginItem)
        if let register { register() } else if !launchAtLogin { launchAtLogin = true }
    }

    nonisolated static func shouldOfferLoginItem(didOffer: Bool, bundlePath: String) -> Bool {
        !didOffer && bundlePath.hasPrefix("/Applications/")
    }
}

/// AppDelegate's handle on the Settings window (App/Settings/SettingsWindow.swift holds
/// the one window; this keeps AppDelegate's `settingsWindow.show()` / `close()` calls).
@MainActor
final class SettingsWindowController {
    init(core: IrisCore) { SettingsWindow.core = core }
    func show(pane: SettingsPane? = nil) { SettingsWindow.show(pane: pane) }
    func close() { SettingsWindow.close() }
}
