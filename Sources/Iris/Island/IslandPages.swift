import AppKit
import SwiftUI

// The expanded island (island v2, DECISIONS I-16): pages you click through with a
// tab bar at the bottom. Work edition: Shelf (the default, I-21) · Tools · Clipboard.
// Icon-only tabs (I-31). No to-dos.

enum IslandPage: String, CaseIterable, Identifiable, Sendable {
    case shelf, tools, clipboard
    /// The tab order (⌘1…⌘3, ←/→).
    static let allCases: [IslandPage] = [.shelf, .tools, .clipboard]
    var id: String { rawValue }

    /// The tabs shown.
    @MainActor static var tabs: [IslandPage] { allCases }

    var title: String {
        switch self {
        case .shelf: "Shelf"
        case .tools: "Tools"
        case .clipboard: "Clipboard"
        }
    }

    var symbol: String {
        switch self {
        case .shelf: "tray.full.fill"
        case .tools: "wand.and.stars"
        case .clipboard: "list.clipboard.fill"
        }
    }

    var index: Int { Self.allCases.firstIndex(of: self) ?? Self.allCases.count }

    /// ⌘1…⌘3, shown in the tab's tooltip.
    var shortcut: String { "⌘\(index + 1)" }

    /// ←/→ (wraps around, like a carousel).
    func neighbor(_ step: Int) -> IslandPage {
        let all = Self.allCases
        return all[(index + step + all.count) % all.count]
    }

    /// ⌘1…⌘3.
    static func forDigit(_ d: Int) -> IslandPage? {
        (1...allCases.count).contains(d) ? allCases[d - 1] : nil
    }
}

/// Every page's box size (the morph springs between them). Pure: tested.
enum IslandPageLayout {
    /// The camera row (centered on the system pill) plus a gap under it.
    static let header: CGFloat = 52
    /// The tab bar (52) and the space around it.
    static let tabBar: CGFloat = 52
    static let footer: CGFloat = tabBar + 12 + 12
    static let toolsSize = ToolsPageLayout.size
    static let clipboardSize = CGSize(width: 800, height: 560) // clipboard 2: pinboards row + stack strip
    static let emptyShelfSize = CGSize(width: 600, height: 352)
    /// Above the grid: the camera row; below it: the selection bar + the tab bar.
    static let shelfChrome: CGFloat = header + 4 + 12 + 36 + footer

    /// `maxHeight`: the tallest the island may get (70 % of the screen).
    static func size(_ page: IslandPage, shelfCount: Int, maxHeight: CGFloat) -> CGSize {
        switch page {
        case .tools: return toolsSize
        case .clipboard: return clipboardSize
        case .shelf:
            guard shelfCount > 0 else { return emptyShelfSize }
            let grid = ShelfGridLayout(count: shelfCount, maxGridHeight: maxHeight - shelfChrome)
            return CGSize(width: max(emptyShelfSize.width, grid.width + 2 * ShelfGridLayout.inset),
                          height: shelfChrome + grid.visibleHeight)
        }
    }
}

/// The Shelf page's grid: fixed cells, so the AppKit layer on top (selection,
/// marquee, drag out) and the SwiftUI tiles under it agree on every position.
/// Grows wider (4 → 6 columns) and then taller as the Shelf fills; past
/// `maxGridHeight` it scrolls.
struct ShelfGridLayout: Equatable {
    static let tile = CGSize(width: 112, height: 132)
    static let thumb: CGFloat = 92
    static let spacing: CGFloat = 12
    static let inset: CGFloat = 24
    static let maxColumns = 6
    static let minColumns = 4

    let count: Int
    let columns: Int
    let rows: Int
    let visibleRows: Int

    init(count: Int, maxGridHeight: CGFloat) {
        self.count = max(0, count)
        columns = min(Self.maxColumns, max(Self.minColumns, count))
        rows = count == 0 ? 0 : (count + columns - 1) / columns
        let fit = Int((max(maxGridHeight, Self.tile.height) + Self.spacing) / (Self.tile.height + Self.spacing))
        visibleRows = max(1, min(rows, fit))
    }

    var width: CGFloat { CGFloat(columns) * Self.tile.width + CGFloat(columns - 1) * Self.spacing }
    var visibleHeight: CGFloat { height(rows: visibleRows) }
    var contentHeight: CGFloat { height(rows: rows) }
    var scrolls: Bool { rows > visibleRows }
    var maxScroll: CGFloat { max(0, contentHeight - visibleHeight) }

    private func height(rows: Int) -> CGFloat {
        rows == 0 ? 0 : CGFloat(rows) * Self.tile.height + CGFloat(rows - 1) * Self.spacing
    }

    /// The cell of item `i`, in grid content coordinates (top-left origin).
    func frame(_ i: Int) -> CGRect {
        let col = i % columns, row = i / columns
        return CGRect(x: CGFloat(col) * (Self.tile.width + Self.spacing),
                      y: CGFloat(row) * (Self.tile.height + Self.spacing),
                      width: Self.tile.width, height: Self.tile.height)
    }

