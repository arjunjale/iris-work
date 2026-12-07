import AppKit
import Foundation

/// `iris-ctl drop <target> <path|url|text>…`: exercise the services end to end without a
/// real drag (docs/TESTING in CLAUDE.md). Drops run only on synthetic `iris-test-*` inputs,
/// so a test never touches the owner's files.
@MainActor
enum TestHooks {
    static func handle(_ command: String, args: [String]) -> Bool {
        switch command {
        case "drop": drop(args)
        case "test-cleanup": cleanup()
        // Quick Look's keys (I-30): ql-open <path…> previews files (synthetic ones only);
        // ql-key space|esc|left|right runs the held hot key's action; ql-state logs a line.
        case "ql-open": ShelfQuickLook.shared.show(args.map { URL(fileURLWithPath: $0) })
        case "ql-close": ShelfQuickLook.shared.close()
        case "ql-key": if let k = args.first.flatMap(ShelfQuickLook.Key.init(rawValue:)) { ShelfQuickLook.shared.handle(k) }
        case "ql-state": DebugLog.write(ShelfQuickLook.shared.stateLine())
        // Automation (I-47): one line with paused / rules / watched folders / pending / last runs.
        case "auto-state":
            let e = AutomationEngine.shared
            DebugLog.write("automation: paused=\(e.paused) rules=\(e.rules.map { "\($0.name)[\($0.enabled ? "on" : "off")]" }) watching=\(e.watching.count) pending=\(e.pendingCount) runs=\(e.history.count)")
        default: return ToolsTestHooks.handle(command, args: args)
        }
        DebugLog.write("test hook: \(command) (\(args.count) args)") // args can be paths or text: not logged
        return true
    }

    /// Builds the payload the way a real drop would (a private pasteboard through
    /// `DropPayload.from`), then `IrisActions.perform` — the island shows the result.
    static func payload(_ items: [String]) -> DropPayload {
        var writers: [NSPasteboardWriting] = []
        for item in items {
            if item.hasPrefix("/") { writers.append(URL(fileURLWithPath: item) as NSURL) }
            else if item.hasPrefix("http") || item.hasPrefix("magnet:"), let u = URL(string: item) { writers.append(u as NSURL) }
            else { writers.append(item as NSString) }
        }
        let pb = NSPasteboard(name: .init("com.example.iris.work.test.\(UUID().uuidString)"))
        defer { pb.releaseGlobally() }
        pb.clearContents()
        pb.writeObjects(writers)
        return DropPayload.from(pb)
    }

    /// Removes what test drops left in the local stores (shared with live mode):
    /// only Shelf items, transfer rows and outcomes named `iris-test-…`.
    private static func cleanup() {
        let s = IrisServices.shared
        // Synthetic copies: deleted, not sent to the owner's Trash.
        s.shelf.trashesRemovedFiles = false
        defer { s.shelf.trashesRemovedFiles = true }
        for item in s.shelf.items where item.title.hasPrefix(testPrefix) || (item.text ?? "").hasPrefix(testPrefix) {
            s.shelf.remove(item.id)
        }
        for t in s.transfers.transfers where t.title.hasPrefix(testPrefix) {
            s.transfers.discard(t.id)
        }
        for o in s.outcomes.items where o.title.contains(testPrefix) || (o.detail ?? "").contains(testPrefix)
            || (o.path ?? "").contains(testPrefix) {
            s.outcomes.remove(o.id)
        }
    }

    static let testPrefix = "iris-test-"

    /// A synthetic test input: named iris-test-* AND, with symlinks resolved, still a
    /// regular iris-test-* file (a link named iris-test-x → ~/Documents/… is not).
    nonisolated static func isSynthetic(_ url: URL) -> Bool {
        guard url.lastPathComponent.hasPrefix(testPrefix) else { return false }
        let real = url.resolvingSymlinksInPath()
        guard real.lastPathComponent.hasPrefix(testPrefix),
              let type = try? FileManager.default.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType
        else { return false }
        return type != .typeSymbolicLink
    }

    private static func drop(_ args: [String]) {
        let items = Array(args.dropFirst())
        guard items.allSatisfy({ $0.hasPrefix("/") ? isSynthetic(URL(fileURLWithPath: $0)) : $0.hasPrefix(testPrefix) }) else {
            DebugLog.write("test hook: drop refused (only iris-test-* files or text)")
            return
        }
        // "convert:resize" picks the quick convert (QuickConvert ids; the island asks after a drop on Convert).
        let spec = args.first?.split(separator: ":").map(String.init) ?? []
        let quick = spec.count > 1 ? QuickConvert.named(spec[1]) : nil
        guard let first = spec.first, let target = DropTarget(rawValue: first), args.count > 1 else {
            DebugLog.write("test hook: drop needs <target> <items…>; targets: \(DropTarget.allCases.map(\.rawValue))")
            return
        }
        let p = payload(Array(args.dropFirst()))
        Task {
            let r = await IrisServices.shared.actions.perform(p, on: target, convert: quick)
            DebugLog.write("test hook: drop \(target.rawValue) → \(r.title) failed=\(r.failed) undo=\(r.undoUntil != nil)")
        }
    }
}
