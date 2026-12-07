import CoreGraphics
import Foundation

/// Scrolling capture's stitcher (I-113, beta): frames of the same region, taken while the page
/// scrolls, become one tall image. Pure (CGImage in, CGImage out): tested on synthetic pages.
///
/// How it matches two frames:
///   1. Each row becomes a signature: the luma of `buckets` column bands (the right edge, where
///      overlay scroll bars appear, is left out), plus an exact hash of it.
///   2. Rows that are the same at the same height in both frames are *static* (a sticky header
///      or footer). The contiguous static runs at the top and bottom are fixed the first time
///      the page moves; only the band between them scrolls.
///   3. Each informative row (not flat) of the new frame votes for the offsets where an equal
///      row sits in the previous frame. The best few offsets are checked row by row; the one
///      that differs least (and under a threshold) wins.
///   4. The new rows at the bottom of the band (`offset` of them) are appended; the footer
///      comes from the last frame when the image is built.
/// A frame that matches nothing is skipped (`noMatch`); the next one is compared with the last
/// frame that did match.
struct ScrollStitcher {
    enum Step: Equatable { case first, appended(Int), unchanged, noMatch, capped }

    let maxHeight: Int
    /// Pixels on the right ignored for matching (overlay scroll bars).
    let ignoreRight: Int
    let buckets: Int

    private var first: Frame?
    private var last: Frame?
    private var strips: [CGImage] = []
    private(set) var header: Int?
    private(set) var footer: Int?
    /// The stitched height so far (pixels).
    private(set) var height = 0
    private(set) var appendedFrames = 0
    private(set) var isCapped = false

    init(maxHeight: Int = 20_000, ignoreRight: Int = 32, buckets: Int = 64) {
        self.maxHeight = maxHeight
        self.ignoreRight = ignoreRight
        self.buckets = buckets
    }

    var width: Int { first?.width ?? 0 }

    @discardableResult
    mutating func add(_ image: CGImage) -> Step {
        guard !isCapped else { return .capped }
        guard let frame = Frame(image, buckets: buckets, ignoreRight: ignoreRight) else { return .noMatch }
        guard let prev = last else {
            first = frame; last = frame; height = frame.height
            return .first
        }
        guard frame.width == prev.width, frame.height == prev.height else { return .noMatch }
        let h = frame.height

        // Fixed bands, decided the first time the page moves.
        let (top, bottom) = Self.staticRuns(prev, frame)
        if top >= h { return .unchanged }
        let header = self.header ?? min(top, h / 2)
        let footer = self.footer ?? min(bottom, h / 3)
        let bandTop = header, bandBottom = h - footer
        guard bandBottom - bandTop >= 24 else { return .noMatch }

        guard let dy = Self.offset(prev, frame, bandTop: bandTop, bandBottom: bandBottom) else { return .noMatch }
        if dy == 0 { return .unchanged }
        if self.header == nil { self.header = header; self.footer = footer }

        // The new rows: just above the footer.
        var take = dy
        var step = Step.appended(dy)
        let room = maxHeight - height
        if take >= room { take = max(0, room); isCapped = true; step = .capped }
        if take > 0, let strip = image.cropping(to: CGRect(x: 0, y: bandBottom - dy, width: frame.width, height: take)) {
            strips.append(strip)
            height += take
            appendedFrames += 1
        }
        last = frame
        return step
    }

