import AppKit
import Foundation
import SwiftUI
import UniformTypeIdentifiers

// The Tools engine's vocabulary (DECISIONS I-34). A tool is a value: what it takes, its
// options with defaults, and an async `run` that writes into a private
// work folder. The engine (ToolEngine.swift) decides where outputs end up, so no tool
// ever writes next to an original itself, and none can overwrite one.

/// The Tools page's groups, in display order.
enum ToolCategory: String, CaseIterable, Identifiable, Sendable {
    case image, video, audio, pdf, document, files
    var id: String { rawValue }

    var title: String {
        switch self {
        case .image: "Images"
        case .video: "Video"
        case .audio: "Audio & speech"
        case .pdf: "PDF"
        case .document: "Text & documents"
        case .files: "Files & folders"
        }
    }

    /// Flat, solid accents (owner: no gradients or glows).
    var accent: Color {
        switch self {
        case .image: Color(red: 0.98, green: 0.72, blue: 0.30)
        case .video: Color(red: 1.0, green: 0.45, blue: 0.42)
        case .audio: Color(red: 0.86, green: 0.50, blue: 1.0)
        case .pdf: Color(red: 1.0, green: 0.36, blue: 0.36)
        case .document: Color(red: 0.40, green: 0.68, blue: 1.0)
        case .files: Color(red: 0.42, green: 0.85, blue: 0.62)
        }
    }
}

/// What one input file is, for the tools (finer than DragKind: audio, documents, archives).
enum ToolFileKind: String, CaseIterable, Hashable, Sendable {
    case image, raw, video, audio, pdf, document, archive, folder, other

    static let documentExtensions: Set<String> = ["txt", "text", "md", "markdown", "rtf", "rtfd", "doc", "docx", "odt",
                                                  "html", "htm", "webarchive", "csv", "json", "log", "xml", "yaml", "yml"]
    static let archiveExtensions: Set<String> = ["zip", "tar", "gz", "tgz", "bz2", "tbz", "xz", "txz", "7z", "rar", "cpio", "xar"]

    static func of(_ url: URL) -> ToolFileKind {
        if DropClassifier.isDirectory(url) { return .folder }
        let ext = url.pathExtension.lowercased()
        if DropClassifier.rawExtensions.contains(ext) { return .raw }
        if ext == "pdf" { return .pdf }
        if documentExtensions.contains(ext) { return .document }
        if archiveExtensions.contains(ext) { return .archive }
        guard let t = UTType(filenameExtension: ext) else { return .other }
        if t.conforms(to: .rawImage) { return .raw }
        if t.conforms(to: .image) { return .image }
        if t.conforms(to: .movie) || t.conforms(to: .video) { return .video }
        if t.conforms(to: .audio) { return .audio }
        if t.conforms(to: .pdf) { return .pdf }
        if t.conforms(to: .text) || t.conforms(to: .rtf) || t.conforms(to: .html) { return .document }
        if t.conforms(to: .archive) { return .archive }
        return .other
    }
}

/// What the Tools page works on, resolved to files on disk plus any text / links.
struct ToolSubjectInfo: Equatable, Sendable {
    var files: [URL] = []
    var kinds: [ToolFileKind] = []
    var text: String?
    var links: [String] = []

    init(files: [URL] = [], text: String? = nil, links: [String] = []) {
        self.files = files
        self.kinds = files.map(ToolFileKind.of)
        self.text = text
        self.links = links
    }

    init(_ payload: DropPayload) { self.init(files: payload.fileURLs, text: payload.text, links: payload.links) }

    var isEmpty: Bool { files.isEmpty && (text?.isEmpty ?? true) && links.isEmpty }

    /// The files of these kinds, in subject order.
    func files(of accepted: Set<ToolFileKind>) -> [URL] {
        zip(files, kinds).filter { accepted.contains($0.1) }.map(\.0)
    }

    /// Text and links together (QR code, summarize, translate a Shelf note).
    var textBody: String? {
        let parts = (text.map { [$0] } ?? []) + links
        return parts.isEmpty ? nil : parts.joined(separator: "\n")
    }
}

/// Which subjects a tool takes.
struct ToolAccepts: Sendable {
    var kinds: Set<ToolFileKind> = []
    var minFiles = 1
    /// The subject's text / links can stand in for files.
    var text = false

    static func files(_ kinds: Set<ToolFileKind>, min: Int = 1) -> ToolAccepts { .init(kinds: kinds, minFiles: min) }
    static let anyFile = ToolAccepts(kinds: Set(ToolFileKind.allCases))

