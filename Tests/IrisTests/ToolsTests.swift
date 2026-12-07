import AppKit
import Foundation
import FoundationModels
import PDFKit
import Speech
import Testing
import Translation
@testable import Iris

// The Tools engine and every tool family, on synthetic inputs (ToolsFixtures.swift).

// MARK: - Kit

@Suite struct ToolKitTests {
    @Test func registryIsWellFormed() {
        let ids = ToolRegistry.all.map(\.id)
        #expect(Set(ids).count == ids.count)
        #expect(ToolRegistry.all.count >= 40)
        for t in ToolRegistry.all {
            #expect(!t.title.isEmpty && !t.summary.isEmpty && NSImage(systemSymbolName: t.symbol, accessibilityDescription: nil) != nil,
                    "\(t.id): title, summary and a real SF Symbol")
            for o in t.options {
                if case .choice(let cs) = o.kind { #expect(cs.contains { $0.id == o.defaultValue }, "\(t.id).\(o.id) default") }
            }
        }
    }

    @Test func valuesResolveDefaultsAndForgetSecrets() {
        let v = ToolValues.resolved(PDFTools.protect.options, stored: ["password": "hunter2"])
        #expect(v["password"].isEmpty)
        let r = ToolValues.resolved(ImageTools.resize.options, stored: ["size": "nonsense", "px": "900"])
        #expect(r["size"] == "1920" && r.int("px") == 900)
        #expect(ImageTools.resizeTarget(r) == 1920)
    }

    @Test func applicabilityByKind() {
        let dir = scratchDir()
        let subject = ToolSubjectInfo(files: [dir.appendingPathComponent("a.jpg"), dir.appendingPathComponent("b.pdf"),
                                              dir.appendingPathComponent("c.mov"), dir.appendingPathComponent("d.wav")])
        #expect(subject.kinds == [.image, .pdf, .video, .audio])
        #expect(ImageTools.resize.accepts.matches(subject).map(\.lastPathComponent) == ["a.jpg"])
        #expect(!PDFTools.merge.accepts.applies(to: subject)) // needs two PDFs
        #expect(MediaTools.transcribe.accepts.matches(subject).count == 2)
        #expect(TextTools.qrCode.accepts.applies(to: ToolSubjectInfo(text: "hello")))
        #expect(!TextTools.qrCode.accepts.applies(to: subject))
        #expect(ToolFileKind.of(dir) == .folder)
        #expect(ToolFileKind.of(URL(fileURLWithPath: "/x/IMG.RAF")) == .raw)
        #expect(ToolFileKind.of(URL(fileURLWithPath: "/x/notes.md")) == .document)
        #expect(ToolFileKind.of(URL(fileURLWithPath: "/x/a.tar.gz")) == .archive)
    }

    @Test func filterMatchesTitleAndKeywords() {
        #expect(ImageTools.convert.matches("webp"))
        #expect(ImageTools.convert.matches("conv img") == false)
        #expect(MediaTools.gif.matches("GIF"))
        #expect(FileTools.checksum.matches("sha256 verify"))
    }

    @Test func freeNamesNeverCollide() throws {
        let dir = scratchDir()
        #expect(ToolNames.free("photo.jpg", in: dir).lastPathComponent == "photo.jpg")
        try write("photo.jpg", in: dir)
        #expect(ToolNames.free("photo.jpg", in: dir).lastPathComponent == "photo (converted).jpg")
        try write("photo (converted).jpg", in: dir)
        #expect(ToolNames.free("photo.jpg", in: dir).lastPathComponent == "photo (2).jpg")
        try write("photo (1920px).jpg", in: dir)
        #expect(ToolNames.free("photo (1920px).jpg", in: dir).lastPathComponent == "photo (1920px) (2).jpg")
        #expect(ToolNames.safe("a/b:c") == "a-b-c" && ToolNames.safe("  ") == "Untitled")
        #expect(ToolNames.tagged(URL(fileURLWithPath: "/x/IMG 1.HEIC"), "1920px", ext: "jpg") == "IMG 1 (1920px).jpg")
    }

