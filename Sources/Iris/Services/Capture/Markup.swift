import AppKit
import CoreGraphics
import Observation
import SwiftUI

/// The markup editor's model (I-115): annotations in image pixels (top-left origin), one crop,
/// undo / redo as whole-state snapshots. Rendering is `MarkupRenderer` (pure CoreGraphics), so
/// what the canvas shows, what ⌘C copies and what ⌘S writes are drawn by the same code.

enum MarkupTool: String, CaseIterable, Identifiable, Sendable {
    case arrow, rect, ellipse, line, text, highlight, step, pixelate, crop
    var id: String { rawValue }

    var title: String {
        switch self {
        case .arrow: "Arrow"
        case .rect: "Rectangle"
        case .ellipse: "Ellipse"
        case .line: "Line"
        case .text: "Text"
        case .highlight: "Highlighter"
        case .step: "Numbered step"
        case .pixelate: "Pixelate"
        case .crop: "Crop"
        }
    }

    var symbol: String {
        switch self {
        case .arrow: "arrow.up.right"
        case .rect: "rectangle"
        case .ellipse: "circle"
        case .line: "line.diagonal"
        case .text: "textformat"
        case .highlight: "highlighter"
        case .step: "1.circle"
        case .pixelate: "squareshape.split.3x3"
        case .crop: "crop"
        }
    }

    /// The single key that picks it in the editor.
    var key: Character {
        switch self {
        case .arrow: "a"
        case .rect: "r"
        case .ellipse: "o"
        case .line: "l"
        case .text: "t"
        case .highlight: "h"
        case .step: "n"
        case .pixelate: "p"
        case .crop: "c"
        }
    }
}

/// A flat palette (no gradients): the same solid colours everywhere.
enum MarkupColor: String, CaseIterable, Identifiable, Sendable {
    case red, orange, yellow, green, blue, purple, white, black
    var id: String { rawValue }

    var rgb: (CGFloat, CGFloat, CGFloat) {
        switch self {
        case .red: (1.00, 0.23, 0.19)
        case .orange: (1.00, 0.58, 0.00)
        case .yellow: (1.00, 0.84, 0.04)
        case .green: (0.20, 0.78, 0.35)
        case .blue: (0.04, 0.52, 1.00)
        case .purple: (0.69, 0.32, 0.87)
        case .white: (1, 1, 1)
        case .black: (0, 0, 0)
        }
    }

    func cg(_ alpha: CGFloat = 1) -> CGColor {
        let (r, g, b) = rgb
        return CGColor(srgbRed: r, green: g, blue: b, alpha: alpha)
    }

    var color: Color { let (r, g, b) = rgb; return Color(.sRGB, red: r, green: g, blue: b) }
    /// Text on a filled disc of this colour.
    var onColor: MarkupColor { [.yellow, .white, .orange, .green].contains(self) ? .black : .white }
}

struct MarkupItem: Identifiable, Equatable, Sendable {
    enum Shape: Equatable, Sendable {
        case arrow(CGPoint, CGPoint)
        case line(CGPoint, CGPoint)
        case rect(CGRect)
        case ellipse(CGRect)
        /// Top-left of the text, the text, its point size in image pixels.
        case text(CGPoint, String, CGFloat)
        case highlight([CGPoint])
        case step(CGPoint, Int)
        case pixelate(CGRect)
    }

    var id = UUID()
    var shape: Shape
    var color: MarkupColor = .red
    /// Stroke width in image pixels.
    var width: CGFloat = 5

    var isPixelate: Bool { if case .pixelate = shape { true } else { false } }
}

struct MarkupState: Equatable, Sendable {
    var items: [MarkupItem] = []
    /// In image pixels; nil = the whole image.
    var crop: CGRect?
}

@MainActor @Observable
final class MarkupModel {
    let imageSize: CGSize
    private(set) var state = MarkupState()
    private var undoStack: [MarkupState] = []
    private var redoStack: [MarkupState] = []
    private var savedState = MarkupState()

    var tool: MarkupTool = .arrow
    var color: MarkupColor = .red
    /// 1 = thin, 2 = medium, 3 = thick.
    var weight = 2

    init(imageSize: CGSize) { self.imageSize = imageSize }

