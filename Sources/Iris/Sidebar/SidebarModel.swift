import AppKit
import Foundation
import Observation
import SwiftUI

/// Everything the sidebar shows: read-through accessors for the local services
/// (`IrisServices.shared`: shelf, clipboard, outcomes, actions). Only what the owner can
/// act on or saved for later (DECISIONS I-14). The work edition has no backend: no inbox,
/// no downloads, no transfers, no sign-in.
///
/// A preview model (`SidebarModel(preview:)`) never touches IrisServices:
/// snapshots render it without a running app.
@MainActor
@Observable
final class SidebarModel {
    static let shared = SidebarModel()

    /// A one-line note at the top (copied, what failed).
    private(set) var notice: String?

    let preview: SidebarPreviewData?

    @ObservationIgnored private var noticeTask: Task<Void, Never>?

    init(preview: SidebarPreviewData? = nil) {
        self.preview = preview
        if let p = preview { notice = p.notice }
    }

    // MARK: Sources (live services, or the preview's values)

    var isLive: Bool { preview == nil }

    var shelfItems: [ShelfItem] { preview?.shelf ?? IrisServices.shared.shelf.items }
    /// What Iris did, newest first (OutcomeLog).
    var outcomes: [Outcome] { preview?.outcomes ?? IrisServices.shared.outcomes.visible }
    var clips: [ClipItem] { preview?.clips ?? IrisServices.shared.clipboard.history }

    /// The header's one number: failed actions in the last day.
    static func actCount(failed: Int) -> Int { failed }

    func actCount() -> Int {
        let now = preview?.now ?? .now
        return Self.actCount(failed: outcomes.filter { $0.state == .failed && now.timeIntervalSince($0.at) < 86_400 }.count)
    }

    // MARK: Outcomes

    func copyOutcomeLink(_ o: Outcome) { if let l = o.link { copy(l, note: "Link copied") } }

    /// A local file (a conversion): Finder. Otherwise the path is copied.
    func revealOutcome(_ o: Outcome) {
        guard let path = o.path else { return }
        if FileManager.default.fileExists(atPath: path) {
            if isLive { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) }
        } else {
            copy(path, note: "Path copied")
        }
    }

    /// A conversion's outputs, selected on the island's Shelf page.
    func showOnShelf(_ o: Outcome) {
        guard isLive else { return }
        let shelf = IrisServices.shared.shelf
        let ids = shelf.items.filter { item in
            (o.path != nil && item.fileURL?.path == o.path)
                || ([ToolEngine.shelfGroup, "Converted"].contains(item.group) && abs(item.addedAt.timeIntervalSince(o.at)) < 15)
        }.map(\.id)
        IrisRouter.showShelf(ids)
    }

    func removeOutcome(_ o: Outcome) {
        guard isLive else { return }
        withAnimation(Theme.spring) { IrisServices.shared.outcomes.remove(o.id) }
        UndoCenter.shared.register("Removed “\(o.title)”", scope: "outcomes") {
            withAnimation(Theme.spring) { IrisServices.shared.outcomes.restore([o]) }
        }
    }

    /// Outcomes › Clear: undoable through UndoCenter (the capsule, ⌘Z), I-101.
    func clearOutcomes() {
        guard isLive else { return }
        let log = IrisServices.shared.outcomes
        let cleared = withAnimation(Theme.spring) { log.clear() }
        guard !cleared.isEmpty else { return }
        UndoCenter.shared.register("Cleared \(cleared.count) outcome\(cleared.count == 1 ? "" : "s")", scope: "outcomes") {
            withAnimation(Theme.spring) { log.restore(cleared) }
        }
    }

    // MARK: Shelf

    func addToShelf(_ payload: DropPayload) {
        guard isLive else { return }
        let added = IrisServices.shared.shelf.add(payload)
        show("Added \(added.count) to the Shelf")
    }

    func payload(for item: ShelfItem) -> DropPayload {
        guard isLive, let w = IrisServices.shared.shelf.pasteboardWriter(for: item.id) else { return DropPayload() }
        return SidebarPayload.payload([w])
    }

    func perform(_ payload: DropPayload, on target: DropTarget) {
        guard isLive, !payload.isEmpty else { return }
        Task {
            let r = await IrisServices.shared.actions.perform(payload, on: target)
            if let link = r.link { copy(link, note: "\(r.title) — link copied") } else { show(r.failed ? [r.title, r.detail].compactMap { $0 }.joined(separator: ". ") : r.title) }
        }
    }

    // MARK: Helpers

    func copy(_ string: String, note: String = "Copied") {
        guard isLive else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(string, forType: .string)
        show(note)
    }

    func open(_ link: String?) {
        guard isLive, let link, let url = URL(string: link) else { return }
        NSWorkspace.shared.open(url)
    }

    func show(_ text: String) {
        notice = text
        noticeTask?.cancel()
        noticeTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled else { return }
            withAnimation(Theme.quick) { self?.notice = nil }
        }
    }

    func dismissNotice() { notice = nil }

    static func plain(_ error: Error) -> String { PlainError.describe(error) }
}