    /// The matching files (empty when the tool doesn't apply).
    func matches(_ s: ToolSubjectInfo) -> [URL] {
        let f = s.files(of: kinds)
        return f.count >= minFiles ? f : []
    }

    func applies(to s: ToolSubjectInfo) -> Bool {
        !matches(s).isEmpty || (text && s.textBody != nil)
    }
}

// MARK: - Options

struct ToolOption: Identifiable, Sendable {
    struct Choice: Identifiable, Hashable, Sendable {
        let id: String
        let title: String
    }

    enum Kind: Sendable {
        case choice([Choice])
        /// A whole number; `presets` are shown as quick picks beside the field.
        case number(min: Int, max: Int, unit: String)
        case text(placeholder: String)
        case secret(placeholder: String)
        case toggle
    }

    let id: String
    let title: String
    let kind: Kind
    let defaultValue: String
    /// Shown only when this holds (e.g. "Custom size" only for the Custom preset).
    var visible: (@Sendable (ToolValues) -> Bool)?
    var help: String?

    static func choice(_ id: String, _ title: String, _ choices: [(String, String)], default d: String? = nil,
                       visible: (@Sendable (ToolValues) -> Bool)? = nil) -> ToolOption {
        ToolOption(id: id, title: title, kind: .choice(choices.map { Choice(id: $0.0, title: $0.1) }),
                   defaultValue: d ?? choices.first?.0 ?? "", visible: visible)
    }

    static func number(_ id: String, _ title: String, _ d: Int, min: Int, max: Int, unit: String = "",
                       visible: (@Sendable (ToolValues) -> Bool)? = nil) -> ToolOption {
        ToolOption(id: id, title: title, kind: .number(min: min, max: max, unit: unit), defaultValue: String(d), visible: visible)
    }

    static func text(_ id: String, _ title: String, placeholder: String, default d: String = "", help: String? = nil,
                     visible: (@Sendable (ToolValues) -> Bool)? = nil) -> ToolOption {
        ToolOption(id: id, title: title, kind: .text(placeholder: placeholder), defaultValue: d, visible: visible, help: help)
    }

    static func secret(_ id: String, _ title: String, placeholder: String) -> ToolOption {
        ToolOption(id: id, title: title, kind: .secret(placeholder: placeholder), defaultValue: "")
    }

    static func toggle(_ id: String, _ title: String, _ d: Bool, visible: (@Sendable (ToolValues) -> Bool)? = nil) -> ToolOption {
        ToolOption(id: id, title: title, kind: .toggle, defaultValue: d ? "1" : "0", visible: visible)
    }

    var isSecret: Bool { if case .secret = kind { true } else { false } }
    var isText: Bool { if case .text = kind { true } else { false } }
}

/// A tool's option values (strings, so they persist as a plain dictionary).
struct ToolValues: Equatable, Sendable {
    var raw: [String: String] = [:]

    subscript(_ id: String) -> String {
        get { raw[id] ?? "" }
        set { raw[id] = newValue }
    }

    func int(_ id: String, _ fallback: Int = 0) -> Int { Int(raw[id]?.trimmingCharacters(in: .whitespaces) ?? "") ?? fallback }
    func bool(_ id: String) -> Bool { raw[id] == "1" }

    /// Defaults filled in under `stored`, and stored values that no longer fit dropped.
    static func resolved(_ options: [ToolOption], stored: [String: String]) -> ToolValues {
        var v = ToolValues()
        for o in options {
            var value = stored[o.id] ?? o.defaultValue
            if case .choice(let cs) = o.kind, !cs.contains(where: { $0.id == value }) { value = o.defaultValue }
            if o.isSecret { value = "" }
            v.raw[o.id] = value
        }
        return v
    }
}

// MARK: - Running

/// What `run` gets: the inputs, the values and a private work folder.
struct ToolCall: @unchecked Sendable {
    /// The files this run works on (one, for per-file tools).
    let files: [URL]
    /// The subject's text and links (text tools).
    let text: String?
    let values: ToolValues
    /// A fresh folder only this run writes into; the engine removes it afterwards.
    let workDir: URL
    /// 0…1 for this run.
    let progress: @Sendable (Double) -> Void

    var file: URL { files[0] }
    var stem: String { files.first.map(ToolNames.stem) ?? "Untitled" }

    /// A path in the work folder (unique there).
    func output(_ name: String) -> URL { IrisPaths.unique(ToolNames.safe(name), in: workDir) }

