import AppKit
import Foundation
@testable import Iris

/// A fresh folder for one test.
func scratchDir() -> URL {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("iris-svc-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

@discardableResult
func write(_ name: String, in dir: URL, bytes: Int = 64, text: String? = nil) throws -> URL {
    let url = dir.appendingPathComponent(name)
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    if let text { try Data(text.utf8).write(to: url) } else {
        try Data((0..<bytes).map { UInt8(truncatingIfNeeded: $0 &* 13 &+ name.count) }).write(to: url)
    }
    return url
}

/// Polls `condition` on the main actor until true (fails the wait after `timeout`).
@MainActor
func waitUntil(_ timeout: TimeInterval = 5, _ condition: () -> Bool) async -> Bool {
    let deadline = Date.now.addingTimeInterval(timeout)
    while !condition() {
        if Date.now > deadline { return false }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return true
}

/// A private, uniquely named pasteboard (never the user's clipboard).
func testPasteboard() -> NSPasteboard {
    NSPasteboard(name: .init("com.example.iris.work.tests.\(UUID().uuidString)"))
}
