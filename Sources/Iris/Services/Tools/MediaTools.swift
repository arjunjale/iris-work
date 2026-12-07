import AVFoundation
import Foundation
import Speech

/// Video and audio tools: ffmpeg (progress from `-progress pipe:1`), afconvert as the
/// fallback for plain audio, the Speech framework for on-device transcription.
enum MediaTools {
    static var video: [IrisTool] { [compressVideo, toMP4, trimVideo, extractAudio, gif, frames, mute, rotateVideo, speed] }
    static var audio: [IrisTool] { [convertAudio, trimAudio, normalize, transcribe, ExtraTools.waveform] }

    private static let ffmpeg = ToolRequirement.binaries(["ffmpeg", "ffprobe"])

    // MARK: Compress

    static let compressVideo = IrisTool(
        id: "video.compress", title: "Compress video", summary: "H.264 or HEVC at a chosen size",
        symbol: "film", category: .video, accepts: .files([.video]),
        options: [
            .choice("codec", "Codec", [("h264", "H.264"), ("hevc", "HEVC")]),
            .choice("quality", "Quality", [("high", "High"), ("balanced", "Balanced"), ("small", "Small")], default: "balanced"),
            .choice("height", "Max size", [("0", "Original"), ("2160", "4K"), ("1080", "1080p"), ("720", "720p"), ("480", "480p")], default: "1080"),
        ],
        requirement: ffmpeg,
        keywords: "smaller mp4 h264 hevc h265 shrink encode",
        verb: "Compress",
        run: { call in
            let out = call.output(ToolNames.tagged(call.file, "compressed", ext: "mp4"))
            let d = await ToolSupport.duration(of: call.file)
            var args = ["-i", call.file.path]
            if let f = scaleFilter(call.values.int("height")) { args += ["-vf", f] }
            args += videoCodecArgs(call.values["codec"], crf: crf(call.values))
            args += ["-c:a", "aac", "-b:a", "160k", "-movflags", "+faststart", out.path]
            try await ToolSupport.ffmpeg(args, duration: d, progress: call.progress)
            var p = ImageTools.product(out, from: call.file)
            p.note = ToolSupport.savings(from: ToolSupport.size(call.file), to: ToolSupport.size(out))
            return p
        })

    static func crf(_ v: ToolValues) -> Int {
        let hevc = v["codec"] == "hevc"
        switch v["quality"] {
        case "high": return hevc ? 22 : 20
        case "small": return hevc ? 30 : 28
        default: return hevc ? 26 : 23
        }
    }

    static func videoCodecArgs(_ codec: String, crf: Int) -> [String] {
        codec == "hevc"
            ? ["-c:v", "libx265", "-preset", "medium", "-crf", String(crf), "-tag:v", "hvc1", "-pix_fmt", "yuv420p", "-x265-params", "log-level=error"]
            : ["-c:v", "libx264", "-preset", "medium", "-crf", String(crf), "-pix_fmt", "yuv420p"]
    }

    /// Bounds the SHORT side (a portrait clip keeps its shape, like the the worker); never enlarges.
    static func scaleFilter(_ short: Int) -> String? {
        guard short > 0 else { return nil }
        return "scale=w='if(gte(iw,ih),-2,min(\(short),iw))':h='if(gte(iw,ih),min(\(short),ih),-2)'"
    }

    // MARK: Convert to MP4

