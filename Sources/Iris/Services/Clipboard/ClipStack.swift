import AppKit
import ApplicationServices
import Foundation
import Observation

// The paste stack and the paste engine (DECISIONS I-120). Pure where it can be; the
// pasteboard and the key presses are protocols so tests use fakes (never the owner's apps).

/// What gets put on the pasteboard for one paste.
enum ClipPayload: Equatable, Sendable {
    case text(String, rtf: Data? = nil)
    case files([URL])
    /// PNG data.
    case image(Data)

    var text: String? { if case .text(let s, _) = self { s } else { nil } }
}

/// A pasteboard's full contents (every item, every type), to put back after Iris pastes.
struct PasteboardSnapshot: Equatable, Sendable {
    var items: [[String: Data]]
    static let empty = PasteboardSnapshot(items: [])
    var byteCount: Int { items.reduce(0) { $0 + $1.values.reduce(0) { $0 + $1.count } } }
}

/// The pasteboard as the engine sees it (`NSPasteboard` in the app; a fake in tests).
@MainActor protocol PasteboardIO: AnyObject {
    var changeCount: Int { get }
    /// nil when it's too big to keep (it then isn't restored).
    func snapshot(maxBytes: Int) -> PasteboardSnapshot?
    /// Returns the change count after writing.
    @discardableResult func restore(_ s: PasteboardSnapshot) -> Int
    @discardableResult func write(_ p: ClipPayload) -> Int
}

extension NSPasteboard: PasteboardIO {
    func snapshot(maxBytes: Int) -> PasteboardSnapshot? {
        var out: [[String: Data]] = []
        var total = 0
        for item in pasteboardItems ?? [] {
            var types: [String: Data] = [:]
            for t in item.types {
                guard let d = item.data(forType: t) else { continue }
                total += d.count
                if total > maxBytes { return nil }
                types[t.rawValue] = d
            }
            out.append(types)
        }
        return PasteboardSnapshot(items: out)
    }

    @discardableResult func restore(_ s: PasteboardSnapshot) -> Int {
        clearContents()
        let items = s.items.map { types -> NSPasteboardItem in
            let item = NSPasteboardItem()
            for (t, d) in types { item.setData(d, forType: NSPasteboard.PasteboardType(t)) }
            return item
        }
        if !items.isEmpty { writeObjects(items) }
        return changeCount
    }

    @discardableResult func write(_ p: ClipPayload) -> Int {
        clearContents()
        switch p {
        case .text(let s, let rtf):
            if let rtf {
                declareTypes([.rtf, .string], owner: nil)
                setData(rtf, forType: .rtf)
            }
            setString(s, forType: .string)
        case .files(let urls): writeObjects(urls.map { $0 as NSURL })
        case .image(let png): setData(png, forType: .png)
        }
        return changeCount
    }
}

/// Presses keys in the front app (CGEvent; Accessibility). Tests use a recorder.
@MainActor protocol KeyPoster: AnyObject {
    /// ⌘V, once the keys of the shortcut that asked for it are let go; then `done`.
    func paste(then done: @escaping () -> Void)
    /// ← `count` times (to put the caret on a snippet's `{cursor}`).
    func left(_ count: Int)
}

/// The real one.
@MainActor final class SystemKeyPoster: KeyPoster {
    func paste(then done: @escaping () -> Void) {
        waitForModifiersUp(deadline: Date.now.addingTimeInterval(0.6)) {
            Self.post(9, flags: .maskCommand) // V
            done()
        }
    }

    func left(_ count: Int) {
        for _ in 0..<min(count, 2_000) { Self.post(123, flags: []) }
    }

    /// The hot key's own ⌃/⌥/⇧ still held would turn ⌘V into another shortcut in some apps.
    private func waitForModifiersUp(deadline: Date, _ go: @escaping () -> Void) {
        let held = CGEventSource.flagsState(.combinedSessionState)
            .intersection([.maskControl, .maskAlternate, .maskShift, .maskCommand])
        if held.isEmpty || Date.now > deadline { go(); return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) { [weak self] in self?.waitForModifiersUp(deadline: deadline, go) }
    }

    static func post(_ key: CGKeyCode, flags: CGEventFlags) {
        let src = CGEventSource(stateID: .combinedSessionState)
        let down = CGEvent(keyboardEventSource: src, virtualKey: key, keyDown: true)
        let up = CGEvent(keyboardEventSource: src, virtualKey: key, keyDown: false)
        down?.flags = flags
        up?.flags = flags
        down?.post(tap: .cghidEventTap)
        up?.post(tap: .cghidEventTap)
    }
}

/// Puts something on the pasteboard, presses ⌘V in the front app, and puts the pasteboard
/// back the way it was afterwards. A burst of pastes (Paste next, Paste next…) keeps the
/// original pasteboard and restores it once, after the last one.
@MainActor final class ClipPasteEngine {
    let pasteboard: PasteboardIO
    let poster: KeyPoster
    /// Runs `work` later (tests: right away, or held to fire by hand).
    var schedule: (TimeInterval, @escaping () -> Void) -> Void = { d, w in DispatchQueue.main.asyncAfter(deadline: .now() + d, execute: w) }
    /// How long after ⌘V the pasteboard is put back (apps read it asynchronously).
    var restoreDelay: TimeInterval = 0.6
    /// Tells the history the change is Iris's own (no new clip, no prompt).
    var markOwn: (Int) -> Void = { _ in }
    /// Accessibility (else Iris only copies, and says so).
    var canPost: () -> Bool = { AXIsProcessTrusted() }
    static let maxSnapshotBytes = 32 << 20

