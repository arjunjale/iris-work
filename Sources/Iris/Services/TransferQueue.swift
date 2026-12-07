import AppKit
import Foundation
import Observation

/// Work edition: the queue of long local jobs (Tools runs over ~2 s). There are no uploads
/// or downloads in this edition, so a row is always a `convert` row driven by `ToolEngine`.
/// Rows aren't persisted; when one finishes, `onFinish` logs it to Outcomes.
@MainActor @Observable
final class TransferQueue {
    private(set) var transfers: [Transfer] = []
    var active: [Transfer] { transfers.filter { $0.state == .running || $0.state == .queued } }
    /// 0...1 across active jobs, nil when idle (the island's progress wing).
    var overallProgress: Double? {
        let a = active
        return a.isEmpty ? nil : a.map(\.progress).reduce(0, +) / Double(a.count)
    }

    /// A row went from active to done / failed / cancelled (the Outcome log listens).
    @ObservationIgnored var onFinish: ((Transfer) -> Void)?
    @ObservationIgnored private var localResults: [String: URL] = [:]
    @ObservationIgnored private var cancelHandlers: [String: () -> Void] = [:]
    @ObservationIgnored private var retryHandlers: [String: () -> Void] = [:]

    init() {}

    func start() {}

    /// Files a tool takes, each with the subfolder it came from. A folder becomes its files
    /// (sorted, hidden files skipped): `Trip/day2/a.raf` → subpath `Trip/day2`.
    static func expand(_ urls: [URL], subpath: String?) -> [(URL, String?)] {
        func join(_ parts: [String?]) -> String? {
            let p = parts.compactMap { $0 }.filter { !$0.isEmpty }
            return p.isEmpty ? nil : p.joined(separator: "/")
        }
        var out: [(URL, String?)] = []
        for url in urls {
            guard DropClassifier.isDirectory(url) else { out.append((url, subpath)); continue }
            let base = url.standardizedFileURL.resolvingSymlinksInPath()
            guard let e = FileManager.default.enumerator(at: base, includingPropertiesForKeys: [.isRegularFileKey],
                                                         options: [.skipsHiddenFiles]) else { continue }
            var files: [URL] = []
            for case let f as URL in e where (try? f.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true {
                files.append(f)
            }
            for f in files.sorted(by: { $0.path < $1.path }) {
                let rel = f.resolvingSymlinksInPath().deletingLastPathComponent().path
                    .dropFirst(base.path.count).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                out.append((f, join([subpath, url.lastPathComponent, rel])))
            }
        }
        return out
    }

    /// A readable name for one or more links: a magnet's `dn`, else host › last path part.
    static func title(forLinks links: [String]) -> String {
        guard let first = links.first else { return "Link" }
        var name = first
        if first.lowercased().hasPrefix("magnet:"),
           let dn = URLComponents(string: first)?.queryItems?.first(where: { $0.name == "dn" })?.value {
            name = dn
        } else if let u = URL(string: first) {
            let last = u.lastPathComponent
            name = (last.isEmpty || last == "/") ? (u.host() ?? first) : "\(u.host() ?? "") › \(last)"
        }
        return links.count > 1 ? "\(name) + \(links.count - 1) more" : name
    }

    // MARK: - Job rows (driven by the Tools engine)

    /// A row for a job. `cancel` stops it (Process terminate).
    func beginConvert(title: String, detail: String, cancel: @escaping () -> Void, retry: (() -> Void)? = nil) -> String {
        let id = "cv-\(UUID().uuidString.prefix(12).lowercased())"
        transfers.insert(Transfer(id: id, kind: .convert, title: title, detail: detail, progress: 0, state: .running,
                                  destination: nil, startedAt: .now), at: 0)
        cancelHandlers[id] = cancel
        retryHandlers[id] = retry
        return id
    }

    func updateConvert(_ id: String, progress: Double, detail: String? = nil) {
        update(id) {
            guard $0.state == .running else { return }
            $0.progress = min(max(progress, 0), 1)
            if let detail { $0.detail = detail }
        }
    }

    /// `destination`: where the outputs went (Tools: "Next to the original").
    func finishConvert(_ id: String, outputs: [URL], destination: String = "Shelf") {
        cancelHandlers[id] = nil
        localResults[id] = outputs.first
        update(id) {
            $0.state = .done
            $0.progress = 1
            $0.resultPath = outputs.first?.path
            $0.destination = destination
            $0.detail = outputs.count == 1 ? outputs[0].lastPathComponent : "\(outputs.count) files\(destination == "Shelf" ? " on the Shelf" : "")"
        }
    }

    func failConvert(_ id: String, _ error: Error) {
        cancelHandlers[id] = nil
        update(id) {
            guard $0.state == .running else { return }
            if error is CancellationError { $0.state = .cancelled; $0.detail = "Cancelled" } else {
                $0.state = .failed; $0.detail = PlainError.describe(error)
            }
        }
    }

    // MARK: - Controls

    func cancel(_ id: String) {
        guard let t = transfer(id), t.state != .done, t.state != .cancelled else { return }
        cancelHandlers.removeValue(forKey: id)?()
        update(id) { $0.state = .cancelled; $0.detail = "Cancelled" }
    }

    func retry(_ id: String) {
        guard let t = transfer(id), t.state == .failed || t.state == .cancelled else { return }
        retryHandlers[id]?()
    }

    /// Finder for a local result.
    func reveal(_ id: String) {
        if let local = localResults[id], FileManager.default.fileExists(atPath: local.path) {
            NSWorkspace.shared.activateFileViewerSelecting([local])
        }
    }

    /// Drops a finished / cancelled / failed row.
    func remove(_ id: String) {
        guard let t = transfer(id), t.state != .running, t.state != .queued else { return }
        transfers.removeAll { $0.id == id }
        localResults[id] = nil
        retryHandlers[id] = nil
    }

    /// Drops a row whatever its state.
    func discard(_ id: String) {
        cancelHandlers.removeValue(forKey: id)?()
        transfers.removeAll { $0.id == id }
    }

    func clearFinished() {
        for t in transfers where t.state == .done || t.state == .cancelled { remove(t.id) }
    }

    func transfer(_ id: String) -> Transfer? { transfers.first { $0.id == id } }

    // MARK: - Helpers

    private func update(_ id: String, _ change: (inout Transfer) -> Void) {
        guard let i = transfers.firstIndex(where: { $0.id == id }) else { return }
        var t = transfers[i]
        change(&t)
        let wasActive = transfers[i].isActive
        if t.isActive { t.finishedAt = nil } else if wasActive || t.finishedAt == nil { t.finishedAt = .now }
        if t != transfers[i] { transfers[i] = t }
        if wasActive, !t.isActive { onFinish?(t) }
    }

    static func bytes(_ n: Int64) -> String {
        let f = ByteCountFormatter()
        f.countStyle = .file
        f.allowsNonnumericFormatting = false
        return f.string(fromByteCount: n)
    }
}
