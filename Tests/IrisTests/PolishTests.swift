import Foundation
import Testing
@testable import Iris

/// The polish pass: the sidebar's sections (I-14), spacing tokens, the wings' hover pill
/// and the iris-ctl test hooks.
@MainActor @Suite struct PolishTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func t(_ id: String, _ state: Transfer.State, finished ago: TimeInterval? = nil) -> Transfer {
        Transfer(id: id, kind: .convert, title: id, detail: "", progress: state == .done ? 1 : 0.5, state: state,
                 destination: nil, startedAt: now - 7_200, finishedAt: ago.map { now - $0 })
    }

    @Test func actCountIsRecentFailures() {
        #expect(SidebarModel.actCount(failed: 1) == 1)
        #expect(SidebarModel.actCount(failed: 0) == 0)
    }

    @Test func previewCountsWhatTheHeaderSays() {
        let model = SidebarModel(preview: .full(now: now))
        // 1 failed outcome in the last day.
        #expect(model.actCount() == 1)
        #expect(SidebarModel(preview: .empty()).actCount() == 0)
    }

    @Test func sectionsAreLocalAndClipboardStartsCollapsed() {
        #expect(SidebarSectionID.allCases == [.outcomes, .clipboard])
        let suite = "iris-tests-\(UUID().uuidString)"
        let d = UserDefaults(suiteName: suite)!
        defer { TestDefaults.remove(suite) }
        // Old nine-section key is ignored: the new default applies.
        d.set(["files", "context"], forKey: "sidebar.collapsedSections")
        let layout = SidebarLayout(defaults: d)
        #expect(layout.collapsed == [.clipboard])
        layout.toggle(.clipboard)
        layout.toggle(.outcomes)
        #expect(SidebarLayout(defaults: d).collapsed == [.outcomes])
    }

    @Test func spacingIsOnTheGrid() {
        let values: [CGFloat] = [Theme.Space.xxs, Theme.Space.xs, Theme.Space.sm, Theme.Space.md, Theme.Space.lg, Theme.Space.xl,
                                 Theme.Metric.gutter, Theme.Metric.rowPadding, Theme.Metric.glyph, Theme.Metric.control,
                                 Theme.Metric.pillHeight, Theme.Metric.rowHeight]
        for v in values { #expect(v.truncatingRemainder(dividingBy: 4) == 0, "\(v) is off the 4/8-pt grid") }
        #expect(Theme.Metric.rowHeight >= 44)
        #expect(Theme.Metric.textInset == 24)
    }

    @Test func wingsHoverPillMatchesMacOS() {
        // Measured: macOS's hover pill covers rows 6.5–50.0 pt.
        #expect(IslandModel.hoverPillTop == 6.5)
        #expect(IslandModel.hoverPillTop + IslandModel.hoverPillHeight == 50)
        // Resting: 9.5–47.0 (the camera row).
        let m = IslandModel()
        #expect(IslandModel.topGap + m.cameraRow == 47)
    }

    @Test func testHookPayloadsClassifyLikeADrop() throws {
        let dir = scratchDir()
        let photo = try write("photo.jpg", in: dir)
        let file = TestHooks.payload([photo.path])
        #expect(file.fileURLs.count == 1 && file.kinds.contains(.image))
        let link = TestHooks.payload(["https://example.com/page"])
        #expect(link.links == ["https://example.com/page"] && link.kinds.contains(.link))
        let text = TestHooks.payload(["renew the domain"])
        #expect(text.text == "renew the domain" && text.kinds == [.text])
    }
}

/// Test-only UserDefaults suites leave a plist in ~/Library/Preferences even after
/// `removePersistentDomain`; remove both.
enum TestDefaults {
    static func remove(_ suite: String) {
        UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        let plist = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Preferences/\(suite).plist")
        try? FileManager.default.removeItem(at: plist)
    }
}

@MainActor @Suite struct ByteFormatTests {
    @Test func zeroIsANumber() {
        #expect(!TransferQueue.bytes(0).contains("Zero"))
        #expect(!SidebarFormat.bytes(0).contains("Zero"))
    }
}

