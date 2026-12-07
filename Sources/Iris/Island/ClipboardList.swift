import AppKit
import SwiftUI

/// The Clipboard page's list (B-25 / I-127): fixed 46 pt rows drawn only where they show, our
/// own scroll offset, and an AppKit layer on top for clicks, hover, the wheel, the context
/// menu and dragging clips out (into other apps, or onto a pinboard chip) — like the Shelf's grid.
/// A `ScrollView` + `LazyVStack` cost 30–60 ms to build during the opening spring.
enum ClipListLayout {
    static let row: CGFloat = 46
    static let pitch: CGFloat = 48

    static func contentHeight(_ count: Int) -> CGFloat { count == 0 ? 0 : CGFloat(count) * pitch - (pitch - row) }

    static func maxScroll(count: Int, height: CGFloat) -> CGFloat { max(0, contentHeight(count) - height) }

    /// The rows that show at `scroll` (one extra each side).
    static func visibleRange(count: Int, scroll: CGFloat, height: CGFloat) -> Range<Int> {
        guard count > 0, height > 0 else { return 0..<0 }
        let first = max(0, Int(floor(scroll / pitch)) - 1)
        let last = min(count, Int(ceil((scroll + height) / pitch)) + 1)
        return first < last ? first..<last : 0..<0
    }

    static func index(atY y: CGFloat, scroll: CGFloat, count: Int) -> Int? {
        let c = y + scroll
        guard c >= 0 else { return nil }
        let i = Int(c / pitch)
        guard i < count, c - CGFloat(i) * pitch <= row else { return nil }
        return i
    }

    /// The smallest scroll change that shows row `i` whole.
    static func scroll(toShow i: Int, current: CGFloat, height: CGFloat) -> CGFloat {
        let top = CGFloat(i) * pitch, bottom = top + row
        if top < current { return max(0, top - 2) }
        if bottom > current + height { return bottom - height + 2 }
        return current
    }
}

struct ClipManualList: View {
    let items: [ClipItem]
    let clipboard: ClipboardWatcher
    let model: IslandModel
    let state: ClipPageState
    let handlers: IslandHandlers

    var body: some View {
        GeometryReader { g in
            let h = g.size.height
            let maxScroll = ClipListLayout.maxScroll(count: items.count, height: h)
            let scroll = min(max(0, state.scroll), maxScroll)
            let range = ClipListLayout.visibleRange(count: items.count, scroll: scroll, height: h)
            ZStack(alignment: .topLeading) {
                ForEach(range, id: \.self) { i in
                    let item = items[i]
                    ClipListRow(item: item, text: clipboard.text(of: item.id), image: clipboard.imageURL(of: item.id),
                                files: clipboard.fileURLs(of: item.id), selected: model.clipSelection.contains(item.id),
                                hovered: state.hover == item.id, masked: clipboard.secretKind(item.id) != nil,
                                boards: clipboard.boards.boards(containing: item.id).map(\.color))
                        .frame(width: g.size.width, height: ClipListLayout.row)
                        .offset(y: CGFloat(i) * ClipListLayout.pitch - scroll)
                        .id(item.id)
                }
            }
            .frame(width: g.size.width, height: h, alignment: .topLeading)
            .clipped()
            .overlay {
                if model.liveDrops {
                    ClipListInteraction(ids: items.map(\.id), scroll: scroll, maxScroll: maxScroll, model: model,
                                        state: state, clipboard: clipboard, handlers: handlers)
                }
            }
            .overlay(alignment: .topTrailing) {
                if maxScroll > 0 {
                    let knob = max(28, h * h / ClipListLayout.contentHeight(items.count))
                    Capsule().fill(Color.white.opacity(0.24)).frame(width: 3, height: knob)
                        .offset(x: 6, y: (h - knob) * scroll / maxScroll)
                        .allowsHitTesting(false)
                }
            }
            .onAppear { state.listHeight = h }
            .onChange(of: h) { _, nh in state.listHeight = nh }
            .onGeometryChange(for: CGPoint.self) { $0.frame(in: .named(ClipPageState.space)).origin } action: { state.listOrigin = $0 }
        }
    }
}

// MARK: - AppKit layer

struct ClipListInteraction: NSViewRepresentable {
    let ids: [UUID]
    let scroll: CGFloat
    let maxScroll: CGFloat
    let model: IslandModel
    let state: ClipPageState
    let clipboard: ClipboardWatcher
    let handlers: IslandHandlers

    func makeNSView(context: Context) -> ClipListNSView { ClipListNSView() }

    func updateNSView(_ v: ClipListNSView, context: Context) {
        v.ids = ids
        v.scroll = scroll
        v.maxScroll = maxScroll
        v.model = model
        v.state = state
        v.clipboard = clipboard
        v.handlers = handlers
    }
}

