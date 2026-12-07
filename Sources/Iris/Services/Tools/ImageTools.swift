import AppKit
import CoreImage
import Foundation
import PDFKit
import Vision

/// Image tools: sips / ImageIO for anything macOS can read (HEIC, RAW), ImageMagick for
/// WebP/AVIF, crops and montages, Vision for text, codes and subjects, Core Image for
/// upscaling.
enum ImageTools {
    static let kinds: Set<ToolFileKind> = [.image, .raw]
    static let lossyFormats: Set<String> = ["jpeg", "heic", "webp", "avif"]

    static var all: [IrisTool] {
        [convert, resize, compress, crop, rotate, stripMetadata, removeBackground, extractText,
         toPDF, contactSheet, readCodes, upscale, palette, ExtraTools.watermark, ExtraTools.jpegKeepDates, ExtraTools.iconSet]
    }

    // MARK: Convert

    static let convert = IrisTool(
        id: "image.convert", title: "Convert image", summary: "JPEG, PNG, HEIC, WebP, AVIF or TIFF",
        symbol: "photo.on.rectangle.angled", category: .image, accepts: .files(kinds),
        options: [
            .choice("format", "Format", [("jpeg", "JPEG"), ("png", "PNG"), ("heic", "HEIC"), ("webp", "WebP"), ("avif", "AVIF"), ("tiff", "TIFF")]),
            .number("quality", "Quality", 90, min: 1, max: 100, unit: "%", visible: { lossyFormats.contains($0["format"]) }),
        ],
        keywords: "format heic jpg jpeg png webp avif tiff change type",
        verb: "Convert",
        run: { call in
            let format = call.values["format"]
            let ext = format == "jpeg" ? "jpg" : format
            let same = call.file.pathExtension.lowercased() == ext || (ext == "jpg" && call.file.pathExtension.lowercased() == "jpeg")
            let out = call.output(ToolNames.tagged(call.file, same ? "converted" : nil, ext: ext))
            let q = String(min(100, max(1, call.values.int("quality", 90))))
            if ["jpeg", "png", "heic", "tiff"].contains(format) {
                var args = ["-s", "format", format]
                if lossyFormats.contains(format) { args += ["-s", "formatOptions", q] }
                try await ToolBin.run("sips", args + [call.file.path, "--out", out.path])
            } else {
                let src = try await magickReadable(call.file, call)
                try await ToolBin.run("magick", [src.path, "-auto-orient", "-quality", q, out.path])
            }
            return product(out, from: call.file)
        })

    // MARK: Resize

    static let resize = IrisTool(
        id: "image.resize", title: "Resize", summary: "Longest side to a size; never enlarges",
        symbol: "arrow.down.right.and.arrow.up.left", category: .image, accepts: .files(kinds),
        options: [
            .choice("size", "Longest side", [("3840", "3840"), ("2560", "2560"), ("1920", "1920"), ("1280", "1280"), ("800", "800"), ("custom", "Custom")], default: "1920"),
            .number("px", "Pixels", 1600, min: 16, max: 30000, unit: "px", visible: { $0["size"] == "custom" }),
        ],
        keywords: "scale smaller shrink dimensions pixels",
        verb: "Resize",
        run: { call in
            let target = resizeTarget(call.values)
            if let s = ToolSupport.pixelSize(call.file), Int(max(s.width, s.height)) <= target {
                throw ToolError.nothing("\(call.file.lastPathComponent) is already \(Int(max(s.width, s.height))) px, not bigger than \(target) px.")
            }
            let isRaw = ToolFileKind.of(call.file) == .raw
            let out = call.output(ToolNames.tagged(call.file, "\(target)px", ext: isRaw ? "jpg" : nil))
            var args = ["-Z", String(target)]
            if isRaw { args += ["-s", "format", "jpeg", "-s", "formatOptions", "90"] }
            try await ToolBin.run("sips", args + [call.file.path, "--out", out.path])
            return product(out, from: call.file)
        })

