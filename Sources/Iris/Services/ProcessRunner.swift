import Foundation

/// Runs a command-line tool off the main actor, with cancellation (the process is
/// terminated when the calling task is cancelled) and a stdout line callback (ffmpeg
/// `-progress pipe:1`, osascript output).
enum ProcessRunner {
    struct Failure: LocalizedError {
        let tool: String
        let status: Int32
        let stderr: String
        var errorDescription: String? {
            let tail = stderr.split(whereSeparator: \.isNewline).suffix(2).joined(separator: " ")
            return "\(tool) failed (exit \(status))\(tail.isEmpty ? "" : ": \(tail)")"
        }
    }

    struct Output: Sendable {
        let stdout: String
        let stderr: String
    }

    /// Where Homebrew and the system keep tools (an app launched from Finder has no
    /// Homebrew on its PATH).
    static let searchPath = ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"]

    static func find(_ tool: String) -> URL? {
        for dir in searchPath {
            let url = URL(fileURLWithPath: dir).appendingPathComponent(tool)
            if FileManager.default.isExecutableFile(atPath: url.path) { return url }
        }
        return nil
    }

    /// - Parameter timeout: terminate after this many seconds (nil = none).
    /// - Parameter environment: added to (overriding) the app's environment.
    static func run(_ executable: URL, _ arguments: [String], cwd: URL? = nil, timeout: TimeInterval? = nil,
                    environment: [String: String] = [:],
                    onLine: (@Sendable (String) -> Void)? = nil) async throws -> Output {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        if !environment.isEmpty {
            process.environment = ProcessInfo.processInfo.environment.merging(environment) { _, new in new }
        }
        if let cwd { process.currentDirectoryURL = cwd }
        process.standardInput = FileHandle.nullDevice
        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err
        let collector = Collector(onLine: onLine)
        out.fileHandleForReading.readabilityHandler = { h in collector.stdout(h.availableData) }
        err.fileHandleForReading.readabilityHandler = { h in collector.stderr(h.availableData) }

        // A cancel can arrive before `run()` (B-143): `onCancel` then finds nothing running, so the
        // flag is checked again right after launch, under the same lock.
        let cancel = CancelLatch()
        let status: Int32 = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Int32, Error>) in
                process.terminationHandler = { p in c.resume(returning: p.terminationStatus) }
                do { try process.run() } catch {
                    process.terminationHandler = nil
                    c.resume(throwing: error)
                    return
                }
                if cancel.launched(), process.isRunning { process.terminate() }
                if let timeout {
                    DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                        if process.isRunning { process.terminate() }
                    }
                }
            }
        } onCancel: {
            if cancel.cancel(), process.isRunning { process.terminate() }
        }
        out.fileHandleForReading.readabilityHandler = nil
        err.fileHandleForReading.readabilityHandler = nil
        collector.stdout((try? out.fileHandleForReading.readToEnd()) ?? Data())
        collector.stderr((try? err.fileHandleForReading.readToEnd()) ?? Data())
        try Task.checkCancellation()
        let result = collector.result()
        guard status == 0 else {
            throw Failure(tool: executable.lastPathComponent, status: status, stderr: result.stderr)
        }
        return result
    }
}

/// Cancel vs launch, in either order: whichever comes second terminates the process.
final class CancelLatch: @unchecked Sendable {
    private let lock = NSLock()
    private var isLaunched = false
    private var isCancelled = false

    /// After `run()`: true when a cancel already came (terminate now).
    func launched() -> Bool { lock.withLock { isLaunched = true; return isCancelled } }
    /// On cancel: true when the process is already running (terminate now).
    func cancel() -> Bool { lock.withLock { isCancelled = true; return isLaunched } }
}

/// Thread-safe accumulation of a process's output (readability handlers run on
/// arbitrary queues). Keeps the last 64 KB of stderr.
private final class Collector: @unchecked Sendable {
    private let lock = NSLock()
    private var out = Data()
    private var err = Data()
    private var pending = ""
    private let onLine: (@Sendable (String) -> Void)?

    init(onLine: (@Sendable (String) -> Void)?) { self.onLine = onLine }

    func stdout(_ d: Data) {
        guard !d.isEmpty else { return }
        var lines: [String] = []
        lock.withLock {
            out.append(d)
            if onLine != nil {
                pending += String(decoding: d, as: UTF8.self)
                while let nl = pending.firstIndex(of: "\n") {
                    lines.append(String(pending[..<nl]))
                    pending = String(pending[pending.index(after: nl)...])
                }
            }
        }
        lines.forEach { onLine?($0) }
    }

    func stderr(_ d: Data) {
        guard !d.isEmpty else { return }
        lock.withLock {
            err.append(d)
            if err.count > 65_536 { err = err.suffix(65_536) }
        }
    }

    func result() -> ProcessRunner.Output {
        lock.withLock { .init(stdout: String(decoding: out, as: UTF8.self), stderr: String(decoding: err, as: UTF8.self)) }
    }
}
