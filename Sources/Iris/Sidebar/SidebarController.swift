import AppKit
import SwiftUI

/// The right-edge sidebar: summoned by the hot edge (stays out of your way:
/// leave it and it slides back) or by ⌃⌥Space / a click inside (pinned: stays
/// until Esc, a click elsewhere, or the shortcut again).
@MainActor
final class SidebarController {
    let panel = OverlayPanel(level: .statusBar)
    let state = SidebarState()
    private(set) var pinned = false
    /// Room around the card for its shadow; the card sits `edgeGap` from the screen edge.
    private let shadowPad: CGFloat = 44
    private let edgeGap: CGFloat = 10

    var isShown: Bool { state.shown }
    /// The visible card, in screen coordinates.
    var cardFrame: NSRect {
        let f = panel.frame
        return NSRect(x: f.maxX - edgeGap - Theme.sidebarWidth, y: f.minY + edgeGap,
                      width: Theme.sidebarWidth, height: f.height - 2 * edgeGap)
    }

    init(onSettings: @escaping () -> Void = {}) {
        let root = SidebarRoot(state: state, edgeGap: edgeGap, shadowPad: shadowPad,
                               onSettings: onSettings) {
            NSApp.terminate(nil)
        }
        panel.host(root)
        // The card is dark glass whatever the system appearance.
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.ignoresMouseEvents = true
        layout()

        let center = NotificationCenter.default
        center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: panel, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.pinned = true }
        }
        center.addObserver(forName: NSWindow.didResignKeyNotification, object: panel, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                DebugLog.write("sidebar: resigned key (pinned \(self?.pinned == true))")
                if self?.pinned == true { self?.hide() }
            }
        }
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, event.window === self.panel else { return event }
            if event.keyCode == 53 { self.hide(); return nil } // esc
            // ⌘Z: the newest undoable thing, wherever it happened (UndoCenter, I-101).
            let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
            if mods == .command, event.charactersIgnoringModifiers?.lowercased() == "z",
               !(self.panel.firstResponder is NSTextView), UndoCenter.shared.undoLatest() { return nil }
            return event
        }
    }

    func layout(on screen: NSScreen? = nil) {
        guard let screen = screen ?? NSScreen.containing(NSEvent.mouseLocation) ?? NSScreen.main else { return }
        let visible = screen.visibleFrame
        let width = Theme.sidebarWidth + edgeGap + shadowPad
        panel.setFrame(NSRect(x: screen.frame.maxX - width, y: visible.minY, width: width, height: visible.height), display: true)
    }

    func show(on screen: NSScreen? = nil, pinned: Bool) {
        if !state.shown { layout(on: screen) }
        DebugLog.write("sidebar: show (pinned \(pinned)) frame \(panel.frame)")
        self.pinned = pinned || self.pinned
        panel.ignoresMouseEvents = false
        panel.orderFrontRegardless()
        // Pinned: keyboard for Esc, but no field grabs it.
        if pinned { panel.makeKey() }
        state.shown = true
        // Let the panel draw the card off-screen first, then slide it in. Setting
        // the visible state in the same turn as orderFront was lost now and then
        // (the panel came up empty: iris-ctl sidebar, 2026-12-06).
        DispatchQueue.main.async { [weak self] in
            guard let self, self.state.shown else { return }
            withAnimation(Theme.spring) { self.state.presented = true }
        }
    }

    func hide() {
        guard state.shown else { return }
        DebugLog.write("sidebar: hide")
        pinned = false
        panel.ignoresMouseEvents = true
        if panel.isKeyWindow { panel.resignKey() }
        state.shown = false
        // Reduce Motion: Theme.spring is a short fade (the slide offset still applies, briefly).
        withAnimation(Theme.spring) { state.presented = false }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self] in
            guard let self, !self.state.shown else { return }
            self.panel.orderOut(nil)
        }
    }

    func toggle(pinned: Bool) {
        if state.shown && (self.pinned || pinned) { hide() } else { show(pinned: pinned) }
    }
}

private struct SidebarRoot: View {
    let state: SidebarState
    let edgeGap: CGFloat
    let shadowPad: CGFloat
    let onSettings: () -> Void
    let onQuit: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            Spacer(minLength: shadowPad)
            SidebarView(state: state, onQuit: onQuit, onSettings: onSettings)
                .padding(.vertical, edgeGap)
                .padding(.trailing, edgeGap)
                .offset(x: state.presented || IrisA11y.reduceMotion ? 0 : Theme.sidebarWidth + edgeGap + 30)
                .opacity(state.presented ? 1 : 0)
        }
    }
}