    static func resizeTarget(_ v: ToolValues) -> Int {
        v["size"] == "custom" ? min(30000, max(16, v.int("px", 1600))) : v.int("size", 1920)
    }

    // MARK: Compress

    static let compress = IrisTool(
        id: "image.compress", title: "Compress image", summary: "Smaller file, same size in pixels",
        symbol: "arrow.down.to.line.compact", category: .image, accepts: .files(kinds),
        options: [
            // PNG (screenshots): High = lossless recompress; Medium / Small = 256 / 128 colours, dithered.
            .choice("format", "As", [("jpeg", "JPEG"), ("heic", "HEIC"), ("webp", "WebP"), ("png", "PNG")]),
            .choice("quality", "Quality", [("85", "High"), ("72", "Medium"), ("55", "Small")], default: "72"),
            .toggle("strip", "Remove metadata", false),
        ],
        keywords: "smaller size quality optimize shrink file",
        verb: "Compress",
        run: { call in
            let format = call.values["format"]
            let ext = format == "jpeg" ? "jpg" : format
            let out = call.output(ToolNames.tagged(call.file, "compressed", ext: ext))
            let src = try await magickReadable(call.file, call)
            var args = [src.path, "-auto-orient"]
            // Keeps the colour profile (P3 photos stay P3), drops everything else.
            if call.values.bool("strip") { args += ["+profile", "!icc,*"] }
            if format == "png" {
                // -quality 95 = zlib level 9 + adaptive filtering (lossless); a palette for the smaller sizes.
                let palette: [String] = switch call.values["quality"] {
                case "85": []
                case "55": ["-dither", "FloydSteinberg", "-colors", "128"]
                default: ["-dither", "FloydSteinberg", "-colors", "256"]
                }
                try await ToolBin.run("magick", args + palette + ["-quality", "95", (palette.isEmpty ? "" : "PNG8:") + out.path])
            } else {
                try await ToolBin.run("magick", args + ["-quality", call.values["quality"], out.path])
            }
            var p = product(out, from: call.file)
            p.note = ToolSupport.savings(from: ToolSupport.size(call.file), to: ToolSupport.size(out))
            return p
        })

    // MARK: Crop

    static let crop = IrisTool(
        id: "image.crop", title: "Crop to aspect", summary: "Centre crop to a ratio",
        symbol: "crop", category: .image, accepts: .files(kinds),
        options: [.choice("ratio", "Ratio", [("1:1", "1:1"), ("4:5", "4:5"), ("3:2", "3:2"), ("4:3", "4:3"), ("16:9", "16:9"), ("9:16", "9:16")])],
        keywords: "square instagram aspect ratio trim",
        verb: "Crop",
        run: { call in
            let ratio = call.values["ratio"]
            let src = try await magickReadable(call.file, call)
            let isRaw = ToolFileKind.of(call.file) == .raw
            let out = call.output(ToolNames.tagged(call.file, ratio.replacingOccurrences(of: ":", with: "x"), ext: isRaw ? "jpg" : nil))
            try await ToolBin.run("magick", [src.path, "-auto-orient", "-gravity", "center", "-crop", ratio, "+repage", "-quality", "94", out.path])
            return product(out, from: call.file)
        })

    // MARK: Rotate / flip

    static let rotate = IrisTool(
        id: "image.rotate", title: "Rotate or flip", summary: "90° either way, 180°, mirror",
        symbol: "rotate.right", category: .image, accepts: .files(kinds),
        options: [.choice("turn", "Turn", [("90", "Right 90°"), ("270", "Left 90°"), ("180", "180°"), ("flop", "Mirror"), ("flip", "Upside down")])],
        keywords: "rotate flip mirror turn orientation",
        verb: "Rotate",
        run: { call in
            let turn = call.values["turn"]
            let src = try await magickReadable(call.file, call)
            let isRaw = ToolFileKind.of(call.file) == .raw
            let tag = turn == "flop" || turn == "flip" ? "flipped" : "rotated"
            let out = call.output(ToolNames.tagged(call.file, tag, ext: isRaw ? "jpg" : nil))
            let op: [String] = turn == "flop" ? ["-flop"] : turn == "flip" ? ["-flip"] : ["-rotate", turn]
            try await ToolBin.run("magick", [src.path, "-auto-orient"] + op + ["-quality", "95", out.path])
            return product(out, from: call.file)
        })

