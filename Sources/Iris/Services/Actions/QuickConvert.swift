import Foundation

/// A quick conversion (`IrisActions.perform(.convert, convert:)`). Each is a Tools-engine
/// preset, so the droplet's instant actions (I-46), watched folders (I-47) and the Tools page
/// all speak one vocabulary: `IrisActionSpec` run by `ToolEngine` (I-100).
struct QuickConvert: Hashable, Identifiable, Sendable {
    let id: String
    let label: String
    let subtitle: String
    let symbol: String
    /// nil = the kind's default conversion (ActionPrefs › convert defaults, what ⌥ does on
    /// the droplet).
    let preset: ToolPreset?
    /// What it takes (drag kinds).
    let kinds: Set<DragKind>

    /// The spec it runs. Drop page converts keep their results on the Shelf (as before, I-34).
    var spec: IrisActionSpec {
        guard let preset else { return IrisActionSpec(kind: .convert, resultsToShelf: true) }
        return .tool(preset.toolId, preset.values, toShelf: true)
    }

    static let fileKinds: Set<DragKind> = [.file, .folder, .image, .raw, .video, .pdf, .html, .stl]

    /// The ⌥ default first, then the classic quick converts.
    static let all: [QuickConvert] = [
        QuickConvert(id: "default", label: "Quick convert", subtitle: "What ⌥ does on the droplet", symbol: "wand.and.stars",
                     preset: nil, kinds: [.image, .raw, .video, .pdf]),
        QuickConvert(id: "jpeg", label: "To JPG", subtitle: "HEIC, RAW, PNG → JPG", symbol: "photo",
                     preset: ToolPreset(toolId: "image.convert", values: ["format": "jpeg", "quality": "90"]), kinds: [.image, .raw]),
        QuickConvert(id: "resize", label: "Resize", subtitle: "Long edge 1920", symbol: "arrow.down.right.and.arrow.up.left",
                     preset: ToolPreset(toolId: "image.resize", values: ["size": "1920"]), kinds: [.image, .raw]),
        QuickConvert(id: "strip", label: "Strip metadata", subtitle: "Camera, place, dates", symbol: "eye.slash",
                     preset: ToolPreset(toolId: "image.strip", values: ["what": "all"]), kinds: [.image, .raw, .video]),
        QuickConvert(id: "video", label: "Compress video", subtitle: "H.264, 1080p", symbol: "film",
                     preset: ToolPreset(toolId: "video.compress", values: ["codec": "h264", "quality": "balanced", "height": "1080"]),
                     kinds: [.video]),
        QuickConvert(id: "merge", label: "Merge PDFs", subtitle: "One PDF", symbol: "doc.on.doc",
                     preset: ToolPreset(toolId: "pdf.merge"), kinds: [.pdf]),
        QuickConvert(id: "ocr-pdf", label: "OCR PDF", subtitle: "Searchable, on this Mac", symbol: "doc.text.magnifyingglass",
                     preset: ToolPreset(toolId: "pdf.ocr"), kinds: [.pdf]),
        QuickConvert(id: "ocr", label: "Extract text", subtitle: "Picture → text", symbol: "text.viewfinder",
                     preset: ToolPreset(toolId: "image.ocr"), kinds: [.image]),
        QuickConvert(id: "zip", label: "Zip", subtitle: "One archive", symbol: "doc.zipper",
                     preset: ToolPreset(toolId: "files.zip", values: ["mode": "one"]), kinds: fileKinds),
        QuickConvert(id: "checksum", label: "Checksums", subtitle: "SHA-256 + BLAKE3", symbol: "number",
                     preset: ToolPreset(toolId: "files.checksum", values: ["algo": "both", "save": "1"]), kinds: fileKinds),
    ]

    static func named(_ id: String) -> QuickConvert? { all.first { $0.id == id } }

    /// The ones that take what's dragged, in a stable order (all of them when nothing is known).
    static func applicable(to kinds: Set<DragKind>) -> [QuickConvert] {
        guard !kinds.isEmpty else { return all }
        return all.filter { !$0.kinds.isDisjoint(with: kinds) }
    }
}