final class ClipListNSView: NSView, NSDraggingSource {
    var ids: [UUID] = []
    var scroll: CGFloat = 0
    var maxScroll: CGFloat = 0
    weak var model: IslandModel?
    weak var state: ClipPageState?
    weak var clipboard: ClipboardWatcher?
    var handlers = IslandHandlers()

    private var downId: UUID?
    private var downPoint: NSPoint = .zero
    /// A plain click on a row already selected: narrowed on mouse-up unless it became a drag.
    private var pendingNarrow: UUID?
    private var dragged: [UUID] = []

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    private func id(at e: NSEvent) -> UUID? { id(atWindow: e.locationInWindow) }
    private func id(atWindow w: NSPoint) -> UUID? {
        let p = convert(w, from: nil)
        return ClipListLayout.index(atY: p.y, scroll: scroll, count: ids.count).map { ids[$0] }
    }

    override func mouseMoved(with e: NSEvent) { setHover(id(at: e)) }
    override func mouseExited(with e: NSEvent) { setHover(nil) }
    private func setHover(_ id: UUID?) {
        guard let state, state.hover != id else { return }
        state.hover = id
    }

    override func mouseDown(with e: NSEvent) {
        window?.makeKey()
        guard let id = id(at: e), let model else { return }
        let cmd = e.modifierFlags.contains(.command), shift = e.modifierFlags.contains(.shift)
        downPoint = e.locationInWindow
        downId = id
        if e.clickCount >= 2, !cmd, !shift {
            handlers.clipCommand(.click(id, command: false, shift: false, double: true))
            downId = nil
            return
        }
        if model.clipSelection.contains(id), !cmd, !shift {
            pendingNarrow = id // a drag takes the whole selection; a click narrows to this one
        } else {
            handlers.clipCommand(.click(id, command: cmd, shift: shift, double: false))
        }
    }

    override func mouseDragged(with e: NSEvent) {
        guard let downId else { return }
        let w = e.locationInWindow
        guard hypot(w.x - downPoint.x, w.y - downPoint.y) > 4 else { return }
        self.downId = nil
        pendingNarrow = nil
        beginDrag(from: downId, event: e)
    }

    override func mouseUp(with e: NSEvent) {
        if let id = pendingNarrow { handlers.clipCommand(.click(id, command: false, shift: false, double: false)) }
        pendingNarrow = nil
        downId = nil
    }

    override func scrollWheel(with e: NSEvent) {
        guard let state, maxScroll > 0 else { return }
        let dy = e.hasPreciseScrollingDeltas ? e.scrollingDeltaY : e.scrollingDeltaY * 12
        state.scroll = min(maxScroll, max(0, scroll - dy))
    }

    /// Right-click: the row joins the selection first (as in Finder), then everything you can do.
    override func menu(for event: NSEvent) -> NSMenu? {
        guard let id = id(at: event), let model, let clipboard else { return nil }
        window?.makeKey()
        if !model.clipSelection.contains(id) { handlers.clipCommand(.click(id, command: false, shift: false, double: false)) }
        let sel = ids.filter(model.clipSelection.contains)
        let item = clipboard.history.first { $0.id == id }
        let menu = NSMenu()
        let h = handlers
        menu.addItem(ShelfMenuItem("Copy", symbol: "doc.on.doc", key: "\r") { h.clipAction(.copy) })
        menu.addItem(ShelfMenuItem("Paste", symbol: "arrow.turn.down.left", key: "\r", modifiers: .command) { h.clipAction(.paste) })
        if sel.count == 1, let item, clipboard.secretKind(id) == nil {
            let formats = ClipPasteAs.available(for: item.kind)
            if !formats.isEmpty {
                let sub = NSMenu()
                for f in formats { sub.addItem(ShelfMenuItem(f.title, symbol: f.symbol) { h.clipCommand(.pasteAs(f)) }) }
                sub.addItem(.separator())
                for f in formats { sub.addItem(ShelfMenuItem("Copy as \(f.title)", symbol: "doc.on.doc") { h.clipCommand(.copyAs(f)) }) }
                let parent = NSMenuItem(title: "Paste As", action: nil, keyEquivalent: "")
                parent.image = NSImage(systemSymbolName: "text.badge.checkmark", accessibilityDescription: nil)
                parent.submenu = sub
                menu.addItem(parent)
            }
        }
        menu.addItem(.separator())
        let boards = NSMenuItem(title: "Pinboards", action: nil, keyEquivalent: "")
        boards.image = NSImage(systemSymbolName: "pin", accessibilityDescription: nil)
        boards.submenu = ClipboardFeature.island?.clipBoardMenuItems(sel) ?? NSMenu()
        menu.addItem(boards)
        menu.addItem(ShelfMenuItem(sel.count > 1 ? "Add \(sel.count) to the Stack" : "Add to the Stack", symbol: "square.stack.3d.up") {
            h.clipCommand(.stackAddSelection)
        })
        if sel.count == 1, item?.kind == .text || item?.kind == .address, clipboard.secretKind(id) == nil {
            menu.addItem(ShelfMenuItem("Save as Snippet", symbol: "text.badge.plus") { h.clipCommand(.snippetFromClip) })
        }
        menu.addItem(ShelfMenuItem("Send to Shelf", symbol: "tray.and.arrow.down") { h.clipAction(.shelf) })
        if sel.count == 1, let app = item?.sourceApp, clipboard.bundleId(of: id) != nil {
            menu.addItem(.separator())
            menu.addItem(ShelfMenuItem("Never Keep Copies from \(app)", symbol: "hand.raised") { h.clipCommand(.excludeSourceApp) })
        }
        menu.addItem(.separator())
        menu.addItem(ShelfMenuItem(sel.count > 1 ? "Delete \(sel.count) Clips" : "Delete", symbol: "trash") { h.clipAction(.delete) })
        return menu
    }

