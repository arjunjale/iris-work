import AppKit
import SwiftUI

/// `Iris --snapshot <dir>`: the island features' states (Snapshot.swift calls
/// this). Synthetic data; the camera stand-in is drawn in red, as in Snapshot.
@MainActor
enum IslandSnapshots {
    static func run(into dir: URL) {
        let feed = sampleFeed()
        // A throwaway Shelf with synthetic links / text (no files, nothing persisted for real).
        let shelfDir = FileManager.default.temporaryDirectory.appendingPathComponent("iris-snapshot-shelf-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: shelfDir) }
        let shelf = ShelfStore(directory: shelfDir)
        shelf.makesThumbnails = false
        for i in 1...9 { shelf.add(.text("Sample note \(i) for the snapshot")) }
        shelf.add(DropPayload(links: ["https://example.com/firmware-notes"]))

        render("island-page-shelf", into: dir, shelf: shelf, feed: feed) { m in
            m.phase = .open; m.page = .shelf; m.shelfCount = shelf.items.count
            m.shelfSelection.select(Array(shelf.items.map(\.id).prefix(3)))
        }
        render("island-page-tools", into: dir, shelf: shelf, feed: feed) { m in m.phase = .open; m.page = .tools }

        render("island-result-working", into: dir, shelf: shelf, feed: feed) { m in m.phase = .result }
        render("island-result-undo", into: dir, shelf: shelf, feed: feed) { m in
            m.phase = .result; m.result = IslandSamples.result(undo: true)
        }
        render("island-result-no-undo", into: dir, shelf: shelf, feed: feed) { m in
            m.phase = .result
            m.result = ActionResult(id: UUID(), title: "Copied 3 checksums", detail: "SHA-256",
                                    symbol: "number", undoUntil: nil, link: nil)
        }
        render("island-result-undone", into: dir, shelf: shelf, feed: feed) { m in
            m.phase = .result; m.result = IslandSamples.result(undo: true); m.resultUndone = true
        }
        render("island-result-failed", into: dir, shelf: shelf, feed: feed) { m in
            m.phase = .result
            m.result = ActionResult(id: UUID(), title: "Couldn't convert 2 files", detail: "The files couldn't be read",
                                    symbol: DropTarget.convert.symbol, failed: true)
        }
        // Quiet modes (I-92): what was held, as one capsule.
        render("island-held", into: dir, shelf: shelf, feed: feed) { m in
            m.phase = .held(HeldSummary(count: 2, detail: "2 results"))
        }

        // Wings (collapsed, no system live activity), drawn close up.
        let wingCases: [(String, Wings?, Bool)] = [
            ("island-wings-transfer", IslandSamples.wings, false),
            ("island-wings-paused", Wings.paused, false), // I-93
            ("island-pulse", nil, true),
        ]
        for (name, wings, pulse) in wingCases {
            render(name, into: dir, shelf: shelf, feed: feed, closeUp: true, pulseRing: pulse) { m in
                m.phase = .collapsed
                m.wings = wings
                if wings != nil {
                    m.pillSize = CGSize(width: m.island.width - 1 + 2 * Wings.width(wings), height: IslandModel.wingHeight)
                    m.pillTop = IslandModel.wingTop
                    m.pillIsWinged = true
                }
            }
        }
    }

    static func sampleFeed() -> IslandFeed {
        let f = IslandFeed()
        f.transfers = [
            Transfer(id: "cv_1", kind: .convert, title: "Compress video: IMG_2041.mov", detail: "", progress: 0.42, state: .running,
                     destination: "Next to the original", startedAt: .now - 60),
        ]
        return f
    }

    private static func render(_ name: String, into dir: URL, shelf: ShelfStore, feed: IslandFeed,
                               closeUp: Bool = false, pulseRing: Bool = false, _ setup: (IslandModel) -> Void) {
        let model = IslandModel()
        model.liveDrops = false
        model.drawsInk = true
        setup(model)
        model.liveSize = model.shape.size
        model.liveTop = model.shapeTop
        model.shapeVisible = model.phase != .collapsed || model.wings != nil
        let canvas = CGSize(width: IslandController.canvas.width, height: max(IslandController.canvas.height, model.shape.size.height + 80))
        let view = ZStack(alignment: .top) {
            Color(white: 0.55)
            RoundedRectangle(cornerRadius: 20).fill(Color.red.opacity(0.6)).frame(width: model.island.width, height: model.cameraRow)
                .padding(.top, IslandModel.topGap)
            IslandView(model: model, shelf: shelf, feed: feed)
            if pulseRing {
                // PulseRing's middle beat, frozen (ImageRenderer doesn't run keyframes).
                Capsule(style: .continuous).strokeBorder(Theme.gold, lineWidth: 1.5)
                    .frame(width: model.pillSize.width, height: model.pillSize.height)
                    .scaleEffect(x: 1.06, y: 1.12)
                    .opacity(0.7)
                    .padding(.top, model.pillTop)
            }
            RoundedRectangle(cornerRadius: 20).strokeBorder(Color.red, lineWidth: 1).frame(width: model.island.width, height: model.cameraRow)
                .padding(.top, IslandModel.topGap)
        }
        .frame(width: canvas.width, height: canvas.height, alignment: .top)
        let framed = closeUp
            ? AnyView(view.frame(width: 420, height: 64, alignment: .top).clipped())
            : AnyView(view)
        write(framed, scale: closeUp ? 4 : 2, to: dir.appendingPathComponent("\(name).png"))
    }

    private static func write<V: View>(_ view: V, scale: CGFloat, to url: URL) {
        let renderer = ImageRenderer(content: view.environment(\.colorScheme, .dark))
        renderer.scale = scale
        guard let image = renderer.nsImage, let tiff = image.tiffRepresentation,
              let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else {
            print("could not render \(url.lastPathComponent)"); return
        }
        try? png.write(to: url)
    }
}
