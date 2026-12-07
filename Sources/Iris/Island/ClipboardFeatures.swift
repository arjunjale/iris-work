import AppKit
import ApplicationServices
import SwiftUI

/// What the Clipboard page's buttons ask for (IslandHandlers.clipAction).
enum ClipAction: String, Sendable {
    case copy, copyPlain, paste, pastePlain, pin, delete, undoDelete, clearUnpinned, merge, shelf, open, reveal,
         selectAll, refresh
}

/// The Clipboard page's behaviour (ui3, DECISIONS I-32): selection, keyboard, copy back,
/// paste into the app you were in, pins, delete with undo, merge, transforms, and handing a
/// clip to the Shelf / the browser. Everything stays on this Mac until
/// the owner acts on a clip.
extension IslandController {
    var clips: ClipboardWatcher { model.clipDemo ?? IrisServices.shared.clipboard }

    /// The page's list right now (same rule as the view: ClipSearch.visible, within the chosen pinboard).
    var clipVisible: [ClipItem] {
        ClipSearch.visible(clips, query: model.clipQuery, filter: model.clipFilter, board: ClipPageState.shared.board)
    }

    /// Selected clips, in list order.
    var clipSelected: [ClipItem] { clipVisible.filter { model.clipSelection.contains($0.id) } }

    /// The clip the detail pane shows and single-clip actions use.
    var clipPrimary: ClipItem? {
        let sel = clipSelected
        if let c = model.clipCursor, let item = sel.first(where: { $0.id == c }) { return item }
        return sel.first
    }

    /// Before the page shows: a fresh search, the newest clip selected.
    func prepareClipboard() {
        model.clipQuery = ""
        model.clipFlash = nil
        let state = ClipPageState.shared
        state.scroll = 0
        state.inputFocus = nil
        state.revealed = nil
        state.renamingBoard = nil
        if let b = state.board, clips.boards.board(b) == nil { state.board = nil }
        clipRefreshSelection(force: true)
    }

    /// The list changed (query, filter, new copies): keep what's selected if it's still
    /// listed, else select the first clip.
    func clipRefreshSelection(force: Bool = false) {
        if ClipPageState.shared.mode == .snippets { snippetRefreshSelection(force: force); return }
        let visible = clipVisible
        model.clipSelection.prune(visible.map(\.id))
        if force || model.clipSelection.isEmpty, let first = visible.first {
            model.clipSelection.select([first.id])
            model.clipCursor = first.id
            ClipPageState.shared.scroll = 0
        } else if visible.isEmpty {
            model.clipSelection.clear()
            model.clipCursor = nil
        }
    }

    func clipClick(_ id: UUID) {
        let mods = NSEvent.modifierFlags
        clipClick(id, command: mods.contains(.command), shift: mods.contains(.shift), double: (NSApp.currentEvent?.clickCount ?? 1) >= 2)
    }

    func clipClick(_ id: UUID, command: Bool, shift: Bool, double: Bool) {
        let order = clipVisible.map(\.id)
        ClipPageState.shared.showStack = false
        if double, !command, !shift {
            model.clipSelection.select([id])
            model.clipCursor = id
            clipAct(.copy)
            return
        }
        model.clipSelection.click(id, order: order, command: command, shift: shift)
        model.clipCursor = id
        panel.makeKey()
        model.clipFocus += 1
    }

    /// ↑/↓ (⇧ extends the selection).
    func clipMove(_ d: Int, extend: Bool) {
        let order = clipVisible.map(\.id)
        guard !order.isEmpty else { return }
        let from = model.clipCursor.flatMap { order.firstIndex(of: $0) }
            ?? order.firstIndex(where: model.clipSelection.contains) ?? (d > 0 ? -1 : order.count)
        let next = order[min(order.count - 1, max(0, from + d))]
        if extend {
            if model.clipSelection.anchor == nil, let c = model.clipCursor { model.clipSelection.click(c, order: order) }
            model.clipSelection.click(next, order: order, shift: true)
        } else {
            model.clipSelection.select([next])
        }
        model.clipCursor = next
        clipScrollToCursor()
    }