    private var original: PasteboardSnapshot?
    private var generation = 0

    init(pasteboard: PasteboardIO, poster: KeyPoster) {
        self.pasteboard = pasteboard
        self.poster = poster
    }

    enum Outcome: Equatable { case pasted, copiedOnly }

    /// `delay`: wait before pressing ⌘V (the island folding and the target app coming back).
    /// `restore`: put the old pasteboard back after (the stack and snippets do; a plain paste of a
    /// clip leaves it on the clipboard, like copy + paste).
    @discardableResult
    func paste(_ payload: ClipPayload, cursorBack: Int? = nil, restore: Bool = true, delay: TimeInterval = 0) -> Outcome {
        if !restore {
            original = nil // this paste leaves its item on the clipboard: nothing to put back
        } else if original == nil {
            original = pasteboard.snapshot(maxBytes: Self.maxSnapshotBytes)
        }
        markOwn(pasteboard.write(payload))
        guard canPost() else {
            // Nothing will be pasted, so nothing to put back: the item stays on the clipboard.
            original = nil
            return .copiedOnly
        }
        generation += 1
        let gen = generation
        let press = { [weak self] in
            guard let self else { return }
            self.poster.paste { [weak self] in
                guard let self else { return }
                if let n = cursorBack, n > 0 { self.poster.left(n) }
                guard restore else { return }
                self.schedule(self.restoreDelay) { [weak self] in
                    guard let self, self.generation == gen else { return } // a newer paste restores later
                    self.restoreNow()
                }
            }
        }
        if delay > 0 { schedule(delay, press) } else { press() }
        return .pasted
    }

    /// Puts the pasteboard back now (also at quit).
    func restoreNow() {
        guard let snap = original else { return }
        original = nil
        markOwn(pasteboard.restore(snap))
    }

    var isHoldingOriginal: Bool { original != nil }
}

// MARK: - The stack

enum ClipStackSeparator: String, CaseIterable, Identifiable, Sendable {
    case newline, blankLine, space, comma, tab, nothing
    var id: String { rawValue }
    var string: String {
        switch self {
        case .newline: "\n"
        case .blankLine: "\n\n"
        case .space: " "
        case .comma: ", "
        case .tab: "\t"
        case .nothing: ""
        }
    }
    var title: String {
        switch self {
        case .newline: "New line"
        case .blankLine: "Blank line"
        case .space: "Space"
        case .comma: "Comma"
        case .tab: "Tab"
        case .nothing: "Nothing"
        }
    }
}

struct ClipStackItem: Identifiable, Equatable, Sendable {
    var id = UUID()
    /// The history clip it came from (nil: added by Iris directly).
    var clipId: UUID?
    var payload: ClipPayload
    var kind: ClipItem.Kind
    var preview: String
}

/// Copy several things, paste them in order (Collect → every copy joins; Paste next pops the
/// first). In memory only: a stack is for the next few minutes.
@MainActor @Observable
final class ClipStack {
    var collecting = false {
        didSet { if collecting != oldValue { DebugLog.write("clip stack: collecting \(collecting ? "on" : "off") (\(items.count) waiting)") } }
    }
    private(set) var items: [ClipStackItem] = []
    /// Bumped on every change (the strip animates on it).
    private(set) var version = 0
    static let maxItems = 200

    var isEmpty: Bool { items.isEmpty }
    var count: Int { items.count }

    func append(_ item: ClipStackItem) {
        // The same thing copied twice in a row is one item.
        if let last = items.last, last.payload == item.payload { return }
        items.append(item)
        if items.count > Self.maxItems { items.removeFirst(items.count - Self.maxItems) }
        version += 1
    }

    /// Takes the next item (first in, first out).
    func popNext() -> ClipStackItem? {
        guard !items.isEmpty else { return nil }
        version += 1
        return items.removeFirst()
    }

    /// Puts an item back on top (an Undo, or a paste that couldn't happen).
    func pushFront(_ item: ClipStackItem) {
        items.insert(item, at: 0)
        version += 1
    }

    func move(from: Int, to: Int) {
        guard items.indices.contains(from) else { return }
        let to = min(max(0, to), items.count - 1)
        guard from != to else { return }
        let it = items.remove(at: from)
        items.insert(it, at: to)
        version += 1
    }

    func move(_ id: UUID, by delta: Int) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        move(from: i, to: i + delta)
    }

    @discardableResult
    func remove(_ id: UUID) -> ClipStackItem? {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return nil }
        version += 1
        return items.remove(at: i)
    }

    @discardableResult
    func clear() -> [ClipStackItem] {
        let all = items
        items = []
        version += 1
        return all
    }

    func replaceAll(_ new: [ClipStackItem]) {
        items = new
        version += 1
    }

    /// The text items joined (Paste all); nil when there's no text.
    func joined(_ separator: ClipStackSeparator) -> String? {
        let texts = items.compactMap(\.payload.text)
        return texts.isEmpty ? nil : texts.joined(separator: separator.string)
    }

    var nonTextCount: Int { items.filter { $0.payload.text == nil }.count }
}