    // MARK: Strip metadata

    static let stripMetadata = IrisTool(
        id: "image.strip", title: "Remove metadata", summary: "Camera, location and dates gone; orientation kept",
        symbol: "eye.slash", category: .image, accepts: .files([.image, .raw, .video]),
        options: [.choice("what", "Remove", [("all", "Everything"), ("gps", "Location only")])],
        requirement: .binary("exiftool"),
        keywords: "exif gps location privacy strip clean",
        verb: "Remove",
        run: { call in
            let gpsOnly = call.values["what"] == "gps"
            let out = call.output(ToolNames.tagged(call.file, gpsOnly ? "no location" : "no metadata"))
            let args = gpsOnly
                ? ["-q", "-q", "-gps:all=", "-xmp-exif:gps*=", "-o", out.path, call.file.path]
                : ["-q", "-q", "-all=", "-tagsfromfile", "@", "-Orientation", "-ICC_Profile", "-o", out.path, call.file.path]
            try await ToolBin.run("exiftool", args)
            guard FileManager.default.fileExists(atPath: out.path) else {
                throw ToolError.failed("exiftool couldn't write \(call.file.lastPathComponent).")
            }
            return product(out, from: call.file)
        })

    // MARK: Remove background (Vision)

    static let removeBackground = IrisTool(
        id: "image.cutout", title: "Remove background", summary: "Subject on transparent PNG (on-device)",
        symbol: "person.crop.rectangle", category: .image, accepts: .files(kinds),
        options: [.toggle("crop", "Crop to the subject", true)],
        keywords: "cutout subject lift transparent background mask",
        verb: "Remove background",
        run: { call in
            let image = try ToolSupport.uprightImage(call.file)
            let cut = try await Task.detached(priority: .userInitiated) { () throws -> CGImage in
                let request = VNGenerateForegroundInstanceMaskRequest()
                let handler = VNImageRequestHandler(cgImage: image)
                try handler.perform([request])
                guard let r = request.results?.first, !r.allInstances.isEmpty else {
                    throw ToolError.nothing("No subject found in the picture.")
                }
                let buffer = try r.generateMaskedImage(ofInstances: r.allInstances, from: handler,
                                                       croppedToInstancesExtent: call.values.bool("crop"))
                let ci = CIImage(cvPixelBuffer: buffer)
                guard let cg = CIContext().createCGImage(ci, from: ci.extent) else { throw ToolError.failed("Couldn't make the cut-out.") }
                return cg
            }.value
            let out = call.output(ToolNames.tagged(call.file, "cutout", ext: "png"))
            try ToolSupport.writePNG(cut, to: out)
            return product(out, from: call.file)
        })

    // MARK: Extract text (Vision OCR)

    static let extractText = IrisTool(
        id: "image.ocr", title: "Extract text", summary: "Text in the picture, copied and saved",
        symbol: "text.viewfinder", category: .image, accepts: .files(kinds),
        options: [.toggle("save", "Save a .txt next to it", true)],
        keywords: "ocr read text scan recognize copy",
        verb: "Extract",
        run: { call in
            let text = try await recognizeText(call.file)
            guard !text.isEmpty else { throw ToolError.nothing("No text found in \(call.file.lastPathComponent).") }
            var p = ToolProduct(text: text)
            if call.values.bool("save") {
                let out = call.output(ToolNames.tagged(call.file, "text", ext: "txt"))
                try Data(text.utf8).write(to: out)
                p.add(out, anchor: call.file)
            }
            return p
        })

    nonisolated static func recognizeText(_ url: URL) async throws -> String {
        let image = try ToolSupport.uprightImage(url)
        return try await Task.detached(priority: .userInitiated) {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = true
            request.automaticallyDetectsLanguage = true
            try VNImageRequestHandler(cgImage: image).perform([request])
            return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
        }.value
    }

