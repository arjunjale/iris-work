import AppKit
import Foundation
import Observation
import UniformTypeIdentifiers

// THE SERVICES CONTRACT (plan 2026-12-06-iris-v1 §2.2/§2.3/§2.5).
//
// Three teams work in parallel against this file:
//   - Services team (M3) OWNS this file and the implementations. It may ADD API but
//     never renames or removes anything declared here.
//   - Island team (I) and Sidebar team (S) only CALL this API (+ IrisCore).
// The value types live here; each service class lives in its own file in this folder
// (same names, same members as the original stand-ins, plus additions marked "Added").

// MARK: - What is being dragged / dropped

/// What a drag or drop contains, classified once.
enum DragKind: String, CaseIterable, Hashable, Sendable {
    case link, magnet, torrent, videoPage, file, folder, image, raw, video, pdf, html, stl, text
}

struct DropPayload: Hashable, Sendable {
    var fileURLs: [URL] = []
    var links: [String] = []          // http(s) + magnet, deduped, torrents already converted to magnets
    var text: String?
    var kinds: Set<DragKind> = []
    var isEmpty: Bool { fileURLs.isEmpty && links.isEmpty && (text?.isEmpty ?? true) }

    /// Classify a pasteboard (drag or general): file URLs (folders, images, RAW, video,
    /// pdf, html, 3D models), http(s) links (yt-dlp hosts → `.videoPage`), magnets,
    /// `.torrent` files (→ magnet, via `TorrentMagnet`), `.webloc` (→ link), plain text.
    /// See DropClassifier.swift; `DropPayload.resolve(_:)` also receives file promises.
    @MainActor static func from(_ pasteboard: NSPasteboard) -> DropPayload {
        DropClassifier.payload(from: pasteboard, readFiles: true)
    }
}

/// Where a drop can go in the work edition (local only): the Shelf, or a conversion
/// through the Tools engine (results next to the originals / on the Shelf).
enum DropTarget: String, CaseIterable, Identifiable, Sendable {
    case shelf, convert
    var id: String { rawValue }

    var label: String {
        switch self {
        case .shelf: "Shelf"
        case .convert: "Convert"
        }
    }

    var symbol: String {
        switch self {
        case .shelf: "tray.full.fill"
        case .convert: "wand.and.stars"
        }
    }

    /// Lit during a drag only when it can take what's dragged.
    func accepts(_ kinds: Set<DragKind>) -> Bool {
        switch self {
        case .shelf: !kinds.isEmpty
        case .convert: !kinds.isDisjoint(with: [.image, .raw, .video, .pdf])
        }
    }
}

// MARK: - Drag detection

// `DragWatcher` — DragWatcher.swift (global mouse monitors + drag-pasteboard polling
// while the button is down; `isDragging`, `kinds`, `pointer`).

// MARK: - Shelf

struct ShelfItem: Identifiable, Hashable, Sendable, Codable {
    enum Kind: String, Hashable, Sendable, Codable { case file, link, text, image }
    let id: UUID
    var kind: Kind
    var title: String
    /// The file on disk: the ORIGINAL the owner dropped (Iris never copies it, owner
    /// 2026-12-07), or a file Iris made itself (a conversion output in Iris's folder).
    var fileURL: URL?
    var link: String?
    var text: String?
    var group: String?
    var addedAt: Date
    /// Added (ink, 2026-12-07): where a dropped file or folder came from. Folders open
    /// and reveal there while it still exists, else Iris's copy (ShelfStore.openURL).
    var originalURL: URL? = nil
    /// A dropped folder, kept whole (never flattened).
    var isFolder: Bool? = nil
    /// Pinned: sorts first, never pruned, survives Clear.
    var pinnedAt: Date? = nil
    /// A bookmark to the original, so the Shelf follows it when it's moved or renamed.
    var bookmark: Data? = nil
    /// Added (stacks, 2026-12-07, I-36): the stack it's in (`ShelfStore.stacks`); nil = loose on
    /// the Shelf. Separate from `group`, which records where an item came from ("Tools").
    var stackId: UUID? = nil

    var isPinned: Bool { pinnedAt != nil }
    var folder: Bool { isFolder ?? false }
}

// `ShelfStore` — ShelfStore.swift (persistent in ~/Library/Application Support/Iris/Shelf,
// QuickLook `thumbnails`, prune 500 items / 10 GB).

// MARK: - Jobs (long local Tools runs)

struct Transfer: Identifiable, Hashable, Sendable, Codable {
    enum Kind: String, Hashable, Sendable, Codable { case convert }
    enum State: String, Hashable, Sendable, Codable { case queued, running, paused, done, failed, cancelled }
    let id: String
    var kind: Kind
    var title: String
    var detail: String
    var progress: Double         // 0...1
    var state: State
    var destination: String?     // "Shelf", "Next to the original"
    var resultPath: String?      // local path of the first output
    var link: String?
    var startedAt: Date
    /// When it reached done / failed / cancelled (TransferQueue sets it). Nil while active.
    var finishedAt: Date? = nil

    /// Running, queued or paused.
    var isActive: Bool { state == .running || state == .queued || state == .paused }
}

// `TransferQueue` — TransferQueue.swift (rows for long local Tools jobs).

// MARK: - Convert

// Conversions are Tools-engine presets (`QuickConvert`, `IrisActionSpec`): Services/Tools and
// Services/Actions (I-100).

// MARK: - Clipboard

struct ClipItem: Identifiable, Hashable, Sendable, Codable {
    enum Kind: String, Hashable, Sendable, Codable { case link, magnet, videoPage, address, text, image, file }
    let id: UUID
    var kind: Kind
    var preview: String
    var copiedAt: Date
    var sourceApp: String?
    /// Added (ui3, the Clipboard page): pinned clips sort first, never fall off the
    /// 200-item history and survive "Clear unpinned". Optional: old history loads unchanged.
    var pinnedAt: Date? = nil

    var isPinned: Bool { pinnedAt != nil }
}

// `ClipboardWatcher` — ClipboardWatcher.swift (history 200, local only; concealed /
// transient / password-manager copies are never read).

// MARK: - Actions (what a drop does), with undo

struct ActionResult: Identifiable, Hashable, Sendable {
    let id: UUID
    var title: String          // "3 items on the Shelf"
    var detail: String?
    var symbol: String
    var undoUntil: Date?       // 10 s window; nil = can't undo
    var link: String?
    var failed: Bool = false
    /// When it happened (the Drop page's recents merge these with the Outcomes log).
    var at: Date = .now
}

// `IrisActions` — IrisActions.swift (routes a drop to its service, builds the result
// and its 10 s undo).

// MARK: - The container

/// Everything above, created once (AppDelegate starts it after IrisCore).
@MainActor
final class IrisServices {
    static let shared = IrisServices()
    let drag = DragWatcher()
    let shelf = ShelfStore()
    let transfers = TransferQueue()
    let clipboard = ClipboardWatcher()
    let actions = IrisActions()
    /// Added (island v2): what Iris did, for the sidebar's Outcomes.
    let outcomes = OutcomeLog()

    init() {
        shelf.trashesRemovedFiles = true
        actions.shelf = shelf
        actions.transfers = transfers
        actions.outcomes = outcomes
        transfers.onFinish = { [outcomes] t in outcomes.record(transfer: t) }
        LivePrefs.apply(to: self) // Settings: Shelf caps, clipboard limit, outcomes
    }

    func start() {
        drag.start(); transfers.start(); clipboard.start()
        // Watched folders (I-47): no stream at all unless a rule is enabled (none by default).
        AutomationEngine.shared.start()
    }
}