    @Test func timesAndRanges() throws {
        #expect(ToolSupport.seconds("90") == 90 && ToolSupport.seconds("1:30") == 90 && ToolSupport.seconds("1:02:03.5") == 3723.5)
        #expect(ToolSupport.seconds("1m30s") == 90 && ToolSupport.seconds("") == nil && ToolSupport.seconds("abc") == nil)
        #expect(ToolSupport.clock(83.25) == "1:23.25" && ToolSupport.clock(3723) == "1:02:03")
        #expect(ToolSupport.srtTime(62.345) == "00:01:02,345")
        #expect(try ToolSupport.pageRanges("1-3, 5, 8-", pageCount: 10) == [1...3, 5...5, 8...10])
        #expect(try ToolSupport.pageRanges("", pageCount: 4) == [1...4])
        #expect(try ToolSupport.pageRanges("2-99", pageCount: 4) == [2...4])
        #expect(throws: ToolError.self) { try ToolSupport.pageRanges("5", pageCount: 4) }
        #expect(throws: ToolError.self) { try ToolSupport.pageRanges("3-1", pageCount: 4) }
    }

    @Test func mediaHelpers() {
        #expect(MediaTools.atempo(4) == "atempo=2,atempo=2.0")
        #expect(MediaTools.atempo(0.25) == "atempo=0.5,atempo=0.5")
        #expect(MediaTools.scaleFilter(0) == nil && MediaTools.scaleFilter(720)!.contains("min(720,ih)"))
        let words = [MediaTranscriber.Word(text: "Hello there.", start: 0, end: 0.8),
                     MediaTranscriber.Word(text: " This is a test of subtitles that keeps going for a while.", start: 0.8, end: 4),
                     MediaTranscriber.Word(text: " The end.", start: 4, end: 5)]
        let cues = MediaTranscriber.cues(words)
        #expect(cues.count == 2 && cues[0].start == 0 && cues[1].text == "The end.")
        let srt = MediaTranscriber.srt(cues)
        #expect(srt.hasPrefix("1\n00:00:00,000 --> 00:00:04,000\nHello there. This is a test"))
    }

    @Test func textHelpers() {
        let s = TextTools.stats("One two three. Four five!\n\nSix.")
        #expect(s.words == 6 && s.sentences == 3 && s.paragraphs == 2)
        let chunks = TextTools.chunk(String(repeating: "A sentence here. ", count: 1000), size: 2000)
        #expect(chunks.count > 5 && chunks.allSatisfy { $0.count <= 2000 })
        let colors = ImageTools.parseHistogram("   10: (255,0,0) #FF0000 red\n  30: (0,0,255) #0000FF blue\n")
        #expect(colors.map(\.hex) == ["#0000FF", "#FF0000"])
    }
}

// MARK: - Engine

@MainActor @Suite struct ToolEngineTests {
    @Test func outputsGoNextToTheOriginalAndNeverReplace() async throws {
        let dir = scratchDir()
        let img = try ToolFixtures.image(in: dir)
        let before = try Data(contentsOf: img)
        // Something already has the plain name: the output gets " (converted)".
        try write("iris-test-picture.jpg", in: dir, text: "occupied")
        let e = testEngine()
        let job = await runJob(e, ImageTools.convert, [img], ["format": "jpeg"])
        #expect(job.state == .done)
        let out = try #require(job.outputs.first)
        #expect(out.url.deletingLastPathComponent().standardizedFileURL == dir.standardizedFileURL && !out.inIrisFolder)
        #expect(out.url.lastPathComponent == "iris-test-picture (converted).jpg")
        #expect(try String(contentsOf: dir.appendingPathComponent("iris-test-picture.jpg"), encoding: .utf8) == "occupied")
        #expect(try Data(contentsOf: img) == before) // the original is untouched
    }

