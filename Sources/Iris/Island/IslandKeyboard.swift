import AppKit
import Observation
import SwiftUI

// Keyboard everywhere (DECISIONS I-103). The rules, one place:
//   - ⌃Tab / ⌃⇧Tab and ⌘1…⌘3 switch pages on every page.
//   - ←/→ switch pages only where they have no meaning inside the page: Clipboard (a
//     vertical list; search empty). On the grids (Shelf, Tools) the arrows move through
//     the grid and stop at its edges.
//   - Return = the focused thing's main action (open, run, send), Space = preview (Quick
//     Look on the Shelf) or the same as Return elsewhere, ⌘⌫ = remove/delete, ⌘Z = undo
//     (UndoCenter, any page).

/// Moves a keyboard cursor through a grid laid out row by row. Pure: tested.
enum GridNav {
    enum Move: Equatable { case left, right, up, down, home, end }

    /// `rows`: how many items each row holds (row-major, flat indices). nil `index` = nothing
    /// focused yet: any move lands on the first item.
    static func move(_ index: Int?, _ m: Move, rows: [Int]) -> Int? {
        let count = rows.reduce(0, +)
        guard count > 0 else { return nil }
        guard let index, index >= 0, index < count else { return m == .end ? count - 1 : 0 }
        let (r, c) = position(index, rows: rows)
        switch m {
        case .left: return max(0, index - 1)
        case .right: return min(count - 1, index + 1)
        case .home: return 0
        case .end: return count - 1
        case .up:
            guard r > 0 else { return index }
            return start(r - 1, rows: rows) + min(c, rows[r - 1] - 1)
        case .down:
            guard r + 1 < rows.count, rows[r + 1] > 0 else { return index }
            return start(r + 1, rows: rows) + min(c, rows[r + 1] - 1)
        }
    }

    /// A uniform grid: `count` items, `columns` per row.
    static func rows(count: Int, columns: Int) -> [Int] {
        guard count > 0, columns > 0 else { return [] }
        return stride(from: 0, to: count, by: columns).map { min(columns, count - $0) }
    }

    static func move(for keyCode: UInt16) -> Move? {
        switch keyCode {
        case 123: .left
        case 124: .right
        case 126: .up
        case 125: .down
        case 115: .home
        case 119: .end
        default: nil
        }
    }

    private static func start(_ row: Int, rows: [Int]) -> Int { rows.prefix(row).reduce(0, +) }

    private static func position(_ i: Int, rows: [Int]) -> (Int, Int) {
        var left = i
        for (r, n) in rows.enumerated() {
            if left < n { return (r, left) }
            left -= n
        }
        return (rows.count - 1, max(0, (rows.last ?? 1) - 1))
    }
}

/// Which pages use ←/→ for themselves (I-103). Pure: tested.
@MainActor
enum PageKeys {
    static func arrowsSwitchPages(_ page: IslandPage) -> Bool {
        switch page {
        case .shelf, .tools: false
        case .clipboard: true
        }
    }

    /// ⌃Tab (+1) / ⌃⇧Tab (-1) through the tabs shown.
    static func cycle(from page: IslandPage, _ step: Int) -> IslandPage {
        let tabs = IslandPage.tabs
        let i = tabs.firstIndex(of: page) ?? 0
        return tabs[(i + step + tabs.count) % tabs.count]
    }
}

extension IslandController {
    /// Keys every page shares, then the page's own grid. True = handled.
    func handleSharedKeys(_ e: NSEvent, mods: NSEvent.ModifierFlags, editing: Bool) -> Bool {
        // ⌃Tab / ⌃⇧Tab: the next / previous page, even while typing.
        if e.keyCode == 48, mods.contains(.control) {
            switchPage(PageKeys.cycle(from: model.page, mods.contains(.shift) ? -1 : 1))
            return true
        }
        // ⌘Z: the newest undoable thing (the Clipboard page's own delete undo goes through it too).
        if mods == .command, e.charactersIgnoringModifiers?.lowercased() == "z", !editing {
            if UndoCenter.shared.undoLatest() { return true }
        }
        return false
    }

    // MARK: Shelf grid

    /// ←/→/↑/↓ move the selection through the Shelf (inside a stack: its items); ⇧ extends.
    func shelfArrow(_ move: GridNav.Move, extend: Bool) {
        let ids = shelfEntryIds
        guard !ids.isEmpty else { return }
        let layout = ShelfGridLayout(count: ids.count, maxGridHeight: model.maxBoxHeight - IslandPageLayout.shelfChrome)
        let rows = GridNav.rows(count: ids.count, columns: layout.columns)
        let current = model.shelfSelection.anchor.flatMap { ids.firstIndex(of: $0) }
            ?? ids.lastIndex(where: model.shelfSelection.contains)
        guard let next = GridNav.move(current, move, rows: rows) else { return }
        let id = ids[next]
        withAnimation(Theme.quick) {
            if extend { model.shelfSelection.click(id, order: ids, shift: true) } else { model.shelfSelection.select([id]) }
        }
        // Keep the cursor's row on screen.
        let f = layout.frame(next)
        if f.minY < model.shelfScroll { model.shelfScroll = f.minY }
        else if f.maxY > model.shelfScroll + layout.visibleHeight { model.shelfScroll = min(layout.maxScroll, f.maxY - layout.visibleHeight) }
        if let item = shelf.item(id) { IrisA11y.announce(item.title) } else if let s = shelf.stack(id) { IrisA11y.announce("Stack \(s.name)") }
    }
}