    static let toMP4 = IrisTool(
        id: "video.mp4", title: "Convert to MP4", summary: "Repackages when it can, re-encodes when it must",
        symbol: "arrow.triangle.2.circlepath", category: .video, accepts: .files([.video]),
        options: [.choice("mode", "Re-encode", [("auto", "Only if needed"), ("always", "Always")])],
        requirement: ffmpeg,
        keywords: "mp4 mov mkv avi webm remux convert format",
        verb: "Convert",
        run: { call in
            let isMP4 = call.file.pathExtension.lowercased() == "mp4"
            let out = call.output(ToolNames.tagged(call.file, isMP4 ? "converted" : nil, ext: "mp4"))
            let c = await ToolSupport.codecs(of: call.file)
            let copyable = ["h264", "hevc"].contains(c["video"] ?? "") && ["aac", "mp3", "alac", nil].contains(c["audio"])
            let d = await ToolSupport.duration(of: call.file)
            var args = ["-i", call.file.path, "-map", "0:v:0", "-map", "0:a?"]
            if copyable && call.values["mode"] == "auto" {
                args += ["-c", "copy"]
                if c["video"] == "hevc" { args += ["-tag:v", "hvc1"] }
            } else {
                args += videoCodecArgs("h264", crf: 20) + ["-c:a", "aac", "-b:a", "192k"]
            }
            try await ToolSupport.ffmpeg(args + ["-movflags", "+faststart", out.path], duration: d, progress: call.progress)
            var p = ImageTools.product(out, from: call.file)
            p.note = copyable && call.values["mode"] == "auto" ? "Repackaged without re-encoding" : "Re-encoded as H.264"
            return p
        })

    // MARK: Trim (video + audio)

    static let trimVideo = trim(id: "video.trim", category: .video, kinds: [.video])
    static let trimAudio = trim(id: "audio.trim", category: .audio, kinds: [.audio])

    static func trim(id: String, category: ToolCategory, kinds: Set<ToolFileKind>) -> IrisTool { IrisTool(
        id: id, title: "Trim", summary: "Keep from a start time to an end time",
        symbol: "timeline.selection", category: category, accepts: .files(kinds),
        options: [
            .text("start", "Start", placeholder: "0:00", default: "0:00"),
            .text("end", "End", placeholder: "end", default: "", help: "Leave empty for the end"),
            .choice("mode", "Cut", [("exact", "Exact"), ("fast", "Fast (keyframes)")]),
        ],
        requirement: ffmpeg,
        keywords: "cut clip start end shorten audio video",
        verb: "Trim",
        run: { call in
            guard let start = ToolSupport.seconds(call.values["start"].isEmpty ? "0" : call.values["start"]) else {
                throw ToolError.failed("Start “\(call.values["start"])” isn't a time. Use 1:30 or 90.")
            }
            let endText = call.values["end"]
            let end = endText.isEmpty ? nil : ToolSupport.seconds(endText)
            if !endText.isEmpty, end == nil { throw ToolError.failed("End “\(endText)” isn't a time. Use 1:30 or 90.") }
            let d = await ToolSupport.duration(of: call.file)
            if let d, start >= d { throw ToolError.failed("Start is past the end (\(ToolSupport.clock(d))).") }
            if let end, end <= start { throw ToolError.failed("End must come after the start.") }
            let isVideo = ToolFileKind.of(call.file) == .video
            let out = call.output(ToolNames.tagged(call.file, "trimmed"))
            var args = ["-ss", String(start)]
            if let end { args += ["-to", String(end)] }
            args += ["-i", call.file.path]
            if call.values["mode"] == "fast" {
                args += ["-map", "0", "-c", "copy", "-avoid_negative_ts", "make_zero"]
            } else if isVideo {
                args += videoCodecArgs("h264", crf: 18) + ["-c:a", "aac", "-b:a", "192k"]
            }
            let length = (end ?? d ?? 0) - start
            try await ToolSupport.ffmpeg(args + [out.path], duration: length > 0 ? length : nil, progress: call.progress)
            return ImageTools.product(out, from: call.file)
        })
    }

    // MARK: Extract audio

