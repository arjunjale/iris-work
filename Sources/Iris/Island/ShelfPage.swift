import AppKit
import SwiftUI

/// The Shelf, in the island (island v2): a grid of QuickLook thumbnails that
/// grows wider and taller as it fills (ShelfGridLayout), Finder-style selection
/// (click, ⌘-click, ⇧-click, drag a box), and the whole selection drags out
/// together into Finder, Mail, Messages… Drops onto the page add to it.
struct ShelfPage: View {
    @Bindable var model: IslandModel
    let shelf: ShelfStore
    let handlers: IslandHandlers
    let cameraGap: CGFloat

    var body: some View {
        let entries = shelf.entries(in: model.shelfStack, testOnly: model.shelfTestOnly)
        let layout = ShelfGridLayout(count: entries.count, maxGridHeight: model.maxBoxHeight - IslandPageLayout.shelfChrome)
        VStack(spacing: 0) {
            IslandCameraRow(model: model, cameraGap: cameraGap) {
                if let sid = model.shelfStack, let stack = shelf.stack(sid) {
                    ShelfStackHeader(model: model, stack: stack, handlers: handlers)
                        .transition(.opacity.combined(with: .offset(x: 12)))
                } else {
                    HStack(spacing: 8) {
                        ZStack {
                            Circle().fill(Theme.gold.opacity(0.18)).frame(width: 24, height: 24)
                            Image(systemName: "tray.full.fill").font(.system(size: 10.5, weight: .bold)).foregroundStyle(Theme.gold)
                        }
                        Text("Shelf").font(.system(size: 14, weight: .semibold)).foregroundStyle(.white)
                    }
                    .transition(.opacity.combined(with: .offset(x: -12)))
                }
            } right: {
                Text(summary(entries))
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(model.shelfSelection.isEmpty ? Theme.tertiary : Theme.gold)
                    .contentTransition(.numericText())
                    .animation(Theme.quick, value: model.shelfSelection.count)
            }
            .animation(.spring(response: 0.36, dampingFraction: 0.86), value: model.shelfStack)

            if entries.isEmpty {
                ShelfEmptyState(targeted: model.shelfDropTargeted)
                    .overlay { interaction(layout, entries: []) }
                // Outside the AppKit drop layer, so the click reaches it.
                HStack(spacing: Theme.Space.sm) {
                    IslandButton(title: "Paste from the clipboard", symbol: "doc.on.clipboard") { handlers.shelfPaste() }
                    KeyHint(key: "⌘V", label: "")
                }
                .padding(.bottom, Theme.Space.sm)
            } else {
                ZStack(alignment: .top) {
                    grid(entries, layout)
                        .id(model.shelfStack)
                        .transition(.shelfStack(direction: model.shelfStackDirection))
                }
                .padding(.top, 4)
                ShelfSelectionBar(model: model, shelf: shelf, handlers: handlers)
                    .padding(.top, Theme.Space.sm)
            }
            Spacer(minLength: 0)
        }
        .padding(.bottom, IslandPageLayout.footer)
        .overlay {
            if model.shelfDropTargeted {
                RoundedRectangle(cornerRadius: 26, style: .continuous)
                    .strokeBorder(Theme.gold.opacity(0.85), style: StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
                    .background(RoundedRectangle(cornerRadius: 26, style: .continuous).fill(Theme.gold.opacity(0.05)))
                    .padding(10).padding(.bottom, IslandPageLayout.footer - 10)
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }
        }
        .animation(Theme.quick, value: model.shelfDropTargeted)
    }

    private func summary(_ entries: [ShelfEntry]) -> String {
        if !model.shelfSelection.isEmpty { return "\(model.shelfSelection.count) of \(entries.count) selected" }
        if entries.isEmpty { return "Nothing kept yet" }
        if model.shelfStack != nil { return "\(entries.count) item\(entries.count == 1 ? "" : "s") in this stack" }
        let items = model.shelfTestOnly ? entries.reduce(0) { $0 + $1.items.count } : shelf.items.count
        let stacks = entries.filter(\.isStack).count
        let bytes = shelf.totalBytes
        return "\(items) item\(items == 1 ? "" : "s")" + (stacks > 0 ? " · \(stacks) stack\(stacks == 1 ? "" : "s")" : "")
            + (bytes > 0 ? " · \(SidebarFormat.bytes(bytes))" : "")
    }

    private func grid(_ entries: [ShelfEntry], _ layout: ShelfGridLayout) -> some View {
        let scroll = min(model.shelfScroll, layout.maxScroll)
        return ZStack(alignment: .topLeading) {
            ForEach(Array(entries.enumerated()), id: \.element.id) { i, entry in
                let f = layout.frame(i)
                tile(entry)
                    .frame(width: f.width, height: f.height)
                    // Just dropped through the droplet: it falls in and squashes on landing.
                    .modifier(TileDropIn(progress: model.shelfArriving.contains(entry.id) ? 0 : 1))
                    .offset(x: f.minX, y: f.minY - scroll)
                    .transition(.asymmetric(insertion: .scale(scale: 0.5).combined(with: .opacity),
                                            removal: .scale(scale: 0.7).combined(with: .opacity)))
                    .onAppear { entry.items.prefix(3).forEach { shelf.requestThumbnail(for: $0.id) } }
            }
            if let m = model.marquee {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Theme.gold.opacity(0.10))
                    .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Theme.gold.opacity(0.8), lineWidth: 1))
                    .frame(width: m.width, height: m.height)
                    .offset(x: m.minX, y: m.minY - scroll)
                    .allowsHitTesting(false)
            }
        }
        .frame(width: layout.width, height: layout.visibleHeight, alignment: .topLeading)
        // Room for a hovered tile's lift; clipped only when it scrolls.
        .padding(6)
        .clipShape(Rectangle().inset(by: layout.scrolls ? 0 : -40))
        .padding(-6)
        .overlay { interaction(layout, entries: entries) }
        .overlay(alignment: .topTrailing) {
            if layout.scrolls { scrollBar(layout, scroll: scroll).offset(x: 14) }
        }
        .animation(.spring(response: 0.42, dampingFraction: 0.8), value: entries.map(\.id))
        .animation(.spring(response: 0.3, dampingFraction: 0.9), value: scroll)
    }

    @ViewBuilder private func tile(_ entry: ShelfEntry) -> some View {
        let selected = model.shelfSelection.contains(entry.id)
        let hovered = model.shelfHover == entry.id
        let target = model.shelfDropTile == entry.id
        switch entry {
        case .item(let item):
            ShelfTile(item: item, thumbnail: shelf.thumbnails[item.id], copying: shelf.copying.contains(item.id),
                      selected: selected, hovered: hovered || target, missing: shelf.missing.contains(item.id),
                      dropTarget: target)
        case .stack(let stack, let members):
            ShelfStackTile(stack: stack, members: members, thumbnails: shelf.thumbnails,
                           selected: selected, hovered: hovered, dropTarget: target)
        }
    }

    @ViewBuilder private func interaction(_ layout: ShelfGridLayout, entries: [ShelfEntry]) -> some View {
        if model.liveDrops {
            ShelfGridInteraction(layout: layout, ids: entries.map(\.id), stacks: Set(entries.compactMap { $0.stack?.id }),
                                 model: model, shelf: shelf, handlers: handlers)
        }
    }

    private func scrollBar(_ layout: ShelfGridLayout, scroll: CGFloat) -> some View {
        let h = layout.visibleHeight
        let knob = max(28, h * h / layout.contentHeight)
        let y = layout.maxScroll == 0 ? 0 : (h - knob) * scroll / layout.maxScroll
        return Capsule().fill(Color.white.opacity(0.28)).frame(width: 4, height: knob).offset(y: y)
            .allowsHitTesting(false)
    }
}

