import AppKit
import Carbon.HIToolbox
import CoreImage
import Foundation
import Testing
@testable import Iris

/// Capture (I-110…I-117): selection geometry, the scrolling stitcher on synthetic pages, the
/// markup model (undo/redo, render, true pixelation, crop), OCR / QR on synthetic pictures,
/// files, prefs and the one Screen Recording prompt. Nothing here touches the screen.

// MARK: - Synthetic pictures

enum Synth {
    /// An RGBA image from a per-pixel function (gray levels).
    static func image(width: Int, height: Int, _ f: (Int, Int) -> UInt8) -> CGImage {
        var bytes = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let v = f(x, y), i = (y * width + x) * 4
                bytes[i] = v; bytes[i + 1] = v; bytes[i + 2] = v; bytes[i + 3] = 255
            }
        }
        let provider = CGDataProvider(data: Data(bytes) as CFData)!
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
    }

    static func hash(_ a: Int, _ b: Int) -> Int {
        var h = UInt64(truncatingIfNeeded: a &* 73_856_093 ^ b &* 19_349_663)
        h ^= h >> 13; h = h &* 0x5bd1_e995; h ^= h >> 15
        return Int(h % 1_000_003)
    }

    /// A "page": text-like lines (pairs of rows alike), blank gaps between them.
    static func page(width: Int, height: Int) -> CGImage {
        image(width: width, height: height) { x, y in
            (y % 24) < 17 ? UInt8(30 + hash(y / 2, x / 6) % 190) : 255
        }
    }

    /// The window a scrolled page shows at `offset`: a fixed header on top, a scroll bar that
    /// changes every frame at the right edge.
    static func frame(page: CGImage, offset: Int, height: Int, header: Int, seed: Int) -> CGImage {
        let px = PixelBuffer(page)!
        let w = page.width
        return image(width: w, height: height) { x, y in
            if x >= w - 10 { return UInt8(hash(seed, y / 7) % 255) }           // overlay scroll bar
            if y < header { return x % 40 < 20 ? 60 : 200 }                     // sticky header
            return px.pixel(x, offset + y - header).0
        }
    }

    static func text(_ s: String, size: CGSize = CGSize(width: 1400, height: 260), font: CGFloat = 110) -> CGImage {
        let ctx = MarkupRenderer.context(width: Int(size.width), height: Int(size.height))!
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(CGRect(origin: .zero, size: size))
        ctx.translateBy(x: 0, y: size.height); ctx.scaleBy(x: 1, y: -1)
        MarkupRenderer.drawText(s, size: font, color: CGColor(gray: 0, alpha: 1), at: CGPoint(x: 40, y: 50), in: ctx)
        return ctx.makeImage()!
    }

    static func qr(_ message: String) -> CGImage {
        let f = CIFilter(name: "CIQRCodeGenerator")!
        f.setValue(Data(message.utf8), forKey: "inputMessage")
        f.setValue("M", forKey: "inputCorrectionLevel")
        let big = f.outputImage!.transformed(by: CGAffineTransform(scaleX: 12, y: 12))
        let padded = big.composited(over: CIImage(color: .white).cropped(to: big.extent.insetBy(dx: -60, dy: -60)))
        return CIContext().createCGImage(padded, from: padded.extent)!
    }
}

// MARK: - Geometry

@Suite struct CaptureGeometryTests {
    @Test func dragInAnyDirectionMakesTheSameRect() {
        var s = CaptureSelection(at: CGPoint(x: 100, y: 100))
        s.current = CGPoint(x: 40, y: 160)
        #expect(s.rect == CGRect(x: 40, y: 100, width: 60, height: 60))
        s.current = CGPoint(x: 300, y: 20)
        #expect(s.rect == CGRect(x: 100, y: 20, width: 200, height: 80))
        #expect(!s.isClick)
        var c = CaptureSelection(at: CGPoint(x: 10, y: 10))
        c.current = CGPoint(x: 12, y: 11)
        #expect(c.isClick)
        #expect(c.finalRect(in: CGRect(x: 0, y: 0, width: 500, height: 500)) == nil) // 2 × 1 is not a capture
    }

