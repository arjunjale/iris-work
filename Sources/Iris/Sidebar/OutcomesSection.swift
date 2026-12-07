import SwiftUI

/// What Iris did, newest first (OutcomeLog, DECISIONS I-18): conversions (show on the
/// Shelf), moves, and actions that failed. Clear wipes it (undoable).
struct OutcomesSection: View {
    let model: SidebarModel
    let layout: SidebarLayout
    @State private var showAll = false

    private static let limit = 6

    var body: some View {
        let all = model.outcomes
        let failed = all.filter { $0.state == .failed && Date.now.timeIntervalSince($0.at) < 86_400 }.count
        let rows = showAll ? all : Array(all.prefix(Self.limit))
        CollapsibleSection(id: .outcomes, layout: layout, count: all.count,
                           badge: failed > 0 ? "\(failed) failed" : nil, badgeTint: Theme.overdue) {
            if !all.isEmpty {
                Button { model.clearOutcomes() } label: {
                    Text("Clear").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.tertiary)
                        .padding(.horizontal, Theme.Space.xs).frame(height: Theme.Metric.control)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Clear the history")
            }
        } content: {
            VStack(alignment: .leading, spacing: Theme.Space.xxs) {
                if all.isEmpty {
                    EmptyLine(text: "Nothing yet. Conversions and actions land here.", symbol: "checkmark.circle")
                }
                ForEach(rows) { o in
                    OutcomeRow(outcome: o, model: model)
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }
                if all.count > Self.limit {
                    Button {
                        withAnimation(Theme.spring) { showAll.toggle() }
                    } label: {
                        HStack(spacing: Theme.Space.xs) {
                            Image(systemName: "chevron.down").font(.system(size: 10, weight: .bold))
                                .rotationEffect(.degrees(showAll ? 180 : 0))
                            Text(showAll ? "Show less" : "Show \(all.count - Self.limit) more")
                                .font(.system(size: 12.5, weight: .medium))
                            Spacer()
                        }
                        .foregroundStyle(Theme.secondary)
                        .padding(.horizontal, Theme.Metric.rowPadding)
                        .frame(minHeight: 36)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}

struct OutcomeRow: View {
    let outcome: Outcome
    let model: SidebarModel
    @State private var hovering = false

    var body: some View {
        let o = outcome
        HStack(alignment: .center, spacing: Theme.Space.sm) {
            RowGlyph(symbol: o.symbol, tint: tint)
            VStack(alignment: .leading, spacing: 2) {
                Text(o.title).font(.system(size: 13.5, weight: .medium)).foregroundStyle(Theme.primary)
                    .lineLimit(1).truncationMode(.middle)
                Text(caption).font(.system(size: 12))
                    .foregroundStyle(o.state == .failed ? Theme.overdue : Theme.tertiary)
                    .lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: Theme.Space.xxs)
            HStack(spacing: 6) {
                if o.link != nil {
                    MiniButton(symbol: "link", help: "Copy link") { model.copyOutcomeLink(o) }
                }
                if o.showsOnShelf {
                    MiniButton(symbol: "tray.full", help: "Show on the Shelf") { model.showOnShelf(o) }
                } else if o.path != nil {
                    MiniButton(symbol: "doc.on.doc", help: "Copy path") { model.revealOutcome(o) }
                }
                if hovering {
                    MiniButton(symbol: "xmark", help: "Remove") { model.removeOutcome(o) }
                        .transition(.opacity)
                }
            }
        }
        .sidebarRow()
        .onHover { h in withAnimation(Theme.quick) { hovering = h } }
        .sidebarFocus((o.state == .failed ? "Failed: " : "") + o.title, value: caption,
                      primary: primaryAction, remove: { model.removeOutcome(o) })
    }

    /// Return on the row: copy its link, show it on the Shelf, or its path.
    private var primaryAction: (() -> Void)? {
        let o = outcome
        if o.link != nil { return { model.copyOutcomeLink(o) } }
        if o.showsOnShelf { return { model.showOnShelf(o) } }
        if o.path != nil { return { model.revealOutcome(o) } }
        return nil
    }

    private var tint: Color {
        if outcome.state == .failed { return Theme.overdue }
        switch outcome.kind {
        case .convert: return Theme.color(for: "Personal")
        default: return Color(red: 0.30, green: 0.82, blue: 0.52)
        }
    }

    private var caption: String {
        var parts: [String] = []
        if let d = outcome.detail, !d.isEmpty { parts.append(d) }
        else if let p = outcome.path { parts.append(p) }
        parts.append(SidebarFormat.ago(outcome.at, now: model.preview?.now ?? .now))
        return parts.joined(separator: " · ")
    }
}