    /// Keeps the cursor's row inside the manual list (ClipListLayout).
    func clipScrollToCursor() {
        let state = ClipPageState.shared
        guard let c = model.clipCursor, let i = clipVisible.firstIndex(where: { $0.id == c }) else { return }
        state.scroll = ClipListLayout.scroll(toShow: i, current: state.scroll, height: state.listHeight)
    }

    func clipAct(_ action: ClipAction) {
        let primary = clipPrimary
        // Sample clips (`island-clip-demo`) never reach the front app, the Shelf or the browser.
        if model.clipDemo != nil, [.paste, .pastePlain, .shelf, .open].contains(action) {
            clipFlash("Sample clips: \(action.rawValue) is off")
            return
        }
        switch action {
        case .refresh: clipRefreshSelection()
        case .copy, .copyPlain:
            guard let item = primary else { return }
            clips.copyAgain(item.id, plain: action == .copyPlain)
            model.clipCursor = item.id
            clipFlash(action == .copyPlain ? "Copied as plain text" : "Copied")
        case .pin:
            let ids = clipSelected.map(\.id)
            guard !ids.isEmpty else { return }
            let pinning = !ids.allSatisfy { id in clips.history.first { $0.id == id }?.isPinned == true }
            withAnimation(Theme.quick) { clips.togglePinned(ids) }
            clipFlash(pinning ? (ids.count == 1 ? "Pinned" : "Pinned \(ids.count)") : (ids.count == 1 ? "Unpinned" : "Unpinned \(ids.count)"))
        case .delete:
            let sel = clipSelected
            guard !sel.isEmpty else { return }
            // The clip after the last deleted one takes the selection (else the one before).
            let order = clipVisible.map(\.id)
            let last = sel.compactMap { order.firstIndex(of: $0.id) }.max() ?? 0
            let gone = Set(sel.map(\.id))
            let next = order[(last + 1)...].first { !gone.contains($0) } ?? order[..<last].last { !gone.contains($0) }
            withAnimation(Theme.quick) { clips.remove(sel.map(\.id)) }
            if let next { model.clipSelection.select([next]) } else { model.clipSelection.clear() }
            model.clipCursor = next
            let what = sel.count == 1 ? "1 clip" : "\(sel.count) clips"
            registerClipUndo("Deleted \(what)")
            clipFlash("Deleted \(what) · ⌘Z undoes")
        case .undoDelete:
            UndoCenter.shared.undoLatest(in: ["clipboard"])
        case .clearUnpinned:
            let n = clips.history.filter { !$0.isPinned }.count
            guard n > 0 else { return }
            withAnimation(Theme.quick) { clips.clearUnpinned() }
            clipRefreshSelection(force: true)
            registerClipUndo("Cleared \(n) clip\(n == 1 ? "" : "s")")
            clipFlash("Cleared \(n) · ⌘Z undoes")
        case .merge:
            let items = clipSelected.filter { clips.text(of: $0.id) != nil }
            guard let text = ClipMerge.merged(items.map { ($0.copiedAt, clips.text(of: $0.id) ?? "") }),
                  let id = withAnimation(Theme.quick, { clips.add(text: text) }) else { return }
            clipSelectOnly(id)
            clipFlash("Merged \(items.count) clips · copied")
        case .paste, .pastePlain: clipPaste(plain: action == .pastePlain)
        case .shelf: clipToShelf(clipSelected)
        case .open:
            // Only web and mail links (S-A17): a clip's text could name any app's URL scheme.
            guard let item = primary, let s = clips.text(of: item.id),
                  let url = URL(string: s.trimmingCharacters(in: .whitespacesAndNewlines)),
                  let scheme = url.scheme?.lowercased(), ["http", "https", "mailto"].contains(scheme) else { return }
            NSWorkspace.shared.open(url)
            clipFlash("Opened \(ClipDetect.domain(of: s) ?? "link")")
        case .reveal:
            guard let item = primary else { return }
            let urls = clips.fileURLs(of: item.id) + [clips.imageURL(of: item.id)].compactMap { $0 }
            if !urls.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(urls) }
        case .selectAll:
            model.clipSelection.selectAll(clipVisible.map(\.id))
        }
    }

    /// The history keeps one removal to undo; UndoCenter's "clipboard" scope matches that (I-101).
    private func registerClipUndo(_ title: String) {
        let store = clips
        UndoCenter.shared.register(title, scope: "clipboard") { [weak self] in
            guard store.undoableCount > 0 else { return }
            let back = withAnimation(Theme.quick) { store.undoRemove() }
            guard let self else { return }
            self.model.clipSelection.select(back)
            self.model.clipCursor = back.first
            self.clipFlash("Restored \(back.count == 1 ? "1 clip" : "\(back.count) clips")")
        }
    }

    /// A quick transform on the selected text clip: the result is a new clip on top, copied.
    func clipTransform(_ t: ClipTransform) {
        guard let item = clipPrimary, let s = clips.text(of: item.id), let out = t.apply(s),
              let id = withAnimation(Theme.quick, { clips.add(text: out) }) else { return }
        clipSelectOnly(id)
        clipFlash("\(t.title) · copied")
    }

    /// A colour swatch (or any snippet) clicked: copied as is.
    func clipCopyText(_ s: String) {
        IrisPasteboard.copy(s, to: clips.pasteboard)
        clipFlash("Copied \(s)")
    }

    private func clipSelectOnly(_ id: UUID) {
        if !clipVisible.contains(where: { $0.id == id }) {
            model.clipQuery = ""
            model.clipFilter = .all
        }
        model.clipSelection.select([id])
        model.clipCursor = id
    }

    func clipFlash(_ text: String) {
        withAnimation(Theme.quick) { model.clipFlash = text }
        features.clipFlashWork?.cancel()
        let work = DispatchWorkItem { [weak self] in withAnimation(Theme.quick) { self?.model.clipFlash = nil } }
        features.clipFlashWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.2, execute: work)
    }

    /// Onto the Shelf: text and links as they are, files by reference (I-26), images as a
    /// PNG the Shelf owns (the clipboard's copy goes when the clip falls off the history).
    private func clipToShelf(_ items: [ClipItem]) {
        guard !items.isEmpty else { return }
        var added = 0
        for item in items {
            if let png = clips.imageURL(of: item.id) {
                let stamp = item.copiedAt.formatted(.iso8601.year().month().day().time(includingFractionalSeconds: false))
                    .replacingOccurrences(of: ":", with: ".")
                let dir = FileManager.default.temporaryDirectory.appendingPathComponent("iris-clip-\(UUID().uuidString)", isDirectory: true)
                let dest = dir.appendingPathComponent("Clipboard image \(stamp).png")
                do {
                    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                    try FileManager.default.copyItem(at: png, to: dest)
                    added += shelf.addOwnedFiles([dest]).count
                } catch {
                    DebugLog.write("clipboard page: image to Shelf failed: \(error.localizedDescription)")
                }
                try? FileManager.default.removeItem(at: dir)
            } else if let payload = clips.payload(for: item.id) {
                added += shelf.add(payload).count
            }
        }
        DebugLog.write("clipboard page: \(added) item(s) to the Shelf")
        clipFlash(added == 1 ? "On the Shelf" : "\(added) items on the Shelf")
    }

    /// ⌘↩: copy, give the keyboard back to the app you were in and press ⌘V there
    /// (needs Accessibility, which Iris has; without it the clip is just copied).
    private func clipPaste(plain: Bool) {
        guard let item = clipPrimary else { return }
        clips.copyAgain(item.id, plain: plain)
        let target = NSWorkspace.shared.frontmostApplication
        let mine = target?.processIdentifier == ProcessInfo.processInfo.processIdentifier
        collapse()
        guard AXIsProcessTrusted() else {
            showResult(ActionResult(id: UUID(), title: "Copied", detail: "Press ⌘V to paste (Iris needs Accessibility to paste for you)",
                                    symbol: "doc.on.clipboard"))
            return
        }
        if let target, !mine { target.activate() }
        DebugLog.write("clipboard page: paste into \(target?.localizedName ?? "?")")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) { ClipPaste.commandV() }
    }

    /// Esc on the page: backs out one level (an input, a rename, the stack view, the search);
    /// with nothing to back out of, the island closes.
    func clipEscape() -> Bool {
        let state = ClipPageState.shared
        if state.inputFocus != nil { state.inputFocus = nil; model.clipFocus += 1; return true }
        if state.renamingBoard != nil { state.renamingBoard = nil; return true }
        if state.showStack { withAnimation(Theme.quick) { state.showStack = false }; return true }
        guard !model.clipQuery.isEmpty else { return false }
        model.clipQuery = ""
        clipRefreshSelection()
        return true
    }

    /// The page's keys (the search field has the keyboard, so these come first). Clips:
    /// ↑/↓ select (⇧ extends), ↩ copy, ⌘↩ paste, ⌥↩ / ⌥⌘↩ the same as plain text, ⇧⌘↩ Paste as…,
    /// ⌘P pinboards, ⌫ delete (search empty), ⌘⌫ delete, ⌘Z undo, ⌘F search, ⌘A select all,
    /// ⌘K collect on/off, ⌘J paste the stack's next, ⌘1…: pinboard filters with ⌥; ←/→ pages
    /// (search empty). Snippets: ↑/↓, ↩ / ⌘↩ paste (asking its inputs first), ⌥↩ copy.
    /// Typing anywhere searches. ⌘\ switches Clips / Snippets.
    func handleClipKey(_ e: NSEvent, mods: NSEvent.ModifierFlags, editing: Bool) -> Bool {
        let state = ClipPageState.shared
        let chars = e.charactersIgnoringModifiers?.lowercased() ?? ""
        // Renaming a pinboard chip: the field has the keys; ↩ commits.
        if state.renamingBoard != nil {
            if e.keyCode == 36 || e.keyCode == 76 { clipCommand(.commitRename); return true }
            return false
        }
        // A snippet's inputs: Tab / ⇧Tab between them, ↩ next or paste.
        if state.inputFocus != nil {
            if e.keyCode == 48 { snippetMoveInput(mods.contains(.shift) ? -1 : 1); return true }
            if e.keyCode == 36 || e.keyCode == 76 {
                if mods.contains(.option) { clipCommand(.snippetCopy) } else { snippetSubmitInput() }
                return true
            }
            return false
        }
        if mods == .command, chars == "\\" {
            clipCommand(.mode(state.mode == .clips ? .snippets : .clips)); return true
        }
        if mods == .command, chars == "k" { clipCommand(.stackToggle); return true }
        if mods == .command, chars == "j" { clipCommand(.stackPasteNext); return true }
        if state.mode == .snippets { return handleSnippetKey(e, mods: mods, editing: editing) }
        let emptyQuery = model.clipQuery.isEmpty
        if state.showStack, mods == .option, e.keyCode == 126 || e.keyCode == 125, let first = clips.stack.items.first {
            clipCommand(.stackMove(first.id, e.keyCode == 126 ? -1 : 1)); return true
        }
        switch (e.keyCode, mods) {
        case (126, []), (126, [.shift]): clipMove(-1, extend: mods == .shift); return true
        case (125, []), (125, [.shift]): clipMove(1, extend: mods == .shift); return true
        case (36, []), (76, []): clipAct(.copy); return true
        case (36, [.command]), (76, [.command]): clipAct(.paste); return true
        case (36, [.option]), (76, [.option]): clipAct(.copyPlain); return true
        case (36, [.command, .option]), (76, [.command, .option]): clipAct(.pastePlain); return true
        case (36, [.command, .shift]), (76, [.command, .shift]): clipPasteAsMenu(); return true
        case (51, []) where emptyQuery:
            if !e.isARepeat { clipAct(.delete) } // held ⌫ clearing the search never runs on into the clips
            return true
        case (51, []) where !editing:
            // The search's look-alike (before the real field is up): ⌫ edits the query.
            model.clipQuery.removeLast()
            clipRefreshSelection()
            return true
        case (51, [.command]):
            if !e.isARepeat { clipAct(.delete) }
            return true
        case (123, []) where emptyQuery: switchPage(model.page.neighbor(-1)); return true
        case (124, []) where emptyQuery: switchPage(model.page.neighbor(1)); return true
        default: break
        }
        if mods == .command {
            switch chars {
            case "p": clipCommand(.boardMenu(nil)); return true
            case "z" where UndoCenter.shared.canUndo: UndoCenter.shared.undoLatest(); return true
            case "f":
                model.clipFocus += 1
                DispatchQueue.main.async { [weak self] in (self?.panel.firstResponder as? NSTextView)?.selectAll(nil) }
                return true
            case "a" where emptyQuery: clipAct(.selectAll); return true
            default: break
            }
        }
        // ⌥1…⌥9: the n-th pinboard; ⌥0: everything.
        if mods == .option, let d = Int(e.charactersIgnoringModifiers ?? ""), d >= 0, d <= 9 {
            let boards = clips.boards.boards
            clipCommand(.board(d == 0 ? nil : (boards.indices.contains(d - 1) ? boards[d - 1].id : state.board)))
            return true
        }
        return clipTypeIntoSearch(e, mods: mods, editing: editing)
    }

    /// Typing with the keyboard somewhere else on the page: into the search.
    func clipTypeIntoSearch(_ e: NSEvent, mods: NSEvent.ModifierFlags, editing: Bool) -> Bool {
        if !editing, mods.isSubset(of: [.shift]), let typed = e.characters, !typed.isEmpty,
           typed.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) && $0.value < 0xF700 }) {
            model.clipQuery += typed
            model.clipFocus += 1
            DispatchQueue.main.async { [weak self] in
                guard let tv = self?.panel.firstResponder as? NSTextView else { return }
                tv.setSelectedRange(NSRange(location: (tv.string as NSString).length, length: 0))
            }
            clipRefreshSelection()
            return true
        }
        return false
    }

    /// `iris-ctl island-clip-…` hooks (synthetic clips only; see TESTING.md).
    func runClipHook(_ command: String, args: [String]) {
        switch command {
        case "island-clip-select": // island-clip-select <n>: the n-th listed clip (1-based)
            let n = Int(args.first ?? "1") ?? 1
            let v = clipVisible
            if v.indices.contains(n - 1) { model.clipSelection.select([v[n - 1].id]); model.clipCursor = v[n - 1].id }
        case "island-clip-search": // island-clip-search <words…>
            model.clipQuery = args.joined(separator: " ")
            clipRefreshSelection()
        case "island-clip-filter":
            if let f = args.first.flatMap(ClipFilter.init(rawValue:)) { model.clipFilter = f; clipRefreshSelection() }
        case "island-clip-act": // island-clip-act copy|pin|shelf|… (never paste: it types into the front app)
            if let a = args.first.flatMap(ClipAction.init(rawValue:)), a != .paste, a != .pastePlain { clipAct(a) }
        case "island-clip-transform":
            if let t = args.first.flatMap(ClipTransform.init(rawValue:)) { clipTransform(t) }
        case "island-clip-demo": // island-clip-demo on|off
            if args.first == "off" {
                model.clipDemo?.pasteboard.releaseGlobally()
                model.clipDemo = nil
                try? FileManager.default.removeItem(at: ClipSamples.directory)
            } else {
                model.clipDemo = ClipSamples.watcher()
            }
            clipRefreshSelection(force: true)
        default: runClip2Hook(command, args: args)
        }
    }
}

