import AppKit
import SwiftUI

/// `Iris --snapshot <dir>`: every surface rendered offscreen (no windows, no
/// focus changes on the owner's screen).
@MainActor
enum Snapshot {
    static func run(into dir: String) {
        let url = URL(fileURLWithPath: dir)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)

        let sidebarState = SidebarState()
        sidebarState.shown = true
        sidebarState.presented = true
        // Sidebar: synthetic data (never IrisCore/IrisServices), collapse state not persisted.
        let sidebarCases: [(String, SidebarPreviewData, Set<SidebarSectionID>, CGFloat)] = [
            ("sidebar", .full(), SidebarSectionID.collapsedByDefault, 1060),
            ("sidebar-expanded", .full(), [], 1700),
            ("sidebar-empty", .empty(), SidebarSectionID.collapsedByDefault, 1060),
        ]
        for (name, data, collapsed, height) in sidebarCases {
            let view = SidebarView(state: sidebarState, model: SidebarModel(preview: data),
                                   layout: SidebarLayout(defaults: nil, collapsed: collapsed), staticList: true)
            write(view.frame(height: height).padding(30).background(Color(white: 0.55)),
                  to: url.appendingPathComponent("\(name).png"))
        }

        // Island: the pages, result + Undo, wings.
        IslandSnapshots.run(into: url)
        print("snapshots in \(dir)")
    }

    private static func write<V: View>(_ view: V, to url: URL) {
        let renderer = ImageRenderer(content: view.environment(\.colorScheme, .dark))
        renderer.scale = 2
        guard let image = renderer.nsImage, let tiff = image.tiffRepresentation,
              let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else {
            print("could not render \(url.lastPathComponent)"); return
        }
        try? png.write(to: url)
    }
}
