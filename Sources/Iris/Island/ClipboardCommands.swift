import AppKit
import ApplicationServices
import SwiftUI

/// Clipboard 2's behaviour on the page (DECISIONS I-120…I-127): pinboards, the paste stack,
/// snippets, Paste as…, privacy actions, drag out, and the `island-clip-*` hooks for them.
extension IslandController {
    private var pageState: ClipPageState { ClipPageState.shared }
    private var isSample: Bool { model.clipDemo != nil }

    func clipCommand(_ cmd: ClipCommand) {
        let state = pageState
        switch cmd {
        case .mode(let m):
            guard state.mode != m else { return }
            withAnimation(Theme.quick) { state.mode = m; state.showStack = false }
            state.inputFocus = nil
            model.clipQuery = ""
            clipRefreshSelection(force: true)
        case .board(let id):
            withAnimation(Theme.quick) { state.board = (state.board == id ? nil : id); state.scroll = 0 }
            if state.mode != .clips { state.mode = .clips }
            clipRefreshSelection(force: true)
        case .click(let id, let command, let shift, let double): clipClick(id, command: command, shift: shift, double: double)
        case .boardMenu(let at): clipBoardMenu(at: at)
        case .toggleOnBoard(let b): clipToggle(onBoard: b)
        case .newBoard: clipNewBoard()
        case .beginRename(let id):
            guard let b = clips.boards.board(id) else { return }
            state.renameText = b.name
            state.renamingBoard = id
        case .commitRename:
            if let id = state.renamingBoard { clips.boards.rename(id, to: state.renameText) }
            state.renamingBoard = nil
            model.clipFocus += 1
        case .deleteBoard(let id): clipDeleteBoard(id)
        case .moveBoard(let id, let d): withAnimation(Theme.quick) { clips.boards.move(id, by: d) }
        case .recolorBoard(let id, let c): clips.boards.recolor(id, to: c)
        case .exportBoard(let id, let format):
            guard let text = clips.export(board: id, as: format), let b = clips.boards.board(id) else { return }
            IrisPasteboard.copy(text, to: clips.pasteboard)
            clipFlash("Copied “\(b.name)” as \(format == .json ? "JSON" : "text")")
        case .dropOnBoard(let b, let ids): clipAdd(ids, toBoard: b)
        case .pasteAs(let f): clipPasteAs(f, paste: true)
        case .pasteAsMenu: clipPasteAsMenu()
        case .copyAs(let f): clipPasteAs(f, paste: false)
        case .stackToggle:
            withAnimation(Theme.quick) { clips.stack.collecting.toggle() }
            updateWings()
            clipFlash(clips.stack.collecting ? "Collecting · every copy joins the stack" : "Stopped collecting")
        case .stackPasteNext: clipStackPaste(all: false)
        case .stackPasteAll: clipStackPaste(all: true)
        case .stackClear:
            let gone = clips.stack.clear()
            guard !gone.isEmpty else { return }
            let stack = clips.stack
            UndoCenter.shared.register("Cleared the stack (\(gone.count))", scope: "clipstack") { stack.replaceAll(gone) }
            updateWings()
            clipFlash("Cleared the stack · ⌘Z undoes")
        case .stackShow(let on): withAnimation(Theme.quick) { state.showStack = on }
        case .stackAddSelection:
            let items = clipSelected.compactMap { clips.stackItem($0.id) }
            guard !items.isEmpty else { return }
            withAnimation(Theme.quick) { items.forEach(clips.stack.append) }
            updateWings()
            clipFlash(items.count == 1 ? "Added to the stack (\(clips.stack.count))" : "Added \(items.count) to the stack")
        case .stackRemove(let id): withAnimation(Theme.quick) { _ = clips.stack.remove(id) }; updateWings()
        case .stackMove(let id, let d): withAnimation(Theme.quick) { clips.stack.move(id, by: d) }
        case .snippetSelect(let id): state.snippet = id; snippetResetInputs()
        case .snippetPaste: snippetRun(paste: true)
        case .snippetCopy: snippetRun(paste: false)
        case .snippetNew:
            let s = clips.snippets.add(name: "New snippet", body: "Hello {input:Name},\n\n{cursor}\n\n— {date}")
            state.snippet = s.id
            if !isSample { collapse(); SettingsWindow.show(pane: .clipboard); ClipboardPane.editing = s.id }
        case .snippetFromClip:
            guard let item = clipPrimary, let text = clips.text(of: item.id), clips.secretKind(item.id) == nil else { return }
            let s = clips.snippets.add(name: "", body: text)
            state.snippet = s.id
            clipFlash("Saved as the snippet “\(s.name)”")
        case .snippetEdit:
            guard let id = state.snippet, !isSample else { return }
            collapse()
            SettingsWindow.show(pane: .clipboard)
            ClipboardPane.editing = id
        case .snippetDelete:
            guard let id = state.snippet, let s = clips.snippets.remove(id) else { return }
            let store = clips.snippets
            UndoCenter.shared.register("Deleted the snippet “\(s.name)”", scope: "snippets") { store.restore(s) }
            snippetRefreshSelection(force: true)
            clipFlash("Deleted “\(s.name)” · ⌘Z undoes")
        case .pause(let seconds):
            ClipboardPrefs.pause(for: seconds)
            PrefStore.shared.touch()
            clipFlash(seconds == nil ? "History resumed" : seconds!.isInfinite ? "History paused until you resume it"
                      : "History paused for \(seconds! >= 3600 ? "1 hour" : "\(Int(seconds! / 60)) minutes")")
        case .excludeSourceApp:
            guard let item = clipPrimary, let bundle = clips.bundleId(of: item.id), !isSample else { return }
            var list = IrisPrefs.strings(IrisPrefs.Key.clipExcludedApps)
            guard !list.contains(bundle) else { return }
            list.append(bundle)
            PrefStore.shared.set(list, IrisPrefs.Key.clipExcludedApps)
            clipFlash("Copies from \(item.sourceApp ?? bundle) won't be kept")
        case .reveal:
            guard let item = clipPrimary else { return }
            state.revealed = state.revealed == item.id ? nil : item.id
        case .dragOut(let began): handlersDragOut(began)
        }
    }