    @Test func saveToShelfOwnsTheOutput() async throws {
        let dir = scratchDir()
        let img = try ToolFixtures.image(in: dir)
        let shelf = ShelfStore(directory: scratchDir()); shelf.makesThumbnails = false
        let e = testEngine(shelf: shelf)
        e.saveToShelf = true
        let job = await runJob(e, ImageTools.resize, [img], ["size": "custom", "px": "320"])
        let out = try #require(job.outputs.first)
        #expect(out.inIrisFolder && out.shelfItemId != nil)
        #expect(shelf.items.first?.group == ToolEngine.shelfGroup && shelf.isOwned(shelf.items[0]))
        #expect(pixelSize(out.url) == CGSize(width: 320, height: 240))
        // Nothing next to the original.
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path) == ["iris-test-picture.png"])
    }

    @Test func addToShelfIsAReference() async throws {
        let dir = scratchDir()
        let img = try ToolFixtures.image(in: dir)
        let shelf = ShelfStore(directory: scratchDir()); shelf.makesThumbnails = false
        let e = testEngine(shelf: shelf)
        let job = await runJob(e, ImageTools.rotate, [img])
        let out = try #require(job.outputs.first)
        e.addToShelf(out, of: job)
        #expect(job.outputs[0].shelfItemId != nil)
        #expect(shelf.items.first?.fileURL == out.url && !shelf.isOwned(shelf.items[0]))
    }

    @Test func iriFoldersAndUnwritablePlacesFallBackToTheShelf() async throws {
        let shelf = ShelfStore(directory: scratchDir()); shelf.makesThumbnails = false
        let e = testEngine(shelf: shelf)
        // A promised file Iris received into its temp folder: never write beside it.
        let promised = IrisPaths.temporary("promises")
        let img = try ToolFixtures.image(in: promised)
        let job = await runJob(e, ImageTools.rotate, [img])
        #expect(job.outputs.first?.inIrisFolder == true)
        #expect(!ToolEngine.canWrite(promised))
        #expect(!ToolEngine.canWrite(URL(fileURLWithPath: "/System")))
        #expect(ToolEngine.canWrite(scratchDir()))
    }

    @Test func batchKeepsGoingPastAFailure() async throws {
        let dir = scratchDir()
        let a = try ToolFixtures.image("iris-test-a.png", in: dir)
        let bad = try write("iris-test-b.png", in: dir, text: "not an image")
        let e = testEngine()
        let job = await runJob(e, ImageTools.upscale, [a, bad])
        #expect(job.state == .done && job.outputs.count == 1 && job.failures.count == 1)
        #expect(job.failures[0].hasPrefix("iris-test-b.png:"))
        // All fail → failed, in plain words.
        let all = await runJob(e, ImageTools.upscale, [bad])
        #expect(all.state == .failed && all.error?.contains("iris-test-b.png") == true)
    }

    @Test(.enabled(if: ToolFixtures.hasFFmpeg)) func cancelStopsTheProcessAndCleansUp() async throws {
        let dir = scratchDir()
        let clip = try await ToolFixtures.video(in: dir, seconds: 20)
        let e = testEngine()
        var v = ToolValues.resolved(MediaTools.compressVideo.options, stored: [:])
        v["codec"] = "hevc"; v["quality"] = "high"; v["height"] = "0"
        let job = e.run(MediaTools.compressVideo, on: ToolSubjectInfo(files: [clip]), values: v)
        try await Task.sleep(for: .milliseconds(300))
        e.cancel(job)
        await job.task?.value
        #expect(job.state == .cancelled)
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path) == ["iris-test-clip.mp4"])
    }

    @Test func remembersOptionsButNotPasswords() {
        let e = testEngine()
        var v = e.values(for: PDFTools.protect)
        v["password"] = "secret"
        e.remember(v, for: PDFTools.protect)
        #expect(e.values(for: PDFTools.protect)["password"].isEmpty)
        var r = e.values(for: ImageTools.resize)
        r["size"] = "800"
        e.remember(r, for: ImageTools.resize)
        #expect(e.values(for: ImageTools.resize)["size"] == "800" && e.lastToolId == ImageTools.resize.id)
    }

    @Test func textToolsRunOnTheSubjectText() async throws {
        let shelf = ShelfStore(directory: scratchDir()); shelf.makesThumbnails = false
        let e = testEngine(shelf: shelf)
        let job = await runJob(e, TextTools.wordCount, [], text: "iris-test one two three")
        #expect(job.state == .done && job.text?.contains("Words: 5") == true) // "iris-test" is two words
        // A QR code has no original: it goes to Iris's folder and the Shelf.
        let qr = await runJob(e, TextTools.qrCode, [], text: "https://example.com/iris-test")
        #expect(qr.outputs.first?.inIrisFolder == true && shelf.items.count == 1)
    }

    @Test func saveTextPlacesATxt() async throws {
        let dir = scratchDir()
        let f = try write("iris-test-a.bin", in: dir, text: "abc")
        let e = testEngine()
        let job = await runJob(e, FileTools.checksum, [f])
        e.saveText(of: job)
        let out = try #require(job.outputs.first)
        #expect(out.url.lastPathComponent == "iris-test-a (checksums).txt")
        #expect(try String(contentsOf: out.url, encoding: .utf8).contains("ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"))
    }
}

