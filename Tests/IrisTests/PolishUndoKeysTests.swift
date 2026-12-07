import AppKit
import Foundation
import SwiftUI
import Testing
@testable import Iris

// WP-D (2026-12-07 polish 2): UndoCenter for every destructive action, keyboard navigation,
// the converter removal, plain errors and accessibility labels (DECISIONS I-100…I-105).

@MainActor func testUndoCenter() -> UndoCenter {
    let c = UndoCenter()
    c.announce = { _ in }
    return c
}

// MARK: - UndoCenter

@MainActor @Suite struct UndoCenterTests {
    @Test func undoesNewestFirstAndOnlyOnce() {
        let c = testUndoCenter()
        var log: [String] = []
        c.register("a", scope: "shelf") { log.append("a") }
        c.register("b", scope: "outcomes") { log.append("b") }
        #expect(c.capsule?.title == "b" && c.canUndo)
        #expect(c.undoLatest())
        #expect(c.undoLatest())
        #expect(!c.undoLatest())
        #expect(log == ["b", "a"])
        #expect(c.undoneTitle == "Undone: a" && c.capsule == nil)
    }

    @Test func scopedUndoAndUndoById() {
        let c = testUndoCenter()
        var log: [String] = []
        let a = c.register("a", scope: "shelf") { log.append("a") }
        c.register("b", scope: "inbox") { log.append("b") }
        #expect(c.undoLatest(in: ["shelf"]))
        #expect(log == ["a"] && !c.hasEntry(a))
        #expect(!c.undo(a)) // gone
        #expect(c.undoLatest(in: ["inbox"]) && log == ["a", "b"])
    }

    @Test func clipboardScopeKeepsOnlyTheLastAndCommitsTheOld() {
        let c = testUndoCenter()
        var commits = 0, undos = 0
        c.register("first", scope: "clipboard", commit: { commits += 1 }) { undos += 1 }
        c.register("second", scope: "clipboard", commit: { commits += 1 }) { undos += 1 }
        #expect(commits == 1 && c.entries.count == 1 && c.entries[0].title == "second")
        #expect(c.undoLatest() && undos == 1 && !c.undoLatest())
    }

    @Test func expiryRunsTheCommitAndEndsUndo() {
        let c = testUndoCenter()
        var t = Date(timeIntervalSince1970: 1_000)
        c.now = { t }
        var committed = false, undone = false
        c.register("Not now: proposal", scope: "inbox", keep: 6, commit: { committed = true }) { undone = true }
        t += 5
        #expect(c.canUndo)
        t += 2
        c.expire()
        #expect(committed && !c.canUndo && !c.undoLatest() && !undone)
    }

    @Test func commitAllAndCap() {
        let c = testUndoCenter()
        var commits = 0
        for i in 0..<(UndoCenter.maxEntries + 3) { c.register("\(i)", scope: "shelf", commit: { commits += 1 }) {} }
        #expect(c.entries.count == UndoCenter.maxEntries && commits == 3)
        c.commitAll()
        #expect(c.entries.isEmpty && commits == UndoCenter.maxEntries + 3)
    }
}

// MARK: - Every destructive action goes through it

@MainActor @Suite(.serialized) struct UndoActionTests {
    @Test func shelfRemoveComesBack() throws {
        let c = testUndoCenter()
        let shelf = ShelfStore(directory: scratchDir()); shelf.makesThumbnails = false
        let dir = scratchDir()
        let added = shelf.add(.files([try write("iris-test-a.txt", in: dir), try write("iris-test-b.txt", in: dir)]))
        var reselected: [UUID] = []
        #expect(shelf.removeUndoably(added.map(\.id), center: c) { reselected = $0 } == 2)
        #expect(shelf.items.isEmpty && c.capsule?.title == "Removed 2 from the Shelf")
        #expect(c.undoLatest())
        #expect(Set(shelf.items.map(\.id)) == Set(added.map(\.id)) && Set(reselected) == Set(added.map(\.id)))
        #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent("iris-test-a.txt").path)) // originals untouched
    }

    @Test func unstackComesBackWithItsNameAndPin() throws {
        let shelf = ShelfStore(directory: scratchDir()); shelf.makesThumbnails = false
        let dir = scratchDir()
        let added = shelf.add(.files([try write("iris-test-1.txt", in: dir), try write("iris-test-2.txt", in: dir)]))
        let s = try #require(shelf.makeStack(from: added.map(\.id), name: "Receipts"))
        shelf.setStackPinned(s.id, true)
        let pinned = try #require(shelf.stack(s.id))
        let members = shelf.members(of: s.id).map(\.id)
        shelf.unstack(s.id)
        #expect(!shelf.isStack(s.id))
        #expect(shelf.restoreStack(pinned, members: members))
        #expect(shelf.stack(s.id)?.name == "Receipts" && shelf.stack(s.id)?.isPinned == true)
        #expect(Set(shelf.members(of: s.id).map(\.id)) == Set(members))
    }

