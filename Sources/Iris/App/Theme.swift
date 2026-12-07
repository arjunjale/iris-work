import AppKit
import SwiftUI

/// OLED black, iOS-like type. One place for every value the surfaces share.
/// Honours Reduce Motion (springs become short fades) and Increase Contrast (stronger
/// separators and secondary text), read live from the system (I-104).
enum Theme {
    static let background = Color.black
    static let raised = Color.white.opacity(0.06)
    static let hover = Color.white.opacity(0.09)
    static var hairline: Color { Color.white.opacity(IrisA11y.increaseContrast ? 0.32 : 0.10) }
    static let primary = Color.white
    static var secondary: Color { Color.white.opacity(IrisA11y.increaseContrast ? 0.78 : 0.58) }
    static var tertiary: Color { Color.white.opacity(IrisA11y.increaseContrast ? 0.62 : 0.36) }
    /// The keyboard focus ring: a flat 1.5 pt gold outline (no glow).
    static let focusRing: CGFloat = 1.5
    static let overdue = Color(red: 1.0, green: 0.38, blue: 0.35)
    static let gold = Color(red: 0.96, green: 0.74, blue: 0.38)

    static let sidebarWidth: CGFloat = 392
    static let sidebarRadius: CGFloat = 26
    static var spring: Animation { motion(.spring(response: 0.42, dampingFraction: 0.84)) }
    static var quick: Animation { motion(.spring(response: 0.28, dampingFraction: 0.9)) }

    /// `animation`, or a short fade when Reduce Motion is on (no springs, no overshoot).
    static func motion(_ animation: Animation) -> Animation {
        IrisA11y.reduceMotion ? .easeInOut(duration: 0.16) : animation
    }

    /// A spring with these parameters, or the Reduce Motion fade.
    static func spring(_ response: Double, _ damping: Double, delay: Double = 0) -> Animation {
        IrisA11y.reduceMotion ? .easeInOut(duration: 0.16).delay(min(delay, 0.05))
            : .spring(response: response, dampingFraction: damping).delay(delay)
    }

    /// Spacing on an 8-pt grid (4 only as a half step). Every padding and gap
    /// in the sidebar and the island's boxes comes from here.
    enum Space {
        static let xxs: CGFloat = 4
        static let xs: CGFloat = 8
        static let sm: CGFloat = 12
        static let md: CGFloat = 16
        static let lg: CGFloat = 24
        static let xl: CGFloat = 32
    }

    /// Sizes shared by rows and controls.
    enum Metric {
        /// Interactive rows (and section headers) are at least this tall.
        static let rowHeight: CGFloat = 44
        /// The leading icon square of a row.
        static let glyph: CGFloat = 32
        /// Icon-only buttons (row controls, footer).
        static let control: CGFloat = 28
        /// Rows, fields and small cards.
        static let rowRadius: CGFloat = 14
        /// Text buttons (capsules).
        static let pillHeight: CGFloat = 28
        /// The sidebar's gutter: rows sit this far in from the card's edge, and
        /// their text another `rowPadding` in, so everything lines up at 24 pt.
        static let gutter: CGFloat = 12
        static let rowPadding: CGFloat = 12
        static var textInset: CGFloat { gutter + rowPadding }
    }

    /// The sidebar is Liquid Glass (macOS 26), kept dark: a dark tint so white
    /// text reads over any window behind it, translucent white fills for rows
    /// and cards on top (never flat black blocks on glass).
    enum Glass {
        static let tint = Color.black.opacity(0.3)
        /// Smoke between the glass and the content. The tint alone left the glass
        /// mid-gray over a white window (white text and the red/gold captions
        /// lost contrast, measured 2026-12-06); this keeps it dark over anything
        /// while the edges still refract.
        static let smoke = Color.black.opacity(0.5)
        static var edge: Color { Color.white.opacity(IrisA11y.increaseContrast ? 0.40 : 0.16) }
        /// Rows, fields and cards on the glass.
        static let fill = Color.white.opacity(0.07)
        static let fillHover = Color.white.opacity(0.11)
        static let fillStrong = Color.white.opacity(0.13)
        static var separator: Color { Color.white.opacity(IrisA11y.increaseContrast ? 0.34 : 0.10) }
    }