// MARK: - Images

@Suite(.enabled(if: ToolFixtures.hasMagick)) struct ImageToolTests {
    @Test func convertResizeCompress() async throws {
        let img = try ToolFixtures.image(in: scratchDir())
        for (format, ext) in [("jpeg", "jpg"), ("webp", "webp"), ("heic", "heic"), ("avif", "avif"), ("tiff", "tiff")] {
            let p = try await callTool(ImageTools.convert, [img], ["format": format])
            let out = try #require(p.files.first?.url)
            #expect(out.pathExtension == ext && pixelSize(out) == CGSize(width: 640, height: 480), "\(format)")
        }
        let small = try await callTool(ImageTools.resize, [img], ["size": "custom", "px": "200"])
        #expect(pixelSize(small.files[0].url) == CGSize(width: 200, height: 150))
        await #expect(throws: ToolError.self) { _ = try await callTool(ImageTools.resize, [img], ["size": "1920"]) } // never enlarges
        let c = try await callTool(ImageTools.compress, [img], ["quality": "55"])
        #expect(c.files[0].url.pathExtension == "jpg" && c.note != nil)
    }

    @Test func cropRotateUpscale() async throws {
        let img = try ToolFixtures.image(in: scratchDir())
        #expect(pixelSize(try await callTool(ImageTools.crop, [img], ["ratio": "1:1"]).files[0].url) == CGSize(width: 480, height: 480))
        #expect(pixelSize(try await callTool(ImageTools.crop, [img], ["ratio": "16:9"]).files[0].url) == CGSize(width: 640, height: 360))
        #expect(pixelSize(try await callTool(ImageTools.rotate, [img], ["turn": "90"]).files[0].url) == CGSize(width: 480, height: 640))
        #expect(pixelSize(try await callTool(ImageTools.rotate, [img], ["turn": "flop"]).files[0].url) == CGSize(width: 640, height: 480))
        #expect(pixelSize(try await callTool(ImageTools.upscale, [img], ["factor": "2"]).files[0].url) == CGSize(width: 1280, height: 960))
    }

    @Test(.enabled(if: ToolFixtures.hasExiftool)) func stripMetadataKeepsOrientation() async throws {
        let dir = scratchDir()
        let img = try ToolFixtures.image("iris-test-gps.jpg", in: dir)
        try await ToolBin.run("exiftool", ["-q", "-overwrite_original", "-GPSLatitude=37.33", "-GPSLatitudeRef=N",
                                           "-GPSLongitude=121.89", "-GPSLongitudeRef=W", "-Make=IrisTest", "-Orientation#=6", img.path])
        let all = try await callTool(ImageTools.stripMetadata, [img], ["what": "all"])
        let tags = try await ToolBin.run("exiftool", ["-s", "-GPSLatitude", "-Make", "-Orientation#", all.files[0].url.path]).stdout
        #expect(!tags.contains("GPSLatitude") && !tags.contains("IrisTest") && tags.contains("6"))
        let gps = try await callTool(ImageTools.stripMetadata, [img], ["what": "gps"])
        let g = try await ToolBin.run("exiftool", ["-s", "-GPSLatitude", "-Make", gps.files[0].url.path]).stdout
        #expect(!g.contains("GPSLatitude") && g.contains("IrisTest"))
    }

    @Test func visionTextCodesAndCutout() async throws {
        let dir = scratchDir()
        let img = try ToolFixtures.image(in: dir)
        let ocr = try await callTool(ImageTools.extractText, [img])
        #expect(ocr.text?.uppercased().contains("IRIS TOOLS") == true && ocr.files.count == 1)
        // A QR code we make ourselves, read back.
        let qr = try await callTool(TextTools.qrCode, [], text: "https://example.com/iris-test")
        let read = try await callTool(ImageTools.readCodes, [qr.files[0].url])
        #expect(read.text == "https://example.com/iris-test")
        await #expect(throws: ToolError.self) { _ = try await callTool(ImageTools.readCodes, [img]) }
        // Foreground mask: a transparent PNG when Vision finds a subject.
        do {
            let cut = try await callTool(ImageTools.removeBackground, [img])
            let cg = try ToolSupport.uprightImage(cut.files[0].url)
            #expect(cut.files[0].url.pathExtension == "png" && cg.alphaInfo != .none)
        } catch let e as ToolError {
            #expect(e == .nothing("No subject found in the picture."))
        }
    }

    @Test func pdfSheetPalette() async throws {
        let dir = scratchDir()
        let a = try ToolFixtures.image("iris-test-a.png", in: dir)
        let b = try ToolFixtures.image("iris-test-b.jpg", in: dir, text: "SECOND")
        let pdf = try await callTool(ImageTools.toPDF, [a, b], ["page": "a4"])
        let doc = try #require(PDFDocument(url: pdf.files[0].url))
        #expect(doc.pageCount == 2 && doc.page(at: 0)?.bounds(for: .mediaBox).width == 842) // landscape A4
        let sheet = try await callTool(ImageTools.contactSheet, [a, b], ["columns": "3"])
        #expect(pixelSize(sheet.files[0].url).width > 800)
        let pal = try await callTool(ImageTools.palette, [a], ["count": "5"])
        #expect(pal.swatches.count >= 3)
        // Most of the picture is white.
        let top = UInt32(pal.swatches[0].dropFirst(), radix: 16) ?? 0
        #expect(top >> 16 & 0xFF > 0xF0 && top >> 8 & 0xFF > 0xF0 && top & 0xFF > 0xF0, "\(pal.swatches)")
    }
}

