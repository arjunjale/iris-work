import CoreServices
import Foundation

/// One FSEvents stream over a set of folders, delivered on the main queue. The kernel
/// coalesces events for `latency` seconds; nothing runs between events (zero CPU idle).
final class FolderEventStream {
    typealias Handler = (_ paths: [String], _ flags: [FSEventStreamEventFlags]) -> Void

    let paths: [String]
    private let handler: Handler
    private var stream: FSEventStreamRef?

    /// - Parameter ignoreSelf: drop events caused by Iris itself (its own outputs and moves
    ///   never trigger a rule — no loops). Tests turn it off: they write from the same process.
    init?(paths: [String], latency: CFTimeInterval = 0.5, ignoreSelf: Bool = true, handler: @escaping Handler) {
        self.paths = paths
        self.handler = handler
        guard !paths.isEmpty else { return nil }
        var ctx = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                       retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, count, rawPaths, rawFlags, _ in
            guard let info else { return }
            let me = Unmanaged<FolderEventStream>.fromOpaque(info).takeUnretainedValue()
            let list = Unmanaged<CFArray>.fromOpaque(rawPaths).takeUnretainedValue() as? [String] ?? []
            let flags = Array(UnsafeBufferPointer(start: rawFlags, count: count))
            me.handler(list, flags)
        }
        var flags = kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagWatchRoot
        if ignoreSelf { flags |= kFSEventStreamCreateFlagIgnoreSelf }
        guard let s = FSEventStreamCreate(nil, callback, &ctx, paths as CFArray,
                                          FSEventStreamEventId(kFSEventStreamEventIdSinceNow), latency,
                                          FSEventStreamCreateFlags(flags)) else { return nil }
        stream = s
        FSEventStreamSetDispatchQueue(s, .main)
        guard FSEventStreamStart(s) else {
            stop()
            return nil
        }
    }

    func stop() {
        guard let s = stream else { return }
        FSEventStreamStop(s)
        FSEventStreamInvalidate(s)
        FSEventStreamRelease(s)
        stream = nil
    }

    deinit { stop() }

    /// Events that mean "look at the whole folder again" (dropped events, the folder moved).
    static func needsRescan(_ f: FSEventStreamEventFlags) -> Bool {
        let rescan = kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagUserDropped
            | kFSEventStreamEventFlagKernelDropped | kFSEventStreamEventFlagRootChanged
        return f & FSEventStreamEventFlags(rescan) != 0
    }
}