    @Test func shiftKeepsTheShapeAndSpaceMovesIt() {
        var s = CaptureSelection(at: CGPoint(x: 0, y: 0))
        s.current = CGPoint(x: 160, y: 90)
        s.lockAspect()
        #expect(abs(s.aspect! - 16.0 / 9.0) < 0.0001)
        s.current = CGPoint(x: 320, y: 100) // wider: height follows
        #expect(s.rect.width == 320 && abs(s.rect.height - 180) < 0.001)
        s.current = CGPoint(x: -100, y: -200) // up-left: grows from the anchor, still 16:9
        #expect(abs(s.rect.width / s.rect.height - 16.0 / 9.0) < 0.001 && s.rect.maxX == 0 && s.rect.maxY == 0)
        s.unlockAspect()

        var m = CaptureSelection(at: CGPoint(x: 100, y: 100))
        m.current = CGPoint(x: 200, y: 150)
        m.move(by: CGVector(dx: 50, dy: 10), within: CGRect(x: 0, y: 0, width: 1000, height: 1000))
        #expect(m.rect == CGRect(x: 150, y: 110, width: 100, height: 50))
        m.move(by: CGVector(dx: 5000, dy: -5000), within: CGRect(x: 0, y: 0, width: 1000, height: 1000))
        #expect(m.rect == CGRect(x: 900, y: 0, width: 100, height: 50)) // kept on the display
        #expect(m.finalRect(in: CGRect(x: 0, y: 0, width: 950, height: 1000)) == CGRect(x: 900, y: 0, width: 50, height: 50))
    }

    @Test func pixelsReadoutLoupeAndSnapping() {
        let r = CGRect(x: 10.3, y: 20.6, width: 100.2, height: 50.1)
        #expect(CaptureGeometry.readout(CGRect(x: 0, y: 0, width: 640, height: 360), scale: 2) == "1280 × 720")
        let px = CaptureGeometry.pixelRect(r, scale: 2, imageSize: CGSize(width: 3000, height: 2000))
        #expect(px == CGRect(x: 20, y: 41, width: 201, height: 101))
        #expect(CaptureGeometry.pixelRect(CGRect(x: 1490, y: 990, width: 50, height: 50), scale: 2, imageSize: CGSize(width: 3000, height: 2000))
                == CGRect(x: 2980, y: 1980, width: 20, height: 20))
        // Loupe: 15 px around the pixel under the pointer, clamped at the corner.
        #expect(CaptureGeometry.loupeSource(at: CGPoint(x: 100, y: 100), scale: 2, pixels: 15, imageSize: CGSize(width: 1000, height: 1000))
                == CGRect(x: 193, y: 193, width: 15, height: 15))
        #expect(CaptureGeometry.loupeSource(at: CGPoint(x: 1, y: 1), scale: 2, pixels: 15, imageSize: CGSize(width: 1000, height: 1000)).origin == .zero)
        let bounds = CGRect(x: 0, y: 0, width: 1000, height: 600)
        #expect(CaptureGeometry.loupeFrame(at: CGPoint(x: 990, y: 590), size: 132, bounds: bounds).maxX <= 1000)
        // The readout sits under, else above the selection.
        let below = CaptureGeometry.readoutOrigin(for: CGRect(x: 10, y: 10, width: 100, height: 100), size: CGSize(width: 80, height: 22), bounds: bounds)
        #expect(below.y == 118)
        let above = CaptureGeometry.readoutOrigin(for: CGRect(x: 10, y: 400, width: 100, height: 190), size: CGSize(width: 80, height: 22), bounds: bounds)
        #expect(above.y == 370)
        // Front-most window wins.
        let front = CGRect(x: 50, y: 50, width: 100, height: 100), back = CGRect(x: 0, y: 0, width: 400, height: 400)
        #expect(CaptureGeometry.window(at: CGPoint(x: 60, y: 60), in: [front, back]) == front)
        #expect(CaptureGeometry.window(at: CGPoint(x: 300, y: 300), in: [front, back]) == back)
        #expect(CaptureGeometry.window(at: CGPoint(x: 900, y: 900), in: [front, back]) == nil)
        #expect(CaptureGeometry.fit(CGSize(width: 3000, height: 1000), in: CGSize(width: 150, height: 100)) == CGSize(width: 150, height: 50))
    }
}