extension AnyTransition {
    /// Into a stack (+1) the grid comes forward out of the pile and the Shelf behind falls back;
    /// out of one (-1) the other way. Scale and fade only (no blur).
    static func shelfStack(direction: CGFloat) -> AnyTransition {
        .asymmetric(
            insertion: .scale(scale: direction > 0 ? 0.9 : 1.08).combined(with: .opacity)
                .animation(.spring(response: 0.4, dampingFraction: 0.86).delay(0.04)),
            removal: .scale(scale: direction > 0 ? 1.08 : 0.9).combined(with: .opacity)
                .animation(.easeIn(duration: 0.14)))
    }
}

/// A tile falling onto the Shelf: from above, landing with a squash (an underdamped
/// spring on `progress` overshoots past 1, which reads as the squash).
struct TileDropIn: ViewModifier, Animatable {
    var progress: CGFloat
    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }
    func body(content: Content) -> some View {
        let over = max(0, progress - 1)
        content
            .scaleEffect(x: 1 + over * 2.2, y: 1 - over * 2.2, anchor: .bottom)
            .offset(y: -70 * (1 - min(1, progress)))
            .opacity(min(1, Double(progress) * 3))
    }
}

/// One item: thumbnail (or a symbol), name below; gold ring + gold name when selected.
/// Pictures (images, RAW, HEIC, video posters) fill the whole tile edge to edge with a
/// hairline border (owner, 2026-12-07, I-33); other files keep their icon on the tile.
struct ShelfTile: View {
    let item: ShelfItem
    let thumbnail: NSImage?
    let copying: Bool
    let selected: Bool
    let hovered: Bool
    /// The original was moved off a mounted volume or deleted.
    var missing = false
    /// Shelf tiles dragged onto it would stack with it.
    var dropTarget = false

