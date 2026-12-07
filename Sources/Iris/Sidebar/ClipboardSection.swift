import AppKit
import SwiftUI

/// Recent copies, as one line (owner review 2026-12-07): the island's Clipboard page
/// (⌘4 there) is the clipboard history; this shows the count and the latest copy and
/// opens that page. History stays local (I-32).
struct ClipboardSection: View {
    let model: SidebarModel
    let layout: SidebarLayout

    var body: some View {
        let clips = model.clips
        Button { if model.isLive { IrisRouter.showIslandPage(.clipboard) } } label: {
            HStack(spacing: Theme.Space.xs) {
                Image(systemName: SidebarSectionID.clipboard.symbol).font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.secondary).frame(width: 18)
                Text(SidebarSectionID.clipboard.title).font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(Theme.primary.opacity(0.92)).fixedSize()
                if !clips.isEmpty {
                    Text("\(clips.count)").font(.system(size: 12, weight: .semibold, design: .rounded))
                        .foregroundStyle(Theme.tertiary).fixedSize()
                }
                if let latest = clips.first {
                    Text(latest.preview).font(.system(size: 12)).foregroundStyle(Theme.tertiary)
                        .lineLimit(1).truncationMode(.middle)
                }
                Spacer(minLength: Theme.Space.xs)
                KeyHint(key: "\u{2318}4", label: "")
                Image(systemName: "chevron.right").font(.system(size: 10, weight: .bold)).foregroundStyle(Theme.tertiary)
            }
            .padding(.horizontal, Theme.Metric.rowPadding)
            .frame(minHeight: Theme.Metric.rowHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Open the island's Clipboard page")
        .sidebarFocus("Recent copies", value: "\(clips.count) clips", primary: { if model.isLive { IrisRouter.showIslandPage(.clipboard) } })
    }
}

/// Cross-surface: open the island on a page (the sidebar's Recent copies → Clipboard).
/// AppDelegate wires it (one line).
extension IrisRouter {
    static var showIslandPage: (IslandPage) -> Void = { _ in }
}

struct ClipRow: View {
    let clip: ClipItem
    let model: SidebarModel

    var body: some View {
        HStack(spacing: Theme.Space.sm) {
            RowGlyph(symbol: symbol, tint: tint)
            VStack(alignment: .leading, spacing: 2) {
                Text(clip.preview).font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.primary)
                    .lineLimit(1).truncationMode(.middle)
                Text([clip.sourceApp, SidebarFormat.ago(clip.copiedAt)].compactMap { $0 }.joined(separator: " · "))
                    .font(.system(size: 12)).foregroundStyle(Theme.tertiary)
            }
            Spacer(minLength: Theme.Space.xxs)
            if let action = primaryAction {
                PillButton(title: action.title, symbol: action.symbol) { action.run() }
            }
            MiniButton(symbol: "doc.on.doc", help: "Copy again") {
                if model.isLive { IrisServices.shared.clipboard.copyAgain(clip.id) }
            }
        }
        .sidebarRow()
    }

    private struct Action { let title: String; let symbol: String; let run: () -> Void }

    /// One action per kind (the rest is in the island's clipboard prompt).
    private var primaryAction: Action? {
        switch clip.kind {
        case .link, .videoPage, .magnet:
            Action(title: "Shelf", symbol: "tray.and.arrow.down") { model.addToShelf(DropPayload(links: [clip.preview], kinds: [.link])) }
        case .address, .text:
            Action(title: "Shelf", symbol: "tray.and.arrow.down") { model.addToShelf(DropPayload(text: clip.preview, kinds: [.text])) }
        case .image, .file:
            nil
        }
    }

    private var symbol: String {
        switch clip.kind {
        case .link: "link"
        case .magnet: "arrow.down.to.line.circle"
        case .videoPage: "play.rectangle"
        case .address: "mappin.and.ellipse"
        case .text: "text.alignleft"
        case .image: "photo"
        case .file: "doc"
        }
    }

    private var tint: Color {
        switch clip.kind {
        case .link, .videoPage: Theme.color(for: "Links")
        case .magnet: Theme.gold
        case .address: Theme.color(for: "Places")
        case .image: Theme.color(for: "Personal")
        case .text, .file: Theme.secondary
        }
    }
}

extension SidebarModel {
    func perform(links: [String], on target: DropTarget) {
        var p = DropPayload(links: links)
        p.kinds = Set(links.map { $0.hasPrefix("magnet:") ? DragKind.magnet : .link })
        perform(p, on: target)
    }

    func perform(text: String, on target: DropTarget) {
        perform(DropPayload(text: text, kinds: [.text]), on: target)
    }
}
