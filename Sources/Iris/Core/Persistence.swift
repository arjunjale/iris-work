import Foundation

// THE PERSISTENCE SEAM (work-edition plan §3.2).
//
// Stores (Outcomes today; Shelf, Clipboard, watched-folder state and tool presets next)
// load and save their records through `IrisPersistence` instead of writing files
// themselves. Two implementations ship now:
//   - `JSONFilePersistence`: one `<key>.json` per store in Application Support (0600 files,
//     0700 folder). The default.
//   - `InMemoryPersistence`: tests and snapshots.
//
// TODO(SQLiteStore): the work edition's real store — one SQLite file the owner picks
// (Settings › Database; `--db <path>` / `IRIS_DB`), SQLCipher with a random 256-bit key in
// the login keychain, a recovery key shown once, `user_version` migrations, STRICT tables,
// FTS5 for clipboard + Shelf search, one writer actor. Schema and rules: docs/PLAN.md §3–§4.
// It conforms to `IrisPersistence` first (key → JSON blob table, so every store moves over
// at once), then stores move to real tables one by one. Set `IrisStorage.current` at launch.

/// Where a store keeps its records. Keys are short store names ("outcomes", "shelf").
protocol IrisPersistence: AnyObject, Sendable {
    func load<T: Decodable>(_ type: T.Type, key: String) throws -> T?
    func save<T: Encodable>(_ value: T, key: String) throws
    func remove(key: String) throws
}

/// The store the app uses. Set once at launch, before any store is created.
enum IrisStorage {
    nonisolated(unsafe) static var current: IrisPersistence = JSONFilePersistence(directory: IrisPaths.support)
}

/// One JSON file per key under `directory` (created 0700; files 0600, written atomically).
final class JSONFilePersistence: IrisPersistence, @unchecked Sendable {
    let directory: URL
    /// Overrides for a key's file name (default `<key>.json`).
    let fileNames: [String: String]
    private let lock = NSLock()

    init(directory: URL, fileNames: [String: String] = [:]) {
        self.directory = directory
        self.fileNames = fileNames
    }

    func url(for key: String) -> URL {
        directory.appendingPathComponent(fileNames[key] ?? "\(key).json")
    }

    func load<T: Decodable>(_ type: T.Type, key: String) throws -> T? {
        lock.lock(); defer { lock.unlock() }
        guard let data = try? Data(contentsOf: url(for: key)) else { return nil }
        return try JSONDecoder.iris.decode(T.self, from: data)
    }

    func save<T: Encodable>(_ value: T, key: String) throws {
        let data = try JSONEncoder.iris.encode(value)
        lock.lock(); defer { lock.unlock() }
        let fm = FileManager.default
        if !fm.fileExists(atPath: directory.path) {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        let u = url(for: key)
        try data.write(to: u, options: .atomic)
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: u.path)
    }

    func remove(key: String) throws {
        lock.lock(); defer { lock.unlock() }
        let u = url(for: key)
        if FileManager.default.fileExists(atPath: u.path) { try FileManager.default.removeItem(at: u) }
    }
}

/// Keeps encoded records in memory (tests, snapshots). Encodes on save so a test sees the
/// same Codable round trip a file store would.
final class InMemoryPersistence: IrisPersistence, @unchecked Sendable {
    private var blobs: [String: Data] = [:]
    private let lock = NSLock()

    init() {}

    func load<T: Decodable>(_ type: T.Type, key: String) throws -> T? {
        lock.lock(); defer { lock.unlock() }
        guard let data = blobs[key] else { return nil }
        return try JSONDecoder.iris.decode(T.self, from: data)
    }

    func save<T: Encodable>(_ value: T, key: String) throws {
        let data = try JSONEncoder.iris.encode(value)
        lock.lock(); defer { lock.unlock() }
        blobs[key] = data
    }

    func remove(key: String) throws {
        lock.lock(); defer { lock.unlock() }
        blobs[key] = nil
    }

    var keys: [String] { lock.lock(); defer { lock.unlock() }; return blobs.keys.sorted() }
}