    // MARK: Drag out (I-124)

    private func beginDrag(from id: UUID, event: NSEvent) {
        guard let model, let clipboard else { return }
        let sel = ids.filter(model.clipSelection.contains)
        let ids = sel.contains(id) ? sel : [id]
        var items: [NSDraggingItem] = []
        let p = convert(event.locationInWindow, from: nil)
        for (n, cid) in ids.enumerated() {
            guard clipboard.secretKind(cid) == nil else { continue } // a hidden secret never drags out
            for writer in Self.writers(cid, clipboard) {
                let item = NSDraggingItem(pasteboardWriter: writer)
                let off = CGFloat(min(n, 3)) * 4
                item.setDraggingFrame(NSRect(x: p.x - 16 + off, y: p.y - 16 + off, width: 32, height: 32),
                                      contents: Self.dragImage(cid, clipboard))
                items.append(item)
            }
        }
        guard !items.isEmpty else { return }
        dragged = ids
        handlers.clipCommand(.dragOut(true))
        let session = beginDraggingSession(with: items, event: event, source: self)
        session.animatesToStartingPositionsOnCancelOrFail = true
        session.draggingFormation = items.count > 1 ? .pile : .none
    }

    /// Text as text (with its formatting), files as files, images as their PNG file.
    static func writers(_ id: UUID, _ w: ClipboardWatcher) -> [NSPasteboardWriting] {
        switch w.content(of: id) {
        case .text(let s)?:
            let item = NSPasteboardItem()
            if case .text(_, let rtf?)? = w.pastePayload(id) { item.setData(rtf, forType: .rtf) }
            item.setString(s, forType: .string)
            if let u = URL(string: s.trimmingCharacters(in: .whitespacesAndNewlines)), let scheme = u.scheme,
               ["http", "https"].contains(scheme.lowercased()) {
                item.setString(u.absoluteString, forType: .URL)
            }
            return [item]
        case .files?: return w.fileURLs(of: id).map { $0 as NSURL }
        case .image?: return w.imageURL(of: id).map { [$0 as NSURL] } ?? []
        case nil: return []
        }
    }

    static func dragImage(_ id: UUID, _ w: ClipboardWatcher) -> NSImage {
        if let url = w.imageURL(of: id), let i = NSImage(contentsOf: url) { return i }
        if let f = w.fileURLs(of: id).first { return NSWorkspace.shared.icon(forFile: f.path) }
        return NSImage(systemSymbolName: "doc.on.clipboard", accessibilityDescription: nil) ?? NSImage()
    }

    /// The pinboard chip under a screen point (the page's coordinate space via the list's origin).
    private func board(atScreen s: NSPoint) -> UUID? {
        guard let window, let state else { return nil }
        let local = convert(window.convertPoint(fromScreen: s), from: nil)
        return state.boardAt(pagePoint: CGPoint(x: local.x + state.listOrigin.x, y: local.y + state.listOrigin.y))
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? [.copy] : [.copy, .generic]
    }

    func draggingSession(_ session: NSDraggingSession, movedTo screenPoint: NSPoint) {
        let b = board(atScreen: screenPoint)
        if state?.dropBoard != b { withAnimation(Theme.quick) { state?.dropBoard = b } }
        session.animatesToStartingPositionsOnCancelOrFail = b == nil
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        if let b = board(atScreen: screenPoint) { handlers.clipCommand(.dropOnBoard(b, dragged)) }
        dragged = []
        handlers.clipCommand(.dragOut(false))
    }
}
