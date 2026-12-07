import AppKit
import SwiftUI

/// AirDrop from the island (owner, 2026-12-07: "airdrop would be incredible"; I-38):
/// `NSSharingService(named: .sendViaAirDrop)` anchored to the island's panel. The picker runs in
/// Iris's process as a few `SHK…` windows centered on the anchor and at its level (measured
/// 2026-12-07: SHKRemoteWindow 360 × 260 + a dim/shadow and a blur window, all level 101 = the
/// island's); Iris puts them one above (102) so they're never under the island, keeps the
/// island open while they're up (the picker takes key), and ends the session on the delegate's
/// answer or — if the windows go away without one — on a watchdog, so a cancel never leaves
/// Iris waiting.
@MainActor
final class AirDrop: NSObject, NSSharingServiceDelegate {
    static let shared = AirDrop()
    /// SF Symbols has no AirDrop glyph; the waves read as it.
    static let symbol = "wave.3.up.circle"

    enum Outcome: Equatable { case sent, cancelled, failed(String) }

    /// The island's panel: the picker centers on it.
    weak var anchor: NSWindow?
    private(set) var isPresenting = false
    var onEnd: (Outcome) -> Void = { _ in }
    private var before: Set<Int> = []
    private var started = Date.distantPast
    private var watchdog: Timer?
    private var service: NSSharingService?

    static var level: NSWindow.Level { NSWindow.Level(rawValue: (shared.anchor?.level ?? .popUpMenu).rawValue + 1) }

    /// What AirDrop can take: file URLs, and http(s) links.
    static func items(files: [URL], links: [String] = []) -> [Any] {
        files.map { $0 as NSURL } + links.compactMap { l in
            URL(string: l).flatMap { ["http", "https"].contains($0.scheme?.lowercased() ?? "") ? $0 as NSURL : nil }
        }
    }

    /// The picker for `items`. False when there's nothing AirDrop can send, or it's already up.
    @discardableResult
    func send(_ items: [Any]) -> Bool {
        guard !isPresenting, !items.isEmpty, let s = NSSharingService(named: .sendViaAirDrop),
              s.canPerform(withItems: items) else { return false }
        s.delegate = self
        service = s
        before = Set(NSApp.windows.map(\.windowNumber))
        started = .now
        isPresenting = true
        DebugLog.write("airdrop: picker for \(items.count) item(s)")
        s.perform(withItems: items)
        for t in [0.0, 0.15, 0.5, 1.0] { DispatchQueue.main.asyncAfter(deadline: .now() + t) { [weak self] in self?.raise() } }
        watchdog?.invalidate()
        let w = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.check() } }
        RunLoop.main.add(w, forMode: .common)
        watchdog = w
        return true
    }

    /// The picker's own windows (made after `send`).
    private var pickerWindows: [NSWindow] {
        NSApp.windows.filter { !before.contains($0.windowNumber) && String(describing: type(of: $0)).hasPrefix("SHK") }
    }

    private func raise() {
        guard isPresenting else { return }
        for w in pickerWindows where w.isVisible && w.level != Self.level {
            w.level = Self.level
            w.collectionBehavior.insert([.canJoinAllSpaces, .fullScreenAuxiliary])
        }
    }

    private func check() {
        guard isPresenting else { watchdog?.invalidate(); watchdog = nil; return }
        raise()
        // The picker went away without a word from the delegate: done (as a cancel).
        if Date.now.timeIntervalSince(started) > 1.5, !pickerWindows.contains(where: \.isVisible) { finish(.cancelled) }
    }

    /// Closes the picker (tests; never sends).
    func cancel() {
        guard isPresenting else { return }
        pickerWindows.forEach { $0.close() }
        finish(.cancelled)
    }

    func stateLine() -> String {
        let ws = pickerWindows.map { "\(type(of: $0))#\($0.windowNumber) level=\($0.level.rawValue) visible=\($0.isVisible) key=\($0.isKeyWindow)" }
        return "airdrop: presenting=\(isPresenting) anchorLevel=\(anchor?.level.rawValue ?? -1) windows=[\(ws.joined(separator: ", "))]"
    }

    private func finish(_ o: Outcome) {
        guard isPresenting else { return }
        isPresenting = false
        watchdog?.invalidate()
        watchdog = nil
        service = nil
        DebugLog.write("airdrop: \(o)")
        onEnd(o)
    }

    // MARK: NSSharingServiceDelegate

    nonisolated func sharingService(_ sharingService: NSSharingService, sourceWindowForShareItems items: [Any],
                                    sharingContentScope: UnsafeMutablePointer<NSSharingService.SharingContentScope>) -> NSWindow? {
        MainActor.assumeIsolated { anchor }
    }

    nonisolated func sharingService(_ sharingService: NSSharingService, didShareItems items: [Any]) {
        MainActor.assumeIsolated { finish(.sent) }
    }

    nonisolated func sharingService(_ sharingService: NSSharingService, didFailToShareItems items: [Any], error: Error) {
        let e = error as NSError
        let cancelled = e.domain == NSCocoaErrorDomain && e.code == NSUserCancelledError
        let text = e.localizedDescription
        MainActor.assumeIsolated { finish(cancelled ? .cancelled : .failed(text)) }
    }
}

