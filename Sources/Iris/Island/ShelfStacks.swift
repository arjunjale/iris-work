import AppKit
import SwiftUI

// Shelf stacks in the island (owner, 2026-12-07; I-36): one tile per stack showing a crisp
// fanned pile of up to three cards and a count; click it to go in; drag onto it to add.

/// A stack's tile: up to three cards fanned like a pile of prints (solid, hairline edges, no
/// shadows), a gold count badge, the name under it. A drag resting on it spreads the fan.
struct ShelfStackTile: View {
    let stack: ShelfStack
    let members: [ShelfItem]
    let thumbnails: [UUID: NSImage]
    let selected: Bool
    let hovered: Bool
    let dropTarget: Bool

    static let card: CGFloat = 68

    var body: some View {
        let cards = Array(members.prefix(3))
        VStack(spacing: 8) {
            ZStack {
                // Back to front: the newest item is the top card.
                ForEach(Array(cards.enumerated().reversed()), id: \.element.id) { i, item in
                    StackCard(item: item, thumbnail: thumbnails[item.id], size: Self.card, depth: i)
                        .rotationEffect(.degrees(angle(i, of: cards.count)))
                        .offset(x: shift(i, of: cards.count), y: i == 0 ? 0 : -2)
                }
            }
            .frame(width: ShelfGridLayout.thumb, height: ShelfGridLayout.thumb)
            .background {
                RoundedRectangle(cornerRadius: ShelfTile.radius, style: .continuous)
                    .fill(Color.white.opacity(dropTarget ? 0.12 : hovered || selected ? 0.07 : 0))
            }
            .overlay {
                RoundedRectangle(cornerRadius: ShelfTile.radius, style: .continuous)
                    .strokeBorder(selected || dropTarget ? Theme.gold : .clear, lineWidth: 2.5)
            }
            .overlay(alignment: .topTrailing) {
                Text(members.count > 99 ? "99+" : "\(members.count)")
                    .font(.system(size: 10.5, weight: .bold, design: .rounded).monospacedDigit())
                    .foregroundStyle(.black)
                    .padding(.horizontal, 5).frame(minWidth: 20, minHeight: 20)
                    .background(Capsule().fill(Theme.gold))
                    .offset(x: 5, y: -5)
                    .contentTransition(.numericText())
            }
            .overlay(alignment: .topLeading) {
                if stack.isPinned {
                    Image(systemName: "pin.fill")
                        .font(.system(size: 9, weight: .bold)).foregroundStyle(.black)
                        .frame(width: 18, height: 18)
                        .background(Circle().fill(Theme.gold))
                        .offset(x: -5, y: -5)
                }
            }

            HStack(spacing: 4) {
                Image(systemName: "square.stack.3d.up.fill").font(.system(size: 9, weight: .bold))
                Text(stack.name).lineLimit(1).truncationMode(.middle)
            }
            .font(.system(size: 11.5, weight: .semibold))
            .foregroundStyle(selected ? Color.black : Color.white.opacity(0.92))
            .padding(.horizontal, 6).padding(.vertical, 1.5)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(selected ? Theme.gold : .clear))
            .frame(width: ShelfGridLayout.tile.width)
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .scaleEffect(dropTarget ? 1.08 : hovered && !selected ? 1.04 : 1)
        .animation(.spring(response: 0.3, dampingFraction: 0.62), value: dropTarget)
        .animation(.spring(response: 0.25, dampingFraction: 0.72), value: hovered)
        .animation(.spring(response: 0.25, dampingFraction: 0.72), value: selected)
        .animation(.spring(response: 0.42, dampingFraction: 0.8), value: members.map(\.id))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Stack \(stack.name)")
        .accessibilityValue("\(members.count) item\(members.count == 1 ? "" : "s")" + (stack.isPinned ? ", Pinned" : ""))
        .accessibilityHint("Return opens the stack")
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }

    /// The fan: front card straight, the ones behind turned out to either side; wider (and
    /// turned further) while a drag rests on the stack or the pointer is on it.
    private var spread: Double { dropTarget ? 1.9 : hovered ? 1.3 : 1 }
    private func angle(_ i: Int, of n: Int) -> Double {
        switch (i, n) {
        case (0, _): return 0
        case (1, 2): return 9 * spread
        case (1, _): return -10 * spread
        default: return 10 * spread
        }
    }
    private func shift(_ i: Int, of n: Int) -> CGFloat {
        switch (i, n) {
        case (0, _): return 0
        case (1, 2): return 8 * spread
        case (1, _): return -9 * spread
        default: return 9 * spread
        }
    }
}

/// One card of a stack's pile: a picture filling it, else the item's icon on a solid card.
struct StackCard: View {
    let item: ShelfItem
    let thumbnail: NSImage?
    let size: CGFloat
    /// 0 = the top card; cards further back are a lighter solid grey so the layers read apart.
    var depth = 0

    private var picture: Bool { item.fileURL.map(ShelfThumbnail.isPicture) ?? false }
    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: 12, style: .continuous) }

    var body: some View {
        ZStack {
            shape.fill(Color(white: 0.13 + 0.05 * Double(depth)))
            if picture, let thumbnail {
                Image(nsImage: thumbnail).resizable().interpolation(.high).aspectRatio(contentMode: .fill)
                    .frame(width: size, height: size).clipShape(shape)
            } else if let thumbnail {
                Image(nsImage: thumbnail).resizable().aspectRatio(contentMode: .fit).padding(9)
            } else {
                Image(systemName: Self.symbol(for: item)).font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(item.kind == .link ? Theme.gold : Theme.secondary)
            }
        }
        .frame(width: size, height: size)
        .clipShape(shape)
        .overlay(shape.strokeBorder(Color.white.opacity(0.22), lineWidth: 0.5))
    }

    static func symbol(for item: ShelfItem) -> String {
        switch item.kind {
        case .file: SidebarIcons.symbol(forFileNamed: item.title, isDir: item.folder)
        case .image: "photo"
        case .link: "link"
        case .text: "text.alignleft"
        }
    }
}

/// Inside a stack, the camera row's left side: a back chevron and the stack's name (click to
/// rename: Return keeps it, Esc cancels).
struct ShelfStackHeader: View {
    @Bindable var model: IslandModel
    let stack: ShelfStack
    let handlers: IslandHandlers
    @FocusState private var focused: Bool
    @State private var backHover = false

    var body: some View {
        HStack(spacing: 8) {
            Button { handlers.shelfLeaveStack() } label: {
                Image(systemName: "chevron.left").font(.system(size: 11, weight: .bold)).foregroundStyle(.white)
                    .frame(width: 26, height: 26)
                    .background(Circle().fill(Color.white.opacity(backHover ? 0.2 : 0.12)))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .onHover { backHover = $0 }
            .help("Back to the Shelf  Esc / ⌘↑")
            .accessibilityLabel("Back to the Shelf")

            if model.stackRenaming, model.liveDrops {
                TextField("Stack name", text: $model.stackNameDraft)
                    .textFieldStyle(.plain)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white)
                    .focused($focused)
                    .onSubmit { handlers.shelfCommitRename(model.stackNameDraft) }
                    .padding(.horizontal, 8).frame(width: 190, height: 26)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.white.opacity(0.10)))
                    .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Theme.gold.opacity(0.8), lineWidth: 1))
                    .onAppear { DispatchQueue.main.async { focused = true } }
                    .onChange(of: focused) { _, f in if !f, model.stackRenaming { handlers.shelfCommitRename(model.stackNameDraft) } }
            } else {
                Button { handlers.shelfBeginRename() } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "square.stack.3d.up.fill").font(.system(size: 10.5, weight: .bold)).foregroundStyle(Theme.gold)
                        Text(stack.name).font(.system(size: 14, weight: .semibold)).foregroundStyle(.white)
                            .lineLimit(1).truncationMode(.middle)
                    }
                    .frame(maxWidth: 220, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Rename")
            }
        }
    }
}

/// Shelf tiles dropped on a tile (I-36). Pure decision, tested.
enum ShelfTileDrop: Equatable {
    /// Onto a stack: the dragged tiles join it.
    case join(stack: UUID, tiles: [UUID])
    /// Onto a loose item: it and the dragged tiles become a new stack.
    case stackWith(item: UUID, tiles: [UUID])
    case refuse