    // MARK: Images → PDF

    static let toPDF = IrisTool(
        id: "image.pdf", title: "Images to PDF", summary: "One page per image, on the paper size you pick",
        symbol: "doc.richtext", category: .image, accepts: .files(kinds),
        options: [
            .choice("page", "Page", [("fit", "Fit image"), ("a4", "A4"), ("letter", "Letter"), ("legal", "Legal"), ("a5", "A5"), ("a3", "A3")]),
            .choice("margin", "Margin", [("0", "None"), ("18", "Small"), ("36", "Medium"), ("72", "Wide")], default: "18",
                    visible: { $0["page"] != "fit" }),
            .choice("quality", "Image quality", [("0.92", "High"), ("0.75", "Medium"), ("0.55", "Small")], default: "0.75"),
        ],
        mode: .together,
        keywords: "pdf combine scan document pages a4 letter paper print",
        verb: "Make PDF",
        run: { call in
            let q = Double(call.values["quality"]) ?? 0.75
            let paper = pageSize(call.values["page"])
            let margin = paper == nil ? 0 : CGFloat(call.values.int("margin", 18))
            let name = call.files.count == 1 ? "\(call.stem).pdf" : "\(call.stem) and \(call.files.count - 1) more.pdf"
            let out = call.output(name)
            guard let ctx = CGContext(out as CFURL, mediaBox: nil, [kCGPDFContextCreator: "Iris"] as CFDictionary) else {
                throw ToolError.failed("Couldn't write the PDF.")
            }
            for (i, f) in call.files.enumerated() {
                try Task.checkCancellation()
                // Big photos are drawn at up to 3000 px (plenty for print at A4), as JPEG data so
                // the PDF keeps the chosen compression.
                let cg = try jpegBacked(ToolSupport.uprightImage(f, maxPixel: 3000), quality: q)
                let size = CGSize(width: cg.width, height: cg.height)
                var page = CGRect(origin: .zero, size: paper ?? size)
                if paper != nil, size.width > size.height { page.size = CGSize(width: page.height, height: page.width) }
                ctx.beginPage(mediaBox: &page)
                ctx.interpolationQuality = .high
                ctx.draw(cg, in: fit(size, in: page.insetBy(dx: margin, dy: margin), upscale: true))
                ctx.endPage()
                call.progress(Double(i + 1) / Double(call.files.count))
            }
            ctx.closePDF()
            return product(out, from: call.files.first)
        })

    /// Paper sizes in points (portrait); nil = the image's own size.
    static func pageSize(_ id: String) -> CGSize? {
        switch id {
        case "a4": CGSize(width: 595, height: 842)
        case "letter": CGSize(width: 612, height: 792)
        case "legal": CGSize(width: 612, height: 1008)
        case "a5": CGSize(width: 420, height: 595)
        case "a3": CGSize(width: 842, height: 1191)
        default: nil
        }
    }

    /// `size` scaled to fit `box`, centred.
    static func fit(_ size: CGSize, in box: CGRect, upscale: Bool) -> CGRect {
        guard size.width > 0, size.height > 0 else { return box }
        var s = min(box.width / size.width, box.height / size.height)
        if !upscale { s = min(1, s) }
        let w = size.width * s, h = size.height * s
        return CGRect(x: box.midX - w / 2, y: box.midY - h / 2, width: w, height: h)
    }

    /// The image re-encoded as JPEG and decoded lazily from that data, so Quartz embeds the
    /// JPEG bytes (DCT) instead of a lossless copy.
    static func jpegBacked(_ image: CGImage, quality: Double) throws -> CGImage {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil) else { return image }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(dest), let provider = CGDataProvider(data: data),
              let jpeg = CGImage(jpegDataProviderSource: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        else { return image }
        return jpeg
    }

    // MARK: Contact sheet

