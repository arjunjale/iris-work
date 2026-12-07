import Foundation
import Testing
@testable import Iris

/// Island v2 (DECISIONS I-16…I-18): the page model, the Shelf grid and its
/// selection, the Outcome log.
@MainActor @Suite struct IslandV2Tests {

    // MARK: Pages

    @Test func pagesCycleAndDigits() {
        // Work edition: Shelf · Tools · Clipboard.
        #expect(IslandPage.allCases == [.shelf, .tools, .clipboard])
        #expect(IslandPage.shelf.neighbor(1) == .tools && IslandPage.shelf.neighbor(-1) == .clipboard)
        #expect(IslandPage.clipboard.neighbor(1) == .shelf)
        #expect(IslandPage.forDigit(1) == .shelf && IslandPage.forDigit(3) == .clipboard)
        #expect(IslandPage.forDigit(0) == nil && IslandPage.forDigit(4) == nil)
        #expect(IslandPage.clipboard.shortcut == "⌘3")
    }

    @Test func openShapeFollowsThePage() {
        let m = IslandModel()
        m.phase = .open
        for page in IslandPage.allCases {
            m.page = page
            #expect(m.shape.radius == 34)
            #expect(m.shape.size.width >= 600 && m.shape.size.width <= 800, "\(page)")
        }
        m.page = .clipboard
        #expect(m.shape.size == IslandPageLayout.clipboardSize)
    }

    @Test func shelfPageGrowsWiderThenTallerThenScrolls() {
        let maxH: CGFloat = 827 // 70 % of 1182
        let empty = IslandPageLayout.size(.shelf, shelfCount: 0, maxHeight: maxH)
        let three = IslandPageLayout.size(.shelf, shelfCount: 3, maxHeight: maxH)
        let five = IslandPageLayout.size(.shelf, shelfCount: 5, maxHeight: maxH)
        let six = IslandPageLayout.size(.shelf, shelfCount: 6, maxHeight: maxH)
        let seven = IslandPageLayout.size(.shelf, shelfCount: 7, maxHeight: maxH)
        let lots = IslandPageLayout.size(.shelf, shelfCount: 200, maxHeight: maxH)
        #expect(empty == IslandPageLayout.emptyShelfSize)
        #expect(three.width == 600 && five.width > three.width && six.width > five.width && six.width <= 800)
        #expect(seven.width == six.width && seven.height > six.height)
        #expect(lots.width == six.width && lots.height <= maxH)
        let grid = ShelfGridLayout(count: 200, maxGridHeight: maxH - IslandPageLayout.shelfChrome)
        #expect(grid.columns == 6 && grid.rows == 34 && grid.scrolls && grid.visibleRows == 4)
        #expect(grid.maxScroll == grid.contentHeight - grid.visibleHeight)
    }

    @Test func shelfGridHitTesting() {
        let g = ShelfGridLayout(count: 8, maxGridHeight: 600)
        #expect(g.columns == 6 && g.rows == 2)
        #expect(g.index(at: CGPoint(x: 5, y: 5)) == 0)
        #expect(g.index(at: CGPoint(x: 112 + 12 + 1, y: 1)) == 1)
        #expect(g.index(at: CGPoint(x: 114, y: 5)) == nil) // the gap
        #expect(g.index(at: CGPoint(x: 1, y: 132 + 12 + 1)) == 6)
        #expect(g.index(at: CGPoint(x: 3 * 124 + 1, y: 145)) == nil) // past the last item
        #expect(g.indices(in: CGRect(x: 100, y: 100, width: 40, height: 60)) == [0, 1, 6, 7])
    }

    // MARK: Shelf selection