// MARK: - Video and audio

@Suite(.enabled(if: ToolFixtures.hasFFmpeg)) struct MediaToolTests {
    @Test func compressConvertTrim() async throws {
        let dir = scratchDir()
        let clip = try await ToolFixtures.video(in: dir)
        let c = try await callTool(MediaTools.compressVideo, [clip], ["height": "0"])
        #expect(c.files[0].url.lastPathComponent == "iris-test-clip (compressed).mp4")
        let hevc = try await callTool(MediaTools.compressVideo, [clip], ["codec": "hevc", "height": "0"])
        #expect(await ToolSupport.codecs(of: hevc.files[0].url)["video"] == "hevc")
        // A .mov with H.264 + AAC is repackaged, not re-encoded.
        let mov = dir.appendingPathComponent("iris-test-clip.mov")
        try await ToolBin.run("ffmpeg", ["-nostdin", "-v", "error", "-i", clip.path, "-c", "copy", mov.path])
        let mp4 = try await callTool(MediaTools.toMP4, [mov])
        #expect(mp4.files[0].url.lastPathComponent == "iris-test-clip.mp4" && mp4.note == "Repackaged without re-encoding")
        let t = try await callTool(MediaTools.trimVideo, [clip], ["start": "0.5", "end": "1.5"])
        #expect(abs(await duration(t.files[0].url) - 1) < 0.25)
        await #expect(throws: ToolError.self) { _ = try await callTool(MediaTools.trimVideo, [clip], ["start": "1", "end": "0:00.5"]) }
        await #expect(throws: ToolError.self) { _ = try await callTool(MediaTools.trimVideo, [clip], ["start": "9"]) }
    }

    @Test func audioGifFramesMuteRotateSpeed() async throws {
        let dir = scratchDir()
        let clip = try await ToolFixtures.video(in: dir)
        let a = try await callTool(MediaTools.extractAudio, [clip], ["format": "mp3"])
        #expect(await ToolSupport.codecs(of: a.files[0].url)["audio"] == "mp3")
        let g = try await callTool(MediaTools.gif, [clip], ["length": "0", "width": "320"])
        #expect(pixelSize(g.files[0].url).width == 320)
        let f = try await callTool(MediaTools.frames, [clip], ["mode": "count", "count": "4"])
        let n = try FileManager.default.contentsOfDirectory(atPath: f.files[0].url.path).count
        #expect((3...5).contains(n))
        let poster = try await callTool(MediaTools.frames, [clip], ["mode": "poster", "at": "1"])
        #expect(pixelSize(poster.files[0].url) == CGSize(width: 160, height: 120))
        let m = try await callTool(MediaTools.mute, [clip])
        #expect(await ToolSupport.codecs(of: m.files[0].url)["audio"] == nil)
        let r = try await callTool(MediaTools.rotateVideo, [clip], ["turn": "90"])
        #expect(await ToolSupport.rotation(of: r.files[0].url) == -90)
        let s = try await callTool(MediaTools.speed, [clip], ["factor": "2"])
        #expect(abs(await duration(s.files[0].url) - 1) < 0.25)
    }

    @Test func audioConvertTrimNormalize() async throws {
        let dir = scratchDir()
        let wav = try ToolFixtures.wav(in: dir, seconds: 2)
        for f in ["m4a", "mp3", "flac", "aiff"] {
            let p = try await callTool(MediaTools.convertAudio, [wav], ["format": f])
            let d = await duration(p.files[0].url)
            #expect(p.files[0].url.pathExtension == f && abs(d - 2) < 0.2, "\(f)")
        }
        let t = try await callTool(MediaTools.trimAudio, [wav], ["start": "0.5", "end": "1"])
        #expect(abs(await duration(t.files[0].url) - 0.5) < 0.1)
        let n = try await callTool(MediaTools.normalize, [wav], ["target": "-16"])
        #expect(n.files[0].url.lastPathComponent == "iris-test-tone (normalized).wav")
    }

    @Test(.enabled(if: SpeechTranscriber.isAvailable), .timeLimit(.minutes(2)))
    func transcribeSpeech() async throws {
        let dir = scratchDir()
        let speech = dir.appendingPathComponent("iris-test-speech.aiff")
        try await ToolBin.run("say", ["-o", speech.path, "Hello there. This is a quick test of on device transcription."])
        let p = try await callTool(MediaTools.transcribe, [speech], ["language": "en-US"])
        #expect(p.text?.lowercased().contains("quick test") == true)
        let srt = try #require(p.files.first { $0.url.pathExtension == "srt" })
        #expect(try String(contentsOf: srt.url, encoding: .utf8).hasPrefix("1\n00:00:00,"))
    }
}

