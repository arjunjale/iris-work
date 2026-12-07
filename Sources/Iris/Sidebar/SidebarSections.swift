import Foundation
import Observation
import SwiftUI

/// The sidebar's sections, in display order (DECISIONS I-14, I-18): reviewing
/// outcomes and what the owner can act on. The Shelf lives in the island. The work
/// edition has no backend sections (inbox, transfers, todos synced elsewhere).
enum SidebarSectionID: String, CaseIterable, Identifiable, Sendable {
    case outcomes, clipboard
    var id: String { rawValue }

    var title: String {
        switch self {
        case .outcomes: "Outcomes"
        case .clipboard: "Recent copies"
        }
    }

    var symbol: String {
        switch self {
        case .outcomes: "checkmark.seal.fill"
        case .clipboard: "doc.on.clipboard"
        }
    }

    /// Collapsed until the owner opens it.
    static let collapsedByDefault: Set<SidebarSectionID> = [.clipboard]
}

/// Which sections are collapsed, remembered in UserDefaults.
@MainActor
@Observable
final class SidebarLayout {
    static let shared = SidebarLayout()
    /// v3: Outcomes instead of Shelf (I-18); v2 was the five-section sidebar (I-14).
    static let defaultsKey = "sidebar.collapsedSections.v3"

    private(set) var collapsed: Set<SidebarSectionID>
    @ObservationIgnored private let defaults: UserDefaults?

    /// `defaults: nil` = not persisted (snapshots, tests).
    /// The five-section sidebar's key (I-14), orphaned since v3: removed at launch.
    static let orphanedKeys = ["sidebar.collapsedSections.v2"]

    init(defaults: UserDefaults? = .standard, collapsed initial: Set<SidebarSectionID>? = nil) {
        self.defaults = defaults
        for k in Self.orphanedKeys { defaults?.removeObject(forKey: k) }
        if let initial {
            collapsed = initial
        } else if let raw = defaults?.stringArray(forKey: Self.defaultsKey) {
            collapsed = Set(raw.compactMap(SidebarSectionID.init(rawValue:)))
        } else {
            collapsed = SidebarSectionID.collapsedByDefault
        }
    }

    func isCollapsed(_ id: SidebarSectionID) -> Bool { collapsed.contains(id) }

    func toggle(_ id: SidebarSectionID) {
        if collapsed.contains(id) { collapsed.remove(id) } else { collapsed.insert(id) }
        defaults?.set(collapsed.map(\.rawValue).sorted(), forKey: Self.defaultsKey)
    }
}

/// A section: a header row (chevron, symbol, title, count, trailing accessory) that
/// collapses the body.
struct CollapsibleSection<Accessory: View, Content: View>: View {
    let id: SidebarSectionID
    let layout: SidebarLayout
    var count: Int?
    var badge: String?
    var badgeTint: Color = Theme.gold
    @ViewBuilder var accessory: () -> Accessory
    @ViewBuilder var content: () -> Content

    var body: some View {
        let collapsed = layout.isCollapsed(id)
        VStack(alignment: .leading, spacing: Theme.Space.xxs) {
            HStack(spacing: Theme.Space.xs) {
                Button {
                    withAnimation(Theme.spring) { layout.toggle(id) }
                } label: {
                    HStack(spacing: Theme.Space.xs) {
                        Image(systemName: id.symbol).font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Theme.secondary).frame(width: 18)
                        Text(id.title).font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(Theme.primary.opacity(0.92))
                        if let count, count > 0 {
                            Text("\(count)").font(.system(size: 12, weight: .semibold, design: .rounded))
                                .foregroundStyle(Theme.tertiary)
                                .contentTransition(.numericText())
                        }
                        if let badge {
                            Text(badge).font(.system(size: 11, weight: .bold))
                                .foregroundStyle(badgeTint)
                                .padding(.horizontal, Theme.Space.xs).frame(height: 20)
                                .background(Capsule().fill(badgeTint.opacity(0.16)))
                        }
                        Spacer(minLength: Theme.Space.xxs)
                    }
                    .frame(minHeight: Theme.Metric.rowHeight)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(id.title)
                .accessibilityValue([count.flatMap { $0 > 0 ? "\($0)" : nil }, badge, collapsed ? "Collapsed" : "Expanded"]
                    .compactMap { $0 }.joined(separator: ", "))
                .accessibilityHint(collapsed ? "Shows the section" : "Hides the section")
                .accessibilityAddTraits(.isHeader)
                if !collapsed { accessory() }
                Button {
                    withAnimation(Theme.spring) { layout.toggle(id) }
                } label: {
                    Image(systemName: "chevron.right").font(.system(size: 10, weight: .bold))
                        .foregroundStyle(Theme.tertiary)
                        .rotationEffect(.degrees(collapsed ? 0 : 90))
                        .frame(width: 20, height: Theme.Metric.rowHeight)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(collapsed ? "Show \(id.title)" : "Hide \(id.title)")
                .accessibilityHidden(true)
            }
            .padding(.horizontal, Theme.Metric.rowPadding)
            .sidebarFocus(radius: Theme.Metric.rowRadius, primary: { withAnimation(Theme.spring) { layout.toggle(id) } })

            if !collapsed {
                content()
                    .padding(.bottom, Theme.Space.xs)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .clipped()
    }
}

extension CollapsibleSection where Accessory == EmptyView {
    init(id: SidebarSectionID, layout: SidebarLayout, count: Int? = nil, badge: String? = nil,
         badgeTint: Color = Theme.gold, @ViewBuilder content: @escaping () -> Content) {
        self.init(id: id, layout: layout, count: count, badge: badge, badgeTint: badgeTint,
                  accessory: { EmptyView() }, content: content)
    }
}