    static let radius: CGFloat = 18
    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: Self.radius, style: .continuous) }
    private var picture: Bool { item.fileURL.map(ShelfThumbnail.isPicture) ?? false }
    private var movie: Bool { item.fileURL.map(ShelfThumbnail.isMovie) ?? false }

    var body: some View {
        VStack(spacing: 8) {
            ZStack {
                shape.fill(Color.white.opacity(hovered || selected ? 0.10 : 0.06))
                if picture, let thumbnail {
                    Image(nsImage: thumbnail).resizable().interpolation(.high).aspectRatio(contentMode: .fill)
                        .frame(width: ShelfGridLayout.thumb, height: ShelfGridLayout.thumb)
                        .clipShape(shape)
                    if movie {
                        Image(systemName: "play.fill").font(.system(size: 9, weight: .bold)).foregroundStyle(.white)
                            .frame(width: 20, height: 20)
                            .background(Circle().fill(Color.black.opacity(0.72)))
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                            .padding(6)
                    }
                } else if let thumbnail {
                    Image(nsImage: thumbnail).resizable().aspectRatio(contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .padding(10)
                } else {
                    VStack(spacing: 6) {
                        Image(systemName: symbol).font(.system(size: 26, weight: .semibold)).foregroundStyle(tint)
                        if let ext = badge {
                            Text(ext).font(.system(size: 9.5, weight: .bold, design: .rounded)).foregroundStyle(Theme.tertiary)
                        }
                    }
                }
                if copying { ProgressView().controlSize(.small).tint(.white) }
                if missing {
                    Text("Missing").font(.system(size: 10.5, weight: .bold)).foregroundStyle(.black)
                        .padding(.horizontal, 7).padding(.vertical, 3)
                        .background(Capsule().fill(Theme.overdue))
                }
            }
            .opacity(missing ? 0.55 : 1)
            .frame(width: ShelfGridLayout.thumb, height: ShelfGridLayout.thumb)
            .clipShape(shape)
            .overlay(shape.strokeBorder(selected || dropTarget ? Theme.gold : Color.white.opacity(hovered ? 0.24 : (picture && thumbnail != nil ? 0.16 : 0.06)),
                                        lineWidth: selected || dropTarget ? 2.5 : 0.5))
            // Outside the clip: the badge sits on the corner.
            .overlay(alignment: .topLeading) {
                if item.isPinned {
                    Image(systemName: "pin.fill")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.black)
                        .frame(width: 18, height: 18)
                        .background(Circle().fill(Theme.gold))
                        .offset(x: -5, y: -5)
                        .transition(.scale(scale: 0.4).combined(with: .opacity))
                }
            }

            Text(item.title)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(selected ? Color.black : Color.white.opacity(0.92))
                .multilineTextAlignment(.center)
                .lineLimit(2).truncationMode(.middle)
                .padding(.horizontal, 6).padding(.vertical, 1.5)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(selected ? Theme.gold : .clear))
                .frame(width: ShelfGridLayout.tile.width)
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .scaleEffect(dropTarget ? 1.08 : hovered && !selected ? 1.04 : 1)
        .animation(.spring(response: 0.25, dampingFraction: 0.72), value: hovered)
        .animation(.spring(response: 0.25, dampingFraction: 0.72), value: selected)
        .animation(.spring(response: 0.25, dampingFraction: 0.6), value: dropTarget)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(item.title)
        .accessibilityValue(ShelfA11y.value(kind: kindName, pinned: item.isPinned, missing: missing))
        .accessibilityHint("Space previews, Return opens, Command Delete removes")
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }

    private var kindName: String {
        switch item.kind {
        case .file: item.fileURL?.hasDirectoryPath == true ? "Folder" : picture ? (movie ? "Video" : "Picture") : "File"
        case .image: "Picture"
        case .link: item.link?.lowercased().hasPrefix("magnet:") == true ? "Magnet link" : "Link"
        case .text: "Text"
        }
    }

    private var symbol: String {
        switch item.kind {
        case .file: SidebarIcons.symbol(forFileNamed: item.title, isDir: item.fileURL?.hasDirectoryPath ?? false)
        case .image: "photo"
        case .link: item.link?.lowercased().hasPrefix("magnet:") == true ? "link.badge.plus" : "link"
        case .text: "text.alignleft"
        }
    }

    private var tint: Color {
        switch item.kind {
        case .file: Theme.color(for: "Links")
        case .image: Theme.color(for: "Personal")
        case .link: Theme.gold
        case .text: Theme.secondary
        }
    }

    private var badge: String? {
        switch item.kind {
        case .file, .image:
            let ext = (item.title as NSString).pathExtension.uppercased()
            return ext.isEmpty ? nil : ext
        case .link: return URL(string: item.link ?? "")?.host()
        case .text: return "TEXT"
        }
    }
}