/// Pressing ⌘V for the owner (CGEvent; Accessibility).
enum ClipPaste {
    static func commandV() {
        let src = CGEventSource(stateID: .combinedSessionState)
        let v: CGKeyCode = 9
        let down = CGEvent(keyboardEventSource: src, virtualKey: v, keyDown: true)
        let up = CGEvent(keyboardEventSource: src, virtualKey: v, keyDown: false)
        down?.flags = .maskCommand
        up?.flags = .maskCommand
        down?.post(tap: .cghidEventTap)
        up?.post(tap: .cghidEventTap)
    }
}

/// Synthetic clips for recordings (`island-clip-demo on`): a private pasteboard and a temp
/// folder (removed by `island-clip-demo off`), so the owner's clipboard is never read or set.
enum ClipSamples {
    static let directory = FileManager.default.temporaryDirectory.appendingPathComponent("iris-clip-demo", isDirectory: true)

    @MainActor static func watcher() -> ClipboardWatcher {
        let pb = NSPasteboard(name: .init("com.example.iris.work.clip-demo.\(UUID().uuidString)"))
        try? FileManager.default.removeItem(at: directory)
        let w = ClipboardWatcher(pasteboard: pb, directory: directory)
        w.policy = { ClipboardPolicy(enabled: true) } // synthetic clips: shown even with history off
        let apps = ["Notes", "Safari", "Xcode", "Figma", "Messages", "Terminal", "Maps", "Finder", "Preview", "Mail"]
        var n = 0
        w.frontmostApp = { (nil, apps[n % apps.count]) }
        func copy(_ s: String) { n += 1; pb.clearContents(); pb.setString(s, forType: .string); w.check() }
        func copyImage() {
            n += 1
            let img = NSImage(size: NSSize(width: 480, height: 320), flipped: false) { r in
                NSColor(red: 0.12, green: 0.14, blue: 0.2, alpha: 1).setFill(); r.fill()
                NSColor(red: 0.96, green: 0.74, blue: 0.38, alpha: 1).setFill()
                NSBezierPath(ovalIn: NSRect(x: 300, y: 170, width: 110, height: 110)).fill()
                NSColor(red: 0.30, green: 0.36, blue: 0.48, alpha: 1).setFill()
                NSBezierPath(rect: NSRect(x: 0, y: 0, width: 480, height: 120)).fill()
                // Text for the OCR search to find (I-123).
                ("Synthetic receipt 4821" as NSString).draw(at: NSPoint(x: 28, y: 44), withAttributes: [
                    .font: NSFont.systemFont(ofSize: 30, weight: .bold), .foregroundColor: NSColor.white])
                return true
            }
            pb.clearContents()
            pb.writeObjects([img])
            w.check()
        }
        copy("1 Example Way, Springfield")
        n += 1
        pb.clearContents()
        pb.writeObjects([URL(fileURLWithPath: "/System/Applications/Notes.app") as NSURL,
                         URL(fileURLWithPath: "/System/Applications/Calculator.app") as NSURL])
        w.check()
        copy("magnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567&dn=Sample.Synthetic.Pack.2026")
        copy(#"{"name":"iris-test","items":[1,2,3],"ok":true,"url":"https://api.example.test/v1"}"#)
        copyImage()
        copy("c3ludGhldGljIHRleHQgZm9yIHRoZSBkZW1v")
        copy("Palette for the sample: #F5BD61 accent, #1E90FF links, #2ECC71 ok, rgb(255, 99, 71) error")
        copy("func greet(_ name: String) -> String {\n    let trimmed = name.trimmingCharacters(in: .whitespaces)\n    return \"Hello, \\(trimmed)!\"\n}")
        copy("https://docs.example.test/guides/iris-clipboard?ref=sample")
        copy("Pick up synthetic groceries: oat milk, lemons, basil and a loaf of sourdough on the way home.")
        if let palette = w.history.first(where: { $0.preview.hasPrefix("Palette") }) { w.togglePinned([palette.id]) }
        // Clipboard 2 samples: two pinboards, three snippets, a short stack.
        let work = w.boards.create(name: "Work", color: 1)
        let ideas = w.boards.create(name: "Recipes", color: 2)
        let code = w.history.filter { $0.preview.hasPrefix("func") || $0.preview.hasPrefix("{") }.map(\.id)
        w.pin(code, on: work.id)
        if let g = w.history.first(where: { $0.preview.hasPrefix("Pick up") }) { w.pin([g.id], on: ideas.id) }
        w.snippets.add(name: "Standup", body: "Yesterday: {input:Yesterday}\nToday: {input:Today}\nBlockers: none\n— {date:EEE d MMM}")
        w.snippets.add(name: "Review reply", body: "Thanks for the review! I pushed a fix in {clipboard}.{cursor}")
        w.snippets.add(name: "New id", body: "id-{uuid}")
        for text in ["synthetic-row-1, alpha", "synthetic-row-2, beta", "synthetic-row-3, gamma"] {
            w.stack.append(ClipStackItem(payload: .text(text), kind: .text, preview: text))
        }
        return w
    }
}