    static func decide(target: UUID, dragged: [UUID], insideStack: Bool,
                       isStack: (UUID) -> Bool, isItem: (UUID) -> Bool) -> ShelfTileDrop {
        let moving = dragged.filter { $0 != target }
        // One level only: inside a stack tiles don't stack; a tile isn't dropped on itself.
        guard !insideStack, !moving.isEmpty, !dragged.contains(target) else { return .refuse }
        if isStack(target) { return .join(stack: target, tiles: moving) }
        if isItem(target) { return .stackWith(item: target, tiles: moving) }
        return .refuse
    }

    /// Does it; returns the stack the tiles are now in (to select it).
    @MainActor @discardableResult
    static func apply(_ d: ShelfTileDrop, shelf: ShelfStore) -> UUID? {
        switch d {
        case .join(let stack, let tiles):
            shelf.addToStack(tiles, stack: stack)
            return stack
        case .stackWith(let item, let tiles):
            return shelf.makeStack(from: [item] + tiles)?.id
        case .refuse:
            return nil
        }
    }
}

// MARK: - Controller

extension IslandController {
    /// The tiles of the Shelf page as it is now (inside a stack: its items).
    var shelfEntryIds: [UUID] { shelf.entryIds(in: model.shelfStack, testOnly: model.shelfTestOnly) }

    /// Click on a stack: the grid animates to its items; the box springs to their size.
    func shelfEnterStack(_ id: UUID) {
        guard shelf.isStack(id), model.shelfStack != id else { return }
        DebugLog.write("shelf: into stack \(shelf.stack(id)?.name ?? "?") (\(shelf.members(of: id).count) items)")
        moveShelfView(to: id, direction: 1)
    }

    /// Back chevron, Esc, ⌘↑: the whole Shelf, the stack you left selected.
    func shelfLeaveStack() {
        guard let sid = model.shelfStack else { return }
        DebugLog.write("shelf: out of the stack")
        moveShelfView(to: nil, direction: -1, select: shelf.isStack(sid) ? [sid] : [])
    }

    private func moveShelfView(to stack: UUID?, direction: CGFloat, select: [UUID] = []) {
        model.stackRenaming = false
        model.shelfStackDirection = direction
        let count = shelf.entryIds(in: stack, testOnly: model.shelfTestOnly).count
        let target = IslandPageLayout.size(.shelf, shelfCount: count, maxHeight: model.maxBoxHeight)
        if model.phase == .open, model.page == .shelf { ensureCanvas(target.height) }
        withAnimation(Self.pageSpring) {
            model.shelfStack = stack
            model.shelfSelection.select(select)
            model.shelfScroll = 0
            model.shelfHover = nil
            model.shelfCount = count
            if model.phase == .open, model.page == .shelf { model.liveSize = target }
        }
    }

    /// ⌘G / Stack: the selection (items and stacks) becomes one stack, selected. Inside a stack
    /// there's nothing to do (one level only).
    func shelfMakeStack() {
        guard model.shelfStack == nil else { return }
        let ids = shelfEntryIds.filter(model.shelfSelection.contains)
        guard !ids.isEmpty else { return }
        var made: ShelfStack?
        withAnimation(.spring(response: 0.42, dampingFraction: 0.78)) {
            made = shelf.makeStack(from: ids)
            if let made { model.shelfSelection.select([made.id]) }
        }
        DebugLog.write("shelf: stacked \(ids.count) tile(s) as \(made?.name ?? "-")")
    }

    /// ⌘⇧G / Unstack: the selected stacks (or the one you're in) come apart; their items stay
    /// selected on the Shelf.
    func shelfUnstack() {
        let targets = model.shelfStack.map { [$0] } ?? shelfEntryIds.filter { model.shelfSelection.contains($0) && shelf.isStack($0) }
        guard !targets.isEmpty else { return }
        if model.shelfStack != nil { moveShelfView(to: nil, direction: -1) }
        let saved = targets.compactMap { sid in shelf.stack(sid).map { ($0, shelf.members(of: sid).map(\.id)) } }
        withAnimation(Theme.spring(0.42, 0.78)) {
            let freed = targets.flatMap { shelf.unstack($0) }
            model.shelfSelection.select(freed)
        }
        DebugLog.write("shelf: unstacked \(targets.count)")
        let store = shelf
        UndoCenter.shared.register(saved.count == 1 ? "Unstacked \(saved[0].0.name)" : "Unstacked \(saved.count) stacks", scope: "shelf") { [weak self] in
            withAnimation(Theme.spring(0.42, 0.78)) {
                for (s, ids) in saved { store.restoreStack(s, members: ids) }
                self?.model.shelfSelection.select(saved.map(\.0.id))
            }
        }
    }