/// The bar under the grid: what's selected and what to do with it.
struct ShelfSelectionBar: View {
    let model: IslandModel
    let shelf: ShelfStore
    let handlers: IslandHandlers

    var body: some View {
        let sel = model.shelfSelection
        let undo = UndoCenter.shared.capsule.flatMap { $0.scope == "shelf" ? $0 : nil }
        HStack(spacing: Theme.Space.xs) {
            if let u = undo, sel.isEmpty {
                Image(systemName: "arrow.uturn.backward").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.secondary)
                Text(u.title)
                    .font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Theme.secondary).lineLimit(1)
                Spacer(minLength: Theme.Space.xs)
                KeyHint(key: "⌘Z", label: "")
                IslandButton(title: "Undo", symbol: "arrow.uturn.backward", style: .primary) { UndoCenter.shared.undo(u.id) }
            } else if sel.isEmpty {
                Image(systemName: "cursorarrow.click.2").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.tertiary)
                Text("Click or arrow keys to select · Space previews · drag out into any app")
                    .font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.tertiary).lineLimit(1)
                Spacer(minLength: Theme.Space.xs)
                IslandButton(title: "Select all", symbol: "checkmark.circle") { handlers.shelfSelectAll() }
            } else {
                let stacks = sel.selected.filter(shelf.isStack)
                let onlyStack = sel.count == 1 && stacks.count == 1
                Spacer(minLength: 0)
                if onlyStack, let id = stacks.first {
                    IslandButton(title: "Open Stack", symbol: "square.stack.3d.up") { handlers.shelfEnterStack(id) }
                } else {
                    IslandButton(title: "Open", symbol: "arrow.up.forward.app") { handlers.shelfOpen(nil) }
                }
                ShelfBarIcon(symbol: "magnifyingglass", help: "Show in Finder") { handlers.shelfReveal() }
                if model.shelfStack != nil {
                    ShelfBarIcon(symbol: "arrow.up.right.square", help: "Move out of the stack") { handlers.shelfMoveOutOfStack() }
                } else if !stacks.isEmpty && stacks.count == sel.count {
                    ShelfBarIcon(symbol: "square.stack.3d.down.right", help: "Unstack  ⌘⇧G") { handlers.shelfUnstack() }
                } else {
                    ShelfBarIcon(symbol: "square.stack.3d.up", help: "Stack  ⌘G") { handlers.shelfMakeStack() }
                }
                ShelfBarIcon(symbol: AirDrop.symbol, help: "AirDrop  ⌘⇧A") { handlers.shelfAirDrop() }
                IslandButton(title: "Remove", symbol: "trash", style: .destructive) { handlers.shelfRemove() }
                IslandButton(title: "Tools", symbol: "wand.and.stars", style: .primary) { handlers.shelfTools() }
            }
        }
        .padding(.horizontal, Theme.Space.lg)
        .frame(height: 36)
        .animation(Theme.quick, value: sel.isEmpty)
        .animation(Theme.quick, value: undo?.id)
    }
}

