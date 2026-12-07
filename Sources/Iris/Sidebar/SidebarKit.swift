import AppKit
import SwiftUI
import UniformTypeIdentifiers

// Small pieces every sidebar section shares: formatting, row chrome, buttons,
// drag in (SwiftUI drops → DropPayload) and drag out (an AppKit drag source, so a
// row can hand over any NSPasteboardWriting).

// MARK: - Static (snapshot) mode

private struct SidebarStaticKey: EnvironmentKey { static let defaultValue = false }

extension EnvironmentValues {
    /// True while rendering with ImageRenderer (`--snapshot`): no ScrollView, TextField
    /// or AppKit views — they don't draw there.
    var sidebarStatic: Bool {
        get { self[SidebarStaticKey.self] }
        set { self[SidebarStaticKey.self] = newValue }
    }
}

// MARK: - Formatting

enum SidebarFormat {
    /// Binary units, like the server's "low" threshold (75 GiB). Never a percentage.
    static func bytes(_ n: Int64) -> String {
        let f = ByteCountFormatter()
        f.countStyle = .binary
        f.allowsNonnumericFormatting = false
        return f.string(fromByteCount: n)
    }

    static func ago(_ date: Date, now: Date = .now) -> String {
        let s = max(0, now.timeIntervalSince(date))
        switch s {
        case ..<60: return "now"
        case ..<3_600: return "\(Int(s / 60))m"
        case ..<86_400: return "\(Int(s / 3_600))h"
        default: return "\(Int(s / 86_400))d"
        }
    }

    static func until(_ date: Date, now: Date = .now) -> String {
        let s = date.timeIntervalSince(now)
        if s <= 0 { return "expired" }
        if s < 3_600 { return "\(Int(s / 60) + 1) min left" }
        return "\(Int(s / 3_600))h left"
    }

    static func speed(_ bps: Int64) -> String { bytes(bps) + "/s" }

    static func eta(_ seconds: Int64) -> String {
        if seconds <= 0 { return "" }
        if seconds < 60 { return "\(seconds)s left" }
        if seconds < 3_600 { return "\(seconds / 60) min left" }
        return "\(seconds / 3_600)h \(seconds % 3_600 / 60)m left"
    }
}

// MARK: - Row chrome

/// A row on the glass: at least 44 pt tall, 12 pt in, a translucent fill on
/// hover (or always, for card-like rows such as inbox items).
struct SidebarRowBackground: ViewModifier {
    var highlighted = false
    var minHeight: CGFloat = Theme.Metric.rowHeight
    @State private var hovering = false
    func body(content: Content) -> some View {
        content
            .padding(.horizontal, Theme.Metric.rowPadding).padding(.vertical, Theme.Space.xs)
            .frame(minHeight: minHeight)
            .background(RoundedRectangle(cornerRadius: Theme.Metric.rowRadius, style: .continuous)
                .fill(highlighted ? (hovering ? Theme.Glass.fillHover : Theme.Glass.fill)
                      : hovering ? Theme.Glass.fill : .clear))
            .contentShape(Rectangle())
            .onHover { h in withAnimation(Theme.quick) { hovering = h } }
    }
}

extension View {
    func sidebarRow(highlighted: Bool = false, minHeight: CGFloat = Theme.Metric.rowHeight) -> some View {
        modifier(SidebarRowBackground(highlighted: highlighted, minHeight: minHeight))
    }
}

/// The leading square icon of a row.
struct RowGlyph: View {
    let symbol: String
    var tint: Color = Theme.secondary
    var size: CGFloat = Theme.Metric.glyph
    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.44, weight: .semibold))
            .foregroundStyle(tint)
            .frame(width: size, height: size)
            .background(RoundedRectangle(cornerRadius: size * 0.28, style: .continuous).fill(tint.opacity(0.16)))
    }
}

