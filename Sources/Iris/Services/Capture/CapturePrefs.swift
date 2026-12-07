import Foundation

/// Capture's settings (DECISIONS I-110…I-117). Registry-only (App/IrisPrefs.swift, pane
/// `.capture`): read at the moment a capture runs, so a change in Settings applies to the
/// next one. Every key and default:
///
/// | Key | Default | What |
/// |---|---|---|
/// | `hotkey.captureArea` | ⌃⌥⇧4 | Area capture (HotKeyCenter). The only capture key on by default. |
/// | `hotkey.captureWindow` / `.captureScreen` / `.captureScroll` | off | The other modes. |
/// | `capture.folder` | "" | Where Save puts files; "" = `~/Pictures/Iris Captures` (made 0700). |
/// | `capture.format` | png | png / jpeg / heic. |
/// | `capture.scale` | native | native = every pixel of a Retina display; `1x` = one pixel per point. |
/// | `capture.cursor` | false | Draw the pointer into area / screen captures. |
/// | `capture.windowShadow` | false | Window captures keep macOS's shadow (off: transparent, shadow-free). |
/// | `capture.sound` | false | The shutter sound. |
/// | `capture.autoCopy` | true | Every capture goes to the clipboard at once. |
/// | `capture.autoSave` | false | Every capture is saved to the folder at once (else: Save on the card). |
/// | `capture.autoShelf` | false | Every capture goes on the Shelf at once. |
/// | `capture.cardSeconds` | 8 | The result card leaves after this long untouched (0 = stays until dismissed). |
/// | `capture.showText` | true | Text (OCR) shows what it read on the card, besides copying it. |
/// | `capture.scrollMaxPixels` | 20000 | Scrolling capture stops at this height (pixels). |
/// | `capture.askedScreenRecording` | false | State: the one Screen Recording prompt was shown. |
enum CapturePrefs {
    enum Key {
        static let hotKeyArea = "hotkey.captureArea"
        static let hotKeyWindow = "hotkey.captureWindow"
        static let hotKeyScreen = "hotkey.captureScreen"
        static let hotKeyScroll = "hotkey.captureScroll"
        static let folder = "capture.folder"
        static let format = "capture.format"
        static let scale = "capture.scale"
        static let cursor = "capture.cursor"
        static let windowShadow = "capture.windowShadow"
        static let sound = "capture.sound"
        static let autoCopy = "capture.autoCopy"
        static let autoSave = "capture.autoSave"
        static let autoShelf = "capture.autoShelf"
        static let cardSeconds = "capture.cardSeconds"
        static let showText = "capture.showText"
        static let scrollMaxPixels = "capture.scrollMaxPixels"
        static let askedScreenRecording = "capture.askedScreenRecording"
    }

    /// ⌃⌥⇧4: kVK_ANSI_4 (21) with control (4096) | option (2048) | shift (512). Not a macOS
    /// shortcut (those are ⌘⇧3/4/5 and ⌃⌘⇧3/4), not another Iris key.
    static let defaultAreaShortcut = "21:6656"

    static var defaultFolder: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Pictures/Iris Captures", isDirectory: true)
    }
}

enum CaptureFormat: String, CaseIterable, Sendable {
    case png, jpeg, heic

    var title: String {
        switch self {
        case .png: "PNG"
        case .jpeg: "JPEG"
        case .heic: "HEIC"
        }
    }

    var ext: String {
        switch self {
        case .png: "png"
        case .jpeg: "jpg"
        case .heic: "heic"
        }
    }

    var utType: String {
        switch self {
        case .png: "public.png"
        case .jpeg: "public.jpeg"
        case .heic: "public.heic"
        }
    }

    /// From a file's extension (the markup editor saves over a capture in its own format).
    init(ext: String) {
        switch ext.lowercased() {
        case "jpg", "jpeg": self = .jpeg
        case "heic", "heif": self = .heic
        default: self = .png
        }
    }
}

/// What a capture runs with: one read of the registry.
struct CaptureSettings: Equatable, Sendable {
    var folder: URL = CapturePrefs.defaultFolder
    var format: CaptureFormat = .png
    /// false = one pixel per point.
    var nativeScale = true
    var cursor = false
    var windowShadow = false
    var sound = false
    var autoCopy = true
    var autoSave = false
    var autoShelf = false
    var cardSeconds: Double = 8
    var showText = true
    var scrollMaxPixels = 20_000

    static func current(_ d: UserDefaults = .standard) -> CaptureSettings {
        typealias K = CapturePrefs.Key
        var s = CaptureSettings()
        let folder = IrisPrefs.string(K.folder, d).trimmingCharacters(in: .whitespaces)
        if !folder.isEmpty { s.folder = URL(fileURLWithPath: (folder as NSString).expandingTildeInPath, isDirectory: true) }
        s.format = CaptureFormat(rawValue: IrisPrefs.string(K.format, d)) ?? .png
        s.nativeScale = IrisPrefs.string(K.scale, d) != "1x"
        s.cursor = IrisPrefs.bool(K.cursor, d)
        s.windowShadow = IrisPrefs.bool(K.windowShadow, d)
        s.sound = IrisPrefs.bool(K.sound, d)
        s.autoCopy = IrisPrefs.bool(K.autoCopy, d)
        s.autoSave = IrisPrefs.bool(K.autoSave, d)
        s.autoShelf = IrisPrefs.bool(K.autoShelf, d)
        s.cardSeconds = IrisPrefs.double(K.cardSeconds, d)
        s.showText = IrisPrefs.bool(K.showText, d)
        s.scrollMaxPixels = IrisPrefs.int(K.scrollMaxPixels, d)
        return s
    }
}
