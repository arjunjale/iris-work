import Foundation
import Observation

/// A named collection of clips (DECISIONS I-121), with a flat colour. A clip on a pinboard is
/// pinned (never trimmed, survives Clear); unpinning takes it off its pinboards. A clip can be
/// on several pinboards. Deleting a pinboard leaves its clips pinned.
struct Pinboard: Identifiable, Codable, Hashable, Sendable {
    var id = UUID()
    var name: String
    /// Index into `PinboardPalette.colors`.
    var color: Int
    /// Newest first.
    var clips: [UUID] = []
    var createdAt = Date.now
}

/// The flat palette (solid colours on black; no gradients). Names are for VoiceOver and the menu.
enum PinboardPalette {
    static let colors: [(name: String, red: Double, green: Double, blue: Double)] = [
        ("Gold", 0.96, 0.74, 0.38), ("Blue", 0.38, 0.66, 1.0), ("Green", 0.36, 0.84, 0.52), ("Red", 1.0, 0.42, 0.40),
        ("Purple", 0.70, 0.52, 1.0), ("Teal", 0.30, 0.80, 0.78), ("Orange", 1.0, 0.58, 0.24), ("Pink", 1.0, 0.50, 0.72),
    ]
    static func index(_ i: Int) -> Int { ((i % colors.count) + colors.count) % colors.count }
}

enum PinboardExportFormat: String, CaseIterable, Sendable {
    case text, json
    var fileExtension: String { self == .text ? "txt" : "json" }
}

/// One clip as a pinboard export sees it.
struct PinboardExportClip: Sendable {
    var kind: ClipItem.Kind
    var text: String?
    var files: [String] = []
    var copiedAt: Date
    var sourceApp: String?
    /// A hidden secret: exported as its mask only.
    var masked: String?
}

@MainActor @Observable
final class PinboardStore {
    private(set) var boards: [Pinboard] = []
    @ObservationIgnored let url: URL?
    /// Set when the file didn't exist and the old pins became the "Pinned" pinboard (logged once).
    @ObservationIgnored private(set) var migratedPins = 0

    static let migratedName = "Pinned"

    /// `pinned`: the history's pinned clips, newest pin first — they become the "Pinned"
    /// pinboard the first time this store has no file (the migration from the old store).
    init(url: URL?, pinned: [ClipItem] = []) {
        self.url = url
        if !load() {
            let ids = pinned.filter(\.isPinned).sorted { ($0.pinnedAt ?? .distantPast) > ($1.pinnedAt ?? .distantPast) }.map(\.id)
            if !ids.isEmpty {
                boards = [Pinboard(name: Self.migratedName, color: 0, clips: ids)]
                migratedPins = ids.count
                DebugLog.write("clipboard: \(ids.count) pinned clip(s) moved onto the “\(Self.migratedName)” pinboard")
            }
            save()
        }
    }

    func board(_ id: UUID) -> Pinboard? { boards.first { $0.id == id } }

    func boards(containing clip: UUID) -> [Pinboard] { boards.filter { $0.clips.contains(clip) } }

    func contains(_ clip: UUID) -> Bool { boards.contains { $0.clips.contains(clip) } }

    // MARK: CRUD

    @discardableResult
    func create(name: String, color: Int? = nil) -> Pinboard {
        let used = Set(boards.map(\.color))
        let c = color.map(PinboardPalette.index) ?? (0..<PinboardPalette.colors.count).first { !used.contains($0) } ?? boards.count
        let b = Pinboard(name: uniqueName(name), color: PinboardPalette.index(c))
        boards.append(b)
        save()
        return b
    }

    func rename(_ id: UUID, to name: String) {
        guard let i = boards.firstIndex(where: { $0.id == id }) else { return }
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty, n != boards[i].name else { return }
        boards[i].name = uniqueName(n, except: id)
        save()
    }

    func recolor(_ id: UUID, to color: Int) {
        guard let i = boards.firstIndex(where: { $0.id == id }) else { return }
        boards[i].color = PinboardPalette.index(color)
        save()
    }

    /// Moves a pinboard by `delta` places (the chips' order and the menu's).
    func move(_ id: UUID, by delta: Int) {
        guard let i = boards.firstIndex(where: { $0.id == id }) else { return }
        let j = min(boards.count - 1, max(0, i + delta))
        guard j != i else { return }
        let b = boards.remove(at: i)
        boards.insert(b, at: j)
        save()
    }

    func move(fromOffsets source: IndexSet, toOffset destination: Int) {
        let moving = source.sorted().map { boards[$0] }
        var rest = boards.enumerated().filter { !source.contains($0.offset) }.map(\.element)
        let before = source.filter { $0 < destination }.count
        rest.insert(contentsOf: moving, at: min(rest.count, max(0, destination - before)))
        boards = rest
        save()
    }

