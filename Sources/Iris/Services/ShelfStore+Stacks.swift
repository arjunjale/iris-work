import Foundation
import UniformTypeIdentifiers

/// A named pile of Shelf items (owner, 2026-12-07: "stacks for shelf would be awesome"; I-36).
/// Items point at it through `ShelfItem.stackId`; one level only (no stacks in stacks).
struct ShelfStack: Identifiable, Hashable, Sendable, Codable {
    let id: UUID
    var name: String
    var createdAt: Date
    /// Pinned stacks sort first, like pinned items.
    var pinnedAt: Date? = nil
    var isPinned: Bool { pinnedAt != nil }
}

/// One tile on the Shelf page: a loose item, or a stack with its items (newest first).
enum ShelfEntry: Identifiable, Hashable {
    case item(ShelfItem)
    case stack(ShelfStack, [ShelfItem])

    var id: UUID {
        switch self {
        case .item(let i): i.id
        case .stack(let s, _): s.id
        }
    }
    var isStack: Bool { if case .stack = self { true } else { false } }
    var stack: ShelfStack? { if case .stack(let s, _) = self { s } else { nil } }
    var title: String {
        switch self {
        case .item(let i): i.title
        case .stack(let s, _): s.name
        }
    }
    /// The items it stands for: itself, or every item in the stack.
    var items: [ShelfItem] {
        switch self {
        case .item(let i): [i]
        case .stack(_, let m): m
        }
    }
    var pinnedAt: Date? {
        switch self {
        case .item(let i): i.pinnedAt
        case .stack(let s, _): s.pinnedAt
        }
    }
}

extension ShelfStore {
    func stack(_ id: UUID) -> ShelfStack? { stacks.first { $0.id == id } }
    func isStack(_ id: UUID) -> Bool { stacks.contains { $0.id == id } }

    /// A stack's items, in Shelf order (pinned first, then newest first).
    func members(of stack: UUID) -> [ShelfItem] { items.filter { $0.stackId == stack } }

    /// The tiles of the Shelf page: at the top (`stack` nil) loose items and one tile per stack,
    /// a stack where its newest item would be; pinned items and pinned stacks first (most recently
    /// pinned first). Inside a stack: its items.
    func entries(in stack: UUID? = nil) -> [ShelfEntry] {
        if let stack { return members(of: stack).map(ShelfEntry.item) }
        var out: [ShelfEntry] = []
        var seen: Set<UUID> = []
        let byId = Dictionary(uniqueKeysWithValues: stacks.map { ($0.id, $0) })
        for item in items {
            guard let sid = item.stackId, let s = byId[sid] else { out.append(.item(item)); continue }
            guard seen.insert(sid).inserted else { continue }
            out.append(.stack(s, members(of: sid)))
        }
        // Stable: pinned (newest pin first), then the walk order.
        let pinned = out.enumerated().filter { $0.element.pinnedAt != nil }
            .sorted { a, b in a.element.pinnedAt! != b.element.pinnedAt! ? a.element.pinnedAt! > b.element.pinnedAt! : a.offset < b.offset }
            .map(\.element)
        return pinned + out.filter { $0.pinnedAt == nil }
    }

    func entryIds(in stack: UUID? = nil, testOnly: Bool = false) -> [UUID] { entries(in: stack, testOnly: testOnly).map(\.id) }

    /// `testOnly` (iris-ctl island-shelf-testonly): only tiles made of `iris-test-*` items, so
    /// captures never show the owner's Shelf.
    func entries(in stack: UUID?, testOnly: Bool) -> [ShelfEntry] {
        let all = entries(in: stack)
        guard testOnly else { return all }
        return all.filter { e in e.items.allSatisfy { $0.title.hasPrefix("iris-test-") } }
    }

    /// Item ids for a mix of item and stack ids (a stack stands for all its items), in the
    /// order given, each once.
    func expand(_ ids: [UUID]) -> [UUID] {
        var out: [UUID] = []
        var seen: Set<UUID> = []
        for id in ids {
            let these = isStack(id) ? members(of: id).map(\.id) : (item(id) != nil ? [id] : [])
            for i in these where seen.insert(i).inserted { out.append(i) }
        }
        return out
    }

    /// ⌘G, or a tile dropped on a loose tile: one new stack of every item in `ids` (stacks among
    /// them are merged in and go away). Nil when there's nothing to stack.
    @discardableResult
    func makeStack(from ids: [UUID], name: String? = nil, now: Date = .now) -> ShelfStack? {
        let itemIds = expand(ids)
        guard !itemIds.isEmpty else { return nil }
        let picked = itemIds.compactMap { item($0) }
        let merged = ids.compactMap { stack($0) }
        let others = stacks.filter { s in !merged.contains { $0.id == s.id } }.map(\.name)
        let title = Self.cleanName(name) ?? Self.defaultStackName(for: picked, taken: others)
        let s = ShelfStack(id: UUID(), name: title, createdAt: now, pinnedAt: merged.compactMap(\.pinnedAt).max())
        stacks.append(s)
        let set = Set(itemIds)
        setStack(s.id) { set.contains($0.id) }
        dropEmptyStacks()
        save()
        return s
    }