    private func handlersDragOut(_ began: Bool) {
        features.draggingOut = began
        DebugLog.write("clipboard page: drag out \(began ? "began" : "ended")")
        if !began { model.dragActive = false; pageState.dropBoard = nil }
    }

    // MARK: Pinboards (I-121)

    /// ⌘P: every pinboard with a check where the selection already is, New Pinboard…, Unpin.
    private func clipBoardMenu(at point: CGPoint?) {
        let ids = clipSelected.map(\.id)
        guard !ids.isEmpty, let view = panel.contentView else { return }
        let menu = clipBoardMenuItems(ids)
        let p = point ?? NSPoint(x: view.bounds.midX - 30, y: view.bounds.maxY - 180)
        // Pops with the first pinboard under the pointer: ⌘P then ↩ pins to it.
        menu.popUp(positioning: menu.items.first, at: p, in: view)
    }

    func clipBoardMenuItems(_ ids: [UUID]) -> NSMenu {
        let menu = NSMenu()
        for b in clips.boards.boards {
            let on = ids.allSatisfy { b.clips.contains($0) }
            let item = ShelfMenuItem(b.name, symbol: "circle.fill") { [weak self] in self?.clipToggle(onBoard: b.id) }
            item.state = on ? .on : .off
            item.image = ClipBoardDot.image(b.color)
            menu.addItem(item)
        }
        if !clips.boards.boards.isEmpty { menu.addItem(.separator()) }
        menu.addItem(ShelfMenuItem("New Pinboard…", symbol: "plus") { [weak self] in self?.clipNewBoard() })
        if ids.contains(where: { id in clips.history.first { $0.id == id }?.isPinned == true }) {
            menu.addItem(ShelfMenuItem("Unpin", symbol: "pin.slash") { [weak self] in
                guard let self else { return }
                withAnimation(Theme.quick) { self.clips.unpin(ids) }
                self.clipFlash(ids.count == 1 ? "Unpinned" : "Unpinned \(ids.count)")
            })
        }
        return menu
    }