// MARK: - PDF

@Suite struct PDFToolTests {
    @Test func mergeSplitExtractRotate() async throws {
        let dir = scratchDir()
        let a = try ToolFixtures.pdf("iris-test-a.pdf", in: dir, pages: 3)
        let b = try ToolFixtures.pdf("iris-test-b.pdf", in: dir, pages: 2)
        let merged = try await callTool(PDFTools.merge, [a, b])
        #expect(PDFDocument(url: merged.files[0].url)?.pageCount == 5)
        let split = try await callTool(PDFTools.split, [a])
        #expect(try FileManager.default.contentsOfDirectory(atPath: split.files[0].url.path).count == 3)
        let ranges = try await callTool(PDFTools.split, [a], ["mode": "ranges", "ranges": "1-2, 3"])
        #expect(try FileManager.default.contentsOfDirectory(atPath: ranges.files[0].url.path).sorted()
                == ["iris-test-a p1-2.pdf", "iris-test-a p3.pdf"])
        let ex = try await callTool(PDFTools.extract, [a], ["pages": "2-3"])
        let exDoc = try #require(PDFDocument(url: ex.files[0].url))
        #expect(exDoc.pageCount == 2 && exDoc.page(at: 0)?.string?.contains("Page 2") == true)
        let rot = try await callTool(PDFTools.rotate, [a], ["turn": "90", "pages": "2"])
        let rd = try #require(PDFDocument(url: rot.files[0].url))
        #expect(rd.page(at: 0)?.rotation == 0 && rd.page(at: 1)?.rotation == 90)
    }

    @Test func compressImagesTextPasswords() async throws {
        let dir = scratchDir()
        let heavy = try ToolFixtures.pdf("iris-test-photo.pdf", in: dir, pages: 1, withImage: true)
        let c = try await callTool(PDFTools.compress, [heavy], ["level": "strong"])
        #expect(ToolSupport.size(c.files[0].url) < ToolSupport.size(heavy))
        let doc = try ToolFixtures.pdf("iris-test-doc.pdf", in: dir, pages: 2, text: "Zebra quokka")
        let imgs = try await callTool(PDFTools.toImages, [doc], ["dpi": "72"])
        let pngs = try FileManager.default.contentsOfDirectory(atPath: imgs.files[0].url.path)
        #expect(pngs.count == 2)
        #expect(pixelSize(imgs.files[0].url.appendingPathComponent(pngs.sorted()[0])) == CGSize(width: 612, height: 792))
        let text = try await callTool(PDFTools.text, [doc])
        #expect(text.text?.contains("Zebra quokka") == true)
        let locked = try await callTool(PDFTools.protect, [doc], ["password": "iris-pass"])
        let ld = try #require(PDFDocument(url: locked.files[0].url))
        #expect(ld.isEncrypted && ld.isLocked)
        await #expect(throws: ToolError.self) { _ = try await callTool(PDFTools.unlock, [locked.files[0].url], ["password": "wrong"]) }
        let open = try await callTool(PDFTools.unlock, [locked.files[0].url], ["password": "iris-pass"])
        let od = try #require(PDFDocument(url: open.files[0].url))
        #expect(!od.isEncrypted && od.pageCount == 2)
        await #expect(throws: ToolError.self) { _ = try await callTool(PDFTools.merge, [locked.files[0].url, doc]) }
    }
}