    /// The item under a point (content coordinates); the gaps belong to no one.
    func index(at p: CGPoint) -> Int? {
        guard p.x >= 0, p.y >= 0 else { return nil }
        let col = Int(p.x / (Self.tile.width + Self.spacing)), row = Int(p.y / (Self.tile.height + Self.spacing))
        guard col < columns else { return nil }
        let i = row * columns + col
        guard i < count, frame(i).contains(p) else { return nil }
        return i
    }

    /// Items whose cell touches `rect` (marquee selection).
    func indices(in rect: CGRect) -> [Int] {
        (0..<count).filter { frame($0).intersects(rect) }
    }
}

/// The Shelf page's selection, Finder rules: click selects one, ⌘-click toggles,
/// ⇧-click extends from the anchor, a marquee selects what it touches (⌘/⇧ add to
/// what was selected). Pure: tested.
struct ShelfSelection: Equatable {
    private(set) var selected: Set<UUID> = []
    private(set) var anchor: UUID?

    var isEmpty: Bool { selected.isEmpty }
    var count: Int { selected.count }
    func contains(_ id: UUID) -> Bool { selected.contains(id) }

    mutating func click(_ id: UUID, order: [UUID], command: Bool = false, shift: Bool = false) {
        if shift, let a = anchor, let i = order.firstIndex(of: a), let j = order.firstIndex(of: id) {
            let range = Set(order[min(i, j)...max(i, j)])
            selected = command ? selected.union(range) : range
            return
        }
        if command {
            if selected.contains(id) { selected.remove(id) } else { selected.insert(id) }
        } else {
            selected = [id]
        }
        anchor = id
    }

    /// A marquee touching `ids`; `base` is what was selected when it started (kept when additive).
    mutating func marquee(_ ids: [UUID], base: Set<UUID>, additive: Bool) {
        selected = additive ? base.union(ids) : Set(ids)
        if let first = ids.first { anchor = first }
    }

    mutating func select(_ ids: [UUID]) {
        selected = Set(ids)
        anchor = ids.first
    }

    mutating func selectAll(_ order: [UUID]) { select(order) }
    mutating func clear() { selected = []; anchor = nil }

    /// Forget items that left the Shelf.
    mutating func prune(_ existing: [UUID]) {
        let keep = Set(existing)
        selected.formIntersection(keep)
        if let a = anchor, !keep.contains(a) { anchor = nil }
    }

    /// What a drag that starts on `id` carries: the whole selection (in Shelf order)
    /// when `id` is part of it, else just `id`.
    func dragged(from id: UUID, order: [UUID]) -> [UUID] {
        selected.contains(id) ? order.filter(selected.contains) : [id]
    }
}

// MARK: - Tab bar

/// The bottom tab bar: one icon per page, no labels (owner, 2026-12-07); the name and
/// shortcut are the tooltip and the accessibility label. A selection capsule slides
/// between them (matchedGeometryEffect), hover states, a count on Shelf. While a
/// drag is on, resting on a tab opens that page (spring-loaded) and dropping on
/// it hands the drop to that page.
struct IslandTabBar: View {
    let model: IslandModel
    let handlers: IslandHandlers
    let shelfCount: Int
    @Namespace private var ns
    @State private var hovered: IslandPage?

    static let tabWidth: CGFloat = 60
    static let tabHeight: CGFloat = 44

    var body: some View {
        HStack(spacing: 4) {
            ForEach(IslandPage.tabs) { page in tab(page) }
        }
        .padding(4)
        .background(Capsule(style: .continuous).fill(Color.white.opacity(0.055)))
        .overlay(Capsule(style: .continuous).strokeBorder(Color.white.opacity(0.08), lineWidth: 0.5))
    }

