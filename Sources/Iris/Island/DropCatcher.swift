import AppKit
import SwiftUI
import UniformTypeIdentifiers

// Work edition: the drop plumbing and small styles the upstream Drop / Download pages
// defined, kept without those pages.

extension DragKind {
    /// "Image", "3 items": a short summary of what is dragged.
    static func summary(_ kinds: Set<DragKind>, count: Int) -> String? {
        if count > 1 { return "\(count) items" }
        let order: [(DragKind, String)] = [(.magnet, "Magnet link"), (.torrent, "Torrent"), (.videoPage, "Video page"),
                                           (.raw, "RAW photo"), (.image, "Image"), (.video, "Video"), (.pdf, "PDF"),
                                           (.html, "Web page"), (.stl, "3D model"), (.folder, "Folder"),
                                           (.link, "Link"), (.file, "File"), (.text, "Text")]
        return order.first { kinds.contains($0.0) }?.1
    }
}

/// An AppKit drop destination laid over a tile (SwiftUI's onDrop hands over
/// item providers; Iris classifies the real pasteboard: `DropPayload.from`).
struct DropCatcher: NSViewRepresentable {
    var accepts: Bool
    var onHover: (Bool) -> Void
    var onDrop: (NSPasteboard) -> Bool

    func makeNSView(context: Context) -> DropCatcherView { DropCatcherView() }

    func updateNSView(_ view: DropCatcherView, context: Context) {
        view.accepts = accepts
        view.onHover = onHover
        view.onDrop = onDrop
    }
}

final class DropCatcherView: NSView {
    var accepts = false
    var onHover: (Bool) -> Void = { _ in }
    var onDrop: (NSPasteboard) -> Bool = { _ in false }

    /// Files, URLs, text, images and file promises (Photos, Mail).
    static let types: [NSPasteboard.PasteboardType] =
        [.fileURL, .URL, .string, .html, .tiff, .png, NSPasteboard.PasteboardType(UTType.url.identifier)]
        + NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) }

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes(Self.types)
    }
    required init?(coder: NSCoder) { fatalError() }

    private var operation: NSDragOperation { accepts ? .copy : [] }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        onHover(true)
        return operation
    }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { operation }
    override func draggingExited(_ sender: NSDraggingInfo?) { onHover(false) }
    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool { accepts }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        onHover(false)
        return onDrop(sender.draggingPasteboard)
    }
}

/// A button that squishes a little while pressed.
struct PressSquish: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.94 : 1)
            .animation(.spring(response: 0.2, dampingFraction: 0.6), value: configuration.isPressed)
    }
}