// MARK: - Text

@Suite struct TextToolTests {
    @Test func convertDocuments() async throws {
        let dir = scratchDir()
        let md = try write("iris-test-notes.md", in: dir, text: "# Title\n\nHello **world** from Iris.")
        let docx = try await callTool(TextTools.convert, [md], ["format": "docx"])
        #expect(docx.files[0].url.lastPathComponent == "iris-test-notes.docx")
        let back = try await callTool(TextTools.convert, [docx.files[0].url], ["format": "txt"])
        #expect(try String(contentsOf: back.files[0].url, encoding: .utf8).contains("Hello **world** from Iris."))
        let html = try await callTool(TextTools.convert, [docx.files[0].url], ["format": "html"])
        #expect(try String(contentsOf: html.files[0].url, encoding: .utf8).contains("<html"))
    }

    @Test func wordCountFromFiles() async throws {
        let f = try write("iris-test.txt", in: scratchDir(), text: "Alpha beta gamma. Delta epsilon.")
        let p = try await callTool(TextTools.wordCount, [f])
        #expect(p.text?.contains("Words: 5") == true && p.text?.contains("Sentences: 2") == true)
    }

    @Test(.enabled(if: SystemLanguageModel.default.isAvailable), .timeLimit(.minutes(2)))
    func summarizeOnDevice() async throws {
        let text = """
        The library will close for renovation from March 3 to April 14. During this time, books can be returned \
        at the community centre on Elm Street. The new building adds a children's wing, twelve study rooms and a café. \
        Opening hours after the renovation will be 8 am to 9 pm on weekdays.
        """
        let p = try await callTool(TextTools.summarize, [], ["length": "short"], text: text)
        #expect((p.text?.count ?? 0) > 20)
    }

    @Test(.timeLimit(.minutes(1))) func translateWhenInstalled() async throws {
        let status = await LanguageAvailability().status(from: Locale.Language(identifier: "en"), to: Locale.Language(identifier: "es"))
        let text = "The weather is lovely today. We are going to the beach."
        if status == .installed {
            let out = try await TextTools.translate(text, to: "es", progress: { _ in })
            #expect(!out.isEmpty && out != text)
        } else {
            await #expect(throws: ToolError.self) { _ = try await TextTools.translate(text, to: "es", progress: { _ in }) }
        }
        await #expect(throws: ToolError.self) { _ = try await TextTools.translate(text, to: "en", progress: { _ in }) }
    }
}

// MARK: - Files

@MainActor @Suite struct FileToolTests {
    @Test func zipAndUnzip() async throws {
        let dir = scratchDir()
        let a = try write("iris-test-a.txt", in: dir, text: "alpha")
        let folder = dir.appendingPathComponent("iris-test-folder")
        try write("inner/b.txt", in: folder, text: "beta")
        let one = try await callTool(FileTools.zip, [a, folder], ["mode": "one", "name": "bundle"])
        #expect(one.files.count == 1 && one.files[0].url.lastPathComponent == "bundle.zip")
        let each = try await callTool(FileTools.zip, [a, folder], ["mode": "each"])
        #expect(each.files.map(\.url.lastPathComponent).sorted() == ["iris-test-a.txt.zip", "iris-test-folder.zip"])
        let x = try await callTool(FileTools.unzip, [one.files[0].url])
        let names = try FileManager.default.contentsOfDirectory(atPath: x.files[0].url.path).sorted()
        #expect(names == ["iris-test-a.txt", "iris-test-folder"])
        // One top-level item comes out as itself, not wrapped.
        let y = try await callTool(FileTools.unzip, [each.files.first { $0.url.lastPathComponent == "iris-test-folder.zip" }!.url])
        #expect(y.files[0].url.lastPathComponent == "iris-test-folder")
        #expect(try String(contentsOf: y.files[0].url.appendingPathComponent("inner/b.txt"), encoding: .utf8) == "beta")
    }