    static let extractAudio = IrisTool(
        id: "video.audio", title: "Extract audio", summary: "The soundtrack as M4A, MP3 or WAV",
        symbol: "waveform", category: .video, accepts: .files([.video]),
        options: [.choice("format", "Format", [("m4a", "M4A"), ("mp3", "MP3"), ("wav", "WAV")])],
        requirement: ffmpeg,
        keywords: "audio sound mp3 m4a wav soundtrack rip",
        verb: "Extract",
        run: { call in
            let c = await ToolSupport.codecs(of: call.file)
            guard let audio = c["audio"] else { throw ToolError.nothing("\(call.file.lastPathComponent) has no sound.") }
            let format = call.values["format"]
            let out = call.output(ToolNames.tagged(call.file, nil, ext: format))
            var args = ["-i", call.file.path, "-vn", "-map", "0:a:0"]
            switch format {
            case "mp3": args += ["-c:a", "libmp3lame", "-q:a", "2"]
            case "wav": args += ["-c:a", "pcm_s16le"]
            default: args += audio == "aac" ? ["-c:a", "copy"] : ["-c:a", "aac", "-b:a", "256k"]
            }
            try await ToolSupport.ffmpeg(args + [out.path], duration: await ToolSupport.duration(of: call.file), progress: call.progress)
            return ImageTools.product(out, from: call.file)
        })

    // MARK: GIF

    static let gif = IrisTool(
        id: "video.gif", title: "Make GIF", summary: "A looping GIF with its own palette",
        symbol: "photo.stack", category: .video, accepts: .files([.video]),
        options: [
            .text("start", "Start", placeholder: "0:00", default: "0:00"),
            .choice("length", "Length", [("3", "3 s"), ("5", "5 s"), ("10", "10 s"), ("0", "Whole")], default: "5"),
            .choice("fps", "Frames/s", [("10", "10"), ("15", "15"), ("24", "24")], default: "15"),
            .choice("width", "Width", [("320", "320"), ("480", "480"), ("640", "640"), ("800", "800")], default: "480"),
        ],
        requirement: ffmpeg,
        keywords: "gif animation loop meme",
        verb: "Make GIF",
        run: { call in
            let start = ToolSupport.seconds(call.values["start"]) ?? 0
            let length = Double(call.values.int("length", 5))
            let out = call.output(ToolNames.tagged(call.file, nil, ext: "gif"))
            var args = ["-ss", String(start)]
            if length > 0 { args += ["-t", String(length)] }
            let fps = call.values.int("fps", 15), w = call.values.int("width", 480)
            args += ["-i", call.file.path, "-filter_complex",
                     "fps=\(fps),scale=\(w):-1:flags=lanczos,split[a][b];[a]palettegen=stats_mode=diff[p];[b][p]paletteuse=dither=sierra2_4a",
                     "-loop", "0", out.path]
            let d = await ToolSupport.duration(of: call.file)
            try await ToolSupport.ffmpeg(args, duration: length > 0 ? length : d.map { $0 - start }, progress: call.progress)
            return ImageTools.product(out, from: call.file)
        })

    // MARK: Frames

    static let frames = IrisTool(
        id: "video.frames", title: "Extract frames", summary: "A poster frame, or stills at intervals",
        symbol: "photo.on.rectangle", category: .video, accepts: .files([.video]),
        options: [
            .choice("mode", "Take", [("poster", "One frame"), ("every", "Every N seconds"), ("count", "N frames")]),
            .text("at", "At", placeholder: "0:01", default: "0:01", visible: { $0["mode"] == "poster" }),
            .number("every", "Every", 5, min: 1, max: 3600, unit: "s", visible: { $0["mode"] == "every" }),
            .number("count", "Frames", 12, min: 2, max: 500, visible: { $0["mode"] == "count" }),
            .choice("format", "As", [("jpg", "JPEG"), ("png", "PNG")]),
        ],
        requirement: ffmpeg,
        keywords: "still screenshot thumbnail poster frame image",
        verb: "Extract",
        run: { call in
            let ext = call.values["format"] == "png" ? "png" : "jpg"
            let quality = ext == "jpg" ? ["-q:v", "2"] : []
            let d = await ToolSupport.duration(of: call.file)
            switch call.values["mode"] {
            case "poster":
                let at = ToolSupport.seconds(call.values["at"]) ?? 0
                if let d, at >= d { throw ToolError.failed("\(ToolSupport.clock(at)) is past the end (\(ToolSupport.clock(d))).") }
                let out = call.output(ToolNames.tagged(call.file, "frame \(ToolSupport.clock(at).replacingOccurrences(of: ":", with: "."))", ext: ext))
                try await ToolSupport.ffmpeg(["-ss", String(at), "-i", call.file.path, "-frames:v", "1"] + quality + [out.path], duration: nil, progress: call.progress)
                return ImageTools.product(out, from: call.file)
            default:
                let rate: String
                if call.values["mode"] == "every" {
                    rate = "1/\(max(1, call.values.int("every", 5)))"
                } else {
                    guard let d, d > 0 else { throw ToolError.failed("Can't tell how long \(call.file.lastPathComponent) is.") }
                    rate = String(format: "%.6f", Double(max(2, call.values.int("count", 12))) / d)
                }
                let dir = try call.outputFolder("\(call.stem) frames")
                try await ToolSupport.ffmpeg(["-i", call.file.path, "-vf", "fps=\(rate)"] + quality + [dir.appendingPathComponent("\(call.stem) %04d.\(ext)").path],
                                             duration: d, progress: call.progress)
                let n = (try? FileManager.default.contentsOfDirectory(atPath: dir.path).count) ?? 0
                guard n > 0 else { throw ToolError.nothing("No frames came out of \(call.file.lastPathComponent).") }
                var p = ImageTools.product(dir, from: call.file)
                p.note = "\(n) frames"
                return p
            }
        })