    @Test func clipboardDeleteUndoesThroughTheCenter() {
        let pb = NSPasteboard(name: .init("iris-test-undo-\(UUID().uuidString)"))
        defer { pb.releaseGlobally() }
        let w = ClipboardWatcher(pasteboard: pb, directory: nil)
        w.policy = { ClipboardPolicy(enabled: true) } // history is opt-in at work
        for s in ["one", "two", "three"] { pb.clearContents(); pb.setString(s, forType: .string); w.check() }
        let c = testUndoCenter()
        let gone = w.history.prefix(2).map(\.id)
        w.remove(gone)
        c.register("Deleted 2 clips", scope: "clipboard") { _ = w.undoRemove() }
        #expect(w.history.count == 1)
        #expect(c.undoLatest() && w.history.count == 3)
    }

    @Test func outcomesClearComesBack() {
        let log = OutcomeLog(fileURL: nil)
        log.record(Outcome(id: UUID(), key: "k1", kind: .convert, state: .done, title: "Converted a", detail: nil, path: nil,
                           link: nil, transferId: nil, at: .now))
        let c = testUndoCenter()
        let cleared = log.clear()
        c.register("Cleared 1 outcome", scope: "outcomes") { log.restore(cleared) }
        #expect(log.visible.isEmpty)
        #expect(c.undoLatest() && log.visible.map(\.key) == ["k1"])
    }

    @Test func ruleDeleteComesBackInPlace() {
        let (e, _) = testAutomation()
        let c = testUndoCenter()
        let a = WatchRule(name: "A", folder: scratchDir().path, filter: WatchFilter(extensions: ["png"]), action: .shelf)
        let b = WatchRule(name: "B", folder: scratchDir().path, filter: WatchFilter(extensions: ["png"]), action: .shelf)
        e.add(a); e.add(b)
        e.remove(a.id, undo: c)
        #expect(e.rules.map(\.name) == ["B"] && c.capsule?.title == "Deleted the rule “A”")
        #expect(c.undoLatest() && e.rules.map(\.name) == ["A", "B"])
    }

    @Test func batchRenameRegistersAndUndoes() async throws {
        let dir = scratchDir()
        let files = [try write("iris-test-x.txt", in: dir), try write("iris-test-y.txt", in: dir)]
        let engine = testEngine()
        let ui = ToolsUI(engine: engine)
        ui.subject = ToolSubjectInfo(files: files)
        ui.set("pattern", "renamed {n}", for: FileTools.rename)
        let before = UndoCenter.shared.entries.count
        let job = try #require(ui.run(FileTools.rename))
        await job.task?.value
        #expect(job.state == .done)
        #expect(await waitUntil { UndoCenter.shared.entries.count == before + 1 })
        #expect(UndoCenter.shared.entries.last?.scope == "tools")
        #expect(UndoCenter.shared.undoLatest(in: ["tools"]))
        #expect(files.allSatisfy { FileManager.default.fileExists(atPath: $0.path) })
    }
}

// MARK: - Keyboard

@MainActor @Suite struct KeyboardNavTests {
    @Test func gridMoves() {
        let rows = GridNav.rows(count: 10, columns: 3) // 3 3 3 1
        #expect(rows == [3, 3, 3, 1])
        #expect(GridNav.move(nil, .down, rows: rows) == 0)
        #expect(GridNav.move(0, .right, rows: rows) == 1)
        #expect(GridNav.move(2, .right, rows: rows) == 3)   // wraps onto the next row, like Finder
        #expect(GridNav.move(0, .left, rows: rows) == 0)    // stops at the edge
        #expect(GridNav.move(1, .down, rows: rows) == 4)
        #expect(GridNav.move(8, .down, rows: rows) == 9)    // column clamped into the short row
        #expect(GridNav.move(9, .down, rows: rows) == 9)
        #expect(GridNav.move(9, .up, rows: rows) == 6)
        #expect(GridNav.move(4, .end, rows: rows) == 9 && GridNav.move(4, .home, rows: rows) == 0)
        #expect(GridNav.move(nil, .end, rows: rows) == 9)
        #expect(GridNav.move(0, .right, rows: []) == nil)
        // The Drop page: ten tiles, then the recents row.
        let drop = GridNav.rows(count: 10, columns: 3) + [3]
        #expect(GridNav.move(9, .down, rows: drop) == 10 && GridNav.move(11, .up, rows: drop) == 9)
    }

