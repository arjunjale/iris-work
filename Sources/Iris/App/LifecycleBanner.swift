import AppKit
import Carbon.HIToolbox
import Observation
import SwiftUI

// MARK: - Hot key health

/// Which global shortcuts Iris holds, and which another app took (WP-B; I-86). LifecycleApp mirrors
/// `HotKeyCenter`'s status (island, sidebar, clipboard) into it; anything else that registers a
/// key reports with one line:
///
///     HotKeyHealth.shared.report(id: "capture", title: "Quick capture", keyCode: k, modifiers: m, ok: id != nil)
///
/// The onboarding shows the real shortcuts from here; a taken one also gets a sidebar line
/// ("⌥Space is used by another app — change it in Settings").
@MainActor
@Observable
final class HotKeyHealth {
    static let shared = HotKeyHealth()

    struct Entry: Identifiable, Equatable, Sendable {
        let id: String
        let title: String
        let display: String
        let ok: Bool
    }

    private(set) var entries: [Entry] = []
    /// Dismissed warnings (by id + display), until the shortcut changes.
    private(set) var dismissed: Set<String> = []

    var failures: [Entry] { entries.filter { !$0.ok && !dismissed.contains(Self.key($0)) } }

    func report(id: String, title: String, keyCode: Int, modifiers: Int, ok: Bool) {
        report(Entry(id: id, title: title, display: ShortcutText.describe(keyCode: keyCode, carbonModifiers: modifiers), ok: ok))
    }

    func report(_ e: Entry) {
        if let i = entries.firstIndex(where: { $0.id == e.id }) { entries[i] = e } else { entries.append(e) }
        if !e.ok { DebugLog.write("hotkeys: \(e.display) (\(e.id)) is taken by another app") }
    }

    func entry(_ id: String) -> Entry? { entries.first { $0.id == id } }

    func dismiss(_ e: Entry) { dismissed.insert(Self.key(e)) }

    private static func key(_ e: Entry) -> String { "\(e.id)|\(e.display)" }
}

/// "⌃⌥Space" from a Carbon key code + modifiers (the order macOS menus use: ⌃⌥⇧⌘).
enum ShortcutText {
    static func describe(keyCode: Int, carbonModifiers m: Int) -> String {
        var s = ""
        if m & controlKey != 0 { s += "⌃" }
        if m & optionKey != 0 { s += "⌥" }
        if m & shiftKey != 0 { s += "⇧" }
        if m & cmdKey != 0 { s += "⌘" }
        return s + key(keyCode)
    }

    static func key(_ code: Int) -> String {
        switch code {
        case kVK_Space: "Space"
        case kVK_Return: "↩"
        case kVK_Tab: "⇥"
        case kVK_Escape: "esc"
        case kVK_Delete: "⌫"
        case kVK_LeftArrow: "←"
        case kVK_RightArrow: "→"
        case kVK_UpArrow: "↑"
        case kVK_DownArrow: "↓"
        default: letters[code] ?? "key \(code)"
        }
    }

    private static let letters: [Int: String] = [
        kVK_ANSI_A: "A", kVK_ANSI_B: "B", kVK_ANSI_C: "C", kVK_ANSI_D: "D", kVK_ANSI_E: "E", kVK_ANSI_F: "F",
        kVK_ANSI_G: "G", kVK_ANSI_H: "H", kVK_ANSI_I: "I", kVK_ANSI_J: "J", kVK_ANSI_K: "K", kVK_ANSI_L: "L",
        kVK_ANSI_M: "M", kVK_ANSI_N: "N", kVK_ANSI_O: "O", kVK_ANSI_P: "P", kVK_ANSI_Q: "Q", kVK_ANSI_R: "R",
        kVK_ANSI_S: "S", kVK_ANSI_T: "T", kVK_ANSI_U: "U", kVK_ANSI_V: "V", kVK_ANSI_W: "W", kVK_ANSI_X: "X",
        kVK_ANSI_Y: "Y", kVK_ANSI_Z: "Z", kVK_ANSI_0: "0", kVK_ANSI_1: "1", kVK_ANSI_2: "2", kVK_ANSI_3: "3",
        kVK_ANSI_4: "4", kVK_ANSI_5: "5", kVK_ANSI_6: "6", kVK_ANSI_7: "7", kVK_ANSI_8: "8", kVK_ANSI_9: "9",
        kVK_ANSI_Period: ".", kVK_ANSI_Comma: ",", kVK_ANSI_Slash: "/", kVK_ANSI_Semicolon: ";",
    ]
}

// MARK: - The sidebar's banner area

/// Quiet lines at the top of the sidebar: a taken shortcut. Flat on the glass, one accent,
/// a single action.
struct LifecycleBannerArea: View {
    var hotKeys: HotKeyHealth = .shared
    var onSettings: () -> Void = {}

    var body: some View {
        VStack(spacing: 6) {
            ForEach(hotKeys.failures) { e in
                BannerLine(symbol: "keyboard", tint: Theme.gold,
                           text: "\(e.display) is used by another app — change it in Settings",
                           action: "Settings", perform: onSettings, dismiss: { hotKeys.dismiss(e) })
            }
        }
        .padding(.horizontal, Theme.Metric.gutter)
        .padding(.bottom, hasAny ? Theme.Space.sm : 0)
    }

    private var hasAny: Bool { !hotKeys.failures.isEmpty }
}

private struct BannerLine: View {
    let symbol: String
    let tint: Color
    let text: String
    let action: String?
    let perform: () -> Void
    let dismiss: (() -> Void)?

    var body: some View {
        HStack(spacing: Theme.Space.xs) {
            Image(systemName: symbol).font(.system(size: 12, weight: .semibold)).foregroundStyle(tint)
                .frame(width: 18)
            Text(text).font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.secondary)
                .lineLimit(2).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: Theme.Space.xxs)
            if let action {
                Button(action, action: perform).buttonStyle(FlatCapsuleButton())
            }
            if let dismiss {
                Button(action: dismiss) {
                    Image(systemName: "xmark").font(.system(size: 9.5, weight: .bold)).foregroundStyle(Theme.tertiary)
                        .frame(width: 22, height: 22).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Dismiss")
            }
        }
        .padding(.leading, Theme.Metric.rowPadding).padding(.trailing, Theme.Space.xs)
        .frame(minHeight: 36)
        .background(RoundedRectangle(cornerRadius: Theme.Metric.rowRadius, style: .continuous).fill(Theme.Glass.fill))
        .transition(.opacity)
        .accessibilityElement(children: .combine)
    }
}
