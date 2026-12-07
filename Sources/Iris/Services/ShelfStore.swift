import AppKit
import Foundation
import Observation
import ImageIO
import QuickLookThumbnailing
import UniformTypeIdentifiers

/// The two-sided clipboard, persistent across launches.
///
/// Layout (`~/Library/Application Support/Iris/Shelf`):
///   index.json            every item (links and text inline)
///   files/<id>/<name>     only files Iris made itself (conversion outputs)
///
/// Dropped files and folders are NEVER copied (owner, 2026-12-07): the Shelf points at the
/// original, with a bookmark so it follows a move or rename. An original that's gone shows
/// as missing (`missing`) and can be removed. Removing an item never touches the original.
/// Prune: the newest 500 items (pinned excluded) and 10 GB of Iris-made files.
@MainActor @Observable
final class ShelfStore {
    private(set) var items: [ShelfItem] = []
    /// Stacks (I-36): named piles of items; an item's `stackId` points here. Edited through
    /// ShelfStore+Stacks.swift. A stack with no items left is dropped.
    var stacks: [ShelfStack] = []
    var groups: [String] { Array(Set(items.compactMap(\.group))).sorted() }

    /// Added: QuickLook thumbnails by item id (filled as items arrive, or on
    /// `requestThumbnail`). Not persisted (QuickLook caches them).
    private(set) var thumbnails: [UUID: NSImage] = [:]
    /// Kept for the API: nothing is copied any more, so this stays empty.
    private(set) var copying: Set<UUID> = []
    /// Items whose original can't be found (deleted, or on an unmounted volume).
    private(set) var missing: Set<UUID> = []

    @ObservationIgnored let directory: URL
    @ObservationIgnored var maxItems = 500
    @ObservationIgnored var maxBytes: Int64 = 10 << 30
    /// Tests turn QuickLook off.
    @ObservationIgnored var makesThumbnails = true
    /// Added (island v2): removed copies go to the Trash (recoverable, and `restore`
    /// can put them back) instead of being deleted. On for the app; tests leave it off.
    @ObservationIgnored var trashesRemovedFiles = false

    /// Added (island v2): what `remove` took away, enough to put it back.
    struct Removed: Sendable {
        let item: ShelfItem
        /// Where the copy went in the Trash (nil: no file, or deleted).
        let trashed: URL?
        let bytes: Int64
        /// The stack it was in (put back on restore if it went away with it).
        var stack: ShelfStack? = nil
    }
    @ObservationIgnored private var sizes: [UUID: Int64] = [:]
    @ObservationIgnored private var thumbnailsInFlight: Set<UUID> = []

    init(directory: URL = IrisPaths.support.appendingPathComponent("Shelf", isDirectory: true)) {
        self.directory = directory
        load()
    }

    private var indexURL: URL { directory.appendingPathComponent("index.json") }
    private var filesDir: URL { directory.appendingPathComponent("files", isDirectory: true) }

    // MARK: Adding

    /// Duplicate-proof (owner, 2026-12-07): the same file or folder (by its real path,
    /// following moves), the same link or the same text isn't added twice; the existing
    /// item moves to the front instead and is returned as if added.
    /// `stack`: into that stack (I-36); an item already on the Shelf moves into it.
    @discardableResult
    func add(_ payload: DropPayload, group: String? = nil, stack: UUID? = nil) -> [ShelfItem] {
        let stack = stack.flatMap { sid in stacks.contains { $0.id == sid } ? sid : nil }
        var added: [ShelfItem] = []
        var bumped: [UUID] = []
        let now = Date.now
        func existing(_ match: (ShelfItem) -> Bool) -> UUID? { items.first(where: match)?.id }
        for u in payload.fileURLs {
            // Every file item counts, Iris's own included: an owned file dropped back on the
            // Shelf (tab drop, ⌘V, Finder after Show in Finder) bumps its item instead of making
            // a second item that aliases it (B-153). The stored URL is compared, not a fresh
            // stat: a move is followed by `refreshAvailability`, off the main thread (B-160).
            if let id = existing({ $0.fileURL.map { Self.samePath($0, u) } ?? false }) {
                bumped.append(id); continue
            }
            if added.contains(where: { $0.fileURL.map { Self.samePath($0, u) } ?? false }) { continue }
            let isDir = DropClassifier.isDirectory(u)
            added.append(ShelfItem(id: UUID(), kind: Self.fileKind(u), title: u.lastPathComponent, fileURL: u,
                                   group: group, addedAt: now, originalURL: u, isFolder: isDir ? true : nil,
                                   bookmark: try? u.bookmarkData()))
        }
        for l in payload.links {
            if let id = existing({ $0.link == l }) { bumped.append(id); continue }
            if added.contains(where: { $0.link == l }) { continue }
            added.append(.init(id: UUID(), kind: .link, title: l, link: l, group: group, addedAt: now))
        }
        if let t = payload.text, !t.isEmpty {
            if let id = existing({ $0.kind == .text && $0.text == t }) { bumped.append(id) }
            else { added.append(.init(id: UUID(), kind: .text, title: Self.title(for: t), text: t, group: group, addedAt: now)) }
        }
        for id in bumped {
            guard let i = items.firstIndex(where: { $0.id == id }) else { continue }
            items[i].addedAt = now
            if let stack { items[i].stackId = stack }
        }
        if let stack { for i in added.indices { added[i].stackId = stack } }
        items.insert(contentsOf: added, at: 0)
        if stack != nil { dropEmptyStacks() }
        sortItems()
        save()
        prune()
        added.forEach { requestThumbnail(for: $0.id) }
        return added + bumped.compactMap { item($0) }
    }