    /// A folder in the work folder, for tools that make many files.
    func outputFolder(_ name: String) throws -> URL {
        let dir = IrisPaths.unique(ToolNames.safe(name), in: workDir)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
}

/// What a run made.
struct ToolProduct: Sendable {
    struct File: Sendable {
        /// In the work folder.
        let url: URL
        /// The input it was made from (it's saved next to that one). Nil: next to the
        /// first input, or Iris's folder when there's none.
        var anchor: URL?
    }

    var files: [File] = []
    /// Shown on the page (Copy / Save as text).
    var text: String?
    /// Hex colours (palette).
    var swatches: [String] = []
    /// Existing files the result points at (duplicates): Reveal only.
    var references: [URL] = []
    /// One line under the result ("Saved 42 % — 3.1 MB → 1.8 MB").
    var note: String?
    /// Renames / moves done in place, so they can be undone.
    var moves: [ToolMove] = []
    /// Folders the tool created in place (removed on Undo when empty).
    var createdFolders: [URL] = []
    /// Copies the tool put into a created folder (Undo removes just these, B-142).
    var copies: [URL] = []

    mutating func add(_ url: URL, anchor: URL?) { files.append(File(url: url, anchor: anchor)) }

    static func + (a: ToolProduct, b: ToolProduct) -> ToolProduct {
        var r = a
        r.files += b.files
        r.text = [a.text, b.text].compactMap { $0 }.joined(separator: "\n\n").nilIfEmpty
        r.swatches += b.swatches
        r.references += b.references
        r.note = [a.note, b.note].compactMap { $0 }.joined(separator: " · ").nilIfEmpty
        r.moves += b.moves
        r.createdFolders += b.createdFolders
        r.copies += b.copies
        return r
    }
}

struct ToolMove: Hashable, Sendable {
    let from: URL
    let to: URL
}

/// What a tool needs on this Mac; `ToolRequirement.problem` says what's missing in plain words.
enum ToolRequirement: Sendable {
    case none
    case binary(String)
    case binaries([String])
    case languageModel
    case speech

    @MainActor var problem: String? {
        switch self {
        case .none: return nil
        case .binary(let b): return ToolBin.missingMessage([b])
        case .binaries(let bs): return ToolBin.missingMessage(bs)
        case .languageModel: return TextTools.languageModelProblem
        case .speech: return MediaTranscriber.problem
        }
    }
}

struct IrisTool: Identifiable, Sendable {
    enum Mode: Sendable {
        /// `run` once per matching file (a batch is many runs; one failing doesn't stop the rest).
        case perFile
        /// `run` once with every matching file (merge, zip, contact sheet).
        case together
    }

    let id: String
    let title: String
    /// One short line: what you get.
    let summary: String
    let symbol: String
    let category: ToolCategory
    let accepts: ToolAccepts
    var options: [ToolOption] = []
    var mode: Mode = .perFile
    var requirement: ToolRequirement = .none
    /// Words the filter also matches ("heic jpg webp").
    var keywords: String = ""
    /// Changes files in place (rename, new folder): the page says so and offers Undo.
    var inPlace = false
    /// The verb on the Run button.
    var verb = "Run"
    let run: @Sendable (ToolCall) async throws -> ToolProduct

    func matches(_ query: String) -> Bool {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return true }
        let hay = "\(title) \(summary) \(keywords) \(category.title)".lowercased()
        return q.split(separator: " ").allSatisfy { hay.contains($0) }
    }
}

// MARK: - Errors, names, binaries

/// Errors in plain words (the page shows `localizedDescription`).
enum ToolError: LocalizedError, Equatable {
    case missing(String)
    case nothing(String)
    case failed(String)
    case unavailable(String)

    var errorDescription: String? {
        switch self {
        case .missing(let m), .nothing(let m), .failed(let m), .unavailable(let m): m
        }
    }
}

enum ToolNames {
    static func stem(_ url: URL) -> String { url.deletingPathExtension().lastPathComponent }

    /// "photo" + "1600px" + "jpg" → "photo (1600px).jpg".
    static func tagged(_ url: URL, _ tag: String?, ext: String? = nil) -> String {
        let e = ext ?? url.pathExtension
        let base = tag.map { "\(stem(url)) (\($0))" } ?? stem(url)
        return e.isEmpty ? base : "\(base).\(e)"
    }

    /// No path separators or control characters; never empty.
    /// A bare file name handed to a CLI as an operand (zip with a cwd): "./-T" instead of
    /// "-T", so a file named like an option ("-TT=cmd" makes zip run a command) stays a file.
    static func operand(_ name: String) -> String { name.hasPrefix("-") ? "./" + name : name }