/// A round icon-only button for the Shelf's bar (the tooltip names it).
struct ShelfBarIcon: View {
    let symbol: String
    let help: String
    let action: () -> Void
    @State private var hovering = false
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 11.5, weight: .bold)).foregroundStyle(.white)
                .frame(width: Theme.Metric.pillHeight, height: Theme.Metric.pillHeight)
                .background(Circle().fill(Color.white.opacity(hovering ? 0.18 : 0.11)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help)
        .accessibilityLabel(help)
    }
}

/// What VoiceOver says after a Shelf tile's name. Pure: tested.
enum ShelfA11y {
    static func value(kind: String, pinned: Bool, missing: Bool) -> String {
        [kind, pinned ? "Pinned" : nil, missing ? "Missing: the original was moved or deleted" : nil]
            .compactMap { $0 }.joined(separator: ", ")
    }
}

/// Nothing on the Shelf yet: a flat gold tray, one line, one action (I-105).
struct ShelfEmptyState: View {
    let targeted: Bool
    var body: some View {
        VStack(spacing: Theme.Space.md) {
            ZStack {
                Circle().fill(Theme.gold.opacity(targeted ? 0.16 : 0.08)).frame(width: 96, height: 96)
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .strokeBorder(Theme.gold.opacity(0.4), style: StrokeStyle(lineWidth: 1.2, dash: [5, 4]))
                    .frame(width: 76, height: 76)
                Image(systemName: "tray.and.arrow.down.fill").font(.system(size: 28, weight: .semibold)).foregroundStyle(Theme.gold)
                    .scaleEffect(targeted ? 1.12 : 1)
            }
            VStack(spacing: 6) {
                Text("Your Shelf is empty").font(.system(size: 17, weight: .semibold)).foregroundStyle(.white)
                Text("Drop files, links or text here to keep them for later.")
                    .font(.system(size: 12.5)).foregroundStyle(Theme.secondary).multilineTextAlignment(.center)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .contain)
        .animation(.spring(response: 0.3, dampingFraction: 0.6), value: targeted)
    }
}

// MARK: - AppKit layer: selection, marquee, drag out (many at once), drop in

struct ShelfGridInteraction: NSViewRepresentable {
    let layout: ShelfGridLayout
    let ids: [UUID]
    /// Which of `ids` are stacks (I-36).
    var stacks: Set<UUID> = []
    let model: IslandModel
    let shelf: ShelfStore
    let handlers: IslandHandlers

    func makeNSView(context: Context) -> ShelfGridNSView { ShelfGridNSView() }

    func updateNSView(_ v: ShelfGridNSView, context: Context) {
        v.layout = layout
        v.ids = ids
        v.stacks = stacks
        v.model = model
        v.shelf = shelf
        v.handlers = handlers
    }
}

final class ShelfGridNSView: NSView, NSDraggingSource {
    var layout = ShelfGridLayout(count: 0, maxGridHeight: 0)
    var ids: [UUID] = []
    var stacks: Set<UUID> = []
    weak var model: IslandModel?
    weak var shelf: ShelfStore?
    var handlers = IslandHandlers()

