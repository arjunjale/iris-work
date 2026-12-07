import AppKit
import Foundation
import Testing
@testable import Iris

/// Shelf stacks (I-36): the model, persistence and migration, and dropping onto a stack.
@MainActor @Suite struct ShelfStackTests {
    func makeShelf(_ dir: URL) -> ShelfStore {
        let s = ShelfStore(directory: dir)
        s.makesThumbnails = false
        return s
    }

    /// Three synthetic files on disk (the Shelf points at originals).
    func files(_ dir: URL, _ names: [String]) throws -> [URL] {
        let folder = dir.appendingPathComponent("originals", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return try names.map { n in
            let u = folder.appendingPathComponent(n)
            try Data("iris-test \(n)".utf8).write(to: u)
            return u
        }
    }

    @Test func stackMakesOneTileWithItsItems() {
        let shelf = makeShelf(scratchDir())
        let a = shelf.add(.text("a"))[0], b = shelf.add(.text("b"))[0], c = shelf.add(.text("c"))[0]
        let d = shelf.add(.text("d"))[0]
        #expect(shelf.entryIds() == [d.id, c.id, b.id, a.id])
        let s = try! #require(shelf.makeStack(from: [b.id, c.id]))
        #expect(s.name == "Notes", "all text → Notes")
        // The stack sits where its newest item was; its items are newest first.
        #expect(shelf.entryIds() == [d.id, s.id, a.id])
        #expect(shelf.members(of: s.id).map(\.id) == [c.id, b.id])
        #expect(shelf.expand([d.id, s.id]) == [d.id, c.id, b.id], "a stack stands for its items")
        // Merging: a stack plus a loose item → one new stack; the old one goes away.
        let merged = try! #require(shelf.makeStack(from: [s.id, a.id], name: "  Trip  "))
        #expect(merged.name == "Trip" && !shelf.isStack(s.id) && shelf.stacks.count == 1)
        #expect(shelf.members(of: merged.id).count == 3)
        #expect(shelf.makeStack(from: []) == nil)
    }

    @Test func addUnstackRenamePinAndTakeOut() {
        let shelf = makeShelf(scratchDir())
        let a = shelf.add(.text("a"))[0], b = shelf.add(.text("b"))[0], c = shelf.add(.text("c"))[0]
        let s = try! #require(shelf.makeStack(from: [a.id]))
        shelf.addToStack([b.id, c.id], stack: s.id)
        #expect(shelf.entryIds() == [s.id] && shelf.members(of: s.id).count == 3)
        #expect(!shelf.renameStack(s.id, to: "   "), "a blank name is refused")
        #expect(shelf.renameStack(s.id, to: "Receipts") && shelf.stack(s.id)?.name == "Receipts")
        let x = shelf.add(.text("x"))[0]
        shelf.setStackPinned(s.id, true)
        #expect(shelf.entryIds().first == s.id, "a pinned stack sorts first")
        shelf.takeOutOfStack([b.id])
        #expect(shelf.item(b.id)?.stackId == nil && shelf.members(of: s.id).count == 2)
        let freed = shelf.unstack(s.id)
        #expect(Set(freed) == [a.id, c.id] && shelf.stacks.isEmpty)
        #expect(Set(shelf.entryIds()) == [a.id, b.id, c.id, x.id])
    }

    @Test func removingTheLastItemDropsTheStackAndUndoBringsItBack() {
        let shelf = makeShelf(scratchDir())
        let a = shelf.add(.text("a"))[0], b = shelf.add(.text("b"))[0]
        let s = try! #require(shelf.makeStack(from: [a.id, b.id]))
        let r1 = try! #require(shelf.remove(a.id))
        let r2 = try! #require(shelf.remove(b.id))
        #expect(shelf.stacks.isEmpty && shelf.items.isEmpty, "an empty stack goes away")
        #expect(shelf.restore(r1) && shelf.restore(r2))
        #expect(shelf.stack(s.id)?.name == s.name && shelf.members(of: s.id).count == 2, "Undo puts the stack back")
    }

    @Test func dropOnAStackAddsIntoItDuplicateProof() throws {
        let dir = scratchDir()
        let shelf = makeShelf(dir)
        let f = try files(dir, ["iris-test-1.txt", "iris-test-2.txt", "iris-test-3.txt"])
        let loose = shelf.add(.files([f[0]]))[0]
        let first = shelf.add(.files([f[1]]))[0]
        let s = try #require(shelf.makeStack(from: [first.id]))
        // A new file and one that's already loose on the Shelf: both end up in the stack, once.
        let added = shelf.add(.files([f[2], f[0]]), stack: s.id)
        #expect(added.count == 2)
        #expect(shelf.items.count == 3, "never added twice (I-29)")
        #expect(Set(shelf.members(of: s.id).map(\.id)) == Set([first.id, loose.id] + added.filter { $0.id != loose.id }.map(\.id)))
        #expect(shelf.entryIds() == [s.id])
        // An unknown stack id: just the Shelf.
        let other = try files(dir, ["iris-test-4.txt"])
        let plain = shelf.add(.files(other), stack: UUID())[0]
        #expect(plain.stackId == nil)
    }

    @Test func tileDropDecision() {
        let stack = UUID(), item = UUID(), d1 = UUID(), d2 = UUID()
        let isStack: (UUID) -> Bool = { $0 == stack }
        let isItem: (UUID) -> Bool = { [item, d1, d2].contains($0) }
        #expect(ShelfTileDrop.decide(target: stack, dragged: [d1, d2], insideStack: false, isStack: isStack, isItem: isItem)
                == .join(stack: stack, tiles: [d1, d2]))
        #expect(ShelfTileDrop.decide(target: item, dragged: [d1], insideStack: false, isStack: isStack, isItem: isItem)
                == .stackWith(item: item, tiles: [d1]))
        #expect(ShelfTileDrop.decide(target: item, dragged: [d1], insideStack: true, isStack: isStack, isItem: isItem) == .refuse,
                "one level only")
        #expect(ShelfTileDrop.decide(target: item, dragged: [item, d1], insideStack: false, isStack: isStack, isItem: isItem) == .refuse,
                "not onto itself")
        #expect(ShelfTileDrop.decide(target: UUID(), dragged: [d1], insideStack: false, isStack: isStack, isItem: isItem) == .refuse)
    }

    @Test func tileDropApplies() {
        let shelf = makeShelf(scratchDir())
        let a = shelf.add(.text("a"))[0], b = shelf.add(.text("b"))[0], c = shelf.add(.text("c"))[0]
        let made = ShelfTileDrop.apply(.stackWith(item: a.id, tiles: [b.id]), shelf: shelf)
        let s = try! #require(made)
        #expect(shelf.members(of: s).count == 2)
        #expect(ShelfTileDrop.apply(.join(stack: s, tiles: [c.id]), shelf: shelf) == s)
        #expect(shelf.entryIds() == [s] && shelf.members(of: s).count == 3)
    }

    @Test func stacksPersistAndOldIndexesLoad() throws {
        let dir = scratchDir()
        let shelf = makeShelf(dir)
        let a = shelf.add(.text("a"))[0], b = shelf.add(.text("b"))[0]
        let s = try #require(shelf.makeStack(from: [a.id, b.id], name: "Kept"))
        let again = makeShelf(dir)
        #expect(again.stack(s.id)?.name == "Kept" && again.members(of: s.id).count == 2)

        // An index from before stacks (no `stacks`, no `stackId`) loads unchanged.
        let old = scratchDir()
        try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
        let id = UUID()
        try Data(#"{"version":1,"items":[{"bytes":0,"item":{"id":"\#(id.uuidString)","kind":"text","title":"old","text":"old","addedAt":"2026-12-01T10:00:00Z"}}]}"#.utf8)
            .write(to: old.appendingPathComponent("index.json"))
        let legacy = makeShelf(old)
        #expect(legacy.items.map(\.id) == [id] && legacy.stacks.isEmpty && legacy.entryIds() == [id])

        // An item pointing at a stack that isn't in the index comes back loose; an empty stack is dropped.
        let broken = scratchDir()
        try FileManager.default.createDirectory(at: broken, withIntermediateDirectories: true)
        let ghost = UUID(), empty = UUID()
        try Data(#"{"version":1,"stacks":[{"id":"\#(empty.uuidString)","name":"Empty","createdAt":"2026-12-01T10:00:00Z"}],"items":[{"bytes":0,"item":{"id":"\#(id.uuidString)","kind":"text","title":"x","text":"x","addedAt":"2026-12-01T10:00:00Z","stackId":"\#(ghost.uuidString)"}}]}"#.utf8)
            .write(to: broken.appendingPathComponent("index.json"))
        let fixed = makeShelf(broken)
        #expect(fixed.item(id)?.stackId == nil && fixed.stacks.isEmpty)
    }

    @Test func defaultNames() {
        func item(_ kind: ShelfItem.Kind, _ title: String) -> ShelfItem {
            ShelfItem(id: UUID(), kind: kind, title: title, addedAt: .now)
        }
        #expect(ShelfStore.defaultStackName(for: [item(.file, "a.pdf"), item(.file, "b.PDF")], taken: []) == "PDFs")
        #expect(ShelfStore.defaultStackName(for: [item(.image, "a.jpg"), item(.file, "b.heic")], taken: ["images"]) == "Images 2")
        #expect(ShelfStore.defaultStackName(for: [item(.link, "x"), item(.file, "b.zip")], taken: ["Stack", "Stack 2"]) == "Stack 3")
    }

    @Test func testOnlyViewHidesTheOwnersItems() {
        let shelf = makeShelf(scratchDir())
        let real = shelf.add(.text("my real note"))[0]
        let fake = shelf.add(.text("iris-test-note"))[0]
        #expect(shelf.entryIds(testOnly: true) == [fake.id])
        #expect(Set(shelf.entryIds()) == [real.id, fake.id])
    }
}

/// Remember where we were (I-40).
@MainActor @Suite struct IslandRememberTests {
    @Test func windowExpiresAndZeroMeansNever() {
        let m = IslandModel()
        m.page = .clipboard
        let r = IslandRecall.capture(m, toolId: "image.resize", toolQuery: "res", at: Date(timeIntervalSince1970: 1000))
        #expect(IslandRecall.valid(r, now: Date(timeIntervalSince1970: 1059), window: 60) != nil)
        #expect(IslandRecall.valid(r, now: Date(timeIntervalSince1970: 1060), window: 60) != nil)
        #expect(IslandRecall.valid(r, now: Date(timeIntervalSince1970: 1061), window: 60) == nil, "after the minute: fresh")
        #expect(IslandRecall.valid(r, now: Date(timeIntervalSince1970: 1001), window: 0) == nil, "0 = never")
        #expect(IslandRecall.valid(r, now: Date(timeIntervalSince1970: 999), window: 60) == nil, "a clock that went back")
        #expect(IslandRecall.valid(nil, now: .now, window: 60) == nil)
    }

    @Test func restorePutsEverythingBack() {
        let m = IslandModel()
        let stack = UUID(), a = UUID(), b = UUID(), gone = UUID(), clip = UUID()
        m.page = .shelf
        m.shelfStack = stack
        m.shelfScroll = 140
        m.shelfSelection.select([a, gone])
        m.clipQuery = "invoice"
        m.clipFilter = .links
        m.clipSelection.select([clip])
        m.toolsSubject = ToolsSubject(shelfIds: [a, gone])
        let r = IslandRecall.capture(m, toolId: "pdf.merge", toolQuery: "merge")
        IslandRecall.reset(m)
        #expect(m.shelfStack == nil && m.shelfSelection.isEmpty && m.clipQuery.isEmpty)
        let page = r.restore(into: m, isStack: { $0 == stack }, entries: { $0 == stack ? [a, b] : [] },
                             isItem: { $0 == a || $0 == b })
        #expect(page == .shelf && m.shelfStack == stack && m.shelfScroll == 140)
        #expect(m.shelfSelection.contains(a) && !m.shelfSelection.contains(gone), "what left is dropped")
        #expect(m.clipQuery == "invoice" && m.clipFilter == .links && m.clipSelection.contains(clip))
        #expect(m.toolsSubject.shelfIds == [a])
        #expect(r.toolId == "pdf.merge" && r.toolQuery == "merge")
    }

    @Test func aStackThatWentAwayFallsBack() {
        let m = IslandModel()
        m.shelfStack = UUID()
        m.shelfScroll = 50
        m.page = .shelf
        let r = IslandRecall.capture(m, toolId: nil, toolQuery: "")
        let page = r.restore(into: m, isStack: { _ in false }, entries: { _ in [] }, isItem: { _ in false })
        #expect(m.shelfStack == nil && m.shelfScroll == 0)
        #expect(page == .shelf)
    }

    @Test func prefsDefaults() {
        let d = UserDefaults(suiteName: "iris-test-prefs-\(UUID().uuidString)")!
        let p = IslandPrefs(defaults: d)
        #expect(p.rememberSeconds == 60 && p.shelfKeepsOpenDuringDrags)
        p.rememberSeconds = -5
        #expect(d.double(forKey: IslandPrefs.Key.rememberSeconds) == 0)
        #expect(IslandPrefs(defaults: d).rememberSeconds == 0)
    }

}

/// Outside clicks (owner bug, I-41): the panel lets the pointer through outside the box, and a
/// click that still reaches it there closes the island.
@MainActor @Suite struct OutsideClickTests {
    let box = CGRect(x: 400, y: 600, width: 600, height: 400)

    @Test func onlyTheBoxTakesThePointer() {
        let inside = CGPoint(x: 700, y: 800), edge = CGPoint(x: 1004, y: 800), outside = CGPoint(x: 1100, y: 500)
        #expect(!OutsideClick.passesThrough(phase: .open, pointer: inside, box: box, dragging: false, draggingOut: false))
        #expect(!OutsideClick.passesThrough(phase: .open, pointer: edge, box: box, dragging: false, draggingOut: false), "6 pt of slack")
        #expect(OutsideClick.passesThrough(phase: .open, pointer: outside, box: box, dragging: false, draggingOut: false),
                "beside / below the box: the click goes to the app underneath")
        #expect(OutsideClick.passesThrough(phase: .result, pointer: outside, box: box, dragging: false, draggingOut: false))
        #expect(!OutsideClick.passesThrough(phase: .open, pointer: outside, box: box, dragging: true, draggingOut: false), "never mid-drag")
        #expect(!OutsideClick.passesThrough(phase: .open, pointer: outside, box: box, dragging: false, draggingOut: true))
        #expect(OutsideClick.passesThrough(phase: .collapsed, pointer: inside, box: box, dragging: false, draggingOut: false))
        // B-152: once dropped, only the droplet takes the pointer; mid-drag the whole panel does.
        #expect(OutsideClick.passesThrough(phase: .droplet, pointer: outside, box: box, dragging: false, draggingOut: false))
        #expect(!OutsideClick.passesThrough(phase: .droplet, pointer: inside, box: box, dragging: false, draggingOut: false))
        #expect(!OutsideClick.passesThrough(phase: .droplet, pointer: outside, box: box, dragging: true, draggingOut: false))
    }

    @Test func aClickOnTheTransparentPanelCloses() {
        let outside = CGPoint(x: 300, y: 900), inside = CGPoint(x: 700, y: 800)
        #expect(OutsideClick.local(phase: .open, pointer: outside, box: box, inIslandPanel: true, quickLook: false, airDrop: false) == .close)
        #expect(OutsideClick.local(phase: .open, pointer: inside, box: box, inIslandPanel: true, quickLook: false, airDrop: false)
                == .keep("inside the box"))
        #expect(OutsideClick.local(phase: .open, pointer: outside, box: box, inIslandPanel: false, quickLook: false, airDrop: false)
                == .keep("another Iris window"))
        #expect(OutsideClick.local(phase: .open, pointer: outside, box: box, inIslandPanel: true, quickLook: true, airDrop: false)
                == .keep("Quick Look is up"))
        #expect(OutsideClick.local(phase: .open, pointer: outside, box: box, inIslandPanel: true, quickLook: false, airDrop: true)
                == .keep("AirDrop is up"))
        #expect(OutsideClick.local(phase: .collapsed, pointer: outside, box: box, inIslandPanel: true, quickLook: false, airDrop: false)
                == .keep("not open"))
        #expect(OutsideClick.local(phase: .result, pointer: outside, box: box, inIslandPanel: true, quickLook: false, airDrop: false) == .close)
    }
}