    /// Dropped on a stack (tiles from the Shelf, or ⌘G into an open stack): those items join
    /// it; stacks among them are merged in.
    func addToStack(_ ids: [UUID], stack sid: UUID) {
        guard isStack(sid) else { return }
        let set = Set(expand(ids.filter { $0 != sid }))
        guard !set.isEmpty else { return }
        setStack(sid) { set.contains($0.id) }
        dropEmptyStacks()
        save()
    }

    /// Unstack: its items go back on the Shelf, loose. Returns them.
    @discardableResult
    func unstack(_ sid: UUID) -> [UUID] {
        guard isStack(sid) else { return [] }
        let ids = setStack(nil) { $0.stackId == sid }
        stacks.removeAll { $0.id == sid }
        save()
        return ids
    }

    /// Undo of an unstack / "move out" (I-101): the stack comes back with its id, name and pin
    /// (or, still there, takes the items back). False when none of the items is left.
    @discardableResult
    func restoreStack(_ s: ShelfStack, members ids: [UUID]) -> Bool {
        let set = Set(ids.filter { item($0) != nil })
        guard !set.isEmpty else { return false }
        if !isStack(s.id) { stacks.append(s) }
        setStack(s.id) { set.contains($0.id) }
        dropEmptyStacks()
        save()
        return true
    }

    /// "Move out of the stack": these items go back on the Shelf, loose.
    func takeOutOfStack(_ ids: [UUID]) {
        let set = Set(ids)
        guard !setStack(nil, where: { set.contains($0.id) }).isEmpty else { return }
        dropEmptyStacks()
        save()
    }

    /// Renames a stack; a blank name is refused (false).
    @discardableResult
    func renameStack(_ sid: UUID, to name: String) -> Bool {
        guard let clean = Self.cleanName(name), let i = stacks.firstIndex(where: { $0.id == sid }) else { return false }
        guard stacks[i].name != clean else { return true }
        stacks[i].name = clean
        save()
        return true
    }

    func setStackPinned(_ sid: UUID, _ pinned: Bool) {
        guard let i = stacks.firstIndex(where: { $0.id == sid }), stacks[i].isPinned != pinned else { return }
        stacks[i].pinnedAt = pinned ? .now : nil
        save()
    }

    /// Stacks with no items left go away (an item removed, moved out, or merged elsewhere).
    func dropEmptyStacks() {
        let used = Set(items.compactMap(\.stackId))
        stacks.removeAll { !used.contains($0.id) }
    }

    /// After loading: items pointing at a stack that isn't in the index become loose; empty or
    /// duplicate stacks are dropped; blank names get a default.
    func sanitizeStacks() {
        var seen: Set<UUID> = []
        stacks = stacks.filter { seen.insert($0.id).inserted }
        for i in stacks.indices where Self.cleanName(stacks[i].name) == nil { stacks[i].name = "Stack" }
        setStack(nil) { $0.stackId.map { !seen.contains($0) } == true }
        dropEmptyStacks()
    }

    nonisolated static func cleanName(_ name: String?) -> String? {
        guard let t = name?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
        return String(t.prefix(60))
    }

    /// "Images", "PDFs", "Videos", "Links", "Notes" when they're all one kind, else "Stack";
    /// numbered when that name is taken ("Images 2").
    nonisolated static func defaultStackName(for items: [ShelfItem], taken: [String]) -> String {
        func kind(_ i: ShelfItem) -> String {
            switch i.kind {
            case .link: return "Links"
            case .text: return "Notes"
            case .image: return "Images"
            case .file:
                if i.folder { return "Folders" }
                let t = UTType(filenameExtension: (i.title as NSString).pathExtension.lowercased())
                if t?.conforms(to: .pdf) == true { return "PDFs" }
                if t?.conforms(to: .movie) == true { return "Videos" }
                if t?.conforms(to: .audio) == true { return "Audio" }
                if t?.conforms(to: .image) == true { return "Images" }
                return "Stack"
            }
        }
        let kinds = Set(items.map(kind))
        let base = kinds.count == 1 ? kinds.first! : "Stack"
        let lower = Set(taken.map { $0.lowercased() })
        guard lower.contains(base.lowercased()) else { return base }
        var n = 2
        while lower.contains("\(base) \(n)".lowercased()) { n += 1 }
        return "\(base) \(n)"
    }
}
