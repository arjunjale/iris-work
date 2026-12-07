import AppKit
import ImageIO
import SwiftUI

/// The Clipboard page (ui3, DECISIONS I-32; clipboard 2, I-120…I-127): the local copy history
/// (ClipboardWatcher), searchable as you type — text, link titles and the text in images —
/// with pinboards, the paste stack and snippets. Flat: solid fills on black, hairlines, no glows.
///
///   camera row   Clipboard [Clips | Snippets] · counts · [Collect n] [pause]
///   search       [⌕ search…] [All Text Links Images Files Code Colors]
///   pinboards    [All] [● Pinned 12] [● Work 3] [+]          (Clips)
///   body         the list (manual, I-127) | the selected clip / the stack / a snippet
///   stack strip  while collecting or while copies wait: next, Paste next, Paste all, Clear
///   hint row     keys, or what just happened ("Copied")
struct ClipboardPage: View, Equatable {
    /// The island redraws every frame while its box springs; the page's inputs don't change
    /// then (the handlers are closures, which SwiftUI can't compare), so equality skips its
    /// body. What it reads from the model and the watcher still updates it (Observation).
    nonisolated static func == (a: ClipboardPage, b: ClipboardPage) -> Bool {
        a.model === b.model && a.clipboard === b.clipboard && a.cameraGap == b.cameraGap
    }

    @Bindable var model: IslandModel
    let clipboard: ClipboardWatcher
    let handlers: IslandHandlers
    let cameraGap: CGFloat
    @FocusState private var searchFocused: Bool
    /// The detail pane, the real text field and the menus (pause, pinboard chips) are built once
    /// the box has settled (I-127): during the opening spring only the cheap manual list,
    /// look-alike controls and a look-alike field show (measured: each of those cost late frames).
    @State private var ready = false
    @State private var fieldReady = false
    private var state: ClipPageState { ClipPageState.shared }

    static let listWidth: CGFloat = 330
    static let buildDelay: Duration = .milliseconds(900)
    static let fieldDelay: Duration = .milliseconds(80)