    private func tab(_ page: IslandPage) -> some View {
        let selected = model.page == page
        let dragOver = model.tabDragHover == page
        let lit = selected || hovered == page || dragOver
        return Button { handlers.selectPage(page) } label: {
            ZStack(alignment: .topTrailing) {
                Image(systemName: page.symbol).font(.system(size: 16, weight: .semibold))
                    .frame(width: 30, height: 22)
                if page == .shelf, shelfCount > 0 {
                    Text(shelfCount > 99 ? "99+" : "\(shelfCount)")
                        .font(.system(size: 9, weight: .bold, design: .rounded).monospacedDigit())
                        .foregroundStyle(.black)
                        .padding(.horizontal, 4).frame(minWidth: 15, minHeight: 15)
                        .background(Capsule().fill(Theme.gold))
                        .offset(x: 10, y: -6)
                        .contentTransition(.numericText())
                }
            }
            .foregroundStyle(lit ? Color.white : Theme.tertiary)
            .frame(width: Self.tabWidth, height: Self.tabHeight)
            .background {
                if selected {
                    Capsule(style: .continuous).fill(Color.white.opacity(0.14))
                        .overlay(Capsule(style: .continuous).strokeBorder(Color.white.opacity(0.10), lineWidth: 0.5))
                        .matchedGeometryEffect(id: "tab-capsule", in: ns)
                } else if dragOver {
                    Capsule(style: .continuous).strokeBorder(Theme.gold.opacity(0.8), lineWidth: 1)
                } else if hovered == page {
                    Capsule(style: .continuous).fill(Color.white.opacity(0.05))
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { h in withAnimation(Theme.quick) { hovered = h ? page : (hovered == page ? nil : hovered) } }
        .overlay {
            // Only during a drag (a click must reach the button otherwise).
            if model.dragActive, model.liveDrops {
                DropCatcher(accepts: page != .clipboard, onHover: { handlers.tabDragHover(page, $0) },
                            onDrop: { handlers.tabDrop(page, $0) })
            }
        }
        .help("\(page.title)  \(page.shortcut)")
        .accessibilityLabel(page.title)
        .accessibilityValue(page == .shelf && shelfCount > 0 ? "\(shelfCount) items" : "")
        .accessibilityHint("Shows the \(page.title) page (\(page.shortcut), or Control Tab)")
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }
}

/// A page sliding in from the side it lives on (and the old one out the other
/// way), like a card carousel.
struct PageSlide: ViewModifier {
    let offset: CGFloat
    let progress: CGFloat
    func body(content: Content) -> some View {
        content
            .offset(x: offset * (1 - progress))
            .opacity(progress)
            // No blur: blurring two whole pages at once dropped a frame mid-switch
            // (60 fps recording, 2026-12-06); offset + fade alone stay smooth.
    }
}

extension AnyTransition {
    /// `direction` +1: the new page comes from the right (it's further along the tabs).
    /// Reduce Motion: a plain cross-fade (no slide, no spring).
    static func islandPage(direction: CGFloat) -> AnyTransition {
        if IrisA11y.reduceMotion { return .opacity.animation(.easeInOut(duration: 0.16)) }
        return .asymmetric(
            insertion: .modifier(active: PageSlide(offset: 56 * direction, progress: 0),
                                 identity: PageSlide(offset: 56 * direction, progress: 1))
                .animation(.spring(response: 0.42, dampingFraction: 0.86).delay(0.05)),
            removal: .modifier(active: PageSlide(offset: -56 * direction, progress: 0),
                               identity: PageSlide(offset: -56 * direction, progress: 1))
                .animation(.easeIn(duration: 0.15)))
    }
}

// MARK: - Undo capsule

/// The compact "Undo" capsule (I-101): for 5 s after anything destructive, on the island's
/// pages (bottom left, beside the tabs) and at the bottom of the sidebar. Flat: a dark capsule,
/// gold "Undo". ⌘Z does the same.
struct UndoCapsule: View {
    var center = UndoCenter.shared
    /// Scopes another view on screen already offers (the Shelf's own bar).
    var hiding: Set<String> = []
    var onGlass = false
    /// Only "Undo ⌘Z" (the island, where the tabs leave little room); the title is the tooltip.
    var compact = false

    var body: some View {
        Group {
            if let e = center.capsule, !hiding.contains(e.scope) {
                HStack(spacing: 8) {
                    if compact {
                        Image(systemName: "arrow.uturn.backward").font(.system(size: 10.5, weight: .bold)).foregroundStyle(Theme.secondary)
                    } else {
                        Text(e.title).font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.secondary)
                            .lineLimit(1).truncationMode(.middle)
                    }
                    Button { center.undo(e.id) } label: {
                        HStack(spacing: 4) {
                            Text("Undo").font(.system(size: 12, weight: .semibold))
                            Text("⌘Z").font(.system(size: 10, weight: .semibold, design: .rounded)).opacity(0.6)
                        }
                        .foregroundStyle(Theme.gold)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Undo \(e.title)")
                }
                .padding(.horizontal, 12).frame(height: 30)
                .background(Capsule(style: .continuous).fill(onGlass ? Theme.Glass.fillStrong : Color(white: 0.11)))
                .overlay(Capsule(style: .continuous).strokeBorder(Theme.hairline, lineWidth: 0.5))
                .help(e.title)
                .transition(.opacity)
                .id(e.id)
            } else if let t = center.undoneTitle, !compact {
                Text(t).font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.secondary)
                    .lineLimit(1)
                    .padding(.horizontal, 12).frame(height: 30)
                    .background(Capsule(style: .continuous).fill(onGlass ? Theme.Glass.fillStrong : Color(white: 0.11)))
                    .transition(.opacity)
            }
        }
        .animation(Theme.quick, value: center.capsule?.id)
        .animation(Theme.quick, value: center.undoneTitle)
    }
}
