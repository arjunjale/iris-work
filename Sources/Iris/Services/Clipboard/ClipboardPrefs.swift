import Foundation

/// Clipboard 2 settings (DECISIONS I-120…I-126). Registered in `App/IrisPrefs.swift`
/// (clipboard + shortcuts lists); read through `IrisPrefs` at the moment they're used, from
/// `UserDefaults.standard` (the app's domain).
enum ClipboardPrefs {
    enum Key {
        /// `ClipSecretPolicy` raw value ("skip" by default).
        static let secrets = "clipboard.secrets"
        /// Seconds since 1970 until which no copy is read (state: Pause history).
        static let pausedUntil = "clipboard.pausedUntil"
        /// Read the text in copied images (Vision, on this Mac).
        static let ocr = "clipboard.ocr"
        /// `ClipStackSeparator` raw value for Paste all.
        static let stackSeparator = "clipboard.stack.separator"
        /// Put back what was on the clipboard after pasting from the stack or a snippet.
        static let restoreAfterPaste = "clipboard.restoreAfterPaste"
        /// Megabytes of images and rich text the history keeps at most (B-131).
        static let maxMB = "clipboard.maxMB"
        /// Shortcuts ("keyCode:carbonModifiers", "" = off; HotKeyCenter).
        static let hotKeyCollect = "hotkey.clipCollect"
        static let hotKeyPasteNext = "hotkey.clipPasteNext"
        static let hotKeySnippets = "hotkey.snippets"
    }

    static func maxBytes(_ d: UserDefaults = .standard) -> Int64 { Int64(IrisPrefs.int(Key.maxMB, d)) << 20 }

    static func secretPolicy(_ d: UserDefaults = .standard) -> ClipSecretPolicy {
        ClipSecretPolicy(rawValue: IrisPrefs.string(Key.secrets, d)) ?? .skip
    }

    static func separator(_ d: UserDefaults = .standard) -> ClipStackSeparator {
        ClipStackSeparator(rawValue: IrisPrefs.string(Key.stackSeparator, d)) ?? .newline
    }

    static func restoreAfterPaste(_ d: UserDefaults = .standard) -> Bool { IrisPrefs.bool(Key.restoreAfterPaste, d) }

    /// When the pause ends (nil: not paused, or it already ended).
    static func pausedUntil(_ d: UserDefaults = .standard, now: Date = .now) -> Date? {
        let t = IrisPrefs.double(Key.pausedUntil, d)
        guard t > 0 else { return nil }
        let until = Date(timeIntervalSince1970: t)
        return until > now ? until : nil
    }

    /// Pause for `seconds` (nil: resume now). `.infinity` = until resumed.
    static func pause(for seconds: TimeInterval?, _ d: UserDefaults = .standard, now: Date = .now) {
        guard let seconds else { d.removeObject(forKey: Key.pausedUntil); return }
        let until = seconds.isInfinite ? Date.distantFuture : now.addingTimeInterval(seconds)
        d.set(until.timeIntervalSince1970, forKey: Key.pausedUntil)
    }

    /// The suggested keys ("Use suggested shortcuts" in Settings › Clipboard), checked like any
    /// recorded one: ⌃⌥C collect · ⌃⌥V paste next · ⌃⌥S snippets.
    static let suggested: [(HotKeyCenter.Action, Shortcut)] = [
        (.clipCollect, Shortcut(keyCode: 8, modifiers: 4096 | 2048)),   // ⌃⌥C
        (.clipPasteNext, Shortcut(keyCode: 9, modifiers: 4096 | 2048)), // ⌃⌥V
        (.snippets, Shortcut(keyCode: 1, modifiers: 4096 | 2048)),      // ⌃⌥S
    ]
}

/// Settings' clipboard caps apply once the value has stopped changing for `delay` (B-130): stepping
/// "Keep" 200 → 10 → 200 used to delete 190 clips on the way down. Also runs on `flush()`
/// (the Settings window closing).
@MainActor
final class ClipTrimDebounce {
    static let shared = ClipTrimDebounce()
    var delay: TimeInterval = 1.0
    /// Runs `work` later (tests: hold it and fire by hand).
    var timer: (TimeInterval, @escaping () -> Void) -> Void = { d, w in DispatchQueue.main.asyncAfter(deadline: .now() + d, execute: w) }
    private var pending: (() -> Void)?
    private var generation = 0

    func schedule(_ work: @escaping () -> Void) {
        pending = work
        generation += 1
        let gen = generation
        timer(delay) { [weak self] in
            guard let self, self.generation == gen else { return }
            self.flush()
        }
    }

    func flush() {
        let w = pending
        pending = nil
        w?()
    }

    var isPending: Bool { pending != nil }
}