    static func color(for category: String) -> Color {
        switch category {
        case "Links": Color(red: 0.39, green: 0.62, blue: 1.0)
        case "Money": Color(red: 0.30, green: 0.82, blue: 0.52)
        case "Places": Color(red: 1.0, green: 0.62, blue: 0.30)
        case "Personal": Color(red: 0.72, green: 0.55, blue: 1.0)
        default: Color.white.opacity(0.55)
        }
    }
}

/// The Iris mark (the island's notices still use it): a flat solid disc with a flat
/// glyph — no gradient, glow or shadow (owner's flat rule, I-24/I-64). The sidebar
/// header no longer shows it.
struct IrisOrb: View {
    var size: CGFloat = 34
    var body: some View {
        ZStack {
            Circle().fill(Theme.gold)
            Image(systemName: "circle.circle").font(.system(size: size * 0.46, weight: .semibold)).foregroundStyle(.black)
        }
        .frame(width: size, height: size)
    }
}

struct CategoryPill: View {
    let category: String
    var compact = false
    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(Theme.color(for: category)).frame(width: 6, height: 6)
            Text(category).font(.system(size: compact ? 11 : 12, weight: .medium))
            if !compact { Image(systemName: "chevron.up.chevron.down").font(.system(size: 8, weight: .bold)).foregroundStyle(Theme.tertiary) }
        }
        .foregroundStyle(Theme.secondary)
        .padding(.horizontal, 10).frame(height: compact ? 22 : 26)
        .background(Capsule().fill(Color.white.opacity(0.08)))
    }
}

struct KeyHint: View {
    let key: String
    let label: String
    var body: some View {
        HStack(spacing: 6) {
            Text(key).font(.system(size: 10.5, weight: .semibold, design: .rounded))
                .padding(.horizontal, 6).padding(.vertical, 2)
                .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Color.white.opacity(0.10)))
            if !label.isEmpty { Text(label).font(.system(size: 11.5)) }
        }
        .foregroundStyle(Theme.tertiary)
    }
}

/// Accessibility switches read live from the system, and VoiceOver announcements.
enum IrisA11y {
    /// Tests pin these (nil = the system's value).
    nonisolated(unsafe) static var reduceMotionOverride: Bool?
    nonisolated(unsafe) static var increaseContrastOverride: Bool?

    static var reduceMotion: Bool {
        reduceMotionOverride ?? NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }
    static var increaseContrast: Bool {
        increaseContrastOverride ?? NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
    }

    /// The last announcement (tests read it).
    @MainActor private(set) static var lastAnnouncement: String?

    /// Says `text` with VoiceOver (when it's running; harmless otherwise): drops, results,
    /// notices, undo.
    @MainActor static func announce(_ text: String, important: Bool = false) {
        lastAnnouncement = text
        guard NSWorkspace.shared.isVoiceOverEnabled else { return }
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: text,
                                        .priority: (important ? NSAccessibilityPriorityLevel.high : .medium).rawValue])
    }
}

/// The keyboard focus ring Iris draws itself (the system's blue ring doesn't fit on black):
/// a flat 1.5 pt gold outline in the item's shape.
struct FocusRing: ViewModifier {
    let on: Bool
    var radius: CGFloat = Theme.Metric.rowRadius
    func body(content: Content) -> some View {
        content.overlay {
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(Theme.gold, lineWidth: Theme.focusRing)
                .opacity(on ? 1 : 0)
                .allowsHitTesting(false)
        }
    }
}

extension View {
    func focusRing(_ on: Bool, radius: CGFloat = Theme.Metric.rowRadius) -> some View {
        modifier(FocusRing(on: on, radius: radius))
    }
}

/// Announces `text` with VoiceOver when the view appears and whenever it changes (notices,
/// the droplet's caption, results). Nil = nothing to say.
struct Announces: ViewModifier {
    let text: String?
    var important = false
    func body(content: Content) -> some View {
        content
            .onAppear { if let text, !text.isEmpty { IrisA11y.announce(text, important: important) } }
            .onChange(of: text) { _, t in if let t, !t.isEmpty { IrisA11y.announce(t, important: important) } }
    }
}

extension View {
    func announces(_ text: String?, important: Bool = false) -> some View {
        modifier(Announces(text: text, important: important))
    }
}
