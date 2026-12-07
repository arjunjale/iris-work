import AppKit
import Observation
import SwiftUI

/// Clipboard 2 (DECISIONS I-120…I-127): the page's own state (kept out of `IslandModel` so the
/// island team's file needs no new fields), the commands the page sends, the app-wide pieces
/// (hot keys, the paste engine) and the stack's wings.
enum ClipPageMode: String, CaseIterable, Sendable {
    case clips, snippets
    var title: String { self == .clips ? "Clips" : "Snippets" }
}

@MainActor @Observable
final class ClipPageState {
    static let shared = ClipPageState()

    var mode: ClipPageMode = .clips
    /// The pinboard the list is filtered to (nil: everything).
    var board: UUID?
    /// The manual list's scroll offset (points).
    var scroll: CGFloat = 0
    var hover: UUID?
    /// A hidden secret shown for now (until the selection moves).
    var revealed: UUID?
    /// The detail pane shows the paste stack (its order, remove) instead of the selected clip.
    var showStack = false
    /// The pinboard chip a dragged clip is over.
    var dropBoard: UUID?
    /// A pinboard chip being renamed in place, and its text.
    var renamingBoard: UUID?
    var renameText = ""
    /// Snippets: the selected one, and the answers to its `{input:…}` fields.
    var snippet: UUID?
    var inputs: [String: String] = [:]
    /// The input field with the keyboard (nil: the search has it).
    var inputFocus: Int?
    /// A stack row being dragged to a new place: its id and how far (points).
    var stackDrag: (id: UUID, dy: CGFloat)?

    /// Pinboard chip frames in the page's coordinate space, and where the list sits in it (the
    /// list's AppKit layer works out which chip a drag is over). Not observed: geometry only.
    @ObservationIgnored var chipFrames: [UUID: CGRect] = [:]
    @ObservationIgnored var listOrigin: CGPoint = .zero
    /// The manual list's visible height (for scroll-to-cursor).
    @ObservationIgnored var listHeight: CGFloat = 300

    nonisolated static let space = "clipPage"

    func boardAt(pagePoint p: CGPoint) -> UUID? {
        chipFrames.first { $0.value.insetBy(dx: -4, dy: -4).contains(p) }?.key
    }
}

/// What the page's controls ask for beyond `ClipAction` (one handler: `IslandHandlers.clipCommand`).
enum ClipCommand {
    case mode(ClipPageMode)
    case board(UUID?)
    /// Row click from the list's AppKit layer.
    case click(UUID, command: Bool, shift: Bool, double: Bool)
    /// ⌘P / the pin button: the pinboard menu at a point in the panel (nil: under the list's selection).
    case boardMenu(CGPoint?)
    case toggleOnBoard(UUID)
    case newBoard
    case beginRename(UUID)
    case commitRename
    case deleteBoard(UUID)
    case moveBoard(UUID, Int)
    case recolorBoard(UUID, Int)
    case exportBoard(UUID, PinboardExportFormat)
    case dropOnBoard(UUID, [UUID])
    case pasteAs(ClipPasteAs)
    case pasteAsMenu
    case copyAs(ClipPasteAs)
    case stackToggle, stackPasteNext, stackPasteAll, stackClear, stackShow(Bool), stackAddSelection
    case stackRemove(UUID)
    case stackMove(UUID, Int)
    case snippetSelect(UUID)
    case snippetPaste, snippetCopy, snippetNew, snippetFromClip, snippetEdit, snippetDelete
    case pause(TimeInterval?)
    case excludeSourceApp
    case reveal
    case dragOut(Bool)
}

/// The paste engine on the general pasteboard, the Clipboard's hot keys (installed from
/// AppDelegate: one line), and what they do while the island is closed.
@MainActor
enum ClipboardFeature {
    private(set) static weak var island: IslandController?

    static let engine: ClipPasteEngine = {
        let e = ClipPasteEngine(pasteboard: NSPasteboard.general, poster: SystemKeyPoster())
        e.markOwn = { IrisServices.shared.clipboard.noteOwnChange($0) }
        return e
    }()

