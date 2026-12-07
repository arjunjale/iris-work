import Foundation
import Testing
@testable import Iris

/// Pinned Shelf items and folder items (2026-12-07).
@MainActor @Suite struct ShelfPinFolderTests {
    func makeShelf(_ dir: URL) -> ShelfStore {
        let s = ShelfStore(directory: dir)
        s.makesThumbnails = false
        return s
    }

    @Test func pinnedSortFirstAndPersist() throws {
        let store = scratchDir()
        let shelf = makeShelf(store)
        let a = shelf.add(.text("first"))[0]
        let b = shelf.add(.text("second"))[0]
        let c = shelf.add(.text("third"))[0]
        #expect(shelf.items.map(\.id) == [c.id, b.id, a.id], "newest first")
        shelf.setPinned(a.id, true)
        #expect(shelf.items.map(\.id) == [a.id, c.id, b.id], "pinned first")
        #expect(shelf.item(a.id)?.isPinned == true)
        let d = shelf.add(.text("fourth"))[0]
        #expect(shelf.items.first?.id == a.id && shelf.items[1].id == d.id, "new items go after the pins")
        // Relaunch keeps the pin and the order.
        let again = makeShelf(store)
        #expect(again.items.map(\.id) == [a.id, d.id, c.id, b.id])
        // ⌘P on a mixed selection pins all; on an all-pinned one unpins.
        shelf.togglePinned([a.id, b.id])
        #expect(shelf.items.prefix(2).allSatisfy { $0.isPinned })
        shelf.togglePinned([a.id, b.id])
        #expect(!shelf.items.contains { $0.isPinned })
        #expect(shelf.items.map(\.id) == [d.id, c.id, b.id, a.id])
    }

    @Test func pinnedAreNeverPrunedAndSurviveClear() {
        let shelf = makeShelf(scratchDir())
        shelf.maxItems = 2
        let keep = shelf.add(.text("keep me"))[0]
        shelf.setPinned(keep.id, true)
        for i in 0..<4 { shelf.add(.text("note \(i)")) }
        #expect(shelf.items.count == 2 && shelf.items.first?.id == keep.id, "the oldest goes, never the pin")
        shelf.clear(group: nil)
        #expect(shelf.items.map(\.id) == [keep.id], "Clear leaves pinned items")
        // Items from before pins existed decode unpinned.
        let legacy = Data(#"{"id":"\#(UUID().uuidString)","kind":"text","title":"old","text":"old","addedAt":"2026-12-01T10:00:00Z"}"#.utf8)
        let item = try? JSONDecoder.iris.decode(ShelfItem.self, from: legacy)
        #expect(item != nil && item?.isPinned == false && item?.folder == false && item?.originalURL == nil)
    }

    @Test func foldersStayFoldersAndOpenWhereTheyLive() async throws {
        let src = scratchDir()
        let folder = src.appendingPathComponent("Trip", isDirectory: true)
        try write("a.jpg", in: folder, bytes: 300)
        try write("sub/b.txt", in: folder, text: "hi")
        let shelf = makeShelf(scratchDir())
        let item = try #require(shelf.add(.files([folder])).first)
        #expect(shelf.items.count == 1, "one folder item, not flattened")
        #expect(item.folder && item.title == "Trip" && item.originalURL == folder && item.fileURL == folder)
        #expect(shelf.openURL(for: item.id) == folder && shelf.revealURL(for: item.id) == folder)
        // Moved: the Shelf follows it.
        let moved = src.appendingPathComponent("Moved", isDirectory: true)
        try FileManager.default.moveItem(at: folder, to: moved)
        #expect(shelf.openURL(for: item.id)?.lastPathComponent == "Moved")
        // A file opens and reveals the original too.
        let file = try write("notes.txt", in: src, text: "x")
        let f = try #require(shelf.add(.files([file])).first)
        #expect(!f.folder && shelf.openURL(for: f.id) == file && shelf.revealURL(for: f.id) == file)
    }

    @Test func quickLookHasSomethingForEveryKind() throws {
        let shelf = makeShelf(scratchDir())
        let link = shelf.add(.text("https://example.test/page"))[0]
        let url = try #require(ShelfQuickLook.previewURL(for: link, shelf: shelf))
        #expect(FileManager.default.fileExists(atPath: url.path))
        #expect(url.pathExtension == (link.link != nil ? "webloc" : "txt"))
    }
}

@MainActor @Suite struct ShelfDuplicateTests {
    @Test func sameFileLinkOrTextIsNotAddedTwice() throws {
        let src = scratchDir()
        let file = try write("a.txt", in: src, text: "x")
        let shelf = ShelfStore(directory: scratchDir())
        shelf.makesThumbnails = false
        let first = shelf.add(DropPayload(fileURLs: [file], links: ["https://e.example.test"], text: "note"))
        #expect(first.count == 3 && shelf.items.count == 3)
        let again = shelf.add(DropPayload(fileURLs: [file, file], links: ["https://e.example.test"], text: "note"))
        #expect(shelf.items.count == 3, "no duplicates")
        #expect(Set(again.map(\.id)) == Set(first.map(\.id)), "the existing items come back")
    }
}
