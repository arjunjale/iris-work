import Foundation
import Security

/// The `com.example.iris.work.control` distributed notification (`iris-ctl`, TESTING.md) is
/// postable by ANY process in the login session, sandboxed apps included (they can't
/// attach userInfo, but they can send the bare command). So commands are split:
///
///   - **open** (`openCommands`): visual only — open/close the island or sidebar, show a
///     page, play a pretend ink animation, show a built-in sample notice, log a state line.
///     Nothing is read, written, sent, copied or run. Anyone may post these.
///   - **privileged**: everything else (demo mode, drops, tools, Quick Look of a path, the
///     Shelf / clipboard history, undo, pretend modifiers…) and any unknown command. These
///     need `userInfo["token"]` equal to the per-launch secret in
///     `~/Library/Application Support/Iris/control.token` (mode 0600, rewritten at every
///     launch). `iris-ctl` reads that file and attaches it; a sandboxed app can neither read
///     the file nor attach userInfo. (SECURITY.md S-A1.)
///
/// Every observer of the control notification goes through `accept(_:)`.
@MainActor
enum IrisControl {
    static let name = Notification.Name("com.example.iris.work.control")
    static let tokenKey = "token"

    /// Visual-only commands (see above). Keep this list short and boring.
    nonisolated static let openCommands: Set<String> = [
        "open", "close", "compose", "sidebar", "settings", "settings-close", "probe",
        "ql-close", "ql-state", "auto-state",
        "island-page", "island-drop", "island-hover", "island-pulse", "island-wings",
        "island-alert", "island-clip", "island-result", "island-approval",
        "ink-open", "ink-close", "ink-melt", "ink-eager", "ink-hold", "ink-drop",
        "ink-done", "ink-error", "ink-wait", "ink-end",
    ]

    nonisolated static func isOpen(_ command: String) -> Bool { openCommands.contains(command) }

    /// The gate of this launch (set by `start()`; tests make their own).
    private(set) static var gate = Gate(tokenURL: IrisPaths.support.appendingPathComponent("control.token"))

    /// Writes this launch's secret. Call once at launch, before observing.
    static func start() {
        do { try gate.publish() } catch { DebugLog.write("control: couldn't write the token: \(error.localizedDescription)") }
    }

    /// The command and its args when this notification may run; nil (and a log line) when not.
    static func accept(_ note: Notification) -> (command: String, args: [String])? {
        guard let command = note.object as? String else { return nil }
        let info = note.userInfo
        guard gate.allows(command, token: info?[tokenKey] as? String) else {
            DebugLog.write("control: refused \(command) (privileged; no valid token)")
            return nil
        }
        return (command, info?["args"] as? [String] ?? [])
    }

    /// What decides, separate from the app's statics so tests can drive it.
    struct Gate {
        let tokenURL: URL
        let token: String = Gate.randomToken()

        func allows(_ command: String, token presented: String?) -> Bool {
            if IrisControl.isOpen(command) { return true }
            guard let presented else { return false }
            return Gate.constantTimeEqual(presented, token)
        }

        /// Writes the token to `tokenURL` with mode 0600 (its folder 0700), replacing any
        /// older one. Written to a 0600 temp file first, then renamed: never readable by
        /// others, not even for an instant.
        func publish() throws {
            let fm = FileManager.default
            let dir = tokenURL.deletingLastPathComponent()
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
            let tmp = dir.appendingPathComponent(".control.token.\(UUID().uuidString)")
            guard fm.createFile(atPath: tmp.path, contents: Data(token.utf8), attributes: [.posixPermissions: 0o600]) else {
                throw CocoaError(.fileWriteUnknown)
            }
            if rename(tmp.path, tokenURL.path) != 0 {
                try? fm.removeItem(at: tmp)
                throw CocoaError(.fileWriteUnknown)
            }
        }

        static func randomToken() -> String {
            var bytes = [UInt8](repeating: 0, count: 32)
            let ok = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess
            precondition(ok, "SecRandomCopyBytes failed")
            return bytes.map { String(format: "%02x", $0) }.joined()
        }

        static func constantTimeEqual(_ a: String, _ b: String) -> Bool {
            let x = Array(a.utf8), y = Array(b.utf8)
            guard x.count == y.count else { return false }
            var diff: UInt8 = 0
            for i in x.indices { diff |= x[i] ^ y[i] }
            return diff == 0
        }
    }
}
