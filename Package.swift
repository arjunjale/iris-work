// swift-tools-version: 6.2
import PackageDescription

// Iris (work edition): the overlay layer — the island at the camera and a right-edge sidebar,
// above every window. Standalone: no dependencies, no network, no backend.
//
//   Sources/Iris/App       AppDelegate, hot keys, overlay panels, hot edges, Settings, lifecycle
//   Sources/Iris/Core      IrisCore (settings, capabilities), the persistence seam, JSON helpers
//   Sources/Iris/Services  Shelf, clipboard, tools, actions, watched folders, capture, Ask, undo
//   Sources/Iris/Island    the island (geometry is measured — see docs/RESEARCH.md)
//   Sources/Iris/Sidebar   the right-edge sidebar
//   Sources/Iris/Work      work-only code (never touched by the exporter; see README.md)
//
// Built and signed by build.sh (ad hoc for now; Developer ID + notarization later: docs/PLAN.md §7).
let package = Package(
    name: "Iris",
    platforms: [.macOS(.v26)],
    targets: [
        .executableTarget(
            name: "Iris",
            path: "Sources/Iris",
            swiftSettings: [.swiftLanguageMode(.v5), .enableUpcomingFeature("BareSlashRegexLiterals")]
        ),
        .testTarget(
            name: "IrisTests",
            dependencies: ["Iris"],
            path: "Tests/IrisTests"
        ),
    ]
)