    // MARK: Mute

    static let mute = IrisTool(
        id: "video.mute", title: "Remove sound", summary: "Same video, no audio track",
        symbol: "speaker.slash", category: .video, accepts: .files([.video]),
        requirement: ffmpeg,
        keywords: "mute silent audio remove sound",
        verb: "Remove sound",
        run: { call in
            let out = call.output(ToolNames.tagged(call.file, "muted"))
            try await ToolSupport.ffmpeg(["-i", call.file.path, "-map", "0", "-map", "-0:a", "-c", "copy", out.path],
                                         duration: await ToolSupport.duration(of: call.file), progress: call.progress)
            return ImageTools.product(out, from: call.file)
        })

    // MARK: Rotate (lossless: display matrix)

    static let rotateVideo = IrisTool(
        id: "video.rotate", title: "Rotate video", summary: "Lossless: changes how players turn it",
        symbol: "rotate.right", category: .video, accepts: .files([.video]),
        options: [.choice("turn", "Turn", [("90", "Right 90°"), ("-90", "Left 90°"), ("180", "180°")])],
        requirement: ffmpeg,
        keywords: "rotate turn portrait landscape sideways",
        verb: "Rotate",
        run: { call in
            // ffmpeg's display rotation is counter-clockwise; "Right" turns clockwise.
            let current = await ToolSupport.rotation(of: call.file)
            let next = ((current - (Int(call.values["turn"]) ?? 90)) % 360 + 540) % 360 - 180
            let out = call.output(ToolNames.tagged(call.file, "rotated"))
            try await ToolSupport.ffmpeg(["-display_rotation", String(next), "-i", call.file.path, "-map", "0", "-c", "copy", out.path],
                                         duration: await ToolSupport.duration(of: call.file), progress: call.progress)
            return ImageTools.product(out, from: call.file)
        })

    // MARK: Speed

    static let speed = IrisTool(
        id: "video.speed", title: "Change speed", summary: "Slow motion or time-lapse; pitch kept",
        symbol: "gauge.with.dots.needle.67percent", category: .video, accepts: .files([.video]),
        options: [
            .choice("factor", "Speed", [("0.25", "×¼"), ("0.5", "×½"), ("1.5", "×1.5"), ("2", "×2"), ("4", "×4")], default: "2"),
            .toggle("audio", "Keep sound", true),
        ],
        requirement: ffmpeg,
        keywords: "slow motion fast timelapse speed up",
        verb: "Change speed",
        run: { call in
            let f = Double(call.values["factor"]) ?? 2
            let out = call.output(ToolNames.tagged(call.file, "x\(call.values["factor"])", ext: "mp4"))
            var args = ["-i", call.file.path, "-filter:v", "setpts=PTS/\(f)"]
            let hasAudio = await ToolSupport.codecs(of: call.file)["audio"] != nil
            if call.values.bool("audio") && hasAudio {
                args += ["-filter:a", atempo(f), "-c:a", "aac", "-b:a", "160k"]
            } else {
                args += ["-an"]
            }
            args += videoCodecArgs("h264", crf: 20) + ["-movflags", "+faststart", out.path]
            let d = await ToolSupport.duration(of: call.file)
            try await ToolSupport.ffmpeg(args, duration: d.map { $0 / f }, progress: call.progress)
            return ImageTools.product(out, from: call.file)
        })