    private var downId: UUID?
    private var downPoint: NSPoint = .zero
    private var pendingSelect: UUID?
    /// A plain click on a stack: entered on mouse-up unless it became a drag.
    private var pendingEnter: UUID?
    private var marqueeStart: CGPoint?
    private var marqueeBase: Set<UUID> = []
    private var marqueeAdditive = false
    /// The tiles (entry ids) of Iris's own drag out, while it runs.
    private var dragging: [UUID] = []

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes(DropCatcherView.types)
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    private var scroll: CGFloat { min(model?.shelfScroll ?? 0, layout.maxScroll) }

    /// View point → grid content point.
    private func content(_ e: NSEvent) -> CGPoint { content(window: e.locationInWindow) }
    private func content(window w: NSPoint) -> CGPoint {
        let p = convert(w, from: nil)
        return CGPoint(x: p.x, y: p.y + scroll)
    }

    private func id(at p: CGPoint) -> UUID? {
        layout.index(at: p).flatMap { $0 < ids.count ? ids[$0] : nil }
    }

    override func mouseMoved(with e: NSEvent) { setHover(id(at: content(e))) }
    override func mouseExited(with e: NSEvent) { setHover(nil) }

    private func setHover(_ id: UUID?) {
        guard let model, model.shelfHover != id else { return }
        model.shelfHover = id
    }

    override func mouseDown(with e: NSEvent) {
        guard let model else { return }
        window?.makeKey()
        let p = content(e)
        let cmd = e.modifierFlags.contains(.command), shift = e.modifierFlags.contains(.shift)
        downPoint = e.locationInWindow
        pendingEnter = nil
        if let id = id(at: p) {
            if e.clickCount == 2, !stacks.contains(id) { handlers.shelfOpen([id]); return }
            if stacks.contains(id), !cmd, !shift {
                // Clicking a stack takes you into it (owner); a drag still carries it out.
                pendingEnter = id
                if !model.shelfSelection.contains(id) { model.shelfSelection.click(id, order: ids) }
            } else if model.shelfSelection.contains(id), !cmd, !shift {
                pendingSelect = id // a drag takes the whole selection; a click narrows to this one
            } else {
                model.shelfSelection.click(id, order: ids, command: cmd, shift: shift)
            }
            downId = id
        } else {
            marqueeStart = p
            marqueeAdditive = cmd || shift
            marqueeBase = marqueeAdditive ? Set(ids.filter { model.shelfSelection.contains($0) }) : []
            if !marqueeAdditive { model.shelfSelection.clear() }
        }
    }

    override func mouseDragged(with e: NSEvent) {
        guard let model else { return }
        let w = e.locationInWindow
        if let downId {
            guard hypot(w.x - downPoint.x, w.y - downPoint.y) > 4 else { return }
            self.downId = nil
            pendingSelect = nil
            pendingEnter = nil
            beginDrag(from: downId, event: e)
        } else if let start = marqueeStart {
            let p = content(e)
            let rect = CGRect(x: min(start.x, p.x), y: min(start.y, p.y), width: abs(p.x - start.x), height: abs(p.y - start.y))
            model.marquee = rect
            let touched = layout.indices(in: rect).compactMap { $0 < ids.count ? ids[$0] : nil }
            model.shelfSelection.marquee(touched, base: marqueeBase, additive: marqueeAdditive)
            // Drag past the edge of a scrolling grid: scroll along.
            let v = convert(w, from: nil)
            if layout.scrolls, v.y > bounds.maxY - 8 || v.y < 8 {
                model.shelfScroll = min(layout.maxScroll, max(0, scroll + (v.y < 8 ? -12 : 12)))
            }
        }
    }