    var body: some View {
        let snippets = state.mode == .snippets
        let visible = snippets ? [] : ClipSearch.visible(clipboard, query: model.clipQuery, filter: model.clipFilter, board: state.board)
        let selected = visible.filter { model.clipSelection.contains($0.id) }
        let stack = clipboard.stack
        VStack(spacing: 0) {
            IslandCameraRow(model: model, cameraGap: cameraGap) {
                HStack(spacing: 10) {
                    ZStack {
                        Circle().fill(ClipStyle.accent.opacity(0.18)).frame(width: 24, height: 24)
                        Image(systemName: "list.clipboard.fill").font(.system(size: 10.5, weight: .bold)).foregroundStyle(ClipStyle.accent)
                    }
                    ClipModeSwitch(mode: state.mode) { handlers.clipCommand(.mode($0)) }
                }
            } right: {
                HStack(spacing: 8) {
                    ClipPauseButton(handlers: handlers, live: ready)
                    ClipCollectButton(stack: stack, handlers: handlers)
                }
            }

            searchRow(snippets: snippets, visible: visible.count, selected: selected.count)
                .padding(.horizontal, Theme.Space.lg)
                .padding(.top, Theme.Space.xxs)

            if !snippets {
                ClipBoardsRow(clipboard: clipboard, state: state, handlers: handlers, live: ready)
                    .padding(.horizontal, Theme.Space.lg)
                    .padding(.top, 8)
            }

            HStack(alignment: .top, spacing: Theme.Space.md) {
                if snippets {
                    ClipSnippetList(store: clipboard.snippets, query: model.clipQuery, state: state, handlers: handlers)
                        .frame(width: Self.listWidth)
                } else {
                    list(visible).frame(width: Self.listWidth)
                }
                Group {
                    if ready {
                        if snippets {
                            ClipSnippetDetail(store: clipboard.snippets, query: model.clipQuery, state: state, handlers: handlers,
                                              sample: model.clipDemo != nil)
                        } else if state.showStack {
                            ClipStackDetail(stack: stack, state: state, handlers: handlers)
                        } else {
                            detail(selected)
                        }
                    } else {
                        Color.clear
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            .padding(.horizontal, Theme.Space.lg)
            .padding(.top, Theme.Space.sm)
            .frame(maxHeight: .infinity)

            if !snippets, stack.collecting || !stack.isEmpty {
                ClipStackStrip(stack: stack, state: state, handlers: handlers)
                    .padding(.horizontal, Theme.Space.lg)
                    .padding(.top, Theme.Space.xs)
                    .transition(.opacity)
            }

            hintRow(snippets: snippets)
                .padding(.horizontal, Theme.Space.lg)
                .padding(.top, Theme.Space.xs)
        }
        .padding(.bottom, IslandPageLayout.footer)
        .coordinateSpace(name: ClipPageState.space)
        .task {
            try? await Task.sleep(for: Self.buildDelay)
            ready = true
            try? await Task.sleep(for: Self.fieldDelay)
            fieldReady = true
            try? await Task.sleep(for: .milliseconds(30))
            searchFocused = state.inputFocus == nil && state.renamingBoard == nil
        }
        .onChange(of: model.clipFocus) { _, _ in searchFocused = true }
        .onChange(of: model.clipQuery) { _, _ in handlers.clipAction(.refresh) }
        .onChange(of: clipboard.history.count) { _, _ in handlers.clipAction(.refresh) }
        .onChange(of: state.inputFocus) { _, f in if f != nil { searchFocused = false } }
        .onChange(of: state.renamingBoard) { _, r in if r != nil { searchFocused = false } }
    }

    // MARK: Search + filters

    private func searchRow(snippets: Bool, visible: Int, selected: Int) -> some View {
        HStack(spacing: Theme.Space.sm) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.tertiary)
                let prompt = snippets ? "Search snippets" : "Search clips, links, text in images"
                if fieldReady, model.liveDrops {
                    TextField("", text: $model.clipQuery, prompt: Text(prompt).foregroundStyle(Theme.tertiary))
                        .textFieldStyle(.plain)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.white)
                        .focused($searchFocused)
                } else {
                    Text(model.clipQuery.isEmpty ? prompt : model.clipQuery)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(model.clipQuery.isEmpty ? Theme.tertiary : .white)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                if !model.clipQuery.isEmpty {
                    Button { model.clipQuery = "" } label: {
                        Image(systemName: "xmark.circle.fill").font(.system(size: 12)).foregroundStyle(Theme.tertiary)
                    }
                    .buttonStyle(.plain)
                    .help("Clear the search (Esc)")
                }
            }
            .padding(.horizontal, 12)
            .frame(width: Self.listWidth, height: 32)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.white.opacity(0.07)))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(searchFocused ? ClipStyle.accent.opacity(0.55) : Color.white.opacity(0.08), lineWidth: searchFocused ? 1 : 0.5))

            if snippets {
                Text(snippetSummary).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.tertiary)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            } else {
                HStack(spacing: 4) {
                    ForEach(ClipFilter.allCases.filter { $0 != .pinned }) { f in
                        let on = model.clipFilter == f
                        Button { handlers.clipFilter(f) } label: {
                            Text(f.title)
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(on ? Color.black : Theme.secondary)
                                .padding(.horizontal, 8).frame(height: 24)
                                .background(Capsule().fill(on ? Color.white.opacity(0.9) : Color.white.opacity(0.06)))
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Show \(f.title)")
                        .accessibilityAddTraits(on ? .isSelected : [])
                    }
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
    }

    private var snippetSummary: String {
        let n = clipboard.snippets.snippets.count
        return n == 0 ? "No snippets yet" : "\(n) snippet\(n == 1 ? "" : "s")"
    }

    // MARK: List

    @ViewBuilder private func list(_ visible: [ClipItem]) -> some View {
        if visible.isEmpty {
            VStack(spacing: Theme.Space.xs) {
                Image(systemName: model.clipQuery.isEmpty ? "doc.on.clipboard" : "magnifyingglass")
                    .font(.system(size: 22, weight: .semibold)).foregroundStyle(Theme.tertiary)
                Text(emptyText)
                    .font(.system(size: 12.5, weight: .medium)).foregroundStyle(Theme.secondary)
                    .multilineTextAlignment(.center)
                if !model.clipQuery.isEmpty || model.clipFilter != .all || state.board != nil {
                    IslandButton(title: model.clipQuery.isEmpty ? "Show all clips" : "Clear the search", symbol: "xmark.circle") {
                        if model.clipQuery.isEmpty { handlers.clipFilter(.all); handlers.clipCommand(.board(nil)) }
                        else { model.clipQuery = ""; handlers.clipAction(.refresh) }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(0.035)))
        } else {
            ClipManualList(items: visible, clipboard: clipboard, model: model, state: state, handlers: handlers)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }

    private var emptyText: String {
        if !model.clipQuery.isEmpty { return "No clips match “\(model.clipQuery)”" }
        if let b = state.board, let board = clipboard.boards.board(b) {
            return "Nothing on “\(board.name)” yet. ⌘P adds the selected clip; or drag a clip onto its chip"
        }
        if clipboard.history.isEmpty { return "Copy something and it shows up here" }
        return "No \(model.clipFilter.title.lowercased()) clips yet"
    }

    // MARK: Detail

    @ViewBuilder private func detail(_ selected: [ClipItem]) -> some View {
        if selected.count > 1 {
            ClipMultiDetail(items: selected, clipboard: clipboard, handlers: handlers)
        } else if let item = selected.first {
            ClipDetail(item: item, clipboard: clipboard, handlers: handlers, revealed: state.revealed == item.id)
                .id(item.id)
                .transition(.opacity)
        } else {
            Color.clear
        }
    }

    // MARK: Hint row

    private func hintRow(snippets: Bool) -> some View {
        HStack(spacing: Theme.Space.md) {
            if let flash = model.clipFlash {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.circle.fill").font(.system(size: 12, weight: .bold)).foregroundStyle(ClipStyle.green)
                    Text(flash).font(.system(size: 12, weight: .semibold)).foregroundStyle(.white).lineLimit(1)
                }
                .transition(.opacity)
            } else if snippets {
                HStack(spacing: Theme.Space.sm) {
                    KeyHint(key: "↑↓", label: "select")
                    KeyHint(key: "↩", label: "paste")
                    KeyHint(key: "⌥↩", label: "copy")
                    KeyHint(key: "⌘N", label: "new")
                    KeyHint(key: "⌘E", label: "edit")
                }
                .transition(.opacity)
            } else {
                HStack(spacing: Theme.Space.sm) {
                    KeyHint(key: "↩", label: "copy")
                    KeyHint(key: "⌘↩", label: "paste")
                    KeyHint(key: "⇧⌘↩", label: "paste as")
                    KeyHint(key: "⌘P", label: "pinboards")
                    KeyHint(key: "⌘K", label: "collect")
                }
                .transition(.opacity)
            }
            Spacer(minLength: 0)
            if !snippets, clipboard.history.contains(where: { !$0.isPinned }) {
                Button { handlers.clipAction(.clearUnpinned) } label: {
                    Text("Clear unpinned").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Theme.tertiary)
                        .padding(.horizontal, 10).frame(height: 24)
                        .background(Capsule().strokeBorder(Color.white.opacity(0.12), lineWidth: 0.5))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .help("Removes every clip that isn't pinned (⌘Z undoes)")
            }
        }
        .frame(height: 26)
    }
}

// MARK: - Style

enum ClipStyle {
    static let accent = Color(red: 0.45, green: 0.78, blue: 1.0)
    static let green = Color(red: 0.36, green: 0.84, blue: 0.52)
    static let teal = Color(red: 0.30, green: 0.80, blue: 0.78)

    static func tint(_ item: ClipItem, code: Bool) -> Color {
        if code { return green }
        switch item.kind {
        case .link, .videoPage: return Theme.color(for: "Links")
        case .magnet: return teal
        case .image: return Theme.color(for: "Personal")
        case .file: return Theme.gold
        case .address: return Theme.color(for: "Places")
        case .text: return Color.white.opacity(0.75)
        }
    }

    static func symbol(_ item: ClipItem, code: Bool) -> String {
        if code { return "chevron.left.forwardslash.chevron.right" }
        switch item.kind {
        case .link: return "link"
        case .videoPage: return "play.rectangle.fill"
        case .magnet: return "arrow.down.circle.fill"
        case .image: return "photo"
        case .file: return "doc.fill"
        case .address: return "mappin.and.ellipse"
        case .text: return "text.alignleft"
        }
    }

    /// "now", "4 min", "3 h", "Yesterday", "Dec 2".
    static func age(_ d: Date, now: Date = .now) -> String {
        let s = now.timeIntervalSince(d)
        if s < 60 { return "now" }
        if s < 3600 { return "\(Int(s / 60)) min" }
        if Calendar.current.isDateInToday(d) { return "\(Int(s / 3600)) h" }
        if Calendar.current.isDateInYesterday(d) { return "Yesterday" }
        return d.formatted(.dateTime.month(.abbreviated).day())
    }
}

// MARK: - Row

struct ClipListRow: View {
    let item: ClipItem
    let text: String?
    let image: URL?
    let files: [URL]
    let selected: Bool
    var hovered = false
    /// A likely secret kept hidden (I-125): only its mask shows.
    var masked = false
    /// The colours of the pinboards it's on (small dots instead of the pin).
    var boards: [Int] = []

    var body: some View {
        let info = masked ? ClipAnalysis.Info(code: false, colors: []) : ClipAnalysis.shared.info(item, text: text)
        let code = info.code, colors = info.colors
        HStack(spacing: 10) {
            glyph(code: code, colors: colors)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(code ? .system(size: 12, weight: .medium, design: .monospaced) : .system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1).truncationMode(.tail)
                Text(subtitle(code: code))
                    .font(.system(size: 11, weight: .medium)).foregroundStyle(Theme.tertiary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            if !boards.isEmpty {
                HStack(spacing: 3) {
                    ForEach(Array(boards.prefix(3).enumerated()), id: \.offset) { _, c in
                        Circle().fill(ClipBoardDot.color(c)).frame(width: 7, height: 7)
                    }
                }
            } else if item.isPinned {
                Image(systemName: "pin.fill").font(.system(size: 10, weight: .bold)).foregroundStyle(Theme.gold)
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 46)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(selected ? Color.white.opacity(0.13) : Color.white.opacity(hovered ? 0.06 : 0)))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
            .strokeBorder(selected ? Color.white.opacity(0.16) : .clear, lineWidth: 0.5))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue([subtitle(code: false), item.isPinned ? "Pinned" : nil].compactMap { $0 }.joined(separator: ", "))
        .accessibilityHint("Return copies, Command Return pastes, Delete removes")
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }

    private var title: String {
        if masked { return item.preview }
        switch item.kind {
        case .image: return "Image"
        case .file: return files.count > 1 ? "\(files.count) files" : (files.first?.lastPathComponent ?? item.preview)
        default:
            let t = (text ?? item.preview).trimmingCharacters(in: .whitespacesAndNewlines)
            return String(t.split(whereSeparator: \.isNewline).first ?? Substring(item.preview)).trimmingCharacters(in: .whitespaces)
        }
    }

    private func subtitle(code: Bool) -> String {
        var parts: [String] = []
        switch item.kind {
        case .link, .videoPage: parts.append(ClipDetect.domain(of: text ?? item.preview) ?? ClipDetect.kindLabel(item.kind))
        case .image:
            if let image, let px = ClipThumbs.shared.size(image) { parts.append("\(Int(px.width)) × \(Int(px.height))") }
        case .file: parts.append(files.count > 1 ? item.preview : (files.first?.deletingLastPathComponent().lastPathComponent ?? "File"))
        default: parts.append(masked ? "Hidden" : code ? "Code" : ClipDetect.kindLabel(item.kind))
        }
        if let app = item.sourceApp, !app.isEmpty { parts.append(app) }
        parts.append(ClipStyle.age(item.copiedAt))
        return parts.joined(separator: " · ")
    }

    @ViewBuilder private func glyph(code: Bool, colors: [ClipColor]) -> some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        if item.kind == .image, let image, let thumb = ClipThumbs.shared.image(image, maxPixel: 64) {
            Image(nsImage: thumb).resizable().aspectRatio(contentMode: .fill)
                .frame(width: 30, height: 30).clipShape(shape)
                .overlay(shape.strokeBorder(Color.white.opacity(0.14), lineWidth: 0.5))
        } else if item.kind == .file, let first = files.first {
            Image(nsImage: ClipThumbs.shared.icon(first)).resizable().frame(width: 30, height: 30)
        } else if masked {
            shape.fill(Theme.overdue.opacity(0.16)).frame(width: 30, height: 30)
                .overlay(Image(systemName: "key.fill").font(.system(size: 12, weight: .bold)).foregroundStyle(Theme.overdue))
        } else if let c = colors.first {
            shape.fill(c.color).frame(width: 30, height: 30)
                .overlay(shape.strokeBorder(Color.white.opacity(0.18), lineWidth: 0.5))
        } else {
            let tint = ClipStyle.tint(item, code: code)
            shape.fill(tint.opacity(0.16)).frame(width: 30, height: 30)
                .overlay(Image(systemName: ClipStyle.symbol(item, code: code)).font(.system(size: 12, weight: .bold)).foregroundStyle(tint))
        }
    }
}

extension ClipColor {
    var color: Color { Color(.sRGB, red: red, green: green, blue: blue, opacity: alpha) }
}

// MARK: - Detail (one clip)

struct ClipDetail: View {
    let item: ClipItem
    let clipboard: ClipboardWatcher
    let handlers: IslandHandlers
    /// A hidden secret the owner chose to show.
    var revealed = false

    var body: some View {
        if let kind = clipboard.secretKind(item.id), !revealed {
            hidden(kind)
        } else {
            full
        }
    }

    /// A likely secret kept hidden (I-125): the mask, Show, and the plain actions.
    private func hidden(_ kind: String) -> some View {
        VStack(alignment: .leading, spacing: Theme.Space.sm) {
            header(code: false)
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: "key.fill").font(.system(size: 13, weight: .bold)).foregroundStyle(Theme.overdue)
                    Text(item.preview).font(.system(size: 14, weight: .semibold, design: .monospaced)).foregroundStyle(.white)
                }
                Text("Looks like a \(kind.lowercased()). It's kept on this Mac only, left out of search and never dragged out. Settings › Clipboard › Likely secrets.")
                    .font(.system(size: 11.5)).foregroundStyle(Theme.tertiary).fixedSize(horizontal: false, vertical: true)
                IslandButton(title: "Show", symbol: "eye") { handlers.clipCommand(.reveal) }
                Spacer(minLength: 0)
            }
            .padding(12)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(0.05)))
            actions(textLike: true)
        }
    }

    @ViewBuilder private var full: some View {
        let text = clipboard.text(of: item.id)
        let info = ClipAnalysis.shared.info(item, text: text)
        let code = info.code, colors = info.colors
        let textLike = text != nil
        VStack(alignment: .leading, spacing: Theme.Space.sm) {
            header(code: code)
            preview(text: text, code: code)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            if let text, item.kind == .text || item.kind == .address {
                Text(ClipStats(text).summary).font(.system(size: 11, weight: .medium)).foregroundStyle(Theme.tertiary)
            }
            if !colors.isEmpty { swatches(colors) }
            if let text, item.kind == .text || item.kind == .address {
                let transforms = ClipAnalysis.shared.transforms(item, text: text)
                if !transforms.isEmpty {
                    ClipFlow(spacing: 6) {
                        ForEach(transforms) { t in
                            ClipChip(title: t.title) { handlers.clipTransform(t) }
                                .help("\(t.title): the result is copied and kept as a new clip")
                        }
                    }
                }
            }
            actions(textLike: textLike)
        }
    }

    private func header(code: Bool) -> some View {
        let tint = ClipStyle.tint(item, code: code)
        return HStack(spacing: 8) {
            HStack(spacing: 5) {
                Image(systemName: ClipStyle.symbol(item, code: code)).font(.system(size: 9.5, weight: .bold))
                Text(code ? "Code" : ClipDetect.kindLabel(item.kind)).font(.system(size: 11, weight: .bold))
            }
            .foregroundStyle(tint)
            .padding(.horizontal, 8).frame(height: 22)
            .background(Capsule().fill(tint.opacity(0.14)))
            Text([item.sourceApp, item.copiedAt.formatted(.dateTime.hour().minute()) + " · " + ClipStyle.age(item.copiedAt)]
                .compactMap { $0 }.joined(separator: " · "))
                .font(.system(size: 11.5, weight: .medium)).foregroundStyle(Theme.tertiary).lineLimit(1)
            Spacer(minLength: 0)
            if item.isPinned {
                HStack(spacing: 4) {
                    Image(systemName: "pin.fill").font(.system(size: 9.5, weight: .bold))
                    Text("Pinned").font(.system(size: 11, weight: .bold))
                }
                .foregroundStyle(Theme.gold)
            }
        }
    }

    @ViewBuilder private func preview(text: String?, code: Bool) -> some View {
        let box = RoundedRectangle(cornerRadius: 14, style: .continuous)
        switch item.kind {
        case .image:
            if let url = clipboard.imageURL(of: item.id), let image = ClipThumbs.shared.image(url, maxPixel: 900) {
                VStack(alignment: .leading, spacing: 6) {
                    Image(nsImage: image).resizable().aspectRatio(contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.white.opacity(0.14), lineWidth: 0.5))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    if let px = ClipThumbs.shared.size(url) {
                        Text("\(Int(px.width)) × \(Int(px.height)) · PNG · \(SidebarFormat.bytes(ShelfStore.byteCount(url)))")
                            .font(.system(size: 11, weight: .medium)).foregroundStyle(Theme.tertiary)
                    }
                    if let ocr = clipboard.recognizedText(of: item.id), !ocr.isEmpty {
                        // The text Vision read in it (I-123): searchable, and copyable from here.
                        HStack(spacing: 6) {
                            Image(systemName: "text.viewfinder").font(.system(size: 10.5, weight: .bold)).foregroundStyle(ClipStyle.accent)
                            Text(ocr.split(whereSeparator: \.isNewline).joined(separator: " "))
                                .font(.system(size: 11.5)).foregroundStyle(Theme.secondary).lineLimit(2)
                            Spacer(minLength: 0)
                            ClipChip(title: "Copy text") { handlers.clipCopyText(ocr) }
                        }
                    }
                }
            } else {
                box.fill(Color.white.opacity(0.05))
            }
        case .file:
            let files = clipboard.fileURLs(of: item.id)
            VStack(alignment: .leading, spacing: 6) {
                ForEach(files.prefix(5), id: \.self) { f in
                    HStack(spacing: 10) {
                        Image(nsImage: ClipThumbs.shared.icon(f)).resizable().frame(width: 30, height: 30)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(f.lastPathComponent).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(.white).lineLimit(1)
                            Text(f.deletingLastPathComponent().path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                                .font(.system(size: 11)).foregroundStyle(Theme.tertiary).lineLimit(1).truncationMode(.middle)
                        }
                    }
                }
                if files.count > 5 {
                    Text("+\(files.count - 5) more").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Theme.tertiary)
                }
                Spacer(minLength: 0)
            }
            .padding(12)
            .background(box.fill(Color.white.opacity(0.05)))
        case .link, .videoPage, .magnet:
            let s = text ?? item.preview
            VStack(alignment: .leading, spacing: 8) {
                if item.kind == .magnet {
                    Text(TransferQueue.title(forLinks: [s])).font(.system(size: 15, weight: .semibold)).foregroundStyle(.white).lineLimit(2)
                    Text("Magnet link").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(ClipStyle.teal)
                } else {
                    if let t = clipboard.title(of: item.id) {
                        Text(t).font(.system(size: 15, weight: .semibold)).foregroundStyle(.white).lineLimit(2)
                    }
                    // A clean chip: the domain, nothing fetched (no favicon, no preview request).
                    Text(ClipDetect.domain(of: s) ?? "Link")
                        .font(.system(size: 12, weight: .bold)).foregroundStyle(ClipStyle.accent)
                        .padding(.horizontal, 10).frame(height: 24)
                        .background(Capsule().fill(ClipStyle.accent.opacity(0.14)))
                }
                Text(s).font(.system(size: 12, weight: .medium, design: .monospaced)).foregroundStyle(Theme.secondary)
                    .lineLimit(5).truncationMode(.middle).textSelection(.enabled)
                Spacer(minLength: 0)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(box.fill(Color.white.opacity(0.05)))
        case .text, .address:
            let s = text ?? item.preview
            ScrollView(.vertical) {
                Text(String(s.prefix(6000)))
                    .font(code ? .system(size: 11.5, weight: .regular, design: .monospaced) : .system(size: 13, weight: .regular))
                    .foregroundStyle(Color.white.opacity(0.9))
                    .lineSpacing(code ? 1 : 2)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
            }
            .scrollIndicators(.never)
            .background(box.fill(Color.white.opacity(0.05)))
            .clipShape(box)
        }
    }

    private func swatches(_ colors: [ClipColor]) -> some View {
        HStack(spacing: 6) {
            ForEach(colors.prefix(6), id: \.self) { c in
                Button { handlers.clipCopyText(c.hex) } label: {
                    HStack(spacing: 6) {
                        RoundedRectangle(cornerRadius: 5, style: .continuous).fill(c.color).frame(width: 16, height: 16)
                            .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Color.white.opacity(0.2), lineWidth: 0.5))
                        Text(c.hex).font(.system(size: 11, weight: .semibold, design: .monospaced)).foregroundStyle(Theme.secondary)
                    }
                    .padding(.leading, 4).padding(.trailing, 8).frame(height: 24)
                    .background(Capsule().fill(Color.white.opacity(0.06)))
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .help("Copy \(c.hex)")
            }
            if colors.count > 6 { Text("+\(colors.count - 6)").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.tertiary) }
        }
    }

    private func actions(textLike: Bool) -> some View {
        HStack(spacing: 6) {
            IslandButton(title: "Copy", symbol: "doc.on.doc", style: .primary) { handlers.clipAction(.copy) }
                .help("Copy (↩)")
            IslandButton(title: "Paste", symbol: "arrow.turn.down.left") { handlers.clipAction(.paste) }
                .help("Paste into the app you were in (⌘↩)")
            switch item.kind {
            case .link, .videoPage:
                IslandButton(title: "Open", symbol: "safari") { handlers.clipAction(.open) }
            case .file, .image:
                ClipIconButton(symbol: "folder", help: "Show in Finder") { handlers.clipAction(.reveal) }
            default:
                EmptyView()
            }
            Spacer(minLength: 0)
            if textLike, clipboard.secretKind(item.id) == nil, !ClipPasteAs.available(for: item.kind).isEmpty {
                ClipIconButton(symbol: "text.badge.checkmark", help: "Paste as plain text, Markdown link, quoted, slug, JSON (⇧⌘↩)") {
                    handlers.clipCommand(.pasteAsMenu)
                }
            }
            ClipIconButton(symbol: "square.stack.3d.up", help: "Add to the paste stack") { handlers.clipCommand(.stackAddSelection) }
            ClipIconButton(symbol: "tray.and.arrow.down", help: "Send to Shelf") { handlers.clipAction(.shelf) }
            ClipIconButton(symbol: item.isPinned ? "pin.fill" : "pin", help: "Pinboards (⌘P)",
                           tint: item.isPinned ? Theme.gold : nil) { handlers.clipCommand(.boardMenu(nil)) }
            ClipIconButton(symbol: "trash", help: "Delete (⌫)", tint: Theme.overdue) { handlers.clipAction(.delete) }
        }
    }
}

