import AppKit
import SwiftUI

// `iris-ctl island-…` hooks for stacks, AirDrop and remember (CLAUDE.md › Testing).
// Everything that changes the Shelf works ONLY on `iris-test-*` items (the owner's items are never
// stacked, moved or removed by a hook); indexes count the synthetic tiles only.
extension IslandController {
    /// The tiles made only of `iris-test-*` items, in page order.
    private var testTiles: [UUID] {
        shelf.entryIds(in: model.shelfStack, testOnly: true)
    }

    private func testTile(_ s: String?) -> UUID? {
        guard let s, let n = Int(s), n >= 1, n <= testTiles.count else { return nil }
        return testTiles[n - 1]
    }

    private static func isTestPath(_ p: String) -> Bool {
        p.hasPrefix("/") && (p as NSString).lastPathComponent.hasPrefix(TestHooks.testPrefix)
    }

    func runStacksHook(_ command: String, args: [String]) {
        switch command {
        // island-shelf-testonly on|off: the page shows only iris-test-* tiles (and no recents):
        // captures never show the owner's Shelf.
        case "island-shelf-testonly":
            model.shelfTestOnly = args.first != "off"
            model.shelfSelection.clear()
            model.shelfStack = nil
            model.shelfCount = shelfEntryIds.count
            if model.phase == .open, model.page == .shelf {
                let size = model.pageSize(.shelf)
                ensureCanvas(size.height)
                withAnimation(Self.pageSpring) { model.liveSize = size }
            }
        // island-shelf-add <iris-test-* path…> [--stack <n>]: puts synthetic files on the Shelf.
        case "island-shelf-add":
            var paths = args
            var stack: UUID?
            if let i = paths.firstIndex(of: "--stack") {
                stack = testTile(i + 1 < paths.count ? paths[i + 1] : nil).flatMap { shelf.isStack($0) ? $0 : nil }
                paths.removeSubrange(i..<min(paths.count, i + 2))
            }
            let files = paths.filter(Self.isTestPath).map { URL(fileURLWithPath: $0) }
            guard !files.isEmpty else { DebugLog.write("test hook: island-shelf-add takes iris-test-* paths only"); return }
            withAnimation(.spring(response: 0.42, dampingFraction: 0.72)) { _ = shelf.add(.files(files), stack: stack) }
        // island-stack-select <n…> | all: select synthetic tiles.
        case "island-stack-select":
            let ids = args.first == "all" ? testTiles : args.compactMap(testTile)
            withAnimation(Theme.quick) { model.shelfSelection.select(ids) }
        // island-stack-make [n…]: ⌘G on those synthetic tiles (default: all of them).
        case "island-stack-make":
            let ids = args.isEmpty ? testTiles : args.compactMap(testTile)
            guard !ids.isEmpty else { return }
            model.shelfSelection.select(ids)
            shelfMakeStack()
        // island-stack-onto <target n> <dragged n…>: Shelf tiles dropped on a tile.
        case "island-stack-onto":
            guard let target = testTile(args.first) else { return }
            let dragged = args.dropFirst().compactMap(testTile)
            _ = shelfStackDrop(onto: target, dragged: dragged)
        // island-stack-drop <stack n> <iris-test-* path…>: files from anywhere dropped on a stack.
        case "island-stack-drop":
            guard let target = testTile(args.first), shelf.isStack(target) else { return }
            let pb = NSPasteboard(name: .init("com.example.iris.work.test.\(UUID().uuidString)"))
            pb.clearContents()
            pb.writeObjects(args.dropFirst().filter(Self.isTestPath).map { URL(fileURLWithPath: $0) as NSURL })
            _ = shelfDropIntoStack(pb, stack: target)
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { pb.releaseGlobally() }
        // island-stack-hover <n>|none: the drop highlight on a tile, as a resting drag shows it.
        case "island-stack-hover":
            withAnimation(Theme.quick) { model.shelfDropTile = testTile(args.first) }
        case "island-stack-enter":
            if let id = testTile(args.first), shelf.isStack(id) { shelfEnterStack(id) }
        case "island-stack-leave": shelfLeaveStack()
        case "island-stack-rename":
            if args.isEmpty { shelfBeginRename() } else if model.shelfStack != nil {
                shelfBeginRename()
                shelfCommitRename(args.joined(separator: " "))
            }
        case "island-stack-unstack":
            if model.shelfStack == nil, let id = testTile(args.first) { model.shelfSelection.select([id]) }
            shelfUnstack()
        case "island-stack-out":
            model.shelfSelection.select(args.compactMap(testTile))
            shelfMoveOutOfStack()
        case "island-stack-state":
            let tiles = testTiles.map { id -> String in
                if let s = shelf.stack(id) { return "[\(s.name): \(shelf.members(of: id).map(\.title).joined(separator: ", "))]" }
                return shelf.item(id)?.title ?? "?"
            }
            DebugLog.write("stacks: in=\(model.shelfStack.flatMap { shelf.stack($0)?.name } ?? "-") selected=\(model.shelfSelection.count) tiles=\(tiles.joined(separator: " "))")
        // AirDrop: the picker for synthetic files (never sends: cancel it with island-airdrop-cancel).
        case "island-airdrop":
            let files = args.filter(Self.isTestPath).map { URL(fileURLWithPath: $0) }
            if files.isEmpty { shelfAirDrop() } else { airDrop(files) }
        case "island-airdrop-cancel": AirDrop.shared.cancel()
        case "island-airdrop-state": DebugLog.write(AirDrop.shared.stateLine())
        // Remember (I-40): the state line, and backdating the recall to test the window.
        case "island-remember-state":
            let r = features.recall
            let age = r.map { Int(Date.now.timeIntervalSince($0.at)) }
            DebugLog.write("remember: window=\(Int(IslandPrefs.shared.rememberSeconds))s recall=\(r.map { "\($0.page.rawValue) stack=\($0.stack != nil) sel=\($0.selection.count) clip='\($0.clipQuery)' tool=\($0.toolId ?? "-") age=\(age ?? 0)s" } ?? "none") now: page=\(model.page.rawValue) stack=\(model.shelfStack != nil) sel=\(model.shelfSelection.count) clip='\(model.clipQuery)'")
        case "island-remember-age":
            if let s = args.first.flatMap(Double.init), features.recall != nil { features.recall?.at = .now.addingTimeInterval(-s) }
        default:
            break
        }
    }
}