/// A small icon-only button (trailing row controls): 28 pt.
struct MiniButton: View {
    let symbol: String
    var help: String = ""
    var tint: Color = Theme.secondary
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 11, weight: .bold)).foregroundStyle(tint)
                .frame(width: Theme.Metric.control, height: Theme.Metric.control)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.Glass.fill))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(help)
        .accessibilityLabel(help)
    }
}

/// A small text button (inbox actions, clipboard actions, context actions): 28 pt capsule.
struct PillButton: View {
    let title: String
    var symbol: String?
    var destructive = false
    var prominent = false
    var disabled = false
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let symbol { Image(systemName: symbol).font(.system(size: 10, weight: .bold)) }
                Text(title).font(.system(size: 12, weight: .semibold)).lineLimit(1).fixedSize()
            }
            .foregroundStyle(prominent ? Color.black : destructive ? Theme.overdue : Theme.primary.opacity(0.9))
            .padding(.horizontal, Theme.Space.sm)
            .frame(height: Theme.Metric.pillHeight)
            .background(Capsule().fill(prominent ? Theme.gold : destructive ? Theme.overdue.opacity(0.16) : Theme.Glass.fillStrong))
            .contentShape(Capsule())
            .opacity(disabled ? 0.45 : 1)
        }
        .buttonStyle(.plain).disabled(disabled)
    }
}

/// The trailing "•••" menu of a row.
struct RowMenu<Content: View>: View {
    @ViewBuilder let content: () -> Content
    var body: some View {
        Menu(content: content) {
            Image(systemName: "ellipsis").font(.system(size: 12, weight: .bold)).foregroundStyle(Theme.secondary)
                .frame(width: Theme.Metric.control, height: Theme.Metric.control)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.Glass.fill))
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
    }
}

/// A thin progress bar (transfers, printer).
struct ProgressLine: View {
    let value: Double
    var tint: Color = Theme.gold
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.12))
                Capsule().fill(tint).frame(width: max(4, g.size.width * min(1, max(0, value))))
            }
        }
        .frame(height: 4)
    }
}

/// "Nothing here" line inside a section.
struct EmptyLine: View {
    let text: String
    var symbol: String?
    var body: some View {
        HStack(spacing: Theme.Space.xs) {
            if let symbol { Image(systemName: symbol).font(.system(size: 12)) }
            Text(text).font(.system(size: 12.5))
        }
        .foregroundStyle(Theme.tertiary)
        .padding(.horizontal, Theme.Metric.rowPadding)
        .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
    }
}

/// An error line inside a section (plain words, red).
struct ErrorLine: View {
    let text: String
    var retry: (() -> Void)?
    var body: some View {
        HStack(alignment: .center, spacing: Theme.Space.xs) {
            Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 11))
            Text(text).font(.system(size: 12.5)).lineSpacing(2).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: Theme.Space.xs)
            if let retry { PillButton(title: "Retry", action: retry) }
        }
        .foregroundStyle(Theme.overdue.opacity(0.95))
        .padding(.horizontal, Theme.Metric.rowPadding).padding(.vertical, Theme.Space.xs)
        .frame(minHeight: 36)
    }
}