// MARK: - Stitching

@Suite struct ScrollStitcherTests {
    @Test func stitchesAScrolledPageWithAStickyHeaderAndAChangingScrollBar() throws {
        let page = Synth.page(width: 320, height: 2400)
        let h = 400, header = 36, band = h - header
        let offsets = [0, 170, 380, 600, 777, 1000, 1240]
        var st = ScrollStitcher(maxHeight: 20_000, ignoreRight: 16, buckets: 64)
        var steps: [ScrollStitcher.Step] = []
        for (i, o) in offsets.enumerated() {
            steps.append(st.add(Synth.frame(page: page, offset: o, height: h, header: header, seed: i)))
        }
        #expect(steps.first == .first)
        #expect(Array(steps.dropFirst()) == zip(offsets.dropFirst(), offsets).map { .appended($0 - $1) })
        #expect(st.header == header && st.footer == 0)
        let out = try #require(st.image())
        #expect(out.width == 320 && out.height == header + offsets.last! + band)
        // Every row below the header is the page's own row (the scroll bar column is left out).
        let got = PixelBuffer(out)!, want = PixelBuffer(page)!
        var bad = 0
        for y in stride(from: header, to: out.height, by: 3) {
            for x in stride(from: 0, to: 300, by: 7) where got.pixel(x, y).0 != want.pixel(x, y - header).0 { bad += 1 }
        }
        #expect(bad == 0)
    }

    @Test func standingStillAndStrangersAndTheCap() {
        let page = Synth.page(width: 200, height: 1500)
        var st = ScrollStitcher(maxHeight: 700, ignoreRight: 16)
        let f0 = Synth.frame(page: page, offset: 0, height: 300, header: 0, seed: 1)
        #expect(st.add(f0) == .first)
        #expect(st.add(Synth.frame(page: page, offset: 0, height: 300, header: 0, seed: 1)) == .unchanged)
        let stranger = Synth.image(width: 200, height: 300) { x, y in UInt8(Synth.hash(x / 3 + 999, y) % 256) }
        #expect(st.add(stranger) == .noMatch)
        #expect(st.add(Synth.frame(page: page, offset: 200, height: 300, header: 0, seed: 2)) == .appended(200))
        // 500 tall now; the next 250 would pass the 700 cap.
        #expect(st.add(Synth.frame(page: page, offset: 450, height: 300, header: 0, seed: 3)) == .capped)
        #expect(st.height == 700 && st.isCapped)
        #expect(st.image()?.height == 700)
        // A different size never matches.
        #expect(st.add(Synth.page(width: 100, height: 300)) == .capped)
    }

    @Test func aFooterThatStaysIsKeptOnceAtTheBottom() throws {
        let page = Synth.page(width: 240, height: 1600)
        let h = 360, foot = 30
        func frame(_ o: Int, _ seed: Int) -> CGImage {
            let px = PixelBuffer(page)!
            return Synth.image(width: 240, height: h) { x, y in
                if x >= 230 { return UInt8(Synth.hash(seed, y) % 255) }
                if y >= h - foot { return x % 30 < 15 ? 90 : 170 }
                return px.pixel(x, o + y).0
            }
        }
        var st = ScrollStitcher(ignoreRight: 16)
        for (i, o) in [0, 150, 310].enumerated() { st.add(frame(o, i)) }
        // Blank page rows right above it can count as footer too; the output is the same.
        #expect((st.footer ?? 0) >= foot)
        let out = try #require(st.image())
        #expect(out.height == 310 + h)
        let got = PixelBuffer(out)!
        #expect(got.pixel(0, out.height - 1).0 == 90 && got.pixel(20, out.height - 1).0 == 170) // the footer, once
        #expect(got.pixel(5, 400).0 == PixelBuffer(page)!.pixel(5, 400).0)
    }
}

// MARK: - Markup