    /// Removes a pinboard (its clips stay pinned). Returns it and where it was, for Undo.
    func delete(_ id: UUID) -> (Pinboard, Int)? {
        guard let i = boards.firstIndex(where: { $0.id == id }) else { return nil }
        let b = boards.remove(at: i)
        save()
        return (b, i)
    }

    func restore(_ b: Pinboard, at index: Int) {
        guard !boards.contains(where: { $0.id == b.id }) else { return }
        boards.insert(b, at: min(index, boards.count))
        save()
    }

    // MARK: Membership

    /// Adds clips (newest first, no repeats). Returns how many were new.
    @discardableResult
    func add(_ clips: [UUID], to id: UUID) -> Int {
        guard let i = boards.firstIndex(where: { $0.id == id }) else { return 0 }
        let new = clips.filter { !boards[i].clips.contains($0) }
        boards[i].clips.insert(contentsOf: new, at: 0)
        if !new.isEmpty { save() }
        return new.count
    }

    func remove(_ clips: [UUID], from id: UUID) {
        guard let i = boards.firstIndex(where: { $0.id == id }) else { return }
        let gone = Set(clips)
        boards[i].clips.removeAll { gone.contains($0) }
        save()
    }

    /// Takes clips off every pinboard (unpinning them).
    func removeEverywhere(_ clips: [UUID]) {
        let gone = Set(clips)
        guard boards.contains(where: { $0.clips.contains(where: gone.contains) }) else { return }
        for i in boards.indices { boards[i].clips.removeAll { gone.contains($0) } }
        save()
    }

    /// Drops ids the history no longer has (after load; a clip deleted for good).
    func prune(keeping existing: Set<UUID>) {
        var changed = false
        for i in boards.indices {
            let before = boards[i].clips.count
            boards[i].clips.removeAll { !existing.contains($0) }
            changed = changed || boards[i].clips.count != before
        }
        if changed { save() }
    }

    // MARK: Export

    static func export(_ board: Pinboard, clips: [PinboardExportClip], as format: PinboardExportFormat, now: Date = .now) -> String {
        switch format {
        case .text:
            return clips.map { c in
                if let m = c.masked { return m }
                switch c.kind {
                case .file: return c.files.joined(separator: "\n")
                case .image: return "[Image copied \(c.copiedAt.formatted(.iso8601))]"
                default: return c.text ?? ""
                }
            }.joined(separator: "\n\n") + "\n"
        case .json:
            struct Out: Encodable {
                struct Clip: Encodable {
                    let kind: String
                    let text: String?
                    let files: [String]?
                    let copiedAt: Date
                    let sourceApp: String?
                    let hidden: Bool?
                }
                let format = "com.example.iris.work.pinboard"
                let version = 1
                let name: String
                let color: String
                let exportedAt: Date
                let clips: [Clip]
            }
            let out = Out(name: board.name, color: PinboardPalette.colors[PinboardPalette.index(board.color)].name,
                          exportedAt: now, clips: clips.map { c in
                              Out.Clip(kind: c.kind.rawValue, text: c.masked ?? (c.kind == .file || c.kind == .image ? nil : c.text),
                                       files: c.kind == .file ? c.files : nil, copiedAt: c.copiedAt, sourceApp: c.sourceApp,
                                       hidden: c.masked != nil ? true : nil)
                          })
            let enc = JSONEncoder()
            enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            enc.dateEncodingStrategy = .iso8601
            return (try? enc.encode(out)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
        }
    }

    // MARK: Files

    private func uniqueName(_ name: String, except: UUID? = nil) -> String {
        let base = String((name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Pinboard" : name)
            .trimmingCharacters(in: .whitespacesAndNewlines).prefix(40))
        let taken = Set(boards.filter { $0.id != except }.map { $0.name.lowercased() })
        guard taken.contains(base.lowercased()) else { return base }
        var n = 2
        while taken.contains("\(base) \(n)".lowercased()) { n += 1 }
        return "\(base) \(n)"
    }

    private struct File: Codable {
        var version = 1
        var boards: [Pinboard]
    }

    /// False when there's no file yet (first run with pinboards).
    private func load() -> Bool {
        guard let url, let data = try? Data(contentsOf: url) else { return false }
        guard let f = try? JSONDecoder.iris.decode(File.self, from: data) else {
            DebugLog.write("clipboard: pinboards.json unreadable; kept aside")
            try? FileManager.default.moveItem(at: url, to: url.appendingPathExtension("unreadable"))
            return false
        }
        boards = f.boards
        return true
    }

    private func save() {
        guard let url else { return }
        ClipFiles.write(File(boards: boards), to: url)
    }
}