    /// The stitched image: the first frame above its footer, every strip, the last frame's footer.
    func image() -> CGImage? {
        guard let first, let last else { return nil }
        let footer = self.footer ?? 0
        if strips.isEmpty { return first.image }
        let w = first.width
        let total = (first.height - footer) + strips.reduce(0) { $0 + $1.height } + footer
        guard let ctx = CGContext(data: nil, width: w, height: total, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: first.image.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .none
        // CG's origin is bottom-left: draw from the top down.
        var y = total
        func put(_ img: CGImage) {
            y -= img.height
            ctx.draw(img, in: CGRect(x: 0, y: y, width: img.width, height: img.height))
        }
        if let top = first.image.cropping(to: CGRect(x: 0, y: 0, width: w, height: first.height - footer)) { put(top) }
        strips.forEach(put)
        if footer > 0, let foot = last.image.cropping(to: CGRect(x: 0, y: last.height - footer, width: w, height: footer)) { put(foot) }
        return ctx.makeImage()
    }

    // MARK: Matching

    /// Rows equal at the same height, counted from the top and from the bottom.
    static func staticRuns(_ a: Frame, _ b: Frame) -> (top: Int, bottom: Int) {
        let h = a.height
        var top = 0
        while top < h, a.rowDiff(top, b, top) < 0.5 { top += 1 }
        if top == h { return (h, h) }
        var bottom = 0
        while bottom < h - top, a.rowDiff(h - 1 - bottom, b, h - 1 - bottom) < 0.5 { bottom += 1 }
        return (top, bottom)
    }

    /// How far the band's content moved up from `a` to `b` (0 = not at all, nil = no match).
    static func offset(_ a: Frame, _ b: Frame, bandTop: Int, bandBottom: Int) -> Int? {
        let band = bandBottom - bandTop
        let minOverlap = max(8, band / 10)
        var rowsByHash: [UInt64: [Int]] = [:]
        for y in bandTop..<bandBottom where a.informative[y] {
            rowsByHash[a.hashes[y], default: []].append(y)
        }
        var votes: [Int: Int] = [:]
        var informativeB = 0
        for y in bandTop..<bandBottom where b.informative[y] {
            informativeB += 1
            guard let ys = rowsByHash[b.hashes[y]], ys.count <= 12 else { continue } // repeated rows say nothing
            for ya in ys {
                let dy = ya - y
                if dy >= 0, dy <= band - minOverlap { votes[dy, default: 0] += 1 }
            }
        }
        guard informativeB > 0 else { return nil }
        let candidates = votes.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.prefix(6)
        var best: (dy: Int, diff: Double)?
        for (dy, n) in candidates where n >= 3 {
            let d = meanDiff(a, b, dy: dy, bandTop: bandTop, bandBottom: bandBottom)
            if best == nil || d < best!.diff { best = (dy, d) }
        }
        guard let best, best.diff < 1.5 else { return nil }
        return best.dy
    }

    /// Mean per-bucket difference between `b`'s band rows and `a`'s rows `dy` lower.
    static func meanDiff(_ a: Frame, _ b: Frame, dy: Int, bandTop: Int, bandBottom: Int) -> Double {
        var sum = 0.0, n = 0
        var y = bandTop
        while y + dy < bandBottom {
            sum += a.rowDiff(y + dy, b, y)
            n += 1
            y += 1
        }
        return n == 0 ? .infinity : sum / Double(n)
    }

    // MARK: Frame

    struct Frame {
        let image: CGImage
        let width: Int
        let height: Int
        let buckets: Int
        /// `height × buckets` luma averages.
        let luma: [UInt8]
        let hashes: [UInt64]
        let informative: [Bool]

        init?(_ image: CGImage, buckets: Int, ignoreRight: Int) {
            let w = image.width, h = image.height
            guard w > 0, h > 0, let px = PixelBuffer(image) else { return nil }
            let usable = max(1, w - (w > ignoreRight * 3 ? ignoreRight : 0))
            let nb = max(1, min(buckets, usable))
            var luma = [UInt8](repeating: 0, count: h * nb)
            var hashes = [UInt64](repeating: 0, count: h)
            var informative = [Bool](repeating: false, count: h)
            px.bytes.withUnsafeBufferPointer { p in
                for y in 0..<h {
                    let row = y * px.bytesPerRow
                    var hash: UInt64 = 0xcbf2_9ce4_8422_2325
                    var lo: UInt8 = 255, hi: UInt8 = 0
                    for b in 0..<nb {
                        let x0 = b * usable / nb, x1 = max(x0 + 1, (b + 1) * usable / nb)
                        var s = 0
                        for x in x0..<x1 {
                            let i = row + x * 4
                            s += (Int(p[i]) * 77 + Int(p[i + 1]) * 150 + Int(p[i + 2]) * 29) >> 8
                        }
                        let v = UInt8(s / (x1 - x0))
                        luma[y * nb + b] = v
                        hash = (hash ^ UInt64(v)) &* 0x100_0000_01b3
                        lo = min(lo, v); hi = max(hi, v)
                    }
                    hashes[y] = hash
                    informative[y] = hi - lo > 8
                }
            }
            self.image = image
            width = w; height = h; self.buckets = nb
            self.luma = luma; self.hashes = hashes; self.informative = informative
        }

        /// Mean absolute bucket difference between my row `y` and `other`'s row `oy`.
        func rowDiff(_ y: Int, _ other: Frame, _ oy: Int) -> Double {
            var s = 0
            let a = y * buckets, b = oy * other.buckets
            for i in 0..<buckets { s += abs(Int(luma[a + i]) - Int(other.luma[b + i])) }
            return Double(s) / Double(buckets)
        }
    }
}

/// RGBA8 pixels of a CGImage (row 0 = the top row).
struct PixelBuffer {
    let width: Int
    let height: Int
    let bytesPerRow: Int
    var bytes: [UInt8]

    init?(_ image: CGImage) {
        let w = image.width, h = image.height, bpr = w * 4
        var data = [UInt8](repeating: 0, count: bpr * h)
        let ok = data.withUnsafeMutableBytes { raw -> Bool in
            guard let ctx = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                      bytesPerRow: bpr, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.interpolationQuality = .none
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard ok else { return nil }
        width = w; height = h; bytesPerRow = bpr
        bytes = data
    }

    /// (r, g, b, a) at x, y (top-left origin).
    func pixel(_ x: Int, _ y: Int) -> (UInt8, UInt8, UInt8, UInt8) {
        let i = y * bytesPerRow + x * 4
        return (bytes[i], bytes[i + 1], bytes[i + 2], bytes[i + 3])
    }
}