    var items: [MarkupItem] { state.items }
    var crop: CGRect? { state.crop }
    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }
    var isDirty: Bool { state != savedState }

    /// Stroke width for the current weight, scaled to the image (a 4K capture gets thicker lines).
    var strokeWidth: CGFloat { Self.strokeWidth(weight: weight, imageSize: imageSize) }

    static func strokeWidth(weight: Int, imageSize: CGSize) -> CGFloat {
        let base: CGFloat = [3, 5, 9][min(max(weight, 1), 3) - 1]
        let k = max(1, min(imageSize.width, imageSize.height) / 900)
        return (base * k).rounded()
    }

    /// The number the next step gets.
    var nextStep: Int {
        (state.items.compactMap { if case .step(_, let n) = $0.shape { n } else { nil } }.max() ?? 0) + 1
    }

    private func change(_ f: (inout MarkupState) -> Void) {
        var s = state
        f(&s)
        guard s != state else { return }
        undoStack.append(state)
        if undoStack.count > 200 { undoStack.removeFirst() }
        redoStack.removeAll()
        state = s
    }

    func add(_ item: MarkupItem) { change { $0.items.append(item) } }
    func remove(_ id: UUID) { change { $0.items.removeAll { $0.id == id } } }
    func setCrop(_ r: CGRect?) {
        let bounds = CGRect(origin: .zero, size: imageSize)
        let c = r.map { $0.intersection(bounds).integral }
        change { $0.crop = (c?.isEmpty ?? true) || c == bounds ? nil : c }
    }
    func clear() { change { $0 = MarkupState() } }

    func undo() {
        guard let s = undoStack.popLast() else { return }
        redoStack.append(state)
        state = s
    }

    func redo() {
        guard let s = redoStack.popLast() else { return }
        undoStack.append(state)
        state = s
    }

    func markSaved() { savedState = state }
}

enum MarkupRenderer {
    /// The finished image: base, pixelated regions, annotations, then the crop.
    static func render(base: CGImage, state: MarkupState) -> CGImage? {
        guard let ctx = context(width: base.width, height: base.height) else { return nil }
        let h = CGFloat(base.height)
        ctx.draw(base, in: CGRect(x: 0, y: 0, width: base.width, height: base.height))
        ctx.translateBy(x: 0, y: h)
        ctx.scaleBy(x: 1, y: -1) // top-left origin from here on
        drawPixelates(state.items, base: base, in: ctx)
        draw(state.items.filter { !$0.isPixelate }, in: ctx)
        guard let full = ctx.makeImage() else { return nil }
        guard let crop = state.crop else { return full }
        return full.cropping(to: crop.integral) ?? full
    }

    /// The base with its pixelated regions (the editor's background layer).
    static func baseLayer(_ base: CGImage, items: [MarkupItem]) -> CGImage {
        let pix = items.filter(\.isPixelate)
        guard !pix.isEmpty, let ctx = context(width: base.width, height: base.height) else { return base }
        ctx.draw(base, in: CGRect(x: 0, y: 0, width: base.width, height: base.height))
        ctx.translateBy(x: 0, y: CGFloat(base.height))
        ctx.scaleBy(x: 1, y: -1)
        drawPixelates(pix, base: base, in: ctx)
        return ctx.makeImage() ?? base
    }

    static func context(width: Int, height: Int) -> CGContext? {
        CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }

    // MARK: Pixelate (true blocks of one colour, from the original pixels only)

    /// Block edge in pixels: at least 12, bigger for big regions (the text under it must not read).
    static func blockSize(for r: CGRect) -> Int { max(12, min(40, Int(min(r.width, r.height) / 6))) }

    /// `rect` of `base` (top-left pixels) as blocks: each block is the average of what was under it.
    static func pixelated(_ base: CGImage, rect: CGRect, block: Int? = nil) -> CGImage? {
        let r = rect.integral.intersection(CGRect(x: 0, y: 0, width: base.width, height: base.height))
        guard !r.isEmpty, let crop = base.cropping(to: r) else { return nil }
        let b = block ?? blockSize(for: r)
        let sw = max(1, Int((r.width / CGFloat(b)).rounded(.up))), sh = max(1, Int((r.height / CGFloat(b)).rounded(.up)))
        guard let small = context(width: sw, height: sh) else { return nil }
        small.interpolationQuality = .high // area-averaged
        // The whole region into sw × sh pixels: every small pixel is one block's average, all opaque
        // (nothing of the original shows at the edges).
        small.draw(crop, in: CGRect(x: 0, y: 0, width: sw, height: sh))
        guard let smallImage = small.makeImage(), let big = context(width: Int(r.width), height: Int(r.height)) else { return nil }
        big.interpolationQuality = .none // nearest: solid blocks
        big.draw(smallImage, in: CGRect(x: 0, y: 0, width: r.width, height: r.height))
        return big.makeImage()
    }