    static func safe(_ name: String) -> String {
        let cleaned = name.map { c -> Character in
            c == "/" || c == ":" || c.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) ? "-" : c
        }
        let s = String(cleaned).trimmingCharacters(in: .whitespacesAndNewlines)
        return s.isEmpty || s == "." || s == ".." ? "Untitled" : s
    }

    /// A free name in `dir`: `name`, else "stem (converted).ext" for a plain format
    /// change, else numbered ("stem (2).ext"). Never an existing path.
    static func free(_ name: String, in dir: URL) -> URL {
        let fm = FileManager.default
        let first = dir.appendingPathComponent(name)
        guard fm.fileExists(atPath: first.path) else { return first }
        let ns = name as NSString
        if !ns.deletingPathExtension.hasSuffix(")") {
            let converted = ns.pathExtension.isEmpty ? "\(name) (converted)" : "\(ns.deletingPathExtension) (converted).\(ns.pathExtension)"
            let u = dir.appendingPathComponent(converted)
            if !fm.fileExists(atPath: u.path) { return u }
        }
        return IrisPaths.unique(name, in: dir)
    }
}

enum ToolBin {
    static let brewNames = ["magick": "imagemagick", "ffprobe": "ffmpeg"]

    /// Extra environment per tool: ImageMagick gets Iris's restrictive policy.
    static func environment(for name: String) -> [String: String] {
        guard name == "magick", let dir = MagickPolicy.install() else { return [:] }
        return ["MAGICK_CONFIGURE_PATH": dir.path]
    }

    static func find(_ name: String) -> URL? { ProcessRunner.find(name) }

    static func require(_ name: String) throws -> URL {
        guard let u = find(name) else { throw ToolError.missing(missingMessage([name]) ?? "\(name) is missing.") }
        return u
    }

    static func missingMessage(_ names: [String]) -> String? {
        let missing = names.filter { find($0) == nil }
        guard !missing.isEmpty else { return nil }
        let brew = Set(missing.map { brewNames[$0] ?? $0 }).sorted().joined(separator: " ")
        return "Needs \(missing.joined(separator: ", ")) on this Mac (brew install \(brew))."
    }

    /// Runs a tool and turns its failure into a short sentence.
    @discardableResult
    static func run(_ name: String, _ args: [String], cwd: URL? = nil,
                    onLine: (@Sendable (String) -> Void)? = nil) async throws -> ProcessRunner.Output {
        let exe = try require(name)
        do {
            return try await ProcessRunner.run(exe, args, cwd: cwd, environment: environment(for: name), onLine: onLine)
        } catch let f as ProcessRunner.Failure {
            let lines = f.stderr.split(whereSeparator: \.isNewline).map(String.init).filter { !$0.isEmpty }
            let tail = lines.suffix(1).joined().prefix(180)
            throw ToolError.failed(tail.isEmpty ? "\(name) couldn't do it (exit \(f.status))." : "\(name): \(tail)")
        }
    }
}

extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}

/// ImageMagick reads by content, not extension: a "photo.jpg" that is really MVG/MSL/SVG/PS
/// can read local files (`@file`, `text:`), fetch URLs or run Ghostscript. Iris only feeds it
/// raster images, so those coders are off, `@` paths are refused and a run is time-capped
/// (SECURITY.md S-A4). Written to a per-user temp folder and pointed at with
/// MAGICK_CONFIGURE_PATH (searched before Homebrew's policy.xml, whose entries are inert).
enum MagickPolicy {
    static let xml = """
    <policymap>
      <policy domain="coder" rights="none" pattern="{MSL,MVG,URL,HTTP,HTTPS,FTP,EPHEMERAL,TEXT,SHOW,WIN,PLT,PS,PS2,PS3,EPS,EPI,EPSF,EPSI,PDF,XPS,PCL}"/>
      <policy domain="path" rights="none" pattern="@*"/>
      <policy domain="resource" name="time" value="600"/>
      <policy domain="resource" name="width" value="64KP"/>
      <policy domain="resource" name="height" value="64KP"/>
      <policy domain="resource" name="area" value="1GP"/>
      <policy domain="resource" name="disk" value="8GiB"/>
    </policymap>

    """

    static var directory: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("Iris/magick-policy", isDirectory: true)
    }

    /// The folder holding policy.xml (written when missing or different); nil if it can't be.
    @discardableResult
    static func install() -> URL? {
        let fm = FileManager.default
        let dir = directory, file = dir.appendingPathComponent("policy.xml")
        if let have = try? Data(contentsOf: file), have == Data(xml.utf8) { return dir }
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try Data(xml.utf8).write(to: file, options: .atomic)
            return dir
        } catch {
            return nil
        }
    }
}