    @Test func selectionFollowsFinderRules() {
        let ids = (0..<6).map { _ in UUID() }
        var s = ShelfSelection()
        s.click(ids[1], order: ids)
        #expect(s.selected == [ids[1]])
        s.click(ids[3], order: ids, command: true)
        #expect(s.selected == [ids[1], ids[3]])
        s.click(ids[1], order: ids, command: true)
        #expect(s.selected == [ids[3]])
        s.click(ids[5], order: ids, shift: true) // from the anchor (the last ⌘-click, 1) to 5
        #expect(s.selected == Set(ids[1...5]))
        s.click(ids[0], order: ids)
        #expect(s.selected == [ids[0]])

        // A drag from a selected item takes the whole selection, in Shelf order.
        s.select([ids[4], ids[2]])
        #expect(s.dragged(from: ids[4], order: ids) == [ids[2], ids[4]])
        #expect(s.dragged(from: ids[0], order: ids) == [ids[0]])

        // Marquee: replaces, or adds with ⌘/⇧.
        s.marquee([ids[0], ids[1]], base: s.selected, additive: false)
        #expect(s.selected == [ids[0], ids[1]])
        s.marquee([ids[5]], base: [ids[0], ids[1]], additive: true)
        #expect(s.selected == [ids[0], ids[1], ids[5]])

        s.prune(Array(ids.prefix(2)))
        #expect(s.selected == [ids[0], ids[1]])
        s.selectAll(ids)
        #expect(s.count == 6)
        s.clear()
        #expect(s.isEmpty)
    }

    // MARK: Outcomes

    private func row(_ id: String, _ kind: Transfer.Kind, _ state: Transfer.State) -> Transfer {
        Transfer(id: id, kind: kind, title: "thing.bin", detail: state == .failed ? "The file couldn't be read" : "", progress: 1,
                 state: state, destination: "Next to the original", resultPath: "/tmp/iris-test/thing.bin", startedAt: .now)
    }

    @Test func outcomesFromTransfers() throws {
        let done = try #require(Outcome.from(row("cv-1", .convert, .done)))
        #expect(done.kind == .convert && done.state == .done && done.title == "Converted thing.bin")
        #expect(done.path == "/tmp/iris-test/thing.bin" && done.detail == "Next to the original" && !done.canRetry)
        #expect(done.showsOnShelf)
        let failed = try #require(Outcome.from(row("cv-7", .convert, .failed)))
        #expect(failed.canRetry && failed.transferId == "cv-7" && failed.detail == "The file couldn't be read")
        #expect(Outcome.from(row("x", .convert, .cancelled)) == nil)
        #expect(Outcome.from(row("x", .convert, .running)) == nil)
    }

    @Test func outcomeLogDedupesPersistsAndClears() throws {
        let url = scratchDir().appendingPathComponent("outcomes.json")
        let log = OutcomeLog(fileURL: url)
        log.record(transfer: row("cv-7", .convert, .failed))
        #expect(log.failedCount() == 1)
        // The retry finished: same key, the failure is replaced.
        log.record(transfer: row("cv-7", .convert, .done))
        log.record(transfer: row("cv-1", .convert, .done))
        #expect(log.items.map(\.key) == ["cv-1", "cv-7"] && log.failedCount() == 0)

        let reloaded = OutcomeLog(fileURL: url)
        #expect(reloaded.items.map(\.key) == ["cv-1", "cv-7"])
        let perms = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
        #expect(perms == 0o600)

        reloaded.remove(key: "cv-1")
        #expect(reloaded.items.count == 1)
        reloaded.limit = 2
        for i in 0..<5 { reloaded.record(transfer: row("cv-\(i)", .convert, .done)) }
        #expect(reloaded.items.count == 2 && reloaded.items.first?.key == "cv-4")
        reloaded.clear()
        #expect(reloaded.items.isEmpty && OutcomeLog(fileURL: url).items.isEmpty)
    }

    @Test func transferQueueReportsFinishesItWatched() async throws {
        let q = TransferQueue()
        var finished: [Transfer] = []
        q.onFinish = { finished.append($0) }
        let id = q.beginConvert(title: "Compress image: a.png", detail: "On this Mac", cancel: {})
        q.updateConvert(id, progress: 0.5)
        #expect(finished.isEmpty && q.overallProgress == 0.5)
        q.finishConvert(id, outputs: [URL(fileURLWithPath: "/tmp/iris-test/a (compressed).png")], destination: "Next to the original")
        #expect(finished.map(\.id) == [id] && finished.first?.resultPath == "/tmp/iris-test/a (compressed).png")
        #expect(finished.first?.destination == "Next to the original" && q.overallProgress == nil)
        let other = q.beginConvert(title: "x", detail: "", cancel: {})
        q.cancel(other)
        #expect(q.transfer(other)?.state == .cancelled && finished.count == 2)
    }

}