@MainActor
@Suite struct MarkupTests {
    @Test func undoRedoAndSteps() {
        let m = MarkupModel(imageSize: CGSize(width: 800, height: 600))
        #expect(!m.canUndo && !m.isDirty)
        m.add(MarkupItem(shape: .rect(CGRect(x: 10, y: 10, width: 50, height: 50))))
        m.add(MarkupItem(shape: .step(CGPoint(x: 100, y: 100), m.nextStep)))
        m.add(MarkupItem(shape: .step(CGPoint(x: 200, y: 100), m.nextStep)))
        #expect(m.nextStep == 3 && m.items.count == 3 && m.isDirty)
        m.undo()
        #expect(m.items.count == 2 && m.canRedo && m.nextStep == 2)
        m.redo()
        #expect(m.items.count == 3 && !m.canRedo)
        m.undo()
        m.add(MarkupItem(shape: .line(.zero, CGPoint(x: 5, y: 5))))
        #expect(!m.canRedo) // a new change drops the redo
        m.setCrop(CGRect(x: -20, y: 100, width: 400, height: 900))
        #expect(m.crop == CGRect(x: 0, y: 100, width: 380, height: 500))
        m.setCrop(CGRect(x: 0, y: 0, width: 800, height: 600))
        #expect(m.crop == nil) // the whole image is no crop
        m.markSaved()
        #expect(!m.isDirty)
        m.undo()
        #expect(m.isDirty)
        #expect(MarkupModel.strokeWidth(weight: 2, imageSize: CGSize(width: 800, height: 600)) == 5)
        #expect(MarkupModel.strokeWidth(weight: 3, imageSize: CGSize(width: 3600, height: 1800)) == 18)
    }

    @Test func rendersShapesTextAndCrop() throws {
        let base = Synth.image(width: 400, height: 200) { _, _ in 255 }
        var s = MarkupState()
        s.items = [
            MarkupItem(shape: .rect(CGRect(x: 20, y: 20, width: 100, height: 60)), color: .red, width: 6),
            MarkupItem(shape: .text(CGPoint(x: 200, y: 40), "Iris", 40), color: .blue, width: 4),
            MarkupItem(shape: .step(CGPoint(x: 300, y: 150), 1), color: .green, width: 5),
        ]
        let out = try #require(MarkupRenderer.render(base: base, state: s))
        let px = PixelBuffer(out)!
        let edge = px.pixel(22, 50)                     // on the rectangle's left edge (top-left origin)
        #expect(edge.0 > 200 && edge.1 < 100 && edge.2 < 100)
        let inside = px.pixel(70, 50)
        #expect(inside.0 == 255 && inside.1 == 255)     // the inside stays as it was
        var blue = 0
        for y in 40..<90 { for x in 200..<290 { let p = px.pixel(x, y); if p.2 > 200 && p.0 < 100 { blue += 1 } } }
        #expect(blue > 50)                              // the text is drawn, upright where it was put
        let disc = px.pixel(300, 135)
        #expect(disc.1 > 150 && disc.0 < 120)           // the step's green disc
        s.crop = CGRect(x: 10, y: 10, width: 150, height: 100)
        let cropped = try #require(MarkupRenderer.render(base: base, state: s))
        #expect(cropped.width == 150 && cropped.height == 100)
        #expect(PixelBuffer(cropped)!.pixel(12, 40).0 > 200) // the rect's edge, now 10 px in
    }

