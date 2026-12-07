import Foundation

/// A rule the owner can switch on in Settings › Automation. None is on by default:
/// presets only become rules when enabled (`AutomationEngine.setPreset`).
struct AutomationPreset: Identifiable, Hashable, Sendable {
    let id: String
    let title: String
    let summary: String
    let make: @Sendable () -> WatchRule

    func makeRule() -> WatchRule {
        var r = make()
        r.presetId = id
        r.enabled = false
        return r
    }

    static func == (a: AutomationPreset, b: AutomationPreset) -> Bool { a.id == b.id }
    func hash(into h: inout Hasher) { h.combine(id) }
}

enum AutomationPresets {
    static let screenshots = AutomationPreset(
        id: "screenshots-compress-shelf",
        title: "Screenshots on the Desktop → compress PNG, add to Shelf",
        summary: "New screenshots get a smaller PNG copy (256 colours, dithered) on the Shelf. The original stays.",
        make: {
            WatchRule(name: "Screenshots → Shelf", folder: screenshotFolder(),
                      filter: WatchFilter(extensions: ["png"], nameGlob: "Screenshot*, Screen Shot*"),
                      action: .tool("image.compress", ["format": "png", "quality": "72"], toShelf: true))
        })

    static let heic = AutomationPreset(
        id: "downloads-heic",
        title: "Downloads: .heic → JPEG next to it",
        summary: "HEIC photos saved to Downloads get a JPEG copy beside them (the original stays).",
        make: {
            WatchRule(name: "HEIC → JPEG", folder: "~/Downloads",
                      filter: WatchFilter(extensions: ["heic", "heif"]), action: .tool("image.convert", ["format": "jpeg"]))
        })

    static let all = [screenshots, heic]

    static func preset(_ id: String) -> AutomationPreset? { all.first { $0.id == id } }

    /// Where macOS saves screenshots (`com.apple.screencapture location`), else the Desktop.
    static func screenshotFolder() -> String {
        if let loc = UserDefaults(suiteName: "com.apple.screencapture")?.string(forKey: "location"), !loc.isEmpty {
            var isDir: ObjCBool = false
            let path = (loc as NSString).expandingTildeInPath
            if FileManager.default.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue { return loc }
        }
        return "~/Desktop"
    }
}
