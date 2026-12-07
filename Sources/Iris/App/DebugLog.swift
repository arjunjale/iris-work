import Foundation

/// Diagnostics to ~/Library/Logs/iris.log (NSLog lines don't show up in `log`
/// on this macOS). What goes in: UI events, action kinds and counts, tool ids, file and
/// download NAMES, test-hook commands — never clipboard text, credentials or tokens.
/// The file is 0600 and rotates at `maxBytes` (5 MB; one `.1` kept), so it can't grow without
/// bound (SECURITY.md S-A8).
enum DebugLog {
    /// ~/Library/Logs/iris.log; under `swift test`, a file in the temp folder instead, so
    /// tests never write into the owner's log.
    static let url: URL = isTesting
        ? FileManager.default.temporaryDirectory.appendingPathComponent("iris-tests/iris.log")
        : FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/iris.log")
    static let maxBytes: UInt64 = 5 << 20

    /// Running inside a test runner (swift-testing's helper or xctest).
    static let isTesting: Bool = {
        let name = ProcessInfo.processInfo.processName
        return name == "swiftpm-testing-helper" || name == "xctest"
            || Bundle.allBundles.contains { $0.bundlePath.hasSuffix(".xctest") }
    }()
    private static let lock = NSLock()

    static func write(_ line: String) {
        guard isTesting || LivePrefs.debugLogEnabled else { return } // Settings › Advanced › Debug log
        let stamp = Date.now.formatted(.dateTime.hour().minute().second().secondFraction(.fractional(3)))
        append("\(stamp) \(line)\n", to: url)
    }

    /// Appends to a private log file: created 0600 (an older 0644 one is tightened),
    /// rotated to `<name>.1` once it passes `limit`.
    static func append(_ text: String, to file: URL, limit: UInt64 = maxBytes) {
        lock.withLock {
            let fm = FileManager.default
            let path = file.path
            if let size = (try? fm.attributesOfItem(atPath: path))?[.size] as? UInt64, size >= limit {
                let old = path + ".1"
                try? fm.removeItem(atPath: old)
                try? fm.moveItem(atPath: path, toPath: old)
            }
            try? fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            let fd = open(path, O_WRONLY | O_APPEND | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard fd >= 0 else { return }
            defer { close(fd) }
            fchmod(fd, 0o600)
            let data = Array(text.utf8)
            _ = data.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }
        }
    }
}