    @Test func checksums() async throws {
        let dir = scratchDir()
        let f = try write("iris-test-a.bin", in: dir, text: "abc")
        let p = try await callTool(FileTools.checksum, [f], ["algo": "sha256"])
        #expect(p.text == "# SHA-256 (sha256sum -c)\nba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad  iris-test-a.bin")
        let md5 = try await callTool(FileTools.checksum, [f], ["algo": "md5", "save": "1"])
        #expect(md5.text?.contains("900150983cd24fb0d6963f7d28e17f72") == true && md5.files.count == 1)
    }

    @Test func renamePlanAndUndo() async throws {
        let dir = scratchDir()
        let a = try write("IMG_0001.jpg", in: dir), b = try write("IMG_0002.jpg", in: dir)
        try write("Trip 1.jpg", in: dir, text: "someone else's")
        var v = ToolValues.resolved(FileTools.rename.options, stored: [:])
        v["pattern"] = "Trip {n}"
        let plan = try FileTools.renamePlan([a, b], values: v)
        #expect(plan.map(\.to.lastPathComponent) == ["Trip 1 (2).jpg", "Trip 2.jpg"]) // never onto an existing file
        v["pattern"] = "{date} {name}"
        let day = Date(timeIntervalSince1970: 1_780_000_000)
        let dated = try FileTools.renamePlan([a], values: v, dates: { _ in day })
        #expect(dated[0].to.lastPathComponent.hasSuffix(" IMG_0001.jpg") && dated[0].to.lastPathComponent.hasPrefix("2026-"))

        let e = testEngine()
        let job = await runJob(e, FileTools.rename, [a, b], ["pattern": "{n}-{name}", "case": "lower"])
        #expect(job.state == .done && job.canUndo)
        #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent("1-img_0001.jpg").path))
        e.undo(job)
        #expect(job.undone && FileManager.default.fileExists(atPath: a.path) && FileManager.default.fileExists(atPath: b.path))
        // A swap works (two-phase).
        let swap = try FileTools.applyMoves([ToolMove(from: a, to: b), ToolMove(from: b, to: a)])
        #expect(swap.count == 2)
    }

    @Test func folderWithItemsAndUndo() async throws {
        let dir = scratchDir()
        let a = try write("iris-test-a.txt", in: dir), b = try write("iris-test-b.txt", in: dir)
        let e = testEngine()
        let job = await runJob(e, FileTools.folder, [a, b], ["name": "iris-test-group"])
        let made = dir.appendingPathComponent("iris-test-group")
        #expect(job.state == .done && FileManager.default.fileExists(atPath: made.appendingPathComponent("iris-test-a.txt").path))
        #expect(!FileManager.default.fileExists(atPath: a.path))
        e.undo(job)
        #expect(FileManager.default.fileExists(atPath: a.path) && !FileManager.default.fileExists(atPath: made.path))
    }

    @Test func infoAndDuplicates() async throws {
        let dir = scratchDir()
        let img = try ToolFixtures.image(in: dir)
        let info = try await callTool(FileTools.info, [img])
        #expect(info.text?.contains("Dimensions: 640 × 480") == true)
        try write("one/x.bin", in: dir, text: "same bytes")
        try write("two/y.bin", in: dir, text: "same bytes")
        try write("two/z.bin", in: dir, text: "different!")
        let d = try await callTool(FileTools.duplicates, [dir])
        #expect(d.references.map(\.lastPathComponent).sorted() == ["x.bin", "y.bin"])
        #expect(d.text?.hasPrefix("1 set of duplicates") == true)
    }
}