    override func mouseUp(with e: NSEvent) {
        if let id = pendingEnter {
            pendingEnter = nil
            handlers.shelfEnterStack(id)
        } else if let id = pendingSelect, let model { model.shelfSelection.click(id, order: ids) }
        pendingSelect = nil
        downId = nil
        marqueeStart = nil
        model?.marquee = nil
    }

    /// Right-click (or ⌃-click) on a tile: Quick Look, Open, Show in Finder, Stack, AirDrop, Pin,
    /// Remove (and for stacks: Open Stack, Rename, Unstack). The tile joins the selection first,
    /// as in Finder.
    override func menu(for event: NSEvent) -> NSMenu? {
        guard let model, let id = id(at: content(event)) else { return nil }
        window?.makeKey()
        if !model.shelfSelection.contains(id) { model.shelfSelection.click(id, order: ids) }
        let selected = ids.filter(model.shelfSelection.contains)
        let pinned = selected.allSatisfy { sid in
            shelf?.stack(sid)?.isPinned ?? (shelf?.item(sid)?.isPinned == true)
        }
        let isStack = stacks.contains(id)
        let folder = shelf?.item(id)?.folder == true
        let menu = NSMenu()
        if isStack {
            menu.addItem(ShelfMenuItem("Open Stack", symbol: "square.stack.3d.up", key: "\u{F701}", modifiers: .command) { [handlers] in handlers.shelfEnterStack(id) })
            menu.addItem(ShelfMenuItem("Rename Stack…", symbol: "pencil") { [handlers] in
                handlers.shelfEnterStack(id)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { handlers.shelfBeginRename() }
            })
            menu.addItem(.separator())
        }
        menu.addItem(ShelfMenuItem("Quick Look", symbol: "eye", key: " ") { [handlers] in handlers.shelfQuickLook() })
        menu.addItem(ShelfMenuItem(isStack ? "Open All" : folder ? "Open in Finder" : "Open", symbol: "arrow.up.forward.app") { [handlers] in handlers.shelfOpen(nil) })
        menu.addItem(ShelfMenuItem("Show in Finder", symbol: "folder") { [handlers] in handlers.shelfReveal() })
        menu.addItem(ShelfMenuItem("AirDrop", symbol: AirDrop.symbol, key: "a", modifiers: [.command, .shift]) { [handlers] in handlers.shelfAirDrop() })
        menu.addItem(.separator())
        if model.shelfStack != nil {
            menu.addItem(ShelfMenuItem("Move out of the Stack", symbol: "arrow.up.right.square") { [handlers] in handlers.shelfMoveOutOfStack() })
        } else if isStack, selected.allSatisfy(stacks.contains) {
            menu.addItem(ShelfMenuItem("Unstack", symbol: "square.stack.3d.down.right", key: "g", modifiers: [.command, .shift]) { [handlers] in handlers.shelfUnstack() })
        } else {
            menu.addItem(ShelfMenuItem(selected.count > 1 ? "Stack \(selected.count) Items" : "New Stack", symbol: "square.stack.3d.up",
                                       key: "g", modifiers: .command) { [handlers] in handlers.shelfMakeStack() })
        }
        menu.addItem(ShelfMenuItem(pinned ? "Unpin" : "Pin", symbol: pinned ? "pin.slash" : "pin", key: "p",
                                   modifiers: .command) { [handlers] in handlers.shelfTogglePin() })
        menu.addItem(.separator())
        menu.addItem(ShelfMenuItem(isStack ? "Remove Stack and Its Items" : "Remove from Shelf", symbol: "trash") { [handlers] in handlers.shelfRemove() })
        return menu
    }

    override func scrollWheel(with e: NSEvent) {
        guard let model, layout.scrolls else { return }
        let dy = e.hasPreciseScrollingDeltas ? e.scrollingDeltaY : e.scrollingDeltaY * 12
        model.shelfScroll = min(layout.maxScroll, max(0, scroll - dy))
    }

    // MARK: Drag out

    /// The tile's thumbnail square, in this view's coordinates.
    private func thumbRect(_ i: Int) -> NSRect {
        let f = layout.frame(i)
        let t = ShelfGridLayout.thumb
        return NSRect(x: f.minX + (f.width - t) / 2, y: f.minY - scroll, width: t, height: t)
    }

