import AppKit
import CoreGraphics
import ScreenCaptureKit

/// ScreenCaptureKit, the only way Iris reads the screen (I-110, I-116):
///   - displays and areas go through `SCContentFilter(display:excludingApplications:)` with
///     Iris itself excluded, so the island, the sidebar, the card and the selection overlay
///     never appear in a capture;
///   - a window goes through `SCContentFilter(desktopIndependentWindow:)` — that is how the owner
///     captures one of Iris's own windows on purpose (window mode lists them);
///   - nothing here asks for the permission (CaptureCenter does, once).
@MainActor
enum CaptureEngine {
    /// A display as captured: its frozen pixels (or nil), where it is, its scale.
    struct Display {
        let sc: SCDisplay
        let screen: NSScreen?
        /// Global CoreGraphics frame (points, top-left origin).
        let frame: CGRect
    }

    /// A window under the pointer, for hover / click / snap (front to back).
    struct WindowRef: Equatable, Sendable {
        let id: CGWindowID
        /// Global CoreGraphics frame.
        let frame: CGRect
        let pid: pid_t
        let isIris: Bool
    }

    static var hasPermission: Bool { CGPreflightScreenCaptureAccess() }

    static func content() async throws -> SCShareableContent {
        try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
    }

    static func displays(_ content: SCShareableContent) -> [Display] {
        content.displays.map { d in
            Display(sc: d, screen: NSScreen.screens.first { $0.displayID == d.displayID }, frame: d.frame)
        }
    }

    /// The display under the pointer (else the main one).
    static func displayUnderPointer(_ content: SCShareableContent) -> Display? {
        let all = displays(content)
        let p = NSEvent.mouseLocation
        if let s = NSScreen.containing(p), let d = all.first(where: { $0.sc.displayID == s.displayID }) { return d }
        return all.first { $0.sc.displayID == CGMainDisplayID() } ?? all.first
    }

    static func excludingIris(_ display: SCDisplay, _ content: SCShareableContent) -> SCContentFilter {
        let me = getpid()
        return SCContentFilter(display: display, excludingApplications: content.applications.filter { $0.processID == me },
                               exceptingWindows: [])
    }

    /// The display, or `rect` of it (display-local points, top-left origin), without Iris.
    static func capture(_ display: SCDisplay, rect: CGRect? = nil, content: SCShareableContent, cursor: Bool) async throws -> CGImage {
        let filter = excludingIris(display, content)
        let scale = CGFloat(filter.pointPixelScale)
        let area = rect ?? CGRect(origin: .zero, size: display.frame.size)
        let config = SCStreamConfiguration()
        if rect != nil { config.sourceRect = area }
        config.width = max(1, Int((area.width * scale).rounded()))
        config.height = max(1, Int((area.height * scale).rounded()))
        config.showsCursor = cursor
        config.captureResolution = .best
        config.colorSpaceName = CGColorSpace.sRGB
        return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
    }

    /// One window on its own (covered parts included), shadow-free and transparent unless `shadow`.
    static func capture(window id: CGWindowID, content: SCShareableContent, shadow: Bool) async throws -> CGImage {
        guard let w = content.windows.first(where: { $0.windowID == id }) else {
            throw CaptureError.nothing("That window went away.")
        }
        let filter = SCContentFilter(desktopIndependentWindow: w)
        let scale = CGFloat(filter.pointPixelScale)
        let config = SCStreamConfiguration()
        config.width = max(1, Int((filter.contentRect.width * scale).rounded()))
        config.height = max(1, Int((filter.contentRect.height * scale).rounded()))
        config.ignoreShadowsSingleWindow = !shadow
        config.shouldBeOpaque = false
        config.ignoreGlobalClipSingleWindow = true
        config.showsCursor = false
        config.captureResolution = .best
        config.colorSpaceName = CGColorSpace.sRGB
        return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
    }

    /// On-screen windows, front to back (CGWindowList's order), big enough to be a target:
    /// normal app windows (layer 0) and — when `includeIris` — Iris's own panels.
    /// `excluding`: window numbers to skip (the overlay itself).
    static func windows(includeIris: Bool, excluding: Set<CGWindowID> = []) -> [WindowRef] {
        let me = getpid()
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return list.compactMap { w in
            guard let id = w[kCGWindowNumber as String] as? CGWindowID, !excluding.contains(id),
                  let pid = w[kCGWindowOwnerPID as String] as? pid_t,
                  let layer = w[kCGWindowLayer as String] as? Int,
                  let b = w[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: b) else { return nil }
            let alpha = w[kCGWindowAlpha as String] as? Double ?? 1
            let isIris = pid == me
            guard alpha > 0.01, frame.width >= 40, frame.height >= 24 else { return nil }
            guard layer == 0 || (includeIris && isIris) else { return nil }
            if isIris && !includeIris { return nil }
            return WindowRef(id: id, frame: frame, pid: pid, isIris: isIris)
        }
    }

    /// The window front-most at a global CG point (not Iris's).
    static func window(at p: CGPoint) -> WindowRef? {
        windows(includeIris: false).first { $0.frame.contains(p) }
    }
}

extension NSScreen {
    /// This screen's frame in global CoreGraphics coordinates (top-left origin of the main display).
    var cgFrame: CGRect {
        let mainHeight = NSScreen.screens.first?.frame.height ?? frame.height
        return CGRect(x: frame.minX, y: mainHeight - frame.maxY, width: frame.width, height: frame.height)
    }
}
