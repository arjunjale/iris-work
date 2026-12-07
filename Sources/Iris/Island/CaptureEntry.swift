import AppKit
import Carbon.HIToolbox
import SwiftUI

/// Where Capture starts besides its shortcuts (I-110): the pill menu's "Capture ▸" and a small
/// strip on the Drop page. Both go through `CaptureCenter.start`, which folds the island first.
@MainActor
enum CaptureMenu {
    static func item() -> NSMenuItem {
        let top = NSMenuItem(title: "Capture", action: nil, keyEquivalent: "")
        top.image = NSImage(systemSymbolName: "camera.viewfinder", accessibilityDescription: nil)
        let sub = NSMenu(title: "Capture")
        let actions: [(CaptureMode, HotKeyCenter.Action)] = [(.area, .captureArea), (.window, .captureWindow),
                                                             (.screen, .captureScreen), (.scrolling, .captureScroll)]
        for (mode, action) in actions {
            let i = ClosureMenuItem(title: mode.isBeta ? "\(mode.title) (Beta)" : mode.title) {
                // After the menu has closed (ClosureMenuItem defers a turn): nothing of it is frozen.
                CaptureCenter.shared.start(mode)
            }
            i.image = NSImage(systemSymbolName: mode.symbol, accessibilityDescription: nil)
            if let s = HotKeyCenter.shared.shortcut(action), let key = keyEquivalent(s) {
                i.keyEquivalent = key
                i.keyEquivalentModifierMask = modifiers(s)
            }
            sub.addItem(i)
        }
        sub.addItem(.separator())
        sub.addItem(ClosureMenuItem(title: "Capture Settings…") { SettingsWindow.show(pane: .capture) })
        top.submenu = sub
        return top
    }

    /// The shortcut shown next to the item (display only; the hot key does the work).
    private static func keyEquivalent(_ s: Shortcut) -> String? {
        let name = s.keyName
        return name.count == 1 ? name.lowercased() : nil
    }

    private static func modifiers(_ s: Shortcut) -> NSEvent.ModifierFlags {
        var m: NSEvent.ModifierFlags = []
        if s.modifiers & controlKey != 0 { m.insert(.control) }
        if s.modifiers & optionKey != 0 { m.insert(.option) }
        if s.modifiers & shiftKey != 0 { m.insert(.shift) }
        if s.modifiers & cmdKey != 0 { m.insert(.command) }
        return m
    }
}

/// The Drop page's capture strip: four small flat buttons beside "Recent".
struct CaptureStrip: View {
    var body: some View {
        HStack(spacing: 4) {
            Text("Capture").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Theme.tertiary)
                .padding(.trailing, 4)
            ForEach(CaptureMode.allCases, id: \.self) { m in
                Button { CaptureCenter.shared.start(m) } label: {
                    Image(systemName: m.symbol).font(.system(size: 11, weight: .semibold)).foregroundStyle(.white)
                        .frame(width: 26, height: 16)
                        .background(Capsule().fill(Theme.raised))
                }
                .buttonStyle(.plain)
                .help(m.isBeta ? "Capture: \(m.title.lowercased()) (beta)" : "Capture: \(m.title.lowercased())")
                .accessibilityLabel("Capture \(m.title)")
            }
        }
        .frame(height: 16)
    }
}