    @Test func pixelateIsTrueBlocksFromTheOriginal() throws {
        let base = Synth.image(width: 240, height: 120) { x, y in UInt8(Synth.hash(x, y) % 256) }
        let r = CGRect(x: 24, y: 12, width: 96, height: 48) // 12 px blocks: 8 × 4
        #expect(MarkupRenderer.blockSize(for: r) == 12)
        var s = MarkupState()
        s.items = [MarkupItem(shape: .pixelate(r))]
        let out = try #require(MarkupRenderer.render(base: base, state: s))
        let px = PixelBuffer(out)!, orig = PixelBuffer(base)!
        var blocksDiffer = false
        for by in 0..<4 {
            for bx in 0..<8 {
                let x0 = 24 + bx * 12, y0 = 12 + by * 12
                let c = px.pixel(x0, y0)
                for dy in 0..<12 { for dx in 0..<12 { #expect(px.pixel(x0 + dx, y0 + dy) == c) } }
                if bx > 0, px.pixel(x0 - 12, y0) != c { blocksDiffer = true }
                #expect(c.3 == 255) // opaque: nothing of the original shows through
            }
        }
        #expect(blocksDiffer)
        #expect(px.pixel(5, 5) == orig.pixel(5, 5)) // outside the region: untouched
        // The base layer for the editor matches the render (no other items).
        let layer = MarkupRenderer.baseLayer(base, items: s.items)
        #expect(PixelBuffer(layer)!.pixel(40, 30) == px.pixel(40, 30))
    }
}

// MARK: - OCR / QR / files / prefs

@MainActor
@Suite struct CaptureServicesTests {
    @Test func readsTextAndCodesOnThisMac() async throws {
        let text = try await CaptureVision.text(in: Synth.text("IRIS CAPTURE 2026"))
        #expect(text.uppercased().contains("IRIS"))
        #expect(text.contains("2026"))
        let codes = try await CaptureVision.codes(in: Synth.qr("https://example.com/iris-test"))
        #expect(codes == ["https://example.com/iris-test"])
        #expect(try await CaptureVision.codes(in: Synth.text("no code here")).isEmpty)
        #expect(CaptureVision.openableURL("https://example.com/x") != nil)
        #expect(CaptureVision.openableURL("file:///etc/passwd") == nil)
        #expect(CaptureVision.openableURL("javascript:alert(1)") == nil)
        #expect(CaptureVision.openableURL("WIFI:S:home;T:WPA;P:secret;;") == nil)
    }

    @Test func filesNamesFormatsModesAndPrune() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("iris-capture-test-\(UUID().uuidString)/Captures")
        defer { try? FileManager.default.removeItem(at: dir.deletingLastPathComponent()) }
        var c = DateComponents(); c.year = 2026; c.month = 12; c.day = 7; c.hour = 14; c.minute = 3; c.second = 22
        let date = Calendar.current.date(from: c)!
        #expect(CaptureFiles.name(for: .area, at: date, ext: "png") == "Iris Capture 2026-12-07 at 14.03.22.png")
        #expect(CaptureFiles.name(for: .scrolling, at: date, ext: "heic") == "Iris Scroll Capture 2026-12-07 at 14.03.22.heic")
        let img = Synth.page(width: 120, height: 80)
        for f in CaptureFormat.allCases {
            let data = try CaptureFiles.encode(img, as: f)
            let url = try CaptureFiles.write(data, named: "iris-test.\(f.ext)", in: dir)
            let back = try #require(CaptureFiles.load(url))
            #expect(back.width == 120 && back.height == 80, "\(f)")
            let mode = (try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)?.intValue
            #expect(mode == 0o600)
        }
        let dirMode = (try FileManager.default.attributesOfItem(atPath: dir.path)[.posixPermissions] as? NSNumber)?.intValue
        #expect(dirMode == 0o700)
        // Same name again: a free one, never over the first.
        let again = try CaptureFiles.write(Data([1]), named: "iris-test.png", in: dir)
        #expect(again.lastPathComponent == "iris-test (2).png")
        // Saving copies under a free name.
        let saveDir = dir.deletingLastPathComponent().appendingPathComponent("Saved")
        let s1 = try CaptureFiles.save(again, to: saveDir), s2 = try CaptureFiles.save(again, to: saveDir)
        #expect(s1.lastPathComponent == "iris-test (2).png" && s2.lastPathComponent == "iris-test (2) (2).png")
        #expect(CaptureFiles.prune(dir, keepCount: 2) == 2)
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).count == 2)
        #expect(CaptureFiles.downscale(img, by: 2).width == 60)
        #expect(CaptureFormat(ext: "JPG") == .jpeg && CaptureFormat(ext: "heif") == .heic && CaptureFormat(ext: "x") == .png)
    }

    @Test func everyCaptureKeyIsRegisteredAndReadsItsDefault() {
        let keys = [CapturePrefs.Key.hotKeyArea, CapturePrefs.Key.hotKeyWindow, CapturePrefs.Key.hotKeyScreen, CapturePrefs.Key.hotKeyScroll,
                    CapturePrefs.Key.folder, CapturePrefs.Key.format, CapturePrefs.Key.scale, CapturePrefs.Key.cursor,
                    CapturePrefs.Key.windowShadow, CapturePrefs.Key.sound, CapturePrefs.Key.autoCopy, CapturePrefs.Key.autoSave,
                    CapturePrefs.Key.autoShelf, CapturePrefs.Key.cardSeconds, CapturePrefs.Key.showText,
                    CapturePrefs.Key.scrollMaxPixels, CapturePrefs.Key.askedScreenRecording]
        for k in keys {
            let e = IrisPrefs.entry(for: k)
            #expect(e != nil, "\(k)")
            #expect(e?.pane == .capture, "\(k)")
        }
        #expect(IrisPrefs.entry(for: CapturePrefs.Key.askedScreenRecording)?.scope == .state) // never exported
        for a in HotKeyCenter.Action.capture { #expect(IrisPrefs.entry(for: a.key) != nil) }
        #expect(Set(HotKeyCenter.Action.general + HotKeyCenter.Action.capture) == Set(HotKeyCenter.Action.allCases))

        let suite = "iris-capture-\(UUID().uuidString)"
        let d = UserDefaults(suiteName: suite)!
        defer { TestDefaults.remove(suite) }
        let s = CaptureSettings.current(d)
        #expect(s == CaptureSettings())
        #expect(s.folder.path.hasSuffix("Pictures/Iris Captures") && s.autoCopy && !s.autoSave && s.cardSeconds == 8)
        d.set("jpeg", forKey: CapturePrefs.Key.format); d.set("1x", forKey: CapturePrefs.Key.scale)
        d.set("~/Desktop/Shots", forKey: CapturePrefs.Key.folder); d.set(999.0, forKey: CapturePrefs.Key.cardSeconds)
        let t = CaptureSettings.current(d)
        #expect(t.format == .jpeg && !t.nativeScale && t.folder.path.hasSuffix("Desktop/Shots") && !t.folder.path.contains("~"))
        #expect(t.cardSeconds == 60) // clamped

        // ⌃⌥⇧4: what it says, and nothing in the rules refuses it.
        let area = Shortcut(stored: CapturePrefs.defaultAreaShortcut)!
        #expect(area.keyCode == kVK_ANSI_4 && area.display == "⌃⌥⇧4")
        #expect(ShortcutRules.conflict(for: area, owner: "Capture an area", iris: ["Open the island": Shortcut(keyCode: kVK_Space, modifiers: optionKey)],
                                       current: nil, system: SystemShortcuts.current([:]), isFree: { _ in true }) == nil)
        #expect(IrisPrefs.string(CapturePrefs.Key.hotKeyArea, d) == "21:6656")
        #expect(SettingsPane(path: "screenshots") == .capture)
    }

    @Test func screenRecordingIsAskedOnceAndNeverFromAList() {
        let os = FakePermissionOS()
        var granted = false, asked = false, prompts = 0
        var sys = os.system
        sys.screenRecordingGranted = { granted }
        sys.screenRecordingAsked = { asked }
        sys.markScreenRecordingAsked = { asked = true }
        sys.requestScreenRecording = { prompts += 1 }
        let p = Permissions(system: sys)
        let item = p.item(.screenRecording)
        #expect(item?.statusText == "Asks on first capture" && item?.actionTitle == nil)
        #expect(p.requestScreenRecordingOnce())          // the first capture: the one prompt
        #expect(prompts == 1 && asked)
        #expect(!p.requestScreenRecordingOnce())         // never again
        #expect(prompts == 1)
        #expect(p.status(.screenRecording) == .denied && p.item(.screenRecording)?.actionTitle == "Open Settings")
        p.request(.screenRecording)                      // Settings › Permissions: opens Settings, no prompt
        #expect(prompts == 1 && os.opened.last?.absoluteString.hasSuffix("Privacy_ScreenCapture") == true)
        granted = true
        p.refreshLocal()
        #expect(p.status(.screenRecording) == .granted)
    }
}