    /// Inside a stack: the selected items go back on the Shelf, loose.
    func shelfMoveOutOfStack() {
        guard let sid = model.shelfStack else { return }
        let ids = shelf.members(of: sid).map(\.id).filter(model.shelfSelection.contains)
        guard !ids.isEmpty, let stack = shelf.stack(sid) else { return }
        withAnimation(Theme.spring(0.42, 0.8)) {
            shelf.takeOutOfStack(ids)
            model.shelfSelection.clear()
        }
        DebugLog.write("shelf: \(ids.count) moved out of the stack")
        let store = shelf
        UndoCenter.shared.register("Moved \(ids.count) out of \(stack.name)", scope: "shelf") {
            withAnimation(Theme.spring(0.42, 0.8)) { _ = store.restoreStack(stack, members: ids) }
        }
        if !shelf.isStack(sid) { moveShelfView(to: nil, direction: -1, select: ids) }
    }

    func shelfBeginRename() {
        guard let sid = model.shelfStack, let s = shelf.stack(sid) else { return }
        model.stackNameDraft = s.name
        withAnimation(Theme.quick) { model.stackRenaming = true }
        panel.makeKey()
    }

    /// Return / focus lost: keep the name (a blank one is refused); nil = Esc, cancel.
    func shelfCommitRename(_ name: String?) {
        guard model.stackRenaming else { return }
        if let name, let sid = model.shelfStack {
            if shelf.renameStack(sid, to: name) { DebugLog.write("shelf: stack renamed") }
        }
        withAnimation(Theme.quick) { model.stackRenaming = false }
        // The keyboard back to the island (the field had it).
        panel.makeFirstResponder(nil)
    }

    /// Shelf tiles dropped on a tile (I-36): onto a stack they join it; onto a loose tile, the
    /// two (or more) become a new stack in its place.
    func shelfStackDrop(onto target: UUID, dragged: [UUID]) -> Bool {
        let decision = ShelfTileDrop.decide(target: target, dragged: dragged, insideStack: model.shelfStack != nil,
                                            isStack: shelf.isStack, isItem: { [shelf] in shelf.item($0) != nil })
        DebugLog.write("shelf: \(dragged.count) tile(s) dropped on a tile → \(decision)")
        return withAnimation(.spring(response: 0.45, dampingFraction: 0.72)) {
            ShelfTileDrop.apply(decision, shelf: shelf).map { model.shelfSelection.select([$0]); return true } ?? false
        }
    }

    /// Files from anywhere dropped on a stack tile: added to that stack (an item already on the
    /// Shelf moves into it: duplicate-proof, I-29).
    func shelfDropIntoStack(_ pb: NSPasteboard, stack sid: UUID) -> Bool {
        let quick = DropPayload.from(pb)
        guard !(quick.isEmpty && quick.kinds.isEmpty), shelf.isStack(sid) else { return false }
        features.droppedThisDrag = true
        Task { [weak self] in
            let payload = await DropPayload.resolve(pb)
            guard let self, !payload.isEmpty else { return }
            let added = withAnimation(.spring(response: 0.42, dampingFraction: 0.72)) { self.shelf.add(payload, stack: sid) }
            DebugLog.write("shelf: \(added.count) dropped into a stack")
            self.model.shelfSelection.select([sid])
        }
        return true
    }

    /// The Shelf's selection as items: a selected stack stands for all its items.
    var selectedShelfItemIds: [UUID] { shelf.expand(shelfEntryIds.filter(model.shelfSelection.contains)) }

    /// Items changed: inside a stack that went away (emptied, unstacked elsewhere), go back out.
    func shelfStackCheck() {
        if let sid = model.shelfStack, !shelf.isStack(sid) {
            model.shelfStack = nil
            model.stackRenaming = false
        }
    }
}