/// A drop zone hint shown inside sections that accept drops.
struct DropHint: View {
    let text: String
    var symbol = "square.and.arrow.down"
    var targeted = false
    var body: some View {
        HStack(spacing: Theme.Space.xs) {
            Image(systemName: symbol).font(.system(size: 12, weight: .semibold))
            Text(text).font(.system(size: 12, weight: .medium)).lineLimit(2)
            Spacer(minLength: 0)
        }
        .foregroundStyle(targeted ? Theme.gold : Theme.tertiary)
        .padding(.horizontal, Theme.Metric.rowPadding)
        .frame(minHeight: Theme.Metric.rowHeight)
        .background(RoundedRectangle(cornerRadius: Theme.Metric.rowRadius, style: .continuous)
            .fill(targeted ? Theme.gold.opacity(0.08) : .clear))
        .overlay(RoundedRectangle(cornerRadius: Theme.Metric.rowRadius, style: .continuous)
            .strokeBorder(targeted ? Theme.gold.opacity(0.7) : Color.white.opacity(0.16), style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
        .padding(.top, Theme.Space.xxs)
    }
}

// MARK: - Drag in

enum SidebarPayload {
    /// The types a section accepts from a drag.
    static let dropTypes: [UTType] = [.fileURL, .url, .plainText, .utf8PlainText]

    /// Loads dropped item providers, then classifies them the same way the island does
    /// (through `DropPayload.from(_:)` on a private pasteboard).
    @MainActor static func load(_ providers: [NSItemProvider]) async -> DropPayload {
        var objects: [NSPasteboardWriting] = []
        for p in providers {
            if p.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier),
               let u = await loadFileURL(p) {
                objects.append(u as NSURL)
            } else if p.canLoadObject(ofClass: URL.self), let u = await loadObject(p, URL.self) {
                objects.append(u as NSURL)
            } else if p.canLoadObject(ofClass: String.self), let s = await loadObject(p, String.self) {
                objects.append(s as NSString)
            }
        }
        return payload(objects)
    }

    /// What a pasteboard writer (a shelf row) would drop, classified.
    @MainActor static func payload(_ writers: [NSPasteboardWriting]) -> DropPayload {
        guard !writers.isEmpty else { return DropPayload() }
        let pb = NSPasteboard(name: .init("com.example.iris.work.sidebar.\(UUID().uuidString)"))
        defer { pb.releaseGlobally() }
        pb.clearContents()
        pb.writeObjects(writers)
        return DropPayload.from(pb)
    }

    private static func loadFileURL(_ p: NSItemProvider) async -> URL? {
        await withCheckedContinuation { c in
            p.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                if let d = item as? Data { c.resume(returning: URL(dataRepresentation: d, relativeTo: nil)) }
                else if let u = item as? URL { c.resume(returning: u) }
                else { c.resume(returning: nil) }
            }
        }
    }

    private static func loadObject<T: _ObjectiveCBridgeable>(_ p: NSItemProvider, _ type: T.Type) async -> T?
    where T._ObjectiveCType: NSItemProviderReading {
        await withCheckedContinuation { c in
            _ = p.loadObject(ofClass: type) { value, _ in c.resume(returning: value) }
        }
    }
}

extension View {
    /// Accepts files, links and text; `onPayload` gets them classified.
    /// Not applied in static (snapshot) mode: ImageRenderer draws a drop target as a placeholder.
    func sidebarDrop(targeted: Binding<Bool>, onPayload: @escaping @MainActor (DropPayload) -> Void) -> some View {
        modifier(SidebarDropModifier(targeted: targeted, onPayload: onPayload))
    }
}

struct SidebarDropModifier: ViewModifier {
    @Binding var targeted: Bool
    let onPayload: @MainActor (DropPayload) -> Void
    @Environment(\.sidebarStatic) private var isStatic

    func body(content: Content) -> some View {
        if isStatic {
            content
        } else {
            content.onDrop(of: SidebarPayload.dropTypes, isTargeted: $targeted) { providers in
                Task { @MainActor in
                    let payload = await SidebarPayload.load(providers)
                    if !payload.isEmpty { onPayload(payload) }
                }
                return true
            }
        }
    }
}

// MARK: - Drag out

/// An invisible AppKit layer over a row's body: a click calls `onClick`, a drag hands
/// `writer()` to the drag (a file URL, a URL, a string, or an `NSFilePromiseProvider`).
/// AppKit rather than `.onDrag`, which can't carry a file promise.
struct DragSource: NSViewRepresentable {
    var writer: @MainActor () -> NSPasteboardWriting?
    var icon: @MainActor () -> NSImage
    var onClick: (@MainActor () -> Void)?

    func makeNSView(context: Context) -> DragSourceView { DragSourceView() }

    func updateNSView(_ view: DragSourceView, context: Context) {
        view.writer = writer
        view.icon = icon
        view.onClick = onClick
    }
}