    static func drawPixelates(_ items: [MarkupItem], base: CGImage, in ctx: CGContext) {
        for item in items {
            guard case .pixelate(let r) = item.shape, let img = pixelated(base, rect: r) else { continue }
            let rr = r.integral.intersection(CGRect(x: 0, y: 0, width: base.width, height: base.height))
            drawImage(img, in: rr, ctx: ctx)
        }
    }

    /// Draws a CGImage upright into a top-left-origin context.
    static func drawImage(_ img: CGImage, in r: CGRect, ctx: CGContext) {
        ctx.saveGState()
        ctx.interpolationQuality = .none
        ctx.translateBy(x: r.minX, y: r.maxY)
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(img, in: CGRect(origin: .zero, size: r.size))
        ctx.restoreGState()
    }

    // MARK: Shapes (a top-left-origin context in image pixels)

    static func draw(_ items: [MarkupItem], in ctx: CGContext) {
        for item in items { draw(item, in: ctx) }
    }

    static func draw(_ item: MarkupItem, in ctx: CGContext) {
        ctx.saveGState()
        defer { ctx.restoreGState() }
        let w = item.width
        ctx.setLineWidth(w)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.setStrokeColor(item.color.cg())
        ctx.setFillColor(item.color.cg())
        switch item.shape {
        case .line(let a, let b):
            ctx.move(to: a); ctx.addLine(to: b); ctx.strokePath()
        case .arrow(let a, let b):
            let head = max(w * 4, 14)
            let angle = atan2(b.y - a.y, b.x - a.x)
            let len = hypot(b.x - a.x, b.y - a.y)
            // The shaft stops inside the head so the tip stays sharp.
            let shaftEnd = len > head ? CGPoint(x: b.x - cos(angle) * head * 0.6, y: b.y - sin(angle) * head * 0.6) : a
            ctx.move(to: a); ctx.addLine(to: shaftEnd); ctx.strokePath()
            let spread: CGFloat = .pi / 7
            ctx.move(to: b)
            ctx.addLine(to: CGPoint(x: b.x - cos(angle - spread) * head, y: b.y - sin(angle - spread) * head))
            ctx.addLine(to: CGPoint(x: b.x - cos(angle + spread) * head, y: b.y - sin(angle + spread) * head))
            ctx.closePath()
            ctx.fillPath()
        case .rect(let r):
            ctx.stroke(r.insetBy(dx: w / 2, dy: w / 2).standardized)
        case .ellipse(let r):
            ctx.strokeEllipse(in: r.insetBy(dx: w / 2, dy: w / 2).standardized)
        case .highlight(let pts):
            guard let first = pts.first else { return }
            ctx.setStrokeColor(item.color.cg(0.38))
            ctx.setLineWidth(max(18, w * 5))
            ctx.setLineCap(.butt)
            ctx.move(to: first)
            for p in pts.dropFirst() { ctx.addLine(to: p) }
            if pts.count == 1 { ctx.addLine(to: CGPoint(x: first.x + 1, y: first.y)) }
            ctx.strokePath()
        case .step(let c, let n):
            let radius = max(14, w * 3.2)
            ctx.fillEllipse(in: CGRect(x: c.x - radius, y: c.y - radius, width: radius * 2, height: radius * 2))
            drawText("\(n)", size: radius * 1.15, color: item.color.onColor.cg(), centeredAt: c, in: ctx)
        case .text(let p, let s, let size):
            drawText(s, size: size, color: item.color.cg(), at: p, in: ctx)
        case .pixelate:
            break // drawn from the base by `drawPixelates`
        }
    }

    static func attributed(_ s: String, size: CGFloat, color: CGColor) -> NSAttributedString {
        NSAttributedString(string: s, attributes: [
            .font: NSFont.systemFont(ofSize: size, weight: .bold),
            .foregroundColor: NSColor(cgColor: color) ?? .white,
        ])
    }

    /// The text's size in image pixels (the editor's hit box).
    static func textSize(_ s: String, size: CGFloat) -> CGSize {
        attributed(s, size: size, color: CGColor(gray: 1, alpha: 1)).size()
    }

    static func drawText(_ s: String, size: CGFloat, color: CGColor, at p: CGPoint, in ctx: CGContext) {
        let ns = NSGraphicsContext(cgContext: ctx, flipped: true)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = ns
        attributed(s, size: size, color: color).draw(at: p)
        NSGraphicsContext.restoreGraphicsState()
    }

    static func drawText(_ s: String, size: CGFloat, color: CGColor, centeredAt c: CGPoint, in ctx: CGContext) {
        let a = attributed(s, size: size, color: color)
        let sz = a.size()
        drawText(s, size: size, color: color, at: CGPoint(x: c.x - sz.width / 2, y: c.y - sz.height / 2), in: ctx)
    }
}