extension IslandController {
    /// ⌘⇧A / the Shelf's AirDrop button / the tile menu: the selection (a stack = all its items).
    func shelfAirDrop() {
        let ids = selectedShelfItemIds
        var files: [URL] = [], links: [String] = []
        for id in ids {
            guard let item = shelf.item(id) else { continue }
            if item.fileURL != nil { if let u = shelf.resolvedURL(for: id) { files.append(u) } }
            else if let l = item.link { links.append(l) }
        }
        sendAirDrop(AirDrop.items(files: files, links: links), what: "\(ids.count) from the Shelf")
    }

    /// Tools results.
    func airDrop(_ urls: [URL]) { sendAirDrop(AirDrop.items(files: urls), what: "\(urls.count) file(s)") }

    /// The instant action ⌃ (ActionRunner, I-46) presents through here too, so its picker is
    /// anchored above the island like the others. Wired in `startFeatures`.
    func installAirDropForActions() {
        ActionRunner.shared.airdrop = { [weak self] urls in
            guard let self else { return false }
            let items = AirDrop.items(files: urls)
            guard !items.isEmpty, !AirDrop.shared.isPresenting else { return false }
            return self.sendAirDrop(items, what: "an instant action", quiet: true)
        }
    }

    @discardableResult
    private func sendAirDrop(_ items: [Any], what: String, quiet: Bool = false) -> Bool {
        let a = AirDrop.shared
        // A picker is already up: leave it (and the way back to the keyboard it remembers)
        // alone. Replacing `onEnd` first lost the island's keyboard when it closed (B-181).
        guard !a.isPresenting else { DebugLog.write("airdrop: already presenting (\(what) ignored)"); return false }
        a.anchor = panel
        let hadKeyboard = panel.isKeyWindow
        a.onEnd = { [weak self] outcome in
            guard let self else { return }
            // The picker had the keyboard: give it back to the open island, if it had it before
            // (an island opened without the keyboard must not start taking your typing).
            if self.model.phase == .open, hadKeyboard { self.panel.makeKey() }
            if case .failed(let why) = outcome {
                self.showResult(ActionResult(id: UUID(), title: "AirDrop didn't go", detail: why, symbol: AirDrop.symbol, failed: true))
            }
        }
        guard !items.isEmpty, a.send(items) else {
            if !a.isPresenting, !quiet {
                showResult(ActionResult(id: UUID(), title: "Nothing to AirDrop", detail: "Select files or links first",
                                        symbol: AirDrop.symbol, failed: true))
            }
            return false
        }
        DebugLog.write("airdrop: \(what)")
        return true
    }
}
