import AppKit
import SwiftUI

/// What the island's new buttons and drop targets do. The view only calls
/// these; IslandController wires them (IslandFeatures.swift), snapshots leave
/// them empty.
struct IslandHandlers {
    var undo: (UUID) -> Void = { _ in }
    var dismissNotice: () -> Void = {}
    /// The droplet (a drag is on): resting on it, and a drop on it.
    var dropletHover: (Bool) -> Void = { _ in }
    var dropletDrop: (NSPasteboard) -> Bool = { _ in false }

    // Pages (island v2)
    var selectPage: (IslandPage) -> Void = { _ in }
    /// A drag rests on (true) / leaves (false) a tab: spring-loaded.
    var tabDragHover: (IslandPage, Bool) -> Void = { _, _ in }
    var tabDrop: (IslandPage, NSPasteboard) -> Bool = { _, _ in false }

    // Shelf page
    /// nil = the selection.
    var shelfOpen: ([UUID]?) -> Void = { _ in }
    var shelfReveal: () -> Void = {}
    /// Space: Quick Look the selection; ⌘P / the menu: pin or unpin it.
    var shelfQuickLook: () -> Void = {}
    var shelfTogglePin: () -> Void = {}
    var shelfRemove: () -> Void = {}
    var shelfTools: () -> Void = {}
    var shelfSelectAll: () -> Void = {}
    var shelfUndoRemove: () -> Void = {}
    /// Iris's own drag out of the Shelf began (true) / ended (false).
    var shelfDragOut: (Bool) -> Void = { _ in }
    var shelfDropHover: (Bool) -> Void = { _ in }
    var shelfDropIn: (NSPasteboard) -> Bool = { _ in false }
    /// The empty Shelf's "Paste from the clipboard" (what ⌘V does there).
    var shelfPaste: () -> Void = {}
    // Stacks (I-36)
    var shelfEnterStack: (UUID) -> Void = { _ in }
    var shelfLeaveStack: () -> Void = {}
    /// ⌘G: the selection becomes one stack (inside a stack: nothing).
    var shelfMakeStack: () -> Void = {}
    /// ⌘⇧G: the selected stacks (or the one you're in) come apart.
    var shelfUnstack: () -> Void = {}
    var shelfMoveOutOfStack: () -> Void = {}
    var shelfBeginRename: () -> Void = {}
    var shelfCommitRename: (String?) -> Void = { _ in }
    /// Shelf tiles dropped on a tile: onto a stack they join it, onto a loose tile they stack with it.
    var shelfStackDrop: (UUID, [UUID]) -> Bool = { _, _ in false }
    /// Files from anywhere dropped on a stack tile.
    var shelfDropIntoStack: (NSPasteboard, UUID) -> Bool = { _, _ in false }
    // AirDrop (I-38): the Shelf selection, or these files (Tools results).
    var shelfAirDrop: () -> Void = {}
    var airDrop: ([URL]) -> Void = { _ in }

    // Tools page
    var toolsDrop: (NSPasteboard) -> Bool = { _ in false }

    // Clipboard page
    var clipClick: (UUID) -> Void = { _ in }
    var clipAction: (ClipAction) -> Void = { _ in }
    var clipTransform: (ClipTransform) -> Void = { _ in }
    var clipCopyText: (String) -> Void = { _ in }
    var clipFilter: (ClipFilter) -> Void = { _ in }
    var clipCommand: (ClipCommand) -> Void = { _ in } // Clipboard 2 (I-120…I-127)
}

/// The row beside the camera (the same layout as IslandView.cameraRow): left
/// and right content, the middle kept clear, centered on the system pill.
struct IslandCameraRow<L: View, R: View>: View {
    let model: IslandModel
    let cameraGap: CGFloat
    @ViewBuilder var left: L
    @ViewBuilder var right: R

    var body: some View {
        HStack(spacing: 0) {
            left
            Spacer(minLength: cameraGap)
            right
        }
        .padding(.horizontal, Theme.Space.lg)
        .frame(height: model.pillSize.height)
        .padding(.top, max(0, model.pillTop - IslandModel.openTop))
    }
}

