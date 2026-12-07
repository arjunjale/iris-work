import Foundation

/// Synthetic values for `--snapshot`. Every name and number is made up.
struct SidebarPreviewData {
    /// "Now" for relative times.
    var now = Date.now
    var shelf: [ShelfItem] = []
    var outcomes: [Outcome] = []
    var clips: [ClipItem] = []
    var notice: String?

    /// A full sidebar, every section populated.
    @MainActor static func full(now: Date = .now) -> SidebarPreviewData {
        var p = SidebarPreviewData()
        p.now = now
        p.outcomes = [
            Outcome(id: UUID(), key: "job-1", kind: .convert, state: .done, title: "Converted IMG_2210.heic → JPG",
                    detail: "Shelf", path: "/tmp/IMG_2210.jpg", at: now - 1_200),
            Outcome(id: UUID(), key: "job-2", kind: .convert, state: .failed, title: "Compress video failed",
                    detail: "The file couldn't be read", at: now - 2_400),
        ]
        p.shelf = [
            .init(id: UUID(), kind: .image, title: "router-settings.png", fileURL: URL(fileURLWithPath: "/tmp/router-settings.png"), addedAt: now - 120),
            .init(id: UUID(), kind: .link, title: "https://example.com/firmware-notes", link: "https://example.com/firmware-notes", addedAt: now - 500),
            .init(id: UUID(), kind: .file, title: "report.html", fileURL: URL(fileURLWithPath: "/tmp/report.html"), addedAt: now - 900),
        ]
        p.clips = [
            .init(id: UUID(), kind: .address, preview: "1 Infinite Loop, Cupertino, CA", copiedAt: now - 1_800, sourceApp: "Mail"),
            .init(id: UUID(), kind: .text, preview: "renew the domain before friday", copiedAt: now - 3_000, sourceApp: "Notes"),
            .init(id: UUID(), kind: .link, preview: "https://example.com/docs/setup", copiedAt: now - 7_200, sourceApp: "Slack"),
        ]
        p.notice = "Path copied"
        return p
    }

    /// Nothing waiting, nothing moving, nothing saved: the calm sidebar.
    static func empty() -> SidebarPreviewData { SidebarPreviewData() }
}