// MARK: - Detail (several clips)

struct ClipMultiDetail: View {
    let items: [ClipItem]
    let clipboard: ClipboardWatcher
    let handlers: IslandHandlers

    var body: some View {
        let texts = items.filter { clipboard.text(of: $0.id) != nil }
        VStack(alignment: .leading, spacing: Theme.Space.sm) {
            Text("\(items.count) clips selected").font(.system(size: 17, weight: .semibold)).foregroundStyle(.white)
            VStack(alignment: .leading, spacing: 4) {
                ForEach(items.prefix(6)) { item in
                    HStack(spacing: 8) {
                        Circle().fill(ClipStyle.tint(item, code: false)).frame(width: 6, height: 6)
                        Text(item.preview).font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.secondary).lineLimit(1)
                    }
                }
                if items.count > 6 { Text("+\(items.count - 6) more").font(.system(size: 11.5)).foregroundStyle(Theme.tertiary) }
            }
            .padding(12)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(0.05)))
            if texts.count >= 2 {
                Text("Merge joins the \(texts.count) text clips, oldest first, one per line, and copies the result.")
                    .font(.system(size: 11.5)).foregroundStyle(Theme.tertiary)
            }
            HStack(spacing: 6) {
                if texts.count >= 2 {
                    IslandButton(title: "Merge \(texts.count)", symbol: "square.stack.3d.up", style: .primary) { handlers.clipAction(.merge) }
                }
                IslandButton(title: "Stack \(items.count)", symbol: "square.stack.3d.up") { handlers.clipCommand(.stackAddSelection) }
                Spacer(minLength: 0)
                ClipIconButton(symbol: "tray.and.arrow.down", help: "Send to Shelf") { handlers.clipAction(.shelf) }
                ClipIconButton(symbol: "pin", help: "Pinboards (⌘P)") { handlers.clipCommand(.boardMenu(nil)) }
                ClipIconButton(symbol: "trash", help: "Delete \(items.count) (⌫)", tint: Theme.overdue) { handlers.clipAction(.delete) }
            }
        }
    }
}