/// A small capsule button for the island (primary = gold, destructive = red).
struct IslandButton: View {
    enum Style { case primary, plain, destructive }
    let title: String
    var symbol: String?
    var style: Style = .plain
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let symbol { Image(systemName: symbol).font(.system(size: 10.5, weight: .bold)) }
                Text(title).font(.system(size: 12.5, weight: .semibold)).lineLimit(1).fixedSize()
            }
            .foregroundStyle(foreground)
            .padding(.horizontal, 14).frame(height: Theme.Metric.pillHeight)
            .background(Capsule().fill(background))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private var foreground: Color {
        switch style {
        case .primary: .black
        case .plain: .white
        case .destructive: Theme.overdue
        }
    }
    private var background: Color {
        switch style {
        case .primary: Theme.gold
        case .plain: Color.white.opacity(0.11)
        case .destructive: Theme.overdue.opacity(0.14)
        }
    }
}

// MARK: - Result + Undo

/// After an action (drop, clipboard, sidebar): what happened, the link it
/// copied, and Undo while `undoUntil` is ahead. "Working…" until it's known.
struct ResultNotice: View {
    let model: IslandModel
    let handlers: IslandHandlers
    let cameraGap: CGFloat

    var body: some View {
        let r = model.result
        if model.resultIsCompact, let r {
            // The small success capsule: a check on the left of the camera, a few words on the right.
            HStack(spacing: 0) {
                ZStack {
                    Circle().fill(Theme.gold).frame(width: 20, height: 20)
                    Image(systemName: "checkmark").font(.system(size: 9.5, weight: .heavy)).foregroundStyle(.black)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Color.clear.frame(width: cameraGap)
                Text(r.link != nil ? "Link copied" : r.title)
                    .font(.system(size: 12.5, weight: .semibold)).foregroundStyle(.white)
                    .lineLimit(1).truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .padding(.horizontal, 14)
            .frame(maxHeight: .infinity)
        } else {
            card(r)
        }
    }

    @ViewBuilder private func card(_ r: ActionResult?) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            IslandCameraRow(model: model, cameraGap: cameraGap) {
                HStack(spacing: 8) {
                    icon(r)
                    Text(headline(r)).font(.system(size: 14, weight: .semibold)).foregroundStyle(.white)
                }
            } right: {
                if let r, !model.resultUndone, !r.failed, let until = r.undoUntil {
                    TimelineView(.periodic(from: .now, by: 1)) { ctx in
                        let left = Int(ceil(until.timeIntervalSince(ctx.date)))
                        if left > 0 {
                            IslandButton(title: "Undo  \(left)s", symbol: "arrow.uturn.backward") { handlers.undo(r.id) }
                        }
                    }
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                Text(r?.title ?? "Working…")
                    .font(.system(size: 17, weight: .semibold)).foregroundStyle(.white).lineLimit(2)
                    .strikethrough(model.resultUndone, color: Theme.tertiary)
                if let detail = r?.detail, !detail.isEmpty {
                    Text(detail).font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(r?.failed == true ? Theme.overdue : Theme.secondary).lineLimit(1)
                }
                if let link = r?.link, !model.resultUndone {
                    HStack(spacing: 6) {
                        Image(systemName: "link").font(.system(size: 10.5, weight: .bold))
                        Text("Link copied").font(.system(size: 12, weight: .semibold))
                        Text(link).font(.system(size: 11.5, design: .monospaced)).foregroundStyle(Theme.tertiary)
                            .lineLimit(1).truncationMode(.middle)
                    }
                    .foregroundStyle(Theme.gold)
                }
            }
            .padding(.horizontal, 24)
            .padding(.top, 6)
            Spacer(minLength: 0)
        }
    }

    private func headline(_ r: ActionResult?) -> String {
        guard let r else { return "On it" }
        if model.resultUndone { return "Undone" }
        return r.failed ? "Didn't work" : "Done"
    }

    @ViewBuilder private func icon(_ r: ActionResult?) -> some View {
        if r == nil {
            IrisOrb(size: 22)
        } else if model.resultUndone {
            Image(systemName: "arrow.uturn.backward.circle.fill").font(.system(size: 20)).foregroundStyle(Theme.secondary)
        } else if r?.failed == true {
            Image(systemName: "exclamationmark.circle.fill").font(.system(size: 20)).foregroundStyle(Theme.overdue)
        } else {
            ZStack {
                Circle().fill(Theme.gold).frame(width: 22, height: 22)
                Image(systemName: r?.symbol ?? "checkmark").font(.system(size: 10.5, weight: .bold)).foregroundStyle(.black)
            }
        }
    }
}