final class DragSourceView: NSView, NSDraggingSource {
    var writer: @MainActor () -> NSPasteboardWriting? = { nil }
    var icon: @MainActor () -> NSImage = { NSImage() }
    var onClick: (@MainActor () -> Void)?
    private var down: NSEvent?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) { down = event }

    override func mouseDragged(with event: NSEvent) {
        guard let down else { return }
        let a = down.locationInWindow, b = event.locationInWindow
        guard hypot(b.x - a.x, b.y - a.y) > 4 else { return }
        self.down = nil
        guard let w = writer() else { return }
        let item = NSDraggingItem(pasteboardWriter: w)
        let p = convert(a, from: nil)
        item.setDraggingFrame(NSRect(x: p.x - 16, y: p.y - 16, width: 32, height: 32), contents: icon())
        beginDraggingSession(with: [item], event: down, source: self)
    }

    override func mouseUp(with event: NSEvent) {
        if down != nil { onClick?() }
        down = nil
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? [.copy] : [.copy, .generic]
    }
}

enum SidebarIcons {
    @MainActor static func symbolImage(_ name: String) -> NSImage {
        NSImage(systemSymbolName: name, accessibilityDescription: nil) ?? NSImage()
    }

    /// SF Symbol for a file name (rows).
    static func symbol(forFileNamed name: String, isDir: Bool = false) -> String {
        if isDir { return "folder.fill" }
        switch (name as NSString).pathExtension.lowercased() {
        case "jpg", "jpeg", "png", "heic", "gif", "webp", "tiff": return "photo"
        case "raf", "arw", "dng", "cr3", "nef": return "camera.aperture"
        case "mp4", "mov", "mkv", "m4v", "avi": return "film"
        case "pdf": return "doc.richtext"
        case "html", "htm": return "globe"
        case "stl", "3mf", "step", "stp": return "cube"
        case "zip", "gz", "tar", "7z": return "doc.zipper"
        case "txt", "md": return "doc.text"
        default: return "doc"
        }
    }
}

// MARK: - Keyboard

/// Tab / ⇧Tab move through the sidebar's rows; the focused one wears the flat 1.5 pt gold
/// ring (I-103). Return (or Space) runs `primary`, ⌘⌫ runs `remove`. VoiceOver reads `label`.
/// Off in snapshots (ImageRenderer).
struct SidebarFocus: ViewModifier {
    var label: String?
    var value: String?
    var radius: CGFloat = Theme.Metric.rowRadius
    var primary: (() -> Void)?
    var remove: (() -> Void)?
    @FocusState private var focused: Bool
    @Environment(\.sidebarStatic) private var isStatic

    func body(content: Content) -> some View {
        if isStatic {
            content
        } else {
            content
                .focusable()
                .focused($focused)
                .focusEffectDisabled()
                .focusRing(focused, radius: radius)
                .onKeyPress(keys: [.return, .space]) { _ in
                    guard let primary else { return .ignored }
                    primary()
                    return .handled
                }
                .onKeyPress(keys: [.delete]) { press in
                    guard press.modifiers.contains(.command), let remove else { return .ignored }
                    remove()
                    return .handled
                }
                .modifier(OptionalA11yLabel(label: label, value: value))
        }
    }
}

private struct OptionalA11yLabel: ViewModifier {
    let label: String?
    let value: String?
    func body(content: Content) -> some View {
        if let label {
            content.accessibilityElement(children: .contain).accessibilityLabel(label).accessibilityValue(value ?? "")
        } else {
            content
        }
    }
}

extension View {
    func sidebarFocus(_ label: String? = nil, value: String? = nil, radius: CGFloat = Theme.Metric.rowRadius,
                      primary: (() -> Void)? = nil, remove: (() -> Void)? = nil) -> some View {
        modifier(SidebarFocus(label: label, value: value, radius: radius, primary: primary, remove: remove))
    }
}