// MARK: - Small parts

struct ClipIconButton: View {
    let symbol: String
    let help: String
    var tint: Color?
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 11.5, weight: .bold))
                .foregroundStyle(tint ?? Color.white)
                .frame(width: Theme.Metric.control, height: Theme.Metric.control)
                .background(Circle().fill(Color.white.opacity(hovering ? 0.16 : 0.10)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help)
        .accessibilityLabel(help)
    }
}

struct ClipChip: View {
    let title: String
    let action: () -> Void
    @State private var hovering = false
    var body: some View {
        Button(action: action) {
            Text(title).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(.white.opacity(0.88))
                .padding(.horizontal, 9).frame(height: 24)
                .background(Capsule().fill(Color.white.opacity(hovering ? 0.14 : 0.08)))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityLabel(title)
    }
}

/// Lays chips out in rows, wrapping.
struct ClipFlow: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, row: CGFloat = 0, widest: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x > 0, x + s.width > width { y += row + spacing; x = 0; row = 0 }
            x += s.width + spacing
            row = max(row, s.height)
            widest = max(widest, x - spacing)
        }
        return CGSize(width: min(width, widest), height: y + row)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, row: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x > bounds.minX, x + s.width > bounds.maxX { y += row + spacing; x = bounds.minX; row = 0 }
            v.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(s))
            x += s.width + spacing
            row = max(row, s.height)
        }
    }
}

