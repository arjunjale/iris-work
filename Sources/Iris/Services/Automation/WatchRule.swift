import Darwin
import Foundation
import UniformTypeIdentifiers

// Watched folders (DECISIONS I-47): a rule is a folder, a filter and an action. The
// engine (AutomationEngine.swift) watches with FSEvents and runs each matching file once.

struct WatchFilter: Codable, Hashable, Sendable {
    /// UTType identifiers (e.g. `public.image`); a file matches when it conforms to any.
    var types: [String] = []
    /// Extensions without the dot (`stl`, `3mf`); case-insensitive.
    var extensions: [String] = []
    /// Name globs, comma-separated (`Screenshot*, Screen Shot*`); case-insensitive; nil = any name.
    var nameGlob: String?
    /// Files in subfolders too (default: only the folder's own items).
    var includeSubfolders = false
    /// Folders themselves can match (default: files only).
    var includeFolders = false

    /// No types and no extensions = any kind; both given = either may match. The glob must
    /// match too when set.
    func matches(name: String, isDirectory: Bool) -> Bool {
        if isDirectory && !includeFolders { return false }
        if let g = nameGlob?.trimmingCharacters(in: .whitespaces), !g.isEmpty {
            let globs = g.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            guard globs.contains(where: { Self.glob($0, name) }) else { return false }
        }
        if types.isEmpty && extensions.isEmpty { return true }
        let ext = (name as NSString).pathExtension.lowercased()
        if extensions.contains(where: { $0.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ". ")) == ext }) { return true }
        guard !types.isEmpty else { return false }
        let t = isDirectory ? UTType.folder : (ext.isEmpty ? nil : UTType(filenameExtension: ext))
        guard let t else { return false }
        return types.contains { id in UTType(id).map { t.conforms(to: $0) } ?? false }
    }

    static func glob(_ pattern: String, _ name: String) -> Bool {
        fnmatch(pattern, name, FNM_CASEFOLD) == 0
    }
}

/// Names that are still being made or aren't the owner's: hidden files, browser and
/// torrent partials, editor temp files, iCloud placeholders.
enum PartialFiles {
    static let extensions: Set<String> = ["download", "crdownload", "part", "partial", "tmp", "temp", "opdownload",
                                          "filepart", "icloud", "aria2", "!ut", "!qb", "ytdl", "swp", "dtapart", "inprogress"]

    static func isPartial(_ name: String) -> Bool {
        if name.hasPrefix(".") || name.hasPrefix("~$") || name.hasSuffix("~") || name == "Icon\r" { return true }
        return extensions.contains((name as NSString).pathExtension.lowercased())
    }
}

struct WatchRule: Codable, Identifiable, Hashable, Sendable {
    var id = UUID()
    var name: String
    var enabled = false
    /// The watched folder (`~` allowed).
    var folder: String
    var filter = WatchFilter()
    var action: IrisActionSpec
    /// Only files added after `since` (default on). Off: what's already there runs once too.
    var onlyNewFiles = true
    /// A file runs once its size and modification date held still this long (seconds).
    var settleSeconds: Double = 2
    /// Made from this preset (AutomationPresets), if any.
    var presetId: String?
    /// Files added before this aren't "new": set when the rule is enabled and when
    /// automation resumes from a pause (what arrived while paused is skipped). Files that
    /// arrive while Iris isn't running are still new at the next launch.
    var since = Date.now

    var folderURL: URL { URL(fileURLWithPath: (folder as NSString).expandingTildeInPath, isDirectory: true) }
}

/// One file a rule handled (newest first in the engine's history).
struct AutomationRun: Codable, Identifiable, Hashable, Sendable {
    var id = UUID()
    var ruleId: UUID
    var ruleName: String
    var file: String
    var ok: Bool
    var message: String
    var outputs: [String] = []
    var at = Date.now
}

/// Facts about a file on disk (no reads of its contents).
enum FileFacts {
    /// Size + modification time: equal snapshots over the settle time = done being written.
    struct Snapshot: Equatable, Sendable {
        var size: Int64
        var modified: TimeInterval
        var isDirectory: Bool
    }

    static func snapshot(_ path: String) -> Snapshot? {
        var st = stat()
        guard stat(path, &st) == 0 else { return nil }
        let m = TimeInterval(st.st_mtimespec.tv_sec) + TimeInterval(st.st_mtimespec.tv_nsec) / 1e9
        return Snapshot(size: Int64(st.st_size), modified: m, isDirectory: (st.st_mode & S_IFMT) == S_IFDIR)
    }

    /// The path itself is a symbolic link (lstat: not followed).
    static func isSymlink(_ path: String) -> Bool {
        var st = stat()
        guard lstat(path, &st) == 0 else { return false }
        return (st.st_mode & S_IFMT) == S_IFLNK
    }

    /// Stable across renames and moves on the same disk; a new file that reuses an inode
    /// has another birth time: `dev:inode:birthtime`.
    static func identity(_ path: String) -> String? {
        var st = stat()
        guard stat(path, &st) == 0 else { return nil }
        return "\(st.st_dev):\(st.st_ino):\(st.st_birthtimespec.tv_sec).\(st.st_birthtimespec.tv_nsec)"
    }

    /// When the file arrived in its folder (Finder's Date Added), else its status change time.
    static func addedDate(_ url: URL) -> Date? {
        if let d = try? url.resourceValues(forKeys: [.addedToDirectoryDateKey]).addedToDirectoryDate { return d }
        var st = stat()
        guard stat(url.path, &st) == 0 else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(st.st_ctimespec.tv_sec))
    }

    /// One spelling per path (FSEvents reports `/private/var/…`, `/var/…` is a link):
    /// the real parent folder + the name, so it works for files that are already gone.
    static func canonical(_ path: String) -> String {
        let ns = (path as NSString).standardizingPath as NSString
        let parent = ns.deletingLastPathComponent
        let name = ns.lastPathComponent
        guard let real = realpath(parent, nil) else { return ns as String }
        defer { free(real) }
        let p = String(cString: real)
        return name.isEmpty ? p : (p as NSString).appendingPathComponent(name)
    }

    static func canonicalFolder(_ path: String) -> String {
        guard let real = realpath((path as NSString).standardizingPath, nil) else { return (path as NSString).standardizingPath }
        defer { free(real) }
        return String(cString: real)
    }
}

/// Decides when a file is done being written: its snapshot unchanged for `settle`
/// seconds across at least two looks. Empty files never count (a download that hasn't
/// started writing yet). Pure; the engine supplies the clock.
struct SettleTracker {
    struct Entry: Equatable {
        var snapshot: FileFacts.Snapshot
        var stableSince: Date
    }

    private(set) var entries: [String: Entry] = [:]

    /// Records a look at `path` (nil snapshot: it's gone). True once it's ready (and forgotten).
    mutating func observe(_ path: String, _ snap: FileFacts.Snapshot?, now: Date, settle: TimeInterval) -> Bool {
        guard let snap else { entries[path] = nil; return false }
        if let e = entries[path], e.snapshot == snap {
            guard snap.size > 0 || snap.isDirectory else { return false }
            if now.timeIntervalSince(e.stableSince) >= settle {
                entries[path] = nil
                return true
            }
            return false
        }
        entries[path] = Entry(snapshot: snap, stableSince: now)
        return false
    }

    mutating func forget(_ path: String) { entries[path] = nil }
    mutating func reset() { entries = [:] }
    var pending: [String] { Array(entries.keys) }
}
