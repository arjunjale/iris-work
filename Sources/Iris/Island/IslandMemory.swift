import Foundation

/// Where the open island was when it closed (owner, 2026-12-07: "remembers where we were for
/// 1 minute"; I-40): the page, the stack you were in, the Shelf's scroll and selection, the
/// Clipboard page's search and selected clip, the Tools subject and chosen tool. Reopened (click, ⌥Space, the top strip) within `IslandPrefs.rememberSeconds` it comes
/// back as it was; after that it opens fresh on the Shelf. Explicit opens (a page from a hook,
/// the droplet coming home, "Show on Shelf") go where they're sent.
struct IslandRecall: Equatable {
    var page: IslandPage
    var stack: UUID?
    var scroll: CGFloat
    var selection: ShelfSelection
    var clipQuery: String
    var clipFilter: ClipFilter
    var clipSelection: ShelfSelection
    var clipCursor: UUID?
    var toolsSubject: ToolsSubject
    var toolId: String?
    var toolQuery: String
    var at: Date

    @MainActor
    static func capture(_ m: IslandModel, toolId: String?, toolQuery: String, at: Date = .now) -> IslandRecall {
        IslandRecall(page: m.page, stack: m.shelfStack, scroll: m.shelfScroll, selection: m.shelfSelection,
                     clipQuery: m.clipQuery, clipFilter: m.clipFilter, clipSelection: m.clipSelection, clipCursor: m.clipCursor,
                     toolsSubject: m.toolsSubject, toolId: toolId, toolQuery: toolQuery, at: at)
    }

    /// The recall still in its window (nil: none, expired, or remembering is off). Pure: tested.
    static func valid(_ r: IslandRecall?, now: Date, window: TimeInterval) -> IslandRecall? {
        guard let r, window > 0 else { return nil }
        let age = now.timeIntervalSince(r.at)
        return age >= 0 && age <= window ? r : nil
    }

    /// Puts it back on the model. Stacks that are gone, and tiles / Shelf items that left, are
    /// dropped. Returns the page.
    @MainActor
    func restore(into m: IslandModel, isStack: (UUID) -> Bool, entries: (UUID?) -> [UUID], isItem: (UUID) -> Bool) -> IslandPage {
        let stack = self.stack.flatMap { isStack($0) ? $0 : nil }
        m.shelfStack = stack
        var sel = selection
        sel.prune(entries(stack))
        m.shelfSelection = sel
        m.shelfScroll = stack == self.stack ? scroll : 0
        m.clipQuery = clipQuery
        m.clipFilter = clipFilter
        m.clipSelection = clipSelection
        m.clipCursor = clipCursor
        var subject = toolsSubject
        if subject.dropped == nil { subject.shelfIds = subject.shelfIds.filter(isItem) }
        m.toolsSubject = subject
        return page
    }

    /// Fresh: the Shelf, at the top, nothing selected, no search, no subject.
    @MainActor
    static func reset(_ m: IslandModel) {
        m.shelfStack = nil
        m.shelfSelection.clear()
        m.shelfScroll = 0
        m.stackRenaming = false
        m.clipQuery = ""
        m.clipFilter = .all
        m.toolsSubject = ToolsSubject()
    }
}

extension IslandController {
    func captureRecall() {
        features.recall = IslandRecall.capture(model, toolId: ToolsUI.shared.selectedId, toolQuery: ToolsUI.shared.query)
    }

    /// What a plain open shows: where it was (within the window), else fresh on the Shelf.
    func resumePage(now: Date = .now) -> (page: IslandPage, restored: Bool) {
        if let r = IslandRecall.valid(features.recall, now: now, window: IslandPrefs.shared.rememberSeconds) {
            let page = r.restore(into: model, isStack: shelf.isStack, entries: { [shelf, model] in shelf.entryIds(in: $0, testOnly: model.shelfTestOnly) },
                                 isItem: { [shelf] in shelf.item($0) != nil })
            ToolsUI.shared.selectedId = r.toolId
            ToolsUI.shared.query = r.toolQuery
            DebugLog.write("remember: back on \(page.rawValue) (closed \(Int(now.timeIntervalSince(r.at))) s ago)")
            if page == .clipboard { DispatchQueue.main.async { [weak self] in self?.clipRefreshSelection() } }
            return (page, true)
        }
        if features.recall != nil { DebugLog.write("remember: expired, fresh on the Shelf") }
        features.recall = nil
        IslandRecall.reset(model)
        ToolsUI.shared.selectedId = nil
        ToolsUI.shared.query = ""
        return (LivePrefs.defaultPage(), false) // Settings › Island › Opens on
    }
}