    private func clipToggle(onBoard b: UUID) {
        let ids = clipSelected.map(\.id)
        guard !ids.isEmpty, let board = clips.boards.board(b) else { return }
        if ids.allSatisfy({ board.clips.contains($0) }) {
            withAnimation(Theme.quick) { clips.unpin(ids, from: b) }
            clipFlash("Off “\(board.name)”")
        } else {
            clipAdd(ids, toBoard: b)
        }
    }

    private func clipAdd(_ ids: [UUID], toBoard b: UUID) {
        guard let board = clips.boards.board(b), !ids.isEmpty else { return }
        withAnimation(Theme.quick) { clips.pin(ids, on: b) }
        clipFlash(ids.count == 1 ? "On “\(board.name)”" : "\(ids.count) on “\(board.name)”")
    }

    /// A new pinboard holding the selection (if any), its name ready to type.
    private func clipNewBoard() {
        let b = clips.boards.create(name: "Pinboard")
        let ids = clipSelected.map(\.id)
        if !ids.isEmpty { clips.pin(ids, on: b.id) }
        clipCommand(.beginRename(b.id))
    }

    private func clipDeleteBoard(_ id: UUID) {
        guard let (b, i, unpinned) = clips.deleteBoard(id) else { return }
        let store = clips
        if pageState.board == id { pageState.board = nil; clipRefreshSelection(force: true) }
        UndoCenter.shared.register("Deleted the pinboard “\(b.name)”", scope: "pinboards") {
            store.restoreBoard(b, at: i, unpinned: unpinned)
        }
        clipFlash("Deleted “\(b.name)” · ⌘Z undoes")
    }

    // MARK: Paste as (I-124)

    func clipPasteAsMenu() {
        guard let item = clipPrimary, let view = panel.contentView else { return }
        let menu = NSMenu()
        for f in ClipPasteAs.available(for: item.kind) {
            menu.addItem(ShelfMenuItem("Paste as \(f.title)", symbol: f.symbol) { [weak self] in self?.clipPasteAs(f, paste: true) })
        }
        guard !menu.items.isEmpty else { return }
        menu.popUp(positioning: menu.items.first, at: NSPoint(x: view.bounds.midX + 60, y: view.bounds.maxY - 200), in: view)
    }

    private func clipPasteAs(_ f: ClipPasteAs, paste: Bool) {
        guard let item = clipPrimary, let s = clips.text(of: item.id),
              let out = f.apply(s, title: clips.title(of: item.id)) else { return }
        if !paste || isSample {
            IrisPasteboard.copy(out, to: clips.pasteboard)
            clipFlash("Copied as \(f.title)")
            return
        }
        clipPasteIntoFrontApp(.text(out), cursorBack: nil, restore: ClipboardPrefs.restoreAfterPaste(), what: f.title)
    }

    /// Fold the island, give the keyboard back to the app you were in, ⌘V there.
    private func clipPasteIntoFrontApp(_ payload: ClipPayload, cursorBack: Int?, restore: Bool, what: String) {
        let target = NSWorkspace.shared.frontmostApplication
        let mine = target?.processIdentifier == ProcessInfo.processInfo.processIdentifier
        collapse()
        if let target, !mine { target.activate() }
        let out = ClipboardFeature.engine.paste(payload, cursorBack: cursorBack, restore: restore, delay: 0.18)
        DebugLog.write("clipboard page: paste \(what) into \(target?.localizedName ?? "?") (\(out == .pasted ? "pasted" : "copied only"))")
        if out == .copiedOnly {
            showResult(ActionResult(id: UUID(), title: "Copied", detail: "Press ⌘V to paste (Iris needs Accessibility to paste for you)",
                                    symbol: "doc.on.clipboard"))
        }
    }

    // MARK: Paste stack (I-120)