    private func beginDrag(from id: UUID, event: NSEvent) {
        guard let model, let shelf else { return }
        let dragged = model.shelfSelection.dragged(from: id, order: ids)
        var items: [NSDraggingItem] = []
        // A stack drags out as all its files, each starting from the stack's tile.
        for tile in dragged {
            guard let i = ids.firstIndex(of: tile) else { continue }
            let members = stacks.contains(tile) ? shelf.members(of: tile).map(\.id) : [tile]
            for (n, d) in members.enumerated() {
                guard let w = shelf.pasteboardWriter(for: d) else { continue }
                let item = NSDraggingItem(pasteboardWriter: w)
                let r = thumbRect(i).offsetBy(dx: CGFloat(min(n, 2)) * 3, dy: CGFloat(min(n, 2)) * 3)
                item.setDraggingFrame(r, contents: dragImage(d, shelf: shelf))
                items.append(item)
            }
        }
        guard !items.isEmpty else { return }
        self.dragging = dragged
        handlers.shelfDragOut(true)
        let session = beginDraggingSession(with: items, event: event, source: self)
        session.animatesToStartingPositionsOnCancelOrFail = true
        session.draggingFormation = items.count > 1 ? .pile : .none
    }

    private func dragImage(_ id: UUID, shelf: ShelfStore) -> NSImage {
        if let t = shelf.thumbnails[id] { return t }
        if let url = shelf.item(id)?.fileURL { return NSWorkspace.shared.icon(forFile: url.path) }
        return NSImage(systemSymbolName: "link", accessibilityDescription: nil) ?? NSImage()
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? [.copy] : [.copy, .generic]
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        dragging = []
        model?.shelfDropTile = nil
        handlers.shelfDragOut(false)
    }

    // MARK: Drop in

    private func ownDrag(_ sender: NSDraggingInfo) -> Bool { (sender.draggingSource as? ShelfGridNSView) === self }

    /// The tile a drag would land on: for Iris's own tiles, any other tile at the top of the
    /// Shelf (onto a stack: join it; onto a loose tile: stack with it); for a drag from
    /// anywhere else, a stack.
    private func dropTile(_ sender: NSDraggingInfo) -> UUID? {
        guard let id = id(at: content(window: sender.draggingLocation)) else { return nil }
        if ownDrag(sender) {
            guard model?.shelfStack == nil, !dragging.contains(id) else { return nil }
            return id
        }
        return stacks.contains(id) ? id : nil
    }

    private func update(_ sender: NSDraggingInfo) -> NSDragOperation {
        let tile = dropTile(sender)
        if model?.shelfDropTile != tile { withAnimation(Theme.quick) { model?.shelfDropTile = tile } }
        if ownDrag(sender) { return tile == nil ? [] : .generic }
        handlers.shelfDropHover(tile == nil)
        return .copy
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { update(sender) }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { update(sender) }
    override func draggingExited(_ sender: NSDraggingInfo?) {
        model?.shelfDropTile = nil
        handlers.shelfDropHover(false)
    }
    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool { !ownDrag(sender) || dropTile(sender) != nil }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let tile = dropTile(sender)
        model?.shelfDropTile = nil
        handlers.shelfDropHover(false)
        if ownDrag(sender) {
            guard let tile else { return false }
            return handlers.shelfStackDrop(tile, dragging)
        }
        if let tile { return handlers.shelfDropIntoStack(sender.draggingPasteboard, tile) }
        return handlers.shelfDropIn(sender.draggingPasteboard)
    }
}

/// A menu item that runs a closure.
final class ShelfMenuItem: NSMenuItem {
    private let run: () -> Void
    init(_ title: String, symbol: String, key: String = "", modifiers: NSEvent.ModifierFlags = [], run: @escaping () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(fire), keyEquivalent: key)
        keyEquivalentModifierMask = modifiers
        image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        target = self
    }
    required init(coder: NSCoder) { fatalError() }
    @objc private func fire() { run() }
}