    /// atempo takes 0.5…2 per stage on older ffmpeg: chain stages.
    static func atempo(_ f: Double) -> String {
        var stages: [String] = [], r = f
        while r > 2 { stages.append("atempo=2"); r /= 2 }
        while r < 0.5 { stages.append("atempo=0.5"); r /= 0.5 }
        stages.append("atempo=\(r)")
        return stages.joined(separator: ",")
    }

    // MARK: Audio: convert

    static let convertAudio = IrisTool(
        id: "audio.convert", title: "Convert audio", summary: "M4A, MP3, WAV, FLAC or AIFF",
        symbol: "waveform.badge.magnifyingglass", category: .audio, accepts: .files([.audio]),
        options: [.choice("format", "Format", [("m4a", "M4A"), ("mp3", "MP3"), ("wav", "WAV"), ("flac", "FLAC"), ("aiff", "AIFF")])],
        keywords: "mp3 m4a aac wav flac aiff format",
        verb: "Convert",
        run: { call in
            let format = call.values["format"]
            let same = call.file.pathExtension.lowercased() == format
            let out = call.output(ToolNames.tagged(call.file, same ? "converted" : nil, ext: format))
            if ToolBin.find("ffmpeg") != nil {
                let codec: [String] = switch format {
                case "mp3": ["-c:a", "libmp3lame", "-q:a", "2"]
                case "wav": ["-c:a", "pcm_s16le"]
                case "flac": ["-c:a", "flac"]
                case "aiff": ["-c:a", "pcm_s16be"]
                default: ["-c:a", "aac", "-b:a", "256k"]
                }
                try await ToolSupport.ffmpeg(["-i", call.file.path, "-vn", "-map", "0:a:0"] + codec + [out.path],
                                             duration: await ToolSupport.duration(of: call.file), progress: call.progress)
            } else {
                // Without ffmpeg: Core Audio's afconvert (no MP3 / FLAC encoder there).
                let spec: [String] = switch format {
                case "m4a": ["-f", "m4af", "-d", "aac", "-b", "256000"]
                case "wav": ["-f", "WAVE", "-d", "LEI16"]
                case "aiff": ["-f", "AIFF", "-d", "BEI16"]
                default: throw ToolError.missing(ToolBin.missingMessage(["ffmpeg"]) ?? "Needs ffmpeg.")
                }
                try await ToolBin.run("afconvert", spec + [call.file.path, out.path])
            }
            return ImageTools.product(out, from: call.file)
        })

    // MARK: Normalize loudness