    private func clipStackPaste(all: Bool) {
        let stack = clips.stack
        guard !stack.isEmpty else { clipFlash("The stack is empty"); return }
        if isSample {
            // Sample clips never reach an app: the stack moves, nothing is pasted.
            if all { stack.clear() } else { _ = stack.popNext() }
            clipFlash(all ? "Sample stack: pasted all (not really)" : "Sample stack: next (not really) · \(stack.count) left")
            return
        }
        if all {
            let sep = ClipboardPrefs.separator()
            guard let text = stack.joined(sep) else { clipFlash("Paste all joins text; paste files one by one"); return }
            let gone = stack.clear()
            UndoCenter.shared.register("Pasted the stack (\(gone.count))", scope: "clipstack") { stack.replaceAll(gone) }
            clipPasteIntoFrontApp(.text(text), cursorBack: nil, restore: ClipboardPrefs.restoreAfterPaste(), what: "the stack")
        } else if let item = stack.popNext() {
            clipPasteIntoFrontApp(item.payload, cursorBack: nil, restore: ClipboardPrefs.restoreAfterPaste(), what: "the stack's next")
        }
        updateWings()
    }

    // MARK: Snippets (I-122)

    var snippetVisible: [Snippet] { clips.snippets.matching(model.clipQuery) }

    var snippetPrimary: Snippet? {
        let v = snippetVisible
        return v.first { $0.id == pageState.snippet } ?? v.first
    }

    func snippetRefreshSelection(force: Bool = false) {
        let v = snippetVisible
        if force || !v.contains(where: { $0.id == pageState.snippet }) {
            pageState.snippet = v.first?.id
            snippetResetInputs()
        }
    }

    private func snippetResetInputs() {
        pageState.inputs = [:]
        pageState.inputFocus = nil
    }

    func handleSnippetKey(_ e: NSEvent, mods: NSEvent.ModifierFlags, editing: Bool) -> Bool {
        switch (e.keyCode, mods) {
        case (126, []), (125, []):
            let v = snippetVisible
            guard !v.isEmpty else { return true }
            let i = v.firstIndex { $0.id == pageState.snippet } ?? 0
            pageState.snippet = v[min(v.count - 1, max(0, i + (e.keyCode == 126 ? -1 : 1)))].id
            snippetResetInputs()
            return true
        case (36, []), (76, []), (36, [.command]), (76, [.command]): snippetRun(paste: true); return true
        case (36, [.option]), (76, [.option]): snippetRun(paste: false); return true
        case (51, [.command]):
            if !e.isARepeat { clipCommand(.snippetDelete) }
            return true
        case (123, []) where model.clipQuery.isEmpty: switchPage(model.page.neighbor(-1)); return true
        case (124, []) where model.clipQuery.isEmpty: switchPage(model.page.neighbor(1)); return true
        default: break
        }
        if mods == .command, e.charactersIgnoringModifiers == "z", UndoCenter.shared.canUndo { UndoCenter.shared.undoLatest(); return true }
        if mods == .command, e.charactersIgnoringModifiers == "n" { clipCommand(.snippetNew); return true }
        if mods == .command, e.charactersIgnoringModifiers == "e" { clipCommand(.snippetEdit); return true }
        return clipTypeIntoSearch(e, mods: mods, editing: editing)
    }

    /// ↩ on a snippet: asks its `{input:…}` fields first (inline), then pastes (or copies).
    private func snippetRun(paste: Bool) {
        guard let s = snippetPrimary else { return }
        let names = SnippetExpander.inputNames(s.body)
        if !names.isEmpty, pageState.inputFocus == nil, names.contains(where: { (pageState.inputs[$0] ?? "").isEmpty }) {
            pageState.inputFocus = 0
            return
        }
        let r = SnippetExpander.expand(s.body, .init(clipboard: isSample ? "the clipboard" : NSPasteboard.general.string(forType: .string),
                                                     inputs: pageState.inputs))
        clips.snippets.markUsed(s.id)
        let pasted = paste && !isSample
        snippetResetInputs()
        if !pasted {
            IrisPasteboard.copy(r.text, to: clips.pasteboard)
            clipFlash("Copied “\(s.name)”")
            return
        }
        clipPasteIntoFrontApp(.text(r.text), cursorBack: r.cursorFromEnd, restore: ClipboardPrefs.restoreAfterPaste(), what: "a snippet")
    }