/// Image clips' thumbnails, decoded off the main thread at the size they're shown.
@MainActor @Observable
final class ClipThumbs {
    static let shared = ClipThumbs()
    private var images: [String: NSImage] = [:]
    @ObservationIgnored private var loading: Set<String> = []

    /// The cached image (nil while it loads; the view redraws when it arrives).
    func image(_ url: URL, maxPixel: Int) -> NSImage? {
        let key = "\(url.path)@\(maxPixel)"
        if let i = images[key] { return i }
        guard !loading.contains(key) else { return nil }
        loading.insert(key)
        Task.detached(priority: .userInitiated) {
            let cg: CGImage? = {
                guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
                return CGImageSourceCreateThumbnailAtIndex(src, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: maxPixel,
                ] as CFDictionary)
            }()
            await MainActor.run {
                if let cg { self.images[key] = NSImage(cgImage: cg, size: NSSize(width: cg.width / 2, height: cg.height / 2)) }
                self.loading.remove(key)
            }
        }
        return nil
    }

    @ObservationIgnored private var icons: [String: NSImage] = [:]
    @ObservationIgnored private var sizes: [String: CGSize] = [:]

    /// A file's Finder icon (cached: rows redraw often).
    func icon(_ url: URL) -> NSImage {
        if let i = icons[url.path] { return i }
        let i = NSWorkspace.shared.icon(forFile: url.path)
        icons[url.path] = i
        return i
    }

    /// An image clip's pixel size (cached; read from the file's header).
    func size(_ url: URL) -> CGSize? {
        if let s = sizes[url.path] { return s }
        let s = Self.pixelSize(url)
        if let s { sizes[url.path] = s }
        return s
    }

    nonisolated static func pixelSize(_ url: URL) -> CGSize? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = p[kCGImagePropertyPixelWidth] as? Int, let h = p[kCGImagePropertyPixelHeight] as? Int else { return nil }
        return CGSize(width: w, height: h)
    }
}
