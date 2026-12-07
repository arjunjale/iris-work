import AppKit

// `Iris --snapshot <dir>` renders every surface to PNG without opening a
// window (design review). Otherwise: an accessory app (no Dock icon, no menu
// bar) whose only UI is the sidebar and the island.
let arguments = CommandLine.arguments
if let i = arguments.firstIndex(of: "--snapshot"), i + 1 < arguments.count {
    MainActor.assumeIsolated { Snapshot.run(into: arguments[i + 1]) }
    exit(0)
}
// `Iris --ink-frames <dir> [scenario…]`: the ink's frames rendered offscreen (InkFrames.swift).
if let i = arguments.firstIndex(of: "--ink-frames"), i + 1 < arguments.count {
    MainActor.assumeIsolated { InkFrames.run(into: arguments[i + 1], scenarios: Array(arguments.dropFirst(i + 2))) }
    exit(0)
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    withExtendedLifetime(delegate) { app.run() }
}