    @Test func pageKeys() {
        #expect(!PageKeys.arrowsSwitchPages(.shelf) && !PageKeys.arrowsSwitchPages(.tools))
        #expect(PageKeys.arrowsSwitchPages(.clipboard))
        #expect(PageKeys.cycle(from: .shelf, 1) == .tools)
        #expect(PageKeys.cycle(from: .shelf, -1) == .clipboard)
        #expect(PageKeys.cycle(from: .clipboard, 1) == .shelf)
        #expect(GridNav.move(for: 123) == .left && GridNav.move(for: 125) == .down && GridNav.move(for: 36) == nil)
    }

}

// MARK: - Plain errors, motion, a11y

@MainActor @Suite(.serialized) struct PlainErrorA11yTests {
    @Test func errorsArePlainWithANextStep() {
        #expect(PlainError.message(for: URLError(.notConnectedToInternet)).contains("offline"))
        #expect(PlainError.message(for: URLError(.timedOut)).contains("Try again"))
        #expect(PlainError.message(for: CocoaError(.fileReadNoPermission)).contains("System Settings"))
        let f = ProcessRunner.Failure(tool: "magick", status: 1, stderr: "magick: no decode delegate")
        let m = PlainError.message(for: f)
        #expect(m.hasPrefix("magick couldn't finish") && !m.contains("exit"))
        struct Opaque: Error {}
        #expect(!PlainError.message(for: Opaque()).contains("couldn’t be completed"))
    }

    @Test func reduceMotionAndContrast() {
        IrisA11y.reduceMotionOverride = true
        IrisA11y.increaseContrastOverride = true
        defer { IrisA11y.reduceMotionOverride = nil; IrisA11y.increaseContrastOverride = nil }
        #expect(IrisA11y.reduceMotion && IrisA11y.increaseContrast)
        #expect(Theme.Glass.separator != Color.white.opacity(0.10))
        IrisA11y.increaseContrastOverride = false
        #expect(Theme.Glass.separator == Color.white.opacity(0.10))
    }

    @Test func shelfTileValue() {
        #expect(ShelfA11y.value(kind: "Picture", pinned: true, missing: false) == "Picture, Pinned")
        #expect(ShelfA11y.value(kind: "File", pinned: false, missing: true).hasPrefix("File, Missing"))
    }

    /// Hosts the views off screen (never ordered in) and reads the accessibility tree.
    @Test func keyViewsAreLabelled() throws {
        let item = ShelfItem(id: UUID(), kind: .text, title: "iris-test note", text: "hello", addedAt: .now)
        let shelfTile = ShelfTile(item: item, thumbnail: nil, copying: false, selected: true, hovered: false)
        let tool = ToolTile(tool: ImageTools.resize, selected: false, enabled: true, running: false) {}
        let labels = accessibilityLabels(VStack { shelfTile; tool }.frame(width: 400, height: 400))
        #expect(labels.contains("iris-test note"), "\(labels)")
        #expect(labels.contains("Resize"), "\(labels)")
        let tabs = accessibilityLabels(IslandTabBar(model: IslandModel(), handlers: IslandHandlers(), shelfCount: 3))
        #expect(["Shelf", "Tools", "Clipboard"].allSatisfy(tabs.contains), "\(tabs)")
        let capsuleCenter = testUndoCenter()
        capsuleCenter.register("Removed 2 from the Shelf", scope: "shelf") {}
        let undo = accessibilityLabels(UndoCapsule(center: capsuleCenter, compact: true))
        #expect(undo.contains("Undo Removed 2 from the Shelf"), "\(undo)")
    }
}

/// Every accessibility label in a SwiftUI view, hosted in a window that's never shown.
@MainActor func accessibilityLabels<V: View>(_ view: V) -> [String] {
    let app = NSApplication.shared
    // What an assistive client asks for: SwiftUI then builds its accessibility tree.
    for attr in ["AXManualAccessibility", "AXEnhancedUserInterface"] {
        app.accessibilitySetValue(true, forAttribute: NSAccessibility.Attribute(rawValue: attr))
    }
    let host = NSHostingView(rootView: view.environment(\.colorScheme, .dark))
    host.frame = NSRect(x: 0, y: 0, width: 400, height: 400)
    let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: true)
    window.isReleasedWhenClosed = false
    window.contentView = host
    host.layoutSubtreeIfNeeded()
    defer { window.contentView = nil; window.close() }
    // SwiftUI builds its accessibility tree lazily, on the first request plus a turn of the run loop.
    _ = host.accessibilityChildren()
    RunLoop.current.run(until: Date().addingTimeInterval(0.3))
    var out: [String] = []
    func walk(_ e: AnyObject, depth: Int) {
        guard depth < 16 else { return }
        if let l = e.accessibilityLabel?(), !l.isEmpty { out.append(l) }
        for c in (e.accessibilityChildren?() ?? []) ?? [] { walk(c as AnyObject, depth: depth + 1) }
    }
    walk(host, depth: 0)
    return out
}
