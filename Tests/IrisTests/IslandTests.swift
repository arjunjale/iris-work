import Foundation
import Testing
@testable import Iris

/// Island features (WP-I): wings, notice sizing, the feed.
@MainActor
@Suite struct IslandTests {
    @Test func wingsShowLocalJobs() throws {
        #expect(Wings.make(transferProgress: nil, transferCount: 0) == nil)
        let t = try #require(Wings.make(transferProgress: 0.4, transferCount: 3))
        #expect(t.progress == 0.4 && t.progressSource == .convert && t.rightText == "3")
        let one = try #require(Wings.make(transferProgress: 0.9, transferCount: 1))
        #expect(one.rightText == nil)
        #expect(Wings.width(Wings.paused) == 30 && Wings.width(one) == IslandModel.wingWidth)
    }

    @Test func progressUnits() {
        #expect(Wings.unit(62) == 0.62)
        #expect(Wings.unit(0.62) == 0.62)
        #expect(Wings.unit(-1) == 0 && Wings.unit(400) == 1)
        #expect(Wings.shortMinutes(24) == "24m" && Wings.shortMinutes(150) == "2h")
    }

    @Test func noticeShapesStayInTheFamily() {
        let m = IslandModel()
        m.phase = .result
        #expect(m.shape.size.width == 600 && m.shape.radius == 34)
        m.result = IslandSamples.result(undo: false)
        #expect(m.shape.size == CGSize(width: 300, height: 46) && m.shape.radius == 23) // the compact success capsule
        m.phase = .held(HeldSummary(count: 2, detail: "2 results"))
        #expect(m.shape.size == CGSize(width: 540, height: 46))
    }

    @Test func feedAveragesJobs() {
        let feed = IslandFeed()
        #expect(feed.transferProgress == nil && feed.moving.isEmpty)
        feed.transfers = [
            Transfer(id: "a", kind: .convert, title: "A", detail: "", progress: 0.2, state: .running, startedAt: .now),
            Transfer(id: "b", kind: .convert, title: "B", detail: "", progress: 0.6, state: .running, startedAt: .now),
        ]
        #expect(abs((feed.transferProgress ?? 0) - 0.4) < 1e-9)
        #expect(feed.moving.map(\.id) == ["t:a", "t:b"])
    }
}