    static var watcher: ClipboardWatcher { island?.model.clipDemo ?? IrisServices.shared.clipboard }

    /// AppDelegate: `ClipboardFeature.install(island: island)` after HotKeyCenter.install.
    static func install(island: IslandController) {
        self.island = island
        let center = HotKeyCenter.shared
        center.setHandler(.clipCollect) { toggleCollect() }
        center.setHandler(.clipPasteNext) { pasteNext() }
        center.setHandler(.snippets) { [weak island] in island?.toggleSnippets() }
    }

    /// The Collect hot key / button: every copy joins the stack until pressed again.
    static func toggleCollect() {
        let stack = watcher.stack
        stack.collecting.toggle()
        island?.updateWings()
        let next = HotKeyCenter.shared.shortcut(.clipPasteNext)?.display
        if stack.collecting {
            notice("Collecting copies", next.map { "\($0) pastes them in the order you copied" } ?? "Paste them in order from the Clipboard page",
                   symbol: "square.stack.3d.up")
        } else {
            notice("Stopped collecting", stack.isEmpty ? nil : "\(stack.count) waiting in the stack", symbol: "square.stack.3d.up.slash")
        }
    }

    /// The Paste next hot key: the stack's first item into the app you're in.
    static func pasteNext() {
        let w = watcher
        guard w === IrisServices.shared.clipboard else { return } // sample clips never reach an app
        guard let item = w.stack.popNext() else {
            notice("The stack is empty", w.stack.collecting ? "Copy something first" : "Collect copies first", symbol: "square.stack.3d.up")
            return
        }
        let out = engine.paste(item.payload, restore: ClipboardPrefs.restoreAfterPaste())
        DebugLog.write("clip stack: pasted the next item (\(w.stack.count) left, \(out == .pasted ? "pasted" : "copied only"))")
        if out == .copiedOnly {
            notice("Copied", "Press ⌘V to paste (Iris needs Accessibility to paste for you)", symbol: "doc.on.clipboard")
        }
        island?.updateWings()
    }

    private static func notice(_ title: String, _ detail: String?, symbol: String) {
        island?.showResult(ActionResult(id: UUID(), title: title, detail: detail, symbol: symbol))
    }
}

/// The stack's wings (I-120): while collecting or while items wait, a stack glyph and the count
/// on the right. Precedence (I-39): transfers, convert, printer and Claude first; then the stack;
/// then Now Playing and Notes. A click opens the Clipboard page on the stack.
///
/// Hooks (one line each, in the island team's files):
///   IslandFeatures.updateWings  `ClipStackPill.wings(over: Wings.make(…)) ?? NotesPill.wings()`
///   Island.swift catcher.onClick `if ClipStackPill.handleClick(model.wings) { return }`
///   Wings.Source                `.clipStack` (+ its colour)
@MainActor
enum ClipStackPill {
    static func wings(over w: Wings?) -> Wings? {
        let stack = IrisServices.shared.clipboard.stack
        guard stack.collecting || !stack.isEmpty else { return w }
        if let w { return w } // something moving comes first
        return Wings(progress: nil, progressSource: nil, leftText: nil, rightSymbol: "square.stack.3d.up.fill",
                     rightText: "\(stack.count)", rightSource: .clipStack)
    }

    static func handleClick(_ wings: Wings?) -> Bool {
        guard wings?.rightSource == .clipStack, let island = ClipboardFeature.island else { return false }
        ClipPageState.shared.mode = .clips
        ClipPageState.shared.showStack = true
        island.open(page: .clipboard)
        return true
    }
}

extension IslandController {
    /// The Snippets hot key: the Clipboard page in Snippets mode (again: closes it).
    func toggleSnippets() {
        let state = ClipPageState.shared
        if model.phase == .open, model.page == .clipboard, state.mode == .snippets { collapse(); return }
        state.mode = .snippets
        state.showStack = false
        if model.phase == .open, model.page == .clipboard {
            model.clipQuery = ""
            clipRefreshSelection(force: true)
            panel.makeKey()
        } else {
            open(page: .clipboard)
        }
    }
}