    static let normalize = IrisTool(
        id: "media.loudness", title: "Normalize loudness", summary: "Even, standard loudness (EBU R128)",
        symbol: "speaker.wave.2", category: .audio, accepts: .files([.audio, .video]),
        options: [.choice("target", "Target", [("-16", "Voice / podcast"), ("-14", "Music / streaming"), ("-23", "Broadcast")])],
        requirement: ffmpeg,
        keywords: "loudness volume louder normalize level podcast",
        verb: "Normalize",
        run: { call in
            let isVideo = ToolFileKind.of(call.file) == .video
            let ext = call.file.pathExtension.lowercased()
            let audioCodec: [String]
            var outExt = ext
            switch ext {
            case "mp3": audioCodec = ["-c:a", "libmp3lame", "-q:a", "2"]
            case "wav": audioCodec = ["-c:a", "pcm_s16le"]
            case "flac": audioCodec = ["-c:a", "flac"]
            case "aif", "aiff": audioCodec = ["-c:a", "pcm_s16be"]
            default:
                audioCodec = ["-c:a", "aac", "-b:a", "256k"]
                if !isVideo { outExt = "m4a" }
            }
            let out = call.output(ToolNames.tagged(call.file, "normalized", ext: outExt))
            var args = ["-i", call.file.path, "-af", "loudnorm=I=\(call.values["target"]):TP=-1.5:LRA=11", "-ar", "48000"]
            if isVideo { args += ["-map", "0:v?", "-map", "0:a:0", "-c:v", "copy"] } else { args += ["-vn"] }
            try await ToolSupport.ffmpeg(args + audioCodec + [out.path], duration: await ToolSupport.duration(of: call.file), progress: call.progress)
            return ImageTools.product(out, from: call.file)
        })

    // MARK: Transcribe

    static let transcribe = IrisTool(
        id: "media.transcribe", title: "Transcribe", summary: "Speech to text and .srt subtitles, on-device",
        symbol: "captions.bubble", category: .audio, accepts: .files([.audio, .video]),
        options: [
            .choice("language", "Language", MediaTranscriber.languageChoices, default: MediaTranscriber.defaultLanguage),
            .toggle("txt", "Save .txt", true),
            .toggle("srt", "Save .srt subtitles", true),
        ],
        requirement: .speech,
        keywords: "speech text subtitles captions srt dictation transcript",
        verb: "Transcribe",
        run: { call in
            let segments = try await MediaTranscriber.transcribe(call.file, language: call.values["language"], workDir: call.workDir,
                                                                 progress: call.progress)
            let text = MediaTranscriber.plainText(segments)
            guard !text.isEmpty else { throw ToolError.nothing("No speech found in \(call.file.lastPathComponent).") }
            var p = ToolProduct(text: text)
            if call.values.bool("txt") {
                let out = call.output(ToolNames.tagged(call.file, "transcript", ext: "txt"))
                try Data(text.utf8).write(to: out)
                p.add(out, anchor: call.file)
            }
            if call.values.bool("srt") {
                let out = call.output(ToolNames.tagged(call.file, nil, ext: "srt"))
                try Data(MediaTranscriber.srt(segments).utf8).write(to: out)
                p.add(out, anchor: call.file)
            }
            return p
        })
}

/// On-device speech-to-text with SpeechAnalyzer (macOS 26), long-form, word timings.
enum MediaTranscriber {
    struct Word: Equatable, Sendable {
        let text: String
        let start: Double
        let end: Double
    }

    struct Segment: Equatable, Sendable {
        var text: String
        var start: Double
        var end: Double
    }

    static let languageChoices: [(String, String)] = [
        ("en-US", "English (US)"), ("en-GB", "English (UK)"), ("es-ES", "Spanish"), ("fr-FR", "French"),
        ("de-DE", "German"), ("it-IT", "Italian"), ("pt-BR", "Portuguese"), ("ja-JP", "Japanese"),
        ("ko-KR", "Korean"), ("zh-CN", "Chinese"),
    ]

    static var defaultLanguage: String {
        let id = Locale.current.identifier.replacingOccurrences(of: "_", with: "-")
        return languageChoices.first { $0.0 == id }?.0 ?? languageChoices.first { $0.0.hasPrefix(Locale.current.language.languageCode?.identifier ?? "en") }?.0 ?? "en-US"
    }

    static var problem: String? {
        SpeechTranscriber.isAvailable ? nil : "On-device transcription isn't available on this Mac."
    }