    func snippetMoveInput(_ d: Int) {
        guard let s = snippetPrimary, let i = pageState.inputFocus else { return }
        let n = SnippetExpander.inputNames(s.body).count
        pageState.inputFocus = min(n - 1, max(0, i + d))
    }

    func snippetSubmitInput() {
        guard let s = snippetPrimary, let i = pageState.inputFocus else { return }
        let n = SnippetExpander.inputNames(s.body).count
        if i < n - 1 { pageState.inputFocus = i + 1; return }
        pageState.inputFocus = nil
        snippetRun(paste: true)
    }

    // MARK: Hooks

    /// `iris-ctl island-clip-…` (Clipboard 2). Sample clips only for anything that changes data;
    /// `island-clip-state` logs counts, never contents.
    func runClip2Hook(_ command: String, args: [String]) {
        let a = args.first ?? ""
        switch command {
        case "island-clip-mode": clipCommand(.mode(a == "snippets" ? .snippets : .clips))
        case "island-clip-board": // <n> | none
            let boards = clips.boards.boards
            if let n = Int(a), boards.indices.contains(n - 1) { clipCommand(.board(boards[n - 1].id)) } else { clipCommand(.board(nil)) }
        case "island-clip-stack": // show|hide|collect|next|all|clear|add
            guard isSample || ["show", "hide"].contains(a) else { return }
            switch a {
            case "show": clipCommand(.stackShow(true))
            case "hide": clipCommand(.stackShow(false))
            case "collect": clipCommand(.stackToggle)
            case "next": clipCommand(.stackPasteNext)
            case "all": clipCommand(.stackPasteAll)
            case "clear": clipCommand(.stackClear)
            case "add": clipCommand(.stackAddSelection)
            default: break
            }
        case "island-clip-snippet": // <n> | input <n> | copy
            if a == "input" { pageState.inputFocus = Int(args.dropFirst().first ?? "0") }
            else if a == "copy", isSample { snippetRun(paste: false) }
            else if let n = Int(a), snippetVisible.indices.contains(n - 1) { clipCommand(.snippetSelect(snippetVisible[n - 1].id)) }
        case "island-clip-reveal": if isSample { clipCommand(.reveal) }
        case "island-clip-copyas": if let f = ClipPasteAs(rawValue: a), isSample { clipCommand(.copyAs(f)) }
        case "island-clip-state":
            let w = clips
            DebugLog.write("clipboard state: sample=\(isSample) mode=\(pageState.mode.rawValue) clips=\(w.history.count) pinned=\(w.history.filter(\.isPinned).count) boards=\(w.boards.boards.count) snippets=\(w.snippets.snippets.count) stack=\(w.stack.count) collecting=\(w.stack.collecting) skippedSecrets=\(w.skippedSecrets) ocrPending=\(w.ocr.pending) paused=\(ClipboardPrefs.pausedUntil() != nil) visible=\(clipVisible.count) window=\(panel.windowNumber)")
        default: break
        }
    }
}

/// A pinboard's colour as a small solid dot (menus).
enum ClipBoardDot {
    static func image(_ color: Int) -> NSImage {
        let c = PinboardPalette.colors[PinboardPalette.index(color)]
        let img = NSImage(size: NSSize(width: 10, height: 10), flipped: false) { r in
            NSColor(srgbRed: c.red, green: c.green, blue: c.blue, alpha: 1).setFill()
            NSBezierPath(ovalIn: r.insetBy(dx: 1, dy: 1)).fill()
            return true
        }
        return img
    }

    static func color(_ i: Int) -> Color {
        let c = PinboardPalette.colors[PinboardPalette.index(i)]
        return Color(.sRGB, red: c.red, green: c.green, blue: c.blue)
    }
}