    static let contactSheet = IrisTool(
        id: "image.sheet", title: "Contact sheet", summary: "A grid of thumbnails in one JPEG",
        symbol: "square.grid.3x3", category: .image, accepts: .files(kinds, min: 2),
        options: [
            .choice("columns", "Columns", [("3", "3"), ("4", "4"), ("5", "5"), ("6", "6")], default: "4"),
            .toggle("labels", "File names", true),
            .choice("background", "Background", [("#111111", "Dark"), ("#ffffff", "Light")]),
        ],
        mode: .together, requirement: .binary("magick"),
        keywords: "montage grid overview thumbnails proof",
        verb: "Make sheet",
        run: { call in
            // Thumbnails first through ImageIO (RAW, HEIC, orientation), then montage.
            let thumbs = try call.outputFolder("_thumbs")
            var inputs: [String] = []
            for (i, f) in call.files.enumerated() {
                try Task.checkCancellation()
                // One folder per position keeps the order and the plain name for the label.
                let slot = thumbs.appendingPathComponent(String(format: "%04d", i), isDirectory: true)
                try FileManager.default.createDirectory(at: slot, withIntermediateDirectories: true)
                let t = slot.appendingPathComponent("\(ToolNames.stem(f)).jpg")
                try ToolSupport.writeJPEG(try ToolSupport.uprightImage(f, maxPixel: 480), to: t, quality: 0.88)
                inputs.append(t.path)
                call.progress(0.8 * Double(i + 1) / Double(call.files.count))
            }
            let dark = call.values["background"] != "#ffffff"
            let out = call.output("\(call.stem) contact sheet.jpg")
            var args = ["montage"]
            if call.values.bool("labels") {
                args += ["-font", labelFont, "-label", "%t", "-fill", dark ? "#e6e6e6" : "#222222", "-pointsize", "13"]
            }
            args += inputs
            args += ["-tile", "\(call.values.int("columns", 4))x", "-geometry", "400x400+14+14",
                     "-background", call.values["background"], "-quality", "90", out.path]
            try await ToolBin.run("magick", args)
            try? FileManager.default.removeItem(at: thumbs)
            return product(out, from: call.files.first)
        })

    // MARK: Read QR / barcodes

    static let readCodes = IrisTool(
        id: "image.codes", title: "Read QR / barcodes", summary: "What the codes in the picture say",
        symbol: "qrcode.viewfinder", category: .image, accepts: .files(kinds),
        keywords: "qr barcode scan code read link",
        verb: "Read",
        run: { call in
            let image = try ToolSupport.uprightImage(call.file, maxPixel: 4000)
            let found: [String] = try await Task.detached(priority: .userInitiated) {
                let request = VNDetectBarcodesRequest()
                try VNImageRequestHandler(cgImage: image).perform([request])
                var seen: [String] = []
                for r in request.results ?? [] {
                    guard let s = r.payloadStringValue, !seen.contains(s) else { continue }
                    seen.append(s)
                }
                return seen
            }.value
            guard !found.isEmpty else { throw ToolError.nothing("No QR code or barcode found in \(call.file.lastPathComponent).") }
            return ToolProduct(text: found.joined(separator: "\n"))
        })

    // MARK: Upscale (Core Image)

    static let upscale = IrisTool(
        id: "image.upscale", title: "Upscale", summary: "×2–×4 with Lanczos resampling",
        symbol: "arrow.up.left.and.arrow.down.right", category: .image, accepts: .files(kinds),
        options: [.choice("factor", "Scale", [("2", "×2"), ("3", "×3"), ("4", "×4")])],
        keywords: "enlarge bigger upscale scale up",
        verb: "Upscale",
        run: { call in
            let factor = Double(call.values.int("factor", 2))
            let image = try ToolSupport.uprightImage(call.file)
            guard Double(max(image.width, image.height)) * factor <= 16384 else {
                throw ToolError.failed("Too big: \(call.file.lastPathComponent) would be over 16384 px.")
            }
            let scaled: CGImage = try await Task.detached(priority: .userInitiated) {
                let f = CIFilter(name: "CILanczosScaleTransform")!
                f.setValue(CIImage(cgImage: image), forKey: kCIInputImageKey)
                f.setValue(factor, forKey: kCIInputScaleKey)
                f.setValue(1.0, forKey: kCIInputAspectRatioKey)
                guard let out = f.outputImage,
                      let cg = CIContext().createCGImage(out, from: CGRect(x: 0, y: 0, width: Double(image.width) * factor,
                                                                          height: Double(image.height) * factor).integral)
                else { throw ToolError.failed("Couldn't upscale \(call.file.lastPathComponent).") }
                return cg
            }.value
            let png = ["png", "tif", "tiff", "gif"].contains(call.file.pathExtension.lowercased())
            let out = call.output(ToolNames.tagged(call.file, "x\(Int(factor))", ext: png ? "png" : "jpg"))
            if png { try ToolSupport.writePNG(scaled, to: out) } else { try ToolSupport.writeJPEG(scaled, to: out, quality: 0.93) }
            return product(out, from: call.file)
        })

