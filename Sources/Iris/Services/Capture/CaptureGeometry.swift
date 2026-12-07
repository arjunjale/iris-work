import CoreGraphics
import Foundation

/// What a capture is of.
enum CaptureMode: String, CaseIterable, Sendable {
    case area, window, screen, scrolling

    var title: String {
        switch self {
        case .area: "Area"
        case .window: "Window"
        case .screen: "Screen"
        case .scrolling: "Scrolling"
        }
    }

    var symbol: String {
        switch self {
        case .area: "rectangle.dashed"
        case .window: "macwindow"
        case .screen: "display"
        case .scrolling: "arrow.up.and.down.text.horizontal"
        }
    }

    /// Scrolling stitches by overlap detection: good on documents and lists, not on every page
    /// (sticky bars that change, parallax, lazy images). Labelled "beta" (I-113).
    var isBeta: Bool { self == .scrolling }
}

/// The area selection, in the overlay's own coordinates (points, top-left origin, the
/// display's bounds). Pure: every rule the overlay applies is here and tested.
struct CaptureSelection: Equatable, Sendable {
    /// Where the drag started (moves with the selection while Space is held).
    var anchor: CGPoint
    /// The pointer.
    var current: CGPoint
    /// Width ÷ height while ⇧ is held (taken from the selection when ⇧ went down).
    var aspect: CGFloat?

    init(at p: CGPoint) { anchor = p; current = p }

    /// Drags shorter than this are clicks (a click picks the window under the pointer).
    static let clickSlop: CGFloat = 4
    /// Smaller than this is not a capture.
    static let minSide: CGFloat = 2

    var isClick: Bool { hypot(current.x - anchor.x, current.y - anchor.y) < Self.clickSlop }

    /// The rectangle between anchor and pointer; with an aspect lock, the larger side wins and
    /// the other follows, growing from the anchor toward the pointer.
    var rect: CGRect { Self.rect(from: anchor, to: current, aspect: aspect) }

    static func rect(from a: CGPoint, to b: CGPoint, aspect: CGFloat?) -> CGRect {
        var w = abs(b.x - a.x), h = abs(b.y - a.y)
        if let aspect, aspect > 0 {
            if w / max(h, 0.0001) > aspect { h = w / aspect } else { w = h * aspect }
        }
        let x = b.x >= a.x ? a.x : a.x - w
        let y = b.y >= a.y ? a.y : a.y - h
        return CGRect(x: x, y: y, width: w, height: h)
    }

    /// ⇧ went down: lock to the current shape (a square when there's no shape yet).
    mutating func lockAspect() {
        let r = rect
        aspect = r.width >= 1 && r.height >= 1 ? r.width / r.height : 1
    }

    mutating func unlockAspect() { aspect = nil }

    /// Space held: the pointer moved by `delta`; the whole selection follows, kept inside `bounds`.
    mutating func move(by delta: CGVector, within bounds: CGRect) {
        let r = rect
        var dx = delta.dx, dy = delta.dy
        dx = min(max(dx, bounds.minX - r.minX), bounds.maxX - r.maxX)
        dy = min(max(dy, bounds.minY - r.minY), bounds.maxY - r.maxY)
        anchor.x += dx; anchor.y += dy
        current.x += dx; current.y += dy
    }

    /// The final rectangle: clamped to `bounds`, nil when it's too small to be a capture.
    func finalRect(in bounds: CGRect) -> CGRect? {
        let r = rect.intersection(bounds)
        guard !r.isNull, r.width >= Self.minSide, r.height >= Self.minSide else { return nil }
        return r
    }
}

enum CaptureGeometry {
    /// "1280 × 720" in pixels at `scale`.
    static func readout(_ r: CGRect, scale: CGFloat) -> String {
        let (w, h) = pixelSize(r, scale: scale)
        return "\(w) × \(h)"
    }

    static func pixelSize(_ r: CGRect, scale: CGFloat) -> (Int, Int) {
        (Int((r.width * scale).rounded()), Int((r.height * scale).rounded()))
    }

    /// A rectangle in points (top-left origin) → whole pixels inside an image of `size`.
    static func pixelRect(_ r: CGRect, scale: CGFloat, imageSize: CGSize) -> CGRect {
        let x0 = (r.minX * scale).rounded(.down), y0 = (r.minY * scale).rounded(.down)
        let x1 = (r.maxX * scale).rounded(.up), y1 = (r.maxY * scale).rounded(.up)
        let px = CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
        return px.intersection(CGRect(origin: .zero, size: imageSize)).integral
    }

    /// The front-most window rect containing `p` (rects ordered front to back).
    static func window(at p: CGPoint, in rects: [CGRect]) -> CGRect? {
        rects.first { $0.contains(p) }
    }

    /// The loupe's source square: `pixels` wide, centred on the pixel under `p`, kept inside the image.
    static func loupeSource(at p: CGPoint, scale: CGFloat, pixels: Int, imageSize: CGSize) -> CGRect {
        let n = CGFloat(pixels)
        let cx = (p.x * scale).rounded(.down), cy = (p.y * scale).rounded(.down)
        var x = cx - (n / 2).rounded(.down), y = cy - (n / 2).rounded(.down)
        x = min(max(0, x), max(0, imageSize.width - n))
        y = min(max(0, y), max(0, imageSize.height - n))
        return CGRect(x: x, y: y, width: min(n, imageSize.width), height: min(n, imageSize.height))
    }

    /// Where the loupe sits: down-right of the pointer, flipped to stay on the display.
    static func loupeFrame(at p: CGPoint, size: CGFloat, gap: CGFloat = 22, bounds: CGRect) -> CGRect {
        var x = p.x + gap, y = p.y + gap
        if x + size > bounds.maxX { x = p.x - gap - size }
        if y + size > bounds.maxY { y = p.y - gap - size }
        return CGRect(x: max(bounds.minX, x), y: max(bounds.minY, y), width: size, height: size)
    }

    /// Where the size readout sits: under the selection, else above it, else inside it.
    static func readoutOrigin(for r: CGRect, size: CGSize, bounds: CGRect, gap: CGFloat = 8) -> CGPoint {
        var x = r.minX
        x = min(max(bounds.minX + 4, x), bounds.maxX - size.width - 4)
        if r.maxY + gap + size.height <= bounds.maxY { return CGPoint(x: x, y: r.maxY + gap) }
        if r.minY - gap - size.height >= bounds.minY { return CGPoint(x: x, y: r.minY - gap - size.height) }
        return CGPoint(x: x + 6, y: r.maxY - size.height - 6)
    }

    /// Global CoreGraphics rects (top-left origin, all displays) → a display's local coordinates.
    static func local(_ r: CGRect, displayOrigin o: CGPoint) -> CGRect { r.offsetBy(dx: -o.x, dy: -o.y) }

    /// Fits `size` inside `box` (aspect kept), for thumbnails and the markup canvas.
    static func fit(_ size: CGSize, in box: CGSize) -> CGSize {
        guard size.width > 0, size.height > 0 else { return .zero }
        let s = min(box.width / size.width, box.height / size.height, 1)
        return CGSize(width: (size.width * s).rounded(), height: (size.height * s).rounded())
    }
}