    nonisolated static func pathKey(_ u: URL) -> String {
        u.resolvingSymlinksInPath().standardizedFileURL.path.lowercased()
    }

    /// Whether two file URLs are the same file for de-duplication. `pathKey` folds case,
    /// which is right on APFS/HFS+ defaults but merged `A.jpg` and `a.jpg` on a case-sensitive
    /// volume (B-164): when the paths differ only in case, the volume decides.
    nonisolated static func samePath(_ a: URL, _ b: URL) -> Bool {
        let ea = a.resolvingSymlinksInPath().standardizedFileURL.path
        let eb = b.resolvingSymlinksInPath().standardizedFileURL.path
        if ea == eb { return true }
        guard ea.lowercased() == eb.lowercased() else { return false }
        let sensitive = (try? b.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey]))?.volumeSupportsCaseSensitiveNames
        return sensitive != true
    }

    /// Iris's own file: one in ITS OWN folder `files/<item id>/`. By identity, not by the
    /// folder prefix: an item pointing into another item's folder isn't the owner of that
    /// file, and removing it must never delete or trash it (B-153).
    func isOwned(_ item: ShelfItem) -> Bool {
        guard let f = item.fileURL else { return false }
        let own = filesDir.appendingPathComponent(item.id.uuidString, isDirectory: true).standardizedFileURL.path + "/"
        return f.standardizedFileURL.path.hasPrefix(own)
    }

    /// Where the item's file is now: the original (following a move or rename through its
    /// bookmark), or Iris's own file. Nil when it's gone; the item is then `missing`.
    func resolvedURL(for id: UUID) -> URL? {
        guard let i = items.firstIndex(where: { $0.id == id }), let f = items[i].fileURL else { return nil }
        let fm = FileManager.default
        if fm.fileExists(atPath: f.path) { missing.remove(id); return f }
        if !isOwned(items[i]), let b = items[i].bookmark {
            var stale = false
            if let u = try? URL(resolvingBookmarkData: b, options: [.withoutUI, .withoutMounting], relativeTo: nil,
                                bookmarkDataIsStale: &stale), fm.fileExists(atPath: u.path) {
                items[i].fileURL = u
                items[i].originalURL = u
                items[i].title = u.lastPathComponent
                if stale { items[i].bookmark = try? u.bookmarkData() }
                missing.remove(id)
                save()
                return u
            }
        }
        missing.insert(id)
        return nil
    }

    /// Re-checks every file item (on load, and when the Shelf is shown) OFF the main thread:
    /// originals on a slow or gone SMB volume blocked each open of the island for the soft
    /// mount's timeout per item (B-160). Results land back on main; one check at a time.
    @ObservationIgnored private var availabilityCheck: Task<Void, Never>?

    func refreshAvailability() {
        guard availabilityCheck == nil else { return }
        let probes = items.compactMap { i in i.fileURL.map { Availability.Probe(id: i.id, url: $0, bookmark: isOwned(i) ? nil : i.bookmark) } }
        guard !probes.isEmpty else { return }
        availabilityCheck = Task { [weak self] in
            let results = await Task.detached(priority: .utility) { probes.map(Availability.check) }.value
            guard let self else { return }
            self.availabilityCheck = nil
            self.applyAvailability(results)
        }
    }

    /// Waits for a running availability check (tests).
    func availabilitySettled() async { await availabilityCheck?.value }

    enum Availability {
        struct Probe: Sendable { let id: UUID; let url: URL; let bookmark: Data? }
        enum Result: Sendable { case present(UUID, URL), moved(UUID, from: URL, to: URL, stale: Bool), gone(UUID, URL) }

        nonisolated static func check(_ p: Probe) -> Result {
            let fm = FileManager.default
            if fm.fileExists(atPath: p.url.path) { return .present(p.id, p.url) }
            if let b = p.bookmark {
                var stale = false
                if let u = try? URL(resolvingBookmarkData: b, options: [.withoutUI, .withoutMounting], relativeTo: nil,
                                    bookmarkDataIsStale: &stale), fm.fileExists(atPath: u.path) {
                    return .moved(p.id, from: p.url, to: u, stale: stale)
                }
            }
            return .gone(p.id, p.url)
        }
    }

    private func applyAvailability(_ results: [Availability.Result]) {
        var changed = false
        for r in results {
            switch r {
            case .present(let id, let url):
                if item(id)?.fileURL == url { missing.remove(id) }
            case .gone(let id, let url):
                if item(id)?.fileURL == url { missing.insert(id) }
            case .moved(let id, let from, let to, let stale):
                guard let i = items.firstIndex(where: { $0.id == id }), items[i].fileURL == from else { continue }
                items[i].fileURL = to
                items[i].originalURL = to
                items[i].title = to.lastPathComponent
                if stale { items[i].bookmark = try? to.bookmarkData() }
                missing.remove(id)
                changed = true
                requestThumbnail(for: id)
            }
        }
        if changed { save() }
    }

    /// Pinned first (most recently pinned first), then newest first; ties keep their
    /// order (the index stores whole seconds).
    func sortItems() {
        let order = Dictionary(uniqueKeysWithValues: items.enumerated().map { ($1.id, $0) })
        items.sort { a, b in
            switch (a.pinnedAt, b.pinnedAt) {
            case let (x?, y?) where x != y: return x > y
            case (_?, nil): return true
            case (nil, _?): return false
            default: return a.addedAt != b.addedAt ? a.addedAt > b.addedAt : order[a.id, default: 0] < order[b.id, default: 0]
            }
        }
    }

    /// Pin or unpin (pinned items sort first, are never pruned and survive Clear).
    func setPinned(_ id: UUID, _ pinned: Bool) {
        guard let i = items.firstIndex(where: { $0.id == id }), items[i].isPinned != pinned else { return }
        items[i].pinnedAt = pinned ? .now : nil
        sortItems()
        save()
    }

    /// ⌘P: pin all of `ids` unless they're all pinned already (then unpin them).
    func togglePinned(_ ids: [UUID]) {
        let all = !ids.isEmpty && ids.allSatisfy { item($0)?.isPinned == true }
        for id in ids { setPinned(id, !all) }
    }

    /// What Open / double-click / Return opens: a folder at its original place while it
    /// still exists there (else Iris's copy); a file, Iris's copy (it's the Shelf's own,
    /// and the original may have changed or gone).
    func openURL(for id: UUID) -> URL? { resolvedURL(for: id) }

    /// What Show in Finder selects: the original while it exists, else Iris's copy.
    func revealURL(for id: UUID) -> URL? { resolvedURL(for: id) }

    /// Added: takes ownership of files Iris made (convert outputs in a temp folder) by
    /// MOVING them in — synchronous, instant on the same volume. Returns the items, whose
    /// `fileURL`s are final.
    @discardableResult
    func addOwnedFiles(_ urls: [URL], group: String? = nil) -> [ShelfItem] {
        var added: [ShelfItem] = []
        let fm = FileManager.default
        for u in urls {
            let id = UUID()
            let dir = filesDir.appendingPathComponent(id.uuidString, isDirectory: true)
            let dest = dir.appendingPathComponent(u.lastPathComponent)
            do {
                try fm.createDirectory(at: dir, withIntermediateDirectories: true)
                try fm.moveItem(at: u, to: dest)
            } catch {
                continue
            }
            sizes[id] = Self.byteCount(dest)
            added.append(ShelfItem(id: id, kind: Self.fileKind(dest), title: dest.lastPathComponent, fileURL: dest,
                                   group: group, addedAt: .now))
        }
        items.insert(contentsOf: added, at: 0)
        save()
        prune()
        added.forEach { requestThumbnail(for: $0.id) }
        return added
    }

    /// A tool renamed Iris's own files where they are (Batch rename / Rename by date on Shelf
    /// tool outputs, B-140): the items follow, so nothing is orphaned in Iris's folder. Owned
    /// files stay inside `files/<id>/` (renames never leave their folder).
    func followOwnedMoves(_ moves: [ToolMove]) {
        var changed = false
        for m in moves {
            let key = Self.pathKey(m.from)
            guard let i = items.firstIndex(where: { isOwned($0) && $0.fileURL.map(Self.pathKey) == key }) else { continue }
            items[i].fileURL = m.to
            items[i].title = m.to.lastPathComponent
            changed = true
        }
        if changed { save() }
    }

    // MARK: Editing

    @discardableResult
    func remove(_ id: UUID) -> Removed? {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return nil }
        let item = items.remove(at: i)
        let stack = item.stackId.flatMap { sid in stacks.first { $0.id == sid } }
        missing.remove(id)
        let bytes = sizes.removeValue(forKey: id) ?? 0
        thumbnails[id] = nil
        if item.fileURL == nil { ShelfQuickLook.removeStandIns(for: id) }
        var trashed: URL?
        // Only Iris's own files are ever trashed; an original is never touched.
        if let f = item.fileURL, isOwned(item) {
            let fm = FileManager.default
            if trashesRemovedFiles, fm.fileExists(atPath: f.path) {
                var out: NSURL?
                if (try? fm.trashItem(at: f, resultingItemURL: &out)) != nil { trashed = out as URL? }
            }
            try? fm.removeItem(at: filesDir.appendingPathComponent(id.uuidString, isDirectory: true))
        }
        dropEmptyStacks()
        save()
        return Removed(item: item, trashed: trashed, bytes: bytes, stack: stack)
    }

    /// Added (island v2): undo a `remove` (the copy comes back out of the Trash).
    @discardableResult
    func restore(_ r: Removed) -> Bool {
        guard item(r.item.id) == nil else { return false }
        if let f = r.item.fileURL, isOwned(r.item) {
            guard let t = r.trashed else { return false }
            do {
                try FileManager.default.createDirectory(at: f.deletingLastPathComponent(), withIntermediateDirectories: true)
                try FileManager.default.moveItem(at: t, to: f)
            } catch {
                DebugLog.write("shelf: restore failed: \(error.localizedDescription)")
                return false
            }
            sizes[r.item.id] = r.bytes
        }
        var back = r.item
        if let sid = back.stackId, !stacks.contains(where: { $0.id == sid }) {
            if let st = r.stack { stacks.append(st) } else { back.stackId = nil }
        }
        items.append(back)
        sortItems()
        save()
        requestThumbnail(for: r.item.id)
        return true
    }

    /// Added (stacks, I-36): sets `stackId` on every item matching `which`; returns their ids.
    /// The stack operations live in ShelfStore+Stacks.swift.
    @discardableResult
    func setStack(_ sid: UUID?, where which: (ShelfItem) -> Bool) -> [UUID] {
        var ids: [UUID] = []
        for i in items.indices where which(items[i]) && items[i].stackId != sid {
            items[i].stackId = sid
            ids.append(items[i].id)
        }
        return ids
    }

    func move(_ id: UUID, toGroup group: String?) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        items[i].group = group
        save()
    }

    /// Added.
    func renameGroup(_ old: String, to new: String?) {
        for i in items.indices where items[i].group == old { items[i].group = new }
        save()
    }

    /// Added: removes every item in `group` (nil = ungrouped). Pinned items stay.
    func clear(group: String?) {
        for item in items where item.group == group && !item.isPinned { remove(item.id) }
    }

    /// Added.
    func item(_ id: UUID) -> ShelfItem? { items.first { $0.id == id } }

    /// Added (island v2): one item's bytes (0 for links, text, copies in flight).
    func byteCount(of id: UUID) -> Int64 { sizes[id] ?? 0 }

    /// Added: total bytes of the copies on the Shelf.
    var totalBytes: Int64 { sizes.values.reduce(0, +) }

    /// What to hand to a drag-out (file URL, URL or string).
    func pasteboardWriter(for id: UUID) -> NSPasteboardWriting? {
        guard let item = items.first(where: { $0.id == id }) else { return nil }
        if item.fileURL != nil { return resolvedURL(for: id).map { $0 as NSURL } }
        if let l = item.link, let u = URL(string: l) { return u as NSURL }
        return (item.text ?? item.title) as NSString
    }

    /// Added: the drag kinds of an item (which drop targets / convert ops apply).
    func kinds(for id: UUID) -> Set<DragKind> {
        guard let item = item(id) else { return [] }
        if let f = item.fileURL {
            let onDisk = resolvedURL(for: id) ?? f
            return DropClassifier.kinds(forFile: onDisk, isDirectory: DropClassifier.isDirectory(onDisk))
        }
        if let l = item.link { return DropClassifier.classifyLink(l).map { [$0] } ?? [.text] }
        return [.text]
    }

    /// Added: a payload for an item (to send it to a drop target from the sidebar).
    func payload(for id: UUID) -> DropPayload? {
        guard let item = item(id) else { return nil }
        if item.fileURL != nil { return resolvedURL(for: id).map { .files([$0]) } }
        if let l = item.link { return .text(l) }
        return .text(item.text ?? item.title)
    }

    // MARK: Thumbnails

    /// Added: makes the QuickLook thumbnail for a file item if there isn't one yet, at the
    /// size its tile shows it: pictures fill the whole tile (ui3), so their SHORT side must
    /// cover it (ShelfThumbnail.requestSize); other files get the icon-sized one.
    func requestThumbnail(for id: UUID) {
        // The stored URL, not a stat on the main thread (B-160): a missing file just gets no
        // thumbnail; a moved one is re-requested when `refreshAvailability` finds it.
        guard makesThumbnails, thumbnails[id] == nil, !thumbnailsInFlight.contains(id), !missing.contains(id),
              let url = item(id)?.fileURL else { return }
        thumbnailsInFlight.insert(id)
        let picture = ShelfThumbnail.isPicture(url)
        let scale = NSScreen.islandScreen?.backingScaleFactor ?? 2
        Task { [weak self] in
            let pixels = picture ? await Task.detached { ShelfThumbnail.pixelSize(url) }.value : nil
            let size = picture ? ShelfThumbnail.requestSize(pixelSize: pixels, isMovie: ShelfThumbnail.isMovie(url))
                : CGSize(width: ShelfGridLayout.thumb, height: ShelfGridLayout.thumb)
            let request = QLThumbnailGenerator.Request(fileAt: url, size: size,
                                                       scale: scale, representationTypes: .thumbnail)
            let image = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request).nsImage
            guard let self else { return }
            self.thumbnailsInFlight.remove(id)
            if let image, self.item(id) != nil { self.thumbnails[id] = image }
        }
    }

    // MARK: Prune

    /// Keeps the newest `maxItems` and at most `maxBytes` of files; oldest go first.
    /// Items still copying, and pinned items, are never pruned.
    func prune() {
        var total = totalBytes
        var count = items.count
        let oldestFirst = items.sorted { $0.addedAt < $1.addedAt }
        for item in oldestFirst {
            guard count > maxItems || total > maxBytes else { break }
            guard !copying.contains(item.id), !item.isPinned else { continue }
            total -= sizes[item.id] ?? 0
            count -= 1
            remove(item.id)
        }
    }

    // MARK: Persistence

    private struct Index: Codable {
        var version = 1
        var items: [Entry]
        /// Added (I-36). Optional: indexes written before stacks load unchanged, and an
        /// older Iris ignores the key (it just shows every item loose).
        var stacks: [ShelfStack]? = nil
    }

    private struct Entry: Codable {
        let item: ShelfItem
        let bytes: Int64
    }

    private func load() {
        guard let data = try? Data(contentsOf: indexURL),
              let index = try? JSONDecoder.iris.decode(Index.self, from: data) else { return }
        let fm = FileManager.default
        var migrated = 0
        items = index.items.compactMap { e in
            var item = e.item
            // Before 2026-12-07 dropped files were copied in. Point back at the original
            // when it still exists, and move Iris's copy to the Trash (recoverable).
            if isOwned(item), let o = item.originalURL, fm.fileExists(atPath: o.path) {
                let copyDir = filesDir.appendingPathComponent(item.id.uuidString, isDirectory: true)
                try? fm.trashItem(at: copyDir, resultingItemURL: nil)
                item.fileURL = o
                item.bookmark = try? o.bookmarkData()
                migrated += 1
                return item
            }
            // Iris's own file that's gone is dropped; an original that's gone stays, missing.
            if isOwned(item), let f = item.fileURL, !fm.fileExists(atPath: f.path) { return nil }
            if isOwned(item) { sizes[item.id] = e.bytes }
            return item
        }
        stacks = index.stacks ?? []
        sanitizeStacks()
        sortItems()
        if migrated > 0 { DebugLog.write("shelf: \(migrated) items now point at their originals; old copies are in the Trash"); save() }
        refreshAvailability()
        items.prefix(60).forEach { requestThumbnail(for: $0.id) }
    }

    func save() {
        let index = Index(items: items.map { Entry(item: $0, bytes: sizes[$0.id] ?? 0) }, stacks: stacks.isEmpty ? nil : stacks)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try JSONEncoder.iris.encode(index).write(to: indexURL, options: .atomic)
        } catch {
            DebugLog.write("shelf: save failed: \(error.localizedDescription)")
        }
    }

    nonisolated static func byteCount(_ url: URL) -> Int64 {
        let keys: [URLResourceKey] = [.totalFileAllocatedSizeKey, .fileSizeKey, .isDirectoryKey]
        guard let v = try? url.resourceValues(forKeys: Set(keys)) else { return 0 }
        if v.isDirectory != true { return Int64(v.fileSize ?? 0) }
        var total: Int64 = 0
        if let e = FileManager.default.enumerator(at: url, includingPropertiesForKeys: keys) {
            for case let f as URL in e {
                total += Int64((try? f.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
            }
        }
        return total
    }

    static func fileKind(_ url: URL) -> ShelfItem.Kind {
        let k = DropClassifier.kinds(forFile: url, isDirectory: false)
        return !k.isDisjoint(with: [.image, .raw]) && !DropClassifier.isDirectory(url) ? .image : .file
    }

    static func title(for text: String) -> String {
        let line = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? text
        return String(line.trimmingCharacters(in: .whitespaces).prefix(80))
    }
}

/// Picture tiles (ui3, I-33): images (RAW and HEIC included) and video posters fill
/// their whole tile; everything else keeps its icon tile.
enum ShelfThumbnail {
    nonisolated static func isPicture(_ url: URL) -> Bool {
        guard !url.hasDirectoryPath, let t = UTType(filenameExtension: url.pathExtension.lowercased()) else { return false }
        return t.conforms(to: .image) || t.conforms(to: .movie)
    }

    nonisolated static func isMovie(_ url: URL) -> Bool {
        UTType(filenameExtension: url.pathExtension.lowercased())?.conforms(to: .movie) ?? false
    }

    /// The box (points) to ask Quick Look for: square, big enough that the picture's
    /// shorter side still covers the tile once it's fitted into it. Unknown size: a movie is
    /// taken as 16:9, a still as 3:2. Very long panoramas are capped (4:1).
    nonisolated static func requestSize(pixelSize: CGSize?, isMovie: Bool, tile: CGFloat = ShelfGridLayout.thumb) -> CGSize {
        var aspect: CGFloat = isMovie ? 16.0 / 9.0 : 1.5
        if let p = pixelSize, p.width > 0, p.height > 0 { aspect = max(p.width / p.height, p.height / p.width) }
        let side = (tile * min(4, max(1, aspect))).rounded(.up)
        return CGSize(width: side, height: side)
    }

    /// Pixel size from the file's header (ImageIO: cheap, no decode); nil for movies.
    nonisolated static func pixelSize(_ url: URL) -> CGSize? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = p[kCGImagePropertyPixelWidth] as? Int, let h = p[kCGImagePropertyPixelHeight] as? Int else { return nil }
        return CGSize(width: w, height: h)
    }
}

extension JSONEncoder {
    /// Iris's local files (Shelf index, transfer queue, clipboard history).
    static var iris: JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.sortedKeys]
        return e
    }
}

extension JSONDecoder {
    static var iris: JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }
}