    // MARK: Palette

    static let palette = IrisTool(
        id: "image.palette", title: "Colour palette", summary: "The main colours, as hex",
        symbol: "paintpalette", category: .image, accepts: .files(kinds),
        options: [.choice("count", "Colours", [("5", "5"), ("8", "8"), ("12", "12")])],
        requirement: .binary("magick"),
        keywords: "colors colours hex swatches dominant",
        verb: "Extract",
        run: { call in
            let thumb = call.output("_palette-src.png")
            try ToolSupport.writePNG(try ToolSupport.uprightImage(call.file, maxPixel: 256), to: thumb)
            let out = try await ToolBin.run("magick", [thumb.path, "-colors", String(call.values.int("count", 5)),
                                                       "-depth", "8", "-format", "%c", "histogram:info:-"])
            try? FileManager.default.removeItem(at: thumb)
            let colors = parseHistogram(out.stdout)
            guard !colors.isEmpty else { throw ToolError.nothing("Couldn't read colours from \(call.file.lastPathComponent).") }
            let total = colors.reduce(0) { $0 + $1.count }
            let lines = colors.map { "\($0.hex)  \(Int((Double($0.count) / Double(max(total, 1)) * 100).rounded())) %" }
            return ToolProduct(text: lines.joined(separator: "\n"), swatches: colors.map(\.hex))
        })

    /// `magick … histogram:info:-` lines → colours, most used first.
    static func parseHistogram(_ s: String) -> [(hex: String, count: Int)] {
        var r: [(String, Int)] = []
        for line in s.split(whereSeparator: \.isNewline) {
            let t = line.trimmingCharacters(in: .whitespaces)
            guard let colon = t.firstIndex(of: ":"), let count = Int(t[..<colon].trimmingCharacters(in: .whitespaces)),
                  let hash = t.range(of: "#") else { continue }
            let hex = String(t[hash.lowerBound...].prefix(7)).uppercased()
            guard hex.count == 7 else { continue }
            r.append((hex, count))
        }
        return r.sorted { $0.1 > $1.1 }.map { (hex: $0.0, count: $0.1) }
    }

    // MARK: Helpers

    /// ImageMagick has no default font on a stock Mac: point it at a system one.
    static var labelFont: String {
        ["/System/Library/Fonts/Helvetica.ttc", "/System/Library/Fonts/SFNS.ttf", "/System/Library/Fonts/Geneva.ttf"]
            .first { FileManager.default.fileExists(atPath: $0) } ?? "Helvetica"
    }

    static func product(_ url: URL, from input: URL?) -> ToolProduct {
        var p = ToolProduct()
        p.add(url, anchor: input)
        return p
    }

    /// A path ImageMagick can read: RAW goes through ImageIO (sips) to a TIFF first.
    static func magickReadable(_ url: URL, _ call: ToolCall) async throws -> URL {
        _ = try ToolBin.require("magick")
        guard ToolFileKind.of(url) == .raw else { return url }
        let tmp = call.output("_src-\(ToolNames.stem(url)).tiff")
        try await ToolBin.run("sips", ["-s", "format", "tiff", url.path, "--out", tmp.path])
        return tmp
    }
}