    static func transcribe(_ url: URL, language: String, workDir: URL,
                           progress: @escaping @Sendable (Double) -> Void) async throws -> [Segment] {
        guard let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: language)) else {
            throw ToolError.unavailable("Transcription doesn't support \(Locale.current.localizedString(forIdentifier: language) ?? language) yet.")
        }
        let transcriber = SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [],
                                            attributeOptions: [.audioTimeRange])
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            // First use of a language: macOS downloads its model (once).
            try await request.downloadAndInstall()
        }
        let audioURL = try await readableAudio(url, workDir: workDir)
        let file: AVAudioFile
        do { file = try AVAudioFile(forReading: audioURL) } catch {
            throw ToolError.failed("Can't read the sound in \(url.lastPathComponent).")
        }
        let total = Double(file.length) / max(file.processingFormat.sampleRate, 1)
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        let collector = Task { () throws -> [Word] in
            var words: [Word] = []
            for try await result in transcriber.results {
                for run in result.text.runs {
                    let piece = String(result.text[run.range].characters)
                    if let r = run.audioTimeRange {
                        words.append(Word(text: piece, start: r.start.seconds, end: r.end.seconds))
                        if total > 0 { progress(min(0.99, r.end.seconds / total)) }
                    } else if !piece.trimmingCharacters(in: .whitespaces).isEmpty, let last = words.last {
                        words.append(Word(text: piece, start: last.end, end: last.end))
                    }
                }
            }
            return words
        }
        do {
            try await withTaskCancellationHandler {
                if let end = try await analyzer.analyzeSequence(from: file) {
                    try await analyzer.finalizeAndFinish(through: end)
                } else {
                    await analyzer.cancelAndFinishNow()
                }
            } onCancel: {
                Task { await analyzer.cancelAndFinishNow() }
            }
        } catch {
            collector.cancel()
            throw error
        }
        try Task.checkCancellation()
        return cues(try await collector.value)
    }

    /// Video, or audio AVAudioFile can't open: a mono 16 kHz WAV (ffmpeg) first.
    static func readableAudio(_ url: URL, workDir: URL) async throws -> URL {
        if ToolFileKind.of(url) == .audio, (try? AVAudioFile(forReading: url)) != nil { return url }
        guard ToolBin.find("ffmpeg") != nil else {
            throw ToolError.missing(ToolBin.missingMessage(["ffmpeg"]) ?? "Needs ffmpeg to read video sound.")
        }
        let wav = IrisPaths.unique("_speech.wav", in: workDir)
        do {
            try await ToolSupport.ffmpeg(["-i", url.path, "-vn", "-map", "0:a:0", "-ac", "1", "-ar", "16000", "-c:a", "pcm_s16le", wav.path],
                                         duration: nil, progress: { _ in })
        } catch {
            throw ToolError.nothing("\(url.lastPathComponent) has no sound to transcribe.")
        }
        return wav
    }

    /// Words → subtitle cues: at most ~6 s or ~84 characters, ending early at a
    /// sentence end once there's some text.
    static func cues(_ words: [Word]) -> [Segment] {
        var out: [Segment] = []
        var cur: Segment?
        for w in words {
            let piece = w.text
            if var c = cur {
                c.text += piece
                c.end = max(c.end, w.end)
                cur = c
            } else {
                guard !piece.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
                cur = Segment(text: piece, start: w.start, end: w.end)
            }
            guard let c = cur else { continue }
            let t = c.text.trimmingCharacters(in: .whitespaces)
            let sentenceEnd = t.last.map { ".?!…。？！".contains($0) } ?? false
            if c.end - c.start >= 6 || t.count >= 84 || (sentenceEnd && t.count >= 24) {
                out.append(Segment(text: t, start: c.start, end: c.end))
                cur = nil
            }
        }
        if let c = cur, !c.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            out.append(Segment(text: c.text.trimmingCharacters(in: .whitespaces), start: c.start, end: c.end))
        }
        return out
    }

    static func plainText(_ segments: [Segment]) -> String {
        segments.map(\.text).joined(separator: " ").replacingOccurrences(of: "  ", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func srt(_ segments: [Segment]) -> String {
        segments.enumerated().map { i, s in
            "\(i + 1)\n\(ToolSupport.srtTime(s.start)) --> \(ToolSupport.srtTime(max(s.end, s.start + 0.5)))\n\(s.text)\n"
        }.joined(separator: "\n")
    }
}
