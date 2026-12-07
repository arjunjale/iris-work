import AppKit
import Observation
import QuickLookThumbnailing
import SwiftUI

/// What the Tools page works on: the Shelf selection, or files dropped on the page.
struct ToolsSubject: Equatable {
    var shelfIds: [UUID] = []
    var dropped: DropPayload?
    var isEmpty: Bool { shelfIds.isEmpty && (dropped?.isEmpty ?? true) }

    /// Computed by the controller (classifying goes through a pasteboard).
    var title = ""
    var detail = ""
    var kinds: Set<DragKind> = []
    /// Up to four thumbnails / icons for the subject card.
    var previews: [NSImage] = []

    static func == (a: ToolsSubject, b: ToolsSubject) -> Bool {
        a.shelfIds == b.shelfIds && a.dropped == b.dropped && a.title == b.title && a.kinds == b.kinds
    }
}

/// The box size of the Tools page (IslandPageLayout.toolsSize points here).
enum ToolsPageLayout {
    static let size = CGSize(width: 800, height: 640)
    static let detailWidth: CGFloat = 304
    static let tileHeight: CGFloat = 44
}

/// The Tools page's own state: it outlives the page view (pages are rebuilt on every switch).
@MainActor @Observable
final class ToolsUI {
    static let shared = ToolsUI()

    var query = ""
    var selectedId: String?
    /// Option values being edited, per tool (seeded from the engine's memory).
    var values: [String: ToolValues] = [:]
    /// `iris-ctl tools-files`: a subject to show (the page applies it).
    var injected: DropPayload?
    /// What the page shows now (test hooks run against it).
    var subject = ToolSubjectInfo()
    var subjectKinds: Set<DragKind> = []

    let engine: ToolEngine
    /// "Ask about this" (I-130).
    let ask: AskModel
    /// ⌘K and the test hooks focus the Ask field through this.
    var askFocusRequest = 0

    init(engine: ToolEngine? = nil) {
        let e = engine ?? .shared
        self.engine = e
        ask = AskModel(engine: e)
    }

    /// Esc on the Tools page: back out of Ask one level before the island closes (B-146).
    func escape() -> Bool {
        guard ask.isActive else { return false }
        ask.cancel()
        return true
    }

    /// A plan's step opened in the grid, with the plan's values (to edit everything there).
    func openInGrid(_ step: AskPlan.Step) {
        values[step.toolId] = step.values
        query = ""
        selectedId = step.toolId
        ask.clear()
    }

    func values(for tool: IrisTool) -> ToolValues {
        if let v = values[tool.id] { return v }
        let v = engine.values(for: tool)
        values[tool.id] = v
        return v
    }

    func set(_ id: String, _ value: String, for tool: IrisTool) {
        var v = values(for: tool)
        v[id] = value
        values[tool.id] = v
    }

    /// Tools that apply (all of them, dimmed, when nothing is chosen), filtered by the query.
    func visibleTools() -> [IrisTool] {
        ToolRegistry.all.filter { $0.matches(query) && (subject.isEmpty || applies($0)) }
    }

    func applies(_ tool: IrisTool) -> Bool {
        tool.accepts.applies(to: subject)
    }

    func selected(in visible: [IrisTool]) -> IrisTool? {
        if let id = selectedId, let t = visible.first(where: { $0.id == id }) { return t }
        if query.isEmpty, let last = engine.lastToolId, let t = visible.first(where: { $0.id == last }) { return t }
        return visible.first
    }

    func move(_ step: Int) {
        let visible = visibleTools()
        guard !visible.isEmpty else { return }
        let cur = selected(in: visible).flatMap { t in visible.firstIndex { $0.id == t.id } } ?? 0
        selectedId = visible[(cur + step + visible.count) % visible.count].id
    }

    /// Runs a tool on the current subject, on this Mac.
    @discardableResult
    func run(_ tool: IrisTool) -> ToolJob? {
        guard !subject.isEmpty, applies(tool) else { return nil }
        if let running = engine.latest(for: tool.id), running.state == .running { return running }
        let v = values(for: tool)
        let job = engine.run(tool, on: subject, values: v)
        // In-place tools (batch rename, new folder) are undoable from anywhere: ⌘Z, the capsule (I-101).
        if tool.inPlace {
            let engine = engine
            Task { @MainActor in
                await job.task?.value
                guard job.canUndo else { return }
                let n = job.moves.count
                let title = !job.createdFolders.isEmpty ? "Made \(job.createdFolders[0].lastPathComponent)"
                    : "Renamed \(n) file\(n == 1 ? "" : "s")"
                UndoCenter.shared.register(title, scope: "tools") { if job.canUndo { engine.undo(job) } }
            }
        }
        return job
    }
}

/// Every file tool and conversion Iris has (Services/Tools), on the Shelf selection or a
/// drop: a searchable grid grouped by kind, the chosen tool's options inline, Run, live
/// progress, and its results (Reveal · Open · Add to Shelf · drag out). DECISIONS I-34.
struct ToolsPage: View {
    let model: IslandModel
    let handlers: IslandHandlers
    let cameraGap: CGFloat
    @State private var dropTargeted = false
    @State private var ui = ToolsUI.shared
    @State private var engine = ToolEngine.shared
    @State private var icons: [NSImage] = []
    @FocusState private var searchFocused: Bool
    @FocusState private var askFocused: Bool

    private var s: ToolsSubject { model.toolsSubject }
    /// ImageRenderer (snapshots) can't draw text fields or scroll views.
    private var live: Bool { model.liveDrops }

    var body: some View {
        let visible = ui.visibleTools()
        let selected = ui.selected(in: visible)
        VStack(alignment: .leading, spacing: 0) {
            IslandCameraRow(model: model, cameraGap: cameraGap) {
                HStack(spacing: 8) {
                    ZStack {
                        Circle().fill(Theme.gold).frame(width: 24, height: 24)
                        Image(systemName: "wand.and.stars").font(.system(size: 10.5, weight: .bold)).foregroundStyle(.black)
                    }
                    Text("Tools").font(.system(size: 14, weight: .semibold)).foregroundStyle(.white)
                }
            } right: {
                saveSwitch
            }
            subjectStrip
                .padding(.horizontal, Theme.Space.lg)
                .padding(.top, Theme.Space.xs)
            AskBar(ask: ui.ask, live: live, focused: $askFocused, subjectEmpty: s.isEmpty) { ui.ask.submit(subject: ui.subject) }
                .padding(.horizontal, Theme.Space.lg)
                .padding(.top, Theme.Space.sm)
            if ui.ask.isActive {
                AskPanel(ask: ui.ask, ui: ui, engine: engine, handlers: handlers, live: live)
                    .padding(.horizontal, Theme.Space.lg)
                    .padding(.top, Theme.Space.sm)
                    .transition(.opacity)
            } else {
                HStack(alignment: .top, spacing: Theme.Space.md) {
                    VStack(alignment: .leading, spacing: Theme.Space.sm) {
                        searchField(visible: visible, selected: selected)
                        grid(visible, selected: selected)
                    }
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                    detail(selected)
                        .frame(width: ToolsPageLayout.detailWidth)
                }
                .padding(.horizontal, Theme.Space.lg)
                .padding(.top, Theme.Space.sm)
            }
            Spacer(minLength: 0)
        }
        .padding(.bottom, IslandPageLayout.footer)
        .overlay {
            if model.dragActive, model.liveDrops {
                DropCatcher(accepts: true, onHover: { h in withAnimation(Theme.quick) { dropTargeted = h } },
                            onDrop: { dropTargeted = false; return handlers.toolsDrop($0) })
            }
        }
        .onAppear {
            applyInjected()
            refreshSubject()
            if live { DispatchQueue.main.async { searchFocused = true } }
        }
        .onChange(of: model.toolsSubject) { _, _ in refreshSubject(); if ui.ask.phase != .running { ui.ask.clear() } }
        .onChange(of: ui.injected) { _, _ in applyInjected() }
        .onChange(of: ui.askFocusRequest) { _, _ in askFocused = true }
        .background {
            // ⌘K: the Ask field (I-130).
            Button("") { askFocused = true }
                .keyboardShortcut("k", modifiers: .command)
                .opacity(0).frame(width: 0, height: 0).accessibilityHidden(true)
        }
        .animation(Theme.quick, value: ui.ask.isActive)
    }

    // MARK: Subject

    private func applyInjected() {
        guard let p = ui.injected else { return }
        ui.injected = nil
        var subject = ToolsSubject(dropped: p)
        subject.kinds = p.kinds
        model.toolsSubject = subject
    }

    private func refreshSubject() {
        let info: ToolSubjectInfo
        if let d = s.dropped {
            info = ToolSubjectInfo(d)
        } else {
            let shelf = IrisServices.shared.shelf
            var files: [URL] = [], links: [String] = [], texts: [String] = []
            for id in s.shelfIds {
                guard let p = shelf.payload(for: id) else { continue }
                files += p.fileURLs
                links += p.links.filter { !links.contains($0) }
                if let t = p.text { texts.append(t) }
            }
            info = ToolSubjectInfo(files: files, text: texts.isEmpty ? nil : texts.joined(separator: "\n\n"), links: links)
        }
        ui.subject = info
        ui.subjectKinds = s.kinds.isEmpty ? (s.dropped?.kinds ?? []) : s.kinds
        icons = s.previews.isEmpty ? info.files.prefix(4).map { NSWorkspace.shared.icon(forFile: $0.path) } : s.previews
        guard s.previews.isEmpty, !info.files.isEmpty else { return }
        // Real thumbnails for dropped files (the Shelf's own items come with theirs).
        let files = Array(info.files.prefix(4))
        Task { @MainActor in
            var thumbs: [NSImage] = []
            for f in files {
                let r = QLThumbnailGenerator.Request(fileAt: f, size: CGSize(width: 80, height: 80), scale: 2, representationTypes: .thumbnail)
                let img = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: r).nsImage
                thumbs.append(img ?? NSWorkspace.shared.icon(forFile: f.path))
            }
            if ui.subject.files.prefix(4).elementsEqual(files) { icons = thumbs }
        }
    }

    private var subjectTitle: String {
        if !s.title.isEmpty { return s.title }
        let i = ui.subject
        if i.files.count == 1 { return i.files[0].lastPathComponent }
        if !i.files.isEmpty { return "\(i.files.count) items" }
        return i.links.first ?? (i.text.map { ShelfStore.title(for: $0) } ?? "")
    }

    private var subjectDetail: String {
        if !s.detail.isEmpty { return s.detail }
        let counts = Dictionary(grouping: ui.subject.kinds, by: { $0 }).mapValues(\.count)
        let parts = ToolFileKind.allCases.compactMap { k in counts[k].map { "\($0) \(k.label($0))" } }
        return s.dropped != nil ? (["Dropped here"] + parts).joined(separator: " · ") : parts.joined(separator: " · ")
    }

    private var subjectStrip: some View {
        HStack(spacing: Theme.Space.md) {
            ZStack {
                if s.isEmpty {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Theme.gold.opacity(dropTargeted ? 0.9 : 0.45), style: StrokeStyle(lineWidth: 1.2, dash: [4, 4]))
                        .frame(width: 38, height: 38)
                    Image(systemName: "plus").font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.gold)
                } else {
                    ForEach(Array(icons.prefix(4).enumerated()), id: \.offset) { i, img in
                        Image(nsImage: img).resizable().aspectRatio(contentMode: .fill)
                            .frame(width: 38, height: 38)
                            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(.black.opacity(0.7), lineWidth: 1))
                            .offset(x: CGFloat(i) * 12)
                    }
                    if icons.isEmpty {
                        Image(systemName: ui.subject.links.isEmpty ? "text.alignleft" : "link")
                            .font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.secondary)
                            .frame(width: 38, height: 38)
                            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.white.opacity(0.08)))
                    }
                }
            }
            .frame(width: 76, height: 44, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                Text(s.isEmpty ? "Nothing chosen" : subjectTitle)
                    .font(.system(size: 14, weight: .semibold)).foregroundStyle(.white)
                    .lineLimit(1).truncationMode(.middle)
                Text(s.isEmpty ? "Select items on the Shelf, or drop files here. Every tool is listed below." : subjectDetail)
                    .font(.system(size: 12)).foregroundStyle(Theme.secondary).lineLimit(1)
            }
            Spacer(minLength: Theme.Space.sm)
            if s.isEmpty {
                IslandButton(title: "Open Shelf", symbol: "tray.full") { handlers.selectPage(.shelf) }
            } else {
                IslandButton(title: s.shelfIds.isEmpty ? "Shelf" : "Change", symbol: "tray.full") { handlers.selectPage(.shelf) }
            }
        }
        .padding(.horizontal, Theme.Space.sm)
        .frame(height: 60)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.white.opacity(dropTargeted ? 0.10 : 0.06)))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
            .strokeBorder(dropTargeted ? Theme.gold : Color.white.opacity(0.06), lineWidth: dropTargeted ? 1.2 : 0.5))
    }

    /// Where results go: next to the original (default), or Iris's folder + the Shelf.
    private var saveSwitch: some View {
        Button {
            withAnimation(Theme.quick) { engine.saveToShelf.toggle() }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: engine.saveToShelf ? "tray.full" : "folder").font(.system(size: 10.5, weight: .semibold))
                Text(engine.saveToShelf ? "Results go on the Shelf" : "Results go next to the original")
                    .font(.system(size: 11.5, weight: .medium))
            }
            .foregroundStyle(Theme.secondary)
            .padding(.horizontal, 10).frame(height: 24)
            .background(Capsule().fill(Color.white.opacity(0.08)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help("Click to switch where new files go. Originals are never changed.")
    }

    // MARK: Search + grid

    @ViewBuilder
    private func searchField(visible: [IrisTool], selected: IrisTool?) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.tertiary)
            if live {
                TextField("", text: $ui.query, prompt: Text("Type to find a tool").foregroundStyle(Theme.tertiary))
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .foregroundStyle(.white)
                    .focused($searchFocused)
                    .onSubmit { if let t = ui.selected(in: ui.visibleTools()) { run(t) } }
                    .onKeyPress(.downArrow) { ui.move(visible.count > 2 ? 2 : 1); return .handled }
                    .onKeyPress(.upArrow) { ui.move(visible.count > 2 ? -2 : -1); return .handled }
                    .onKeyPress(.tab) { ui.move(1); return .handled }
                    // ←/→ walk the grid while the search is empty (they edit the text otherwise), I-103.
                    .onKeyPress(.leftArrow) { guard ui.query.isEmpty else { return .ignored }; ui.move(-1); return .handled }
                    .onKeyPress(.rightArrow) { guard ui.query.isEmpty else { return .ignored }; ui.move(1); return .handled }
                    .accessibilityLabel("Find a tool")
                    .onChange(of: ui.query) { _, _ in ui.selectedId = nil }
            } else {
                Text(ui.query.isEmpty ? "Type to find a tool" : ui.query).font(.system(size: 13)).foregroundStyle(Theme.tertiary)
            }
            Spacer(minLength: 0)
            if !ui.query.isEmpty {
                Button { ui.query = "" } label: {
                    Image(systemName: "xmark.circle.fill").font(.system(size: 12)).foregroundStyle(Theme.tertiary)
                }.buttonStyle(.plain)
            }
            Text("\(visible.count)").font(.system(size: 11, weight: .semibold).monospacedDigit()).foregroundStyle(Theme.tertiary)
        }
        .padding(.horizontal, 12)
        .frame(height: 34)
        .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Color.white.opacity(0.07)))
        .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous)
            .strokeBorder(searchFocused ? Theme.gold.opacity(0.8) : Color.clear, lineWidth: 1))
    }

    @ViewBuilder
    private func grid(_ visible: [IrisTool], selected: IrisTool?) -> some View {
        let content = VStack(alignment: .leading, spacing: Theme.Space.md) {
            if visible.isEmpty {
                VStack(spacing: Theme.Space.xs) {
                    Text(ui.query.isEmpty ? "No tool works on what's chosen." : "No tool matches “\(ui.query)”.")
                        .font(.system(size: 12.5, weight: .medium)).foregroundStyle(Theme.secondary)
                    if !ui.query.isEmpty {
                        HStack(spacing: Theme.Space.xs) {
                            IslandButton(title: "Ask instead", symbol: "sparkle", style: .primary) {
                                ui.ask.text = ui.query
                                ui.query = ""
                                ui.ask.submit(subject: ui.subject)
                            }
                            IslandButton(title: "Clear the search", symbol: "xmark.circle") { ui.query = "" }
                        }
                    } else {
                        IslandButton(title: "Choose other files", symbol: "tray.full") { handlers.selectPage(.shelf) }
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 100)
            }
            ForEach(ToolCategory.allCases) { cat in
                let tools = visible.filter { $0.category == cat }
                if !tools.isEmpty {
                    VStack(alignment: .leading, spacing: Theme.Space.xs) {
                        Text(cat.title.uppercased()).font(.system(size: 10.5, weight: .bold)).kerning(0.6)
                            .foregroundStyle(Theme.tertiary)
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: Theme.Space.xs), count: 2),
                                  alignment: .leading, spacing: Theme.Space.xs) {
                            ForEach(tools) { t in
                                ToolTile(tool: t, selected: t.id == selected?.id, enabled: !s.isEmpty && ui.applies(t),
                                         running: engine.latest(for: t.id)?.state == .running) {
                                    ui.selectedId = t.id
                                }
                            }
                        }
                    }
                }
            }
        }
        .padding(.bottom, Theme.Space.sm)
        if live {
            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: false) { content }
                    .onChange(of: selected?.id) { _, id in if let id { withAnimation(Theme.quick) { proxy.scrollTo(id) } } }
            }
            .frame(maxHeight: .infinity)
        } else {
            content.frame(maxHeight: .infinity, alignment: .top).clipped()
        }
    }

    // MARK: Detail

    @ViewBuilder
    private func detail(_ tool: IrisTool?) -> some View {
        Group {
            if let tool {
                let body = ToolDetail(tool: tool, ui: ui, engine: engine, subjectEmpty: s.isEmpty, live: live,
                                      run: { run(tool) }, handlers: handlers)
                if live {
                    ScrollView(.vertical, showsIndicators: false) { body }
                } else {
                    body
                }
            } else {
                Text("Pick a tool on the left").font(.system(size: 13)).foregroundStyle(Theme.tertiary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Color.white.opacity(0.05)))
    }

    private func run(_ tool: IrisTool) {
        ui.run(tool)
    }
}

/// One tool in the grid: a flat coloured glyph square and its name.
struct ToolTile: View {
    let tool: IrisTool
    let selected: Bool
    let enabled: Bool
    let running: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(enabled ? tool.category.accent : Color.white.opacity(0.10))
                        .frame(width: 28, height: 28)
                    Image(systemName: tool.symbol).font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(enabled ? Color.black : Theme.tertiary)
                }
                Text(tool.title).font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(enabled ? Color.white : Theme.secondary)
                    .lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 0)
                if running {
                    Circle().fill(tool.category.accent).frame(width: 6, height: 6)
                }
            }
            .padding(.horizontal, 8)
            .frame(height: ToolsPageLayout.tileHeight)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(selected ? Color.white.opacity(0.14) : Color.white.opacity(hovering ? 0.08 : 0.04)))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(selected ? tool.category.accent : Color.clear, lineWidth: 1.2))
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .id(tool.id)
        .onHover { h in withAnimation(Theme.quick) { hovering = h } }
        .help(tool.summary)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(tool.title)
        .accessibilityValue([tool.summary, enabled ? nil : "Doesn't work on what's chosen", running ? "Running" : nil]
            .compactMap { $0 }.joined(separator: ", "))
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }
}

/// The chosen tool: what it does, its options inline, Run, progress and results.
struct ToolDetail: View {
    let tool: IrisTool
    let ui: ToolsUI
    let engine: ToolEngine
    let subjectEmpty: Bool
    let live: Bool
    let run: () -> Void
    let handlers: IslandHandlers

    private var values: ToolValues { ui.values(for: tool) }
    private var job: ToolJob? { engine.latest(for: tool.id) }
    private var matching: [URL] { tool.accepts.matches(ui.subject) }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.md) {
            header
            if !tool.options.isEmpty {
                VStack(alignment: .leading, spacing: Theme.Space.sm) {
                    ForEach(tool.options.filter { $0.visible?(values) ?? true }) { o in
                        OptionRow(option: o, value: values[o.id], live: live) { ui.set(o.id, $0, for: tool) }
                    }
                }
            }
            if tool.id == FileTools.rename.id, !matching.isEmpty { renamePreview }
            runRow
            if let job { ToolJobView(job: job, engine: engine, handlers: handlers, live: live, accent: tool.category.accent) }
        }
        .padding(Theme.Space.md)
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 9, style: .continuous).fill(tool.category.accent).frame(width: 32, height: 32)
                    Image(systemName: tool.symbol).font(.system(size: 14, weight: .semibold)).foregroundStyle(.black)
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(tool.title).font(.system(size: 15, weight: .semibold)).foregroundStyle(.white)
                    Text(tool.summary).font(.system(size: 11.5)).foregroundStyle(Theme.secondary).lineLimit(2)
                }
            }
            if let note = availabilityNote {
                Text(note.text).font(.system(size: 11.5)).foregroundStyle(note.warn ? Theme.overdue : Theme.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var availabilityNote: (text: String, warn: Bool)? {
        if subjectEmpty { return ("Choose files first.", false) }
        if !ui.applies(tool) { return ("Doesn't work on what's chosen.", true) }
        if let p = tool.requirement.problem { return (p, true) }
        if tool.inPlace { return ("Changes the items where they are. You can undo it.", false) }
        let n = matching.count, total = ui.subject.files.count
        if n > 0, n < total { return ("Works on \(n) of the \(total) items.", false) }
        return nil
    }

    private var renamePreview: some View {
        let plan = (try? FileTools.renamePlan(Array(matching.prefix(3)), values: values)) ?? []
        return VStack(alignment: .leading, spacing: 3) {
            ForEach(plan, id: \.self) { m in
                HStack(spacing: 4) {
                    Text(m.from.lastPathComponent).foregroundStyle(Theme.tertiary).lineLimit(1).truncationMode(.middle)
                    Image(systemName: "arrow.right").font(.system(size: 8, weight: .bold)).foregroundStyle(Theme.tertiary)
                    Text(m.to.lastPathComponent).foregroundStyle(.white).lineLimit(1).truncationMode(.middle)
                }
                .font(.system(size: 11.5))
            }
            if matching.count > 3 { Text("and \(matching.count - 3) more").font(.system(size: 11)).foregroundStyle(Theme.tertiary) }
        }
    }

    private var canRun: Bool {
        guard !subjectEmpty, ui.applies(tool) else { return false }
        if job?.state == .running { return false }
        return tool.requirement.problem == nil
    }

    private var runTitle: String {
        let n = matching.count
        return n > 1 ? "\(tool.verb) \(n) files" : tool.verb
    }

    private var runRow: some View {
        VStack(alignment: .leading, spacing: Theme.Space.xs) {
            HStack(spacing: Theme.Space.xs) {
                Button(action: run) {
                    HStack(spacing: 6) {
                        Text(runTitle).font(.system(size: 13, weight: .semibold))
                        Text("↩").font(.system(size: 11, weight: .bold)).opacity(0.6)
                    }
                    .foregroundStyle(canRun ? Color.black : Theme.tertiary)
                    .padding(.horizontal, 16).frame(height: 32)
                    .background(Capsule().fill(canRun ? Theme.gold : Color.white.opacity(0.08)))
                    .contentShape(Capsule())
                }
                .buttonStyle(PressSquish())
                .disabled(!canRun)
                if let job, job.state == .running {
                    Button { engine.cancel(job) } label: {
                        Text("Cancel").font(.system(size: 12.5, weight: .semibold)).foregroundStyle(.white)
                            .padding(.horizontal, 14).frame(height: 32)
                            .background(Capsule().fill(Color.white.opacity(0.11)))
                    }.buttonStyle(.plain)
                }
                Spacer(minLength: 0)
            }
            whereRow
        }
    }

    /// Every tool runs on this Mac (work edition: no remote worker).
    private var whereRow: some View {
        Label("On this Mac", systemImage: "laptopcomputer").font(.system(size: 11.5)).foregroundStyle(Theme.tertiary)
    }
}

/// One option: a label and its control (chips, a menu, a field or a switch).
struct OptionRow: View {
    let option: ToolOption
    let value: String
    let live: Bool
    let set: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(option.title).font(.system(size: 11.5, weight: .medium)).foregroundStyle(Theme.secondary)
            control
            if let help = option.help {
                Text(help).font(.system(size: 10.5)).foregroundStyle(Theme.tertiary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder private var control: some View {
        switch option.kind {
        case .choice(let choices):
            SegmentChips(choices: choices.map { ($0.id, $0.title) }, selected: value, compact: false, set: set)
        case .number(let lo, let hi, let unit):
            HStack(spacing: 6) {
                field(placeholder: String(lo), secret: false)
                    .frame(width: 84)
                if !unit.isEmpty { Text(unit).font(.system(size: 12)).foregroundStyle(Theme.tertiary) }
                if let n = Int(value), n < lo || n > hi {
                    Text("\(lo)–\(hi)").font(.system(size: 11)).foregroundStyle(Theme.overdue)
                }
            }
        case .text(let placeholder):
            field(placeholder: placeholder, secret: false)
        case .secret(let placeholder):
            field(placeholder: placeholder, secret: true)
        case .toggle:
            Button { set(value == "1" ? "0" : "1") } label: {
                HStack(spacing: 8) {
                    ZStack(alignment: value == "1" ? .trailing : .leading) {
                        Capsule().fill(value == "1" ? Theme.gold : Color.white.opacity(0.14)).frame(width: 30, height: 18)
                        Circle().fill(value == "1" ? Color.black : Color.white.opacity(0.8)).frame(width: 14, height: 14).padding(2)
                    }
                    Text(value == "1" ? "On" : "Off").font(.system(size: 12)).foregroundStyle(Theme.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    @ViewBuilder private func field(placeholder: String, secret: Bool) -> some View {
        Group {
            if !live {
                Text(value.isEmpty ? placeholder : (secret ? String(repeating: "•", count: value.count) : value))
                    .foregroundStyle(value.isEmpty ? Theme.tertiary : .white)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else if secret {
                SecureField("", text: Binding(get: { value }, set: set), prompt: Text(placeholder).foregroundStyle(Theme.tertiary))
            } else {
                TextField("", text: Binding(get: { value }, set: set), prompt: Text(placeholder).foregroundStyle(Theme.tertiary))
            }
        }
        .textFieldStyle(.plain)
        .font(.system(size: 12.5))
        .foregroundStyle(.white)
        .padding(.horizontal, 10)
        .frame(height: 28)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.white.opacity(0.08)))
    }
}

/// Flat capsule chips (one selected): wraps onto more lines when they don't fit.
struct SegmentChips: View {
    let choices: [(String, String)]
    let selected: String
    var compact = false
    let set: (String) -> Void

    var body: some View {
        FlowRow(spacing: 5) {
            ForEach(choices, id: \.0) { c in
                let on = c.0 == selected
                Button { set(c.0) } label: {
                    Text(c.1).font(.system(size: compact ? 11 : 12, weight: on ? .semibold : .medium))
                        .foregroundStyle(on ? Color.black : Color.white.opacity(0.85))
                        .padding(.horizontal, compact ? 9 : 10).frame(height: compact ? 22 : 26)
                        .background(Capsule().fill(on ? Color.white : Color.white.opacity(0.08)))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
    }
}

/// A run's progress and results.
struct ToolJobView: View {
    let job: ToolJob
    let engine: ToolEngine
    let handlers: IslandHandlers
    let live: Bool
    let accent: Color
    var textHeight: CGFloat = 150
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.sm) {
            Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1)
            status
            if !job.outputs.isEmpty {
                VStack(spacing: 6) {
                    ForEach(job.outputs) { o in ToolOutputRow(output: o, job: job, engine: engine, handlers: handlers) }
                }
            }
            if !job.swatches.isEmpty { swatches }
            if let t = job.text, !t.isEmpty { textBox(t) }
            if !job.references.isEmpty, job.outputs.isEmpty {
                HStack(spacing: Theme.Space.xs) {
                    IslandButton(title: "Show in Finder", symbol: "magnifyingglass") {
                        NSWorkspace.shared.activateFileViewerSelecting(Array(job.references.prefix(200)))
                    }
                    if job.canUndo { IslandButton(title: "Undo", symbol: "arrow.uturn.backward") { engine.undo(job) } }
                }
            }
            if !job.failures.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(job.failures.prefix(4), id: \.self) { f in
                        Text(f).font(.system(size: 11)).foregroundStyle(Theme.overdue).lineLimit(2)
                    }
                    if job.failures.count > 4 {
                        Text("and \(job.failures.count - 4) more").font(.system(size: 11)).foregroundStyle(Theme.overdue)
                    }
                }
            }
        }
    }

    private var status: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                switch job.state {
                case .running:
                    Text("Working…").foregroundStyle(.white)
                    Spacer(minLength: 0)
                    Text("\(Int(job.progress * 100)) %").monospacedDigit().foregroundStyle(Theme.secondary)
                case .done:
                    Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundStyle(Color(red: 0.35, green: 0.85, blue: 0.5))
                    Text(job.undone ? "Undone" : (job.note ?? "Done")).foregroundStyle(.white).lineLimit(2)
                case .failed:
                    Image(systemName: "exclamationmark").font(.system(size: 10, weight: .bold)).foregroundStyle(Theme.overdue)
                    Text(job.error ?? "That didn't work. Try again.").foregroundStyle(Theme.overdue).lineLimit(4).fixedSize(horizontal: false, vertical: true)
                case .cancelled:
                    Text("Cancelled").foregroundStyle(Theme.secondary)
                }
            }
            .font(.system(size: 12, weight: .medium))
            if job.state == .running {
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.white.opacity(0.10))
                        Capsule().fill(accent).frame(width: max(6, g.size.width * job.progress))
                    }
                }
                .frame(height: 6)
                .animation(.linear(duration: 0.2), value: job.progress)
            }
        }
    }

    private var swatches: some View {
        FlowRow(spacing: 6) {
            ForEach(job.swatches, id: \.self) { hex in
                Button { IrisPasteboard.copy(hex) } label: {
                    VStack(spacing: 3) {
                        RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color(hex: hex)).frame(width: 38, height: 30)
                            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Color.white.opacity(0.15), lineWidth: 0.5))
                        Text(hex).font(.system(size: 9.5, weight: .medium).monospaced()).foregroundStyle(Theme.secondary)
                    }
                }
                .buttonStyle(.plain)
                .help("Copy \(hex)")
            }
        }
    }

    private func textBox(_ t: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Group {
                let text = Text(t).font(.system(size: 11.5, design: t.contains("  ") ? .monospaced : .default))
                    .foregroundStyle(.white.opacity(0.9))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                if live {
                    ScrollView(.vertical) { text.textSelection(.enabled).padding(10) }.frame(maxHeight: textHeight)
                } else {
                    text.lineLimit(Int(textHeight / 16)).padding(10)
                }
            }
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.black.opacity(0.35)))
            HStack(spacing: Theme.Space.xs) {
                IslandButton(title: copied ? "Copied" : "Copy", symbol: copied ? "checkmark" : "doc.on.doc") {
                    IrisPasteboard.copy(t)
                    withAnimation(Theme.quick) { copied = true }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { copied = false }
                }
                if job.outputs.isEmpty {
                    IslandButton(title: "Save as text", symbol: "square.and.arrow.down") { engine.saveText(of: job) }
                }
            }
        }
    }
}

/// One output: drag it out, Reveal, Open, Add to Shelf.
struct ToolOutputRow: View {
    let output: ToolOutput
    let job: ToolJob
    let engine: ToolEngine
    let handlers: IslandHandlers
    @State private var thumb: NSImage?

    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 8) {
                // Quick Look's thumbnail like the subject strip (the file icon until it arrives).
                Image(nsImage: thumb ?? NSWorkspace.shared.icon(forFile: output.url.path)).resizable()
                    .aspectRatio(contentMode: thumb == nil ? .fit : .fill)
                    .frame(width: 26, height: 26)
                    .clipShape(RoundedRectangle(cornerRadius: thumb == nil ? 0 : 5, style: .continuous))
                    .task(id: output.url) { thumb = await ToolThumbnails.image(for: output.url) }
                VStack(alignment: .leading, spacing: 1) {
                    Text(output.url.lastPathComponent).font(.system(size: 12, weight: .medium)).foregroundStyle(.white)
                        .lineLimit(1).truncationMode(.middle)
                    Text(sub).font(.system(size: 10.5)).foregroundStyle(Theme.tertiary).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .overlay(ToolDragSource(url: output.url, onDrag: handlers.shelfDragOut))
            iconButton("magnifyingglass", "Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([output.url]) }
            iconButton("arrow.up.forward.app", "Open") { NSWorkspace.shared.open(output.url) }
            iconButton(AirDrop.symbol, "AirDrop") { handlers.airDrop([output.url]) } // I-38 (stacks branch)
            if output.shelfItemId == nil {
                iconButton("tray.and.arrow.down", "Add to Shelf") { engine.addToShelf(output, of: job) }
            } else {
                Image(systemName: "tray.full.fill").font(.system(size: 11)).foregroundStyle(Theme.gold)
                    .frame(width: 26, height: 26).help("On the Shelf")
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.white.opacity(0.06)))
    }

    private var sub: String {
        let size = ToolSupport.bytes(ToolSupport.size(output.url))
        let place = output.inIrisFolder ? "Iris folder" : output.url.deletingLastPathComponent().lastPathComponent
        return "\(size) · \(place)"
    }

    private func iconButton(_ symbol: String, _ help: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(.white.opacity(0.85))
                .frame(width: 26, height: 26)
                .background(Circle().fill(Color.white.opacity(0.08)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
    }
}

/// Drags a result out of the island (Finder, Mail, …). Tells the island a drag-out is
/// running so it doesn't melt into the droplet as if something were dragged in.
struct ToolDragSource: NSViewRepresentable {
    let url: URL
    let onDrag: (Bool) -> Void

    func makeNSView(context: Context) -> ToolDragSourceView { ToolDragSourceView() }
    func updateNSView(_ v: ToolDragSourceView, context: Context) {
        v.url = url
        v.onDrag = onDrag
    }
}

final class ToolDragSourceView: NSView, NSDraggingSource {
    var url: URL?
    var onDrag: (Bool) -> Void = { _ in }
    private var down: NSEvent?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { down = event }
    override func mouseUp(with event: NSEvent) { down = nil }

    override func mouseDragged(with event: NSEvent) {
        guard let down, let url else { return }
        let a = down.locationInWindow, b = event.locationInWindow
        guard hypot(b.x - a.x, b.y - a.y) > 4 else { return }
        self.down = nil
        let item = NSDraggingItem(pasteboardWriter: url as NSURL)
        let p = convert(a, from: nil)
        item.setDraggingFrame(NSRect(x: p.x - 16, y: p.y - 16, width: 32, height: 32), contents: NSWorkspace.shared.icon(forFile: url.path))
        onDrag(true)
        beginDraggingSession(with: [item], event: down, source: self)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? [.copy] : [.copy, .generic]
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        onDrag(false)
    }
}

extension Color {
    /// "#RRGGBB".
    init(hex: String) {
        let v = UInt32(hex.trimmingCharacters(in: CharacterSet(charactersIn: "#")), radix: 16) ?? 0
        self.init(red: Double(v >> 16 & 0xFF) / 255, green: Double(v >> 8 & 0xFF) / 255, blue: Double(v & 0xFF) / 255)
    }
}

/// A tool button: icon + title, dimmed when it can't take the subject.
struct ToolChip: View {
    let symbol: String
    let title: String
    let enabled: Bool
    let accent: Color
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: symbol).font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(enabled ? (hovering ? Color.black : accent) : Theme.tertiary)
                Text(title).font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(enabled ? (hovering ? Color.black : Color.white) : Theme.tertiary)
            }
            .padding(.horizontal, 11).frame(height: 30)
            .background(Capsule().fill(hovering && enabled ? Theme.gold : Color.white.opacity(enabled ? 0.09 : 0.03)))
            .contentShape(Capsule())
            .opacity(enabled ? 1 : 0.5)
        }
        .buttonStyle(PressSquish())
        .disabled(!enabled)
        .onHover { h in withAnimation(Theme.quick) { hovering = h } }
    }
}

/// Lays chips out left to right, wrapping.
struct FlowRow: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, row: CGFloat = 0, maxX: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x > 0, x + s.width > width { x = 0; y += row + spacing; row = 0 }
            x += s.width + spacing
            maxX = max(maxX, x - spacing)
            row = max(row, s.height)
        }
        return CGSize(width: min(width, maxX), height: y + row)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, row: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x > bounds.minX, x + s.width > bounds.maxX { x = bounds.minX; y += row + spacing; row = 0 }
            v.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(s))
            x += s.width + spacing
            row = max(row, s.height)
        }
    }
}

/// Quick Look thumbnails for result rows, cached by path + modification date.
@MainActor
enum ToolThumbnails {
    private static var cache: [String: NSImage] = [:]

    static func image(for url: URL, side: CGFloat = 52) async -> NSImage? {
        let mod = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)?.timeIntervalSince1970 ?? 0
        let key = "\(url.path)#\(mod)"
        if let hit = cache[key] { return hit }
        let r = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: side, height: side), scale: 2, representationTypes: .thumbnail)
        guard let img = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: r).nsImage else { return nil }
        if cache.count > 200 { cache.removeAll() }
        cache[key] = img
        return img
    }
}

// MARK: - Ask (I-130)

/// "Ask about this": one line above the grid. Return plans; Return again runs; ⌘K focuses it.
struct AskBar: View {
    let ask: AskModel
    let live: Bool
    var focused: FocusState<Bool>.Binding
    let subjectEmpty: Bool
    let submit: () -> Void

    var body: some View {
        @Bindable var ask = ask
        HStack(spacing: 8) {
            Image(systemName: "sparkle").font(.system(size: 12, weight: .bold)).foregroundStyle(Theme.gold)
            if live {
                TextField("", text: $ask.text, prompt: Text(placeholder).foregroundStyle(Theme.tertiary))
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .foregroundStyle(.white)
                    .focused(focused)
                    .onSubmit(submit)
                    .accessibilityLabel("Ask about these files")
            } else {
                Text(ask.text.isEmpty ? placeholder : ask.text).font(.system(size: 13))
                    .foregroundStyle(ask.text.isEmpty ? Theme.tertiary : .white).lineLimit(1)
            }
            Spacer(minLength: 0)
            if ask.phase == .thinking {
                Text("Planning…").font(.system(size: 11.5, weight: .medium)).foregroundStyle(Theme.secondary)
            }
            if ask.isActive || !ask.text.isEmpty {
                Button { ask.clear() } label: {
                    Image(systemName: "xmark.circle.fill").font(.system(size: 12)).foregroundStyle(Theme.tertiary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear Ask")
            } else {
                Text("⌘K").font(.system(size: 10.5, weight: .semibold).monospaced()).foregroundStyle(Theme.tertiary)
                    .padding(.horizontal, 6).frame(height: 18)
                    .background(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Color.white.opacity(0.14), lineWidth: 1))
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 36)
        .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Color.white.opacity(0.07)))
        .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous)
            .strokeBorder(focused.wrappedValue ? Theme.gold : Color.clear, lineWidth: 1))
    }

    private var placeholder: String {
        subjectEmpty ? "Ask: choose files first, then say what you want" : "Ask about this — “make these small enough for email”"
    }
}

/// The plan (steps with their options as chips), Run, and the run's results; or why there's no plan.
struct AskPanel: View {
    let ask: AskModel
    let ui: ToolsUI
    let engine: ToolEngine
    let handlers: IslandHandlers
    let live: Bool

    var body: some View {
        let content = VStack(alignment: .leading, spacing: Theme.Space.sm) {
            if ask.phase == .thinking {
                thinking
            } else if let plan = ask.plan {
                header(plan)
                if !plan.steps.isEmpty {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(plan.steps.enumerated()), id: \.element.id) { i, step in
                            AskStepRow(index: i, step: step, ask: ask, live: live, last: i == plan.steps.count - 1,
                                       open: { ui.openInGrid(step) })
                        }
                    }
                }
                notes(plan)
                if !plan.isRunnable { suggestions(plan) }
                if plan.isRunnable { runRow(plan) }
                if let job = ask.job {
                    ToolJobView(job: job, engine: engine, handlers: handlers, live: live,
                                accent: plan.steps.last?.tool.category.accent ?? Theme.gold, textHeight: 220)
                }
            }
        }
        .padding(Theme.Space.md)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        Group {
            if live { ScrollView(.vertical, showsIndicators: false) { content } } else { content }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Color.white.opacity(0.05)))
    }

    private var thinking: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Planning “\(ask.asked)”").font(.system(size: 13, weight: .semibold)).foregroundStyle(.white).lineLimit(2)
            AskSweep().frame(height: 3)
            Text("On this Mac. Iris only uses its own tools; nothing runs until you say so.")
                .font(.system(size: 11.5)).foregroundStyle(Theme.tertiary)
        }
    }

    private func header(_ plan: AskPlan) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(plan.isRunnable ? (plan.intent == .answer ? "Answer" : "Plan") : "No plan")
                .font(.system(size: 15, weight: .semibold)).foregroundStyle(.white)
            Text(plan.source.rawValue).font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(plan.source == .model ? Color.black : Theme.secondary)
                .padding(.horizontal, 7).frame(height: 18)
                .background(Capsule().fill(plan.source == .model ? Theme.gold : Color.white.opacity(0.08)))
            if !plan.note.isEmpty {
                Text(plan.note).font(.system(size: 12)).foregroundStyle(Theme.secondary).lineLimit(2)
            }
            Spacer(minLength: 0)
        }
    }

    @ViewBuilder
    private func notes(_ plan: AskPlan) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            if let f = ask.fallbackNote {
                Label(f, systemImage: "info.circle").font(.system(size: 11.5)).foregroundStyle(Theme.tertiary)
            }
            ForEach(plan.problems, id: \.self) { p in
                Label(p, systemImage: "exclamationmark.circle").font(.system(size: 11.5)).foregroundStyle(Theme.overdue)
            }
            ForEach(plan.adjustments.prefix(3), id: \.self) { a in
                Text(a).font(.system(size: 11)).foregroundStyle(Theme.tertiary)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private func suggestions(_ plan: AskPlan) -> some View {
        let tools = plan.suggestions.compactMap(AskCatalog.tool)
        if !tools.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("CLOSEST TOOLS").font(.system(size: 10.5, weight: .bold)).kerning(0.6).foregroundStyle(Theme.tertiary)
                FlowRow(spacing: 6) {
                    ForEach(tools) { t in
                        ToolChip(symbol: t.symbol, title: t.title, enabled: true, accent: t.category.accent) {
                            ui.query = ""
                            ui.selectedId = t.id
                            ask.clear()
                        }
                    }
                }
            }
        }
    }

    private func runRow(_ plan: AskPlan) -> some View {
        let confirming = ask.phase == .confirming
        let running = ask.job?.state == .running
        let n = plan.steps.count
        let title: String = {
            if confirming {
                let files = plan.steps[0].tool.accepts.matches(ui.subject).count
                return "\(plan.steps[0].tool.verb) \(files) item\(files == 1 ? "" : "s") where they are?"
            }
            if plan.needsConfirm { return plan.steps[0].tool.verb + "…" }
            if plan.intent == .answer { return ask.job == nil ? "Answer" : "Ask again" }
            return n == 1 ? plan.steps[0].tool.verb : "Run \(n) steps"
        }()
        return HStack(spacing: Theme.Space.xs) {
            Button { ask.run(subject: ui.subject) } label: {
                HStack(spacing: 6) {
                    Text(title).font(.system(size: 13, weight: .semibold))
                    Text("↩").font(.system(size: 11, weight: .bold)).opacity(0.6)
                }
                .foregroundStyle(running ? Theme.tertiary : Color.black)
                .padding(.horizontal, 16).frame(height: 32)
                .background(Capsule().fill(running ? Color.white.opacity(0.08) : confirming ? Theme.overdue : Theme.gold))
                .contentShape(Capsule())
            }
            .buttonStyle(PressSquish())
            .disabled(running)
            if running || confirming {
                Button { ask.cancel() } label: {
                    Text(running ? "Cancel" : "Not now").font(.system(size: 12.5, weight: .semibold)).foregroundStyle(.white)
                        .padding(.horizontal, 14).frame(height: 32)
                        .background(Capsule().fill(Color.white.opacity(0.11)))
                }.buttonStyle(.plain)
            }
            Spacer(minLength: 0)
            if plan.needsConfirm {
                Label("Changes items where they are · Undo with ⌘Z", systemImage: "exclamationmark.triangle")
                    .font(.system(size: 11.5)).foregroundStyle(confirming ? Theme.overdue : Theme.tertiary)
            } else if n > 1 {
                Text("Only the last step's result is kept").font(.system(size: 11.5)).foregroundStyle(Theme.tertiary)
            }
        }
    }
}

/// One step: number, the tool, its options as chips (click cycles a choice, flips a switch;
/// numbers and text are typed in place). Options the request set come first, filled.
struct AskStepRow: View {
    let index: Int
    let step: AskPlan.Step
    let ask: AskModel
    let live: Bool
    let last: Bool
    let open: () -> Void

    var body: some View {
        let tool = step.tool
        HStack(alignment: .top, spacing: 10) {
            VStack(spacing: 0) {
                Text("\(index + 1)").font(.system(size: 11, weight: .bold).monospacedDigit()).foregroundStyle(.white)
                    .frame(width: 22, height: 22)
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.25), lineWidth: 1))
                if !last { Rectangle().fill(Color.white.opacity(0.14)).frame(width: 1).frame(maxHeight: .infinity) }
            }
            .frame(width: 22)
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 7, style: .continuous).fill(tool.category.accent).frame(width: 24, height: 24)
                        Image(systemName: tool.symbol).font(.system(size: 11, weight: .semibold)).foregroundStyle(.black)
                    }
                    Text(tool.title).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(.white)
                    Text(tool.summary).font(.system(size: 11.5)).foregroundStyle(Theme.tertiary).lineLimit(1)
                    Spacer(minLength: 0)
                    Button(action: open) {
                        Image(systemName: "slider.horizontal.3").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.secondary)
                            .frame(width: 24, height: 24).background(Circle().fill(Color.white.opacity(0.08)))
                    }
                    .buttonStyle(.plain).help("Open in Tools with every option").accessibilityLabel("Open \(tool.title) in Tools")
                }
                let shown = options(tool)
                if !shown.isEmpty {
                    FlowRow(spacing: 5) {
                        ForEach(shown) { o in
                            AskChip(option: o, value: step.values[o.id], set: step.setByRequest.contains(o.id), live: live) {
                                ask.set(step: step.id, option: o.id, value: $0)
                            }
                        }
                    }
                }
            }
            .padding(.bottom, last ? 0 : Theme.Space.sm)
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Step \(index + 1): \(tool.title)")
    }

    /// Visible, non-secret options; the ones the request set first.
    private func options(_ tool: IrisTool) -> [ToolOption] {
        let visible = tool.options.filter { !$0.isSecret && ($0.visible?(step.values) ?? true) }
        return visible.filter { step.setByRequest.contains($0.id) } + visible.filter { !step.setByRequest.contains($0.id) }
    }
}

struct AskChip: View {
    let option: ToolOption
    let value: String
    /// Set by the request (filled) rather than a default (outlined).
    let set: Bool
    let live: Bool
    let change: (String) -> Void

    var body: some View {
        HStack(spacing: 4) {
            Text(option.title).foregroundStyle(set ? Color.black.opacity(0.6) : Theme.tertiary)
            control
        }
        .font(.system(size: 11.5, weight: .semibold))
        .padding(.horizontal, 9).frame(height: 24)
        .background(Capsule().fill(set ? Color.white : Color.white.opacity(0.06)))
        .overlay(Capsule().strokeBorder(set ? Color.clear : Color.white.opacity(0.14), lineWidth: 1))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(option.title): \(display)")
    }

    private var display: String {
        switch option.kind {
        case .choice(let cs): cs.first { $0.id == value }?.title ?? value
        case .toggle: value == "1" ? "On" : "Off"
        default: value.isEmpty ? "—" : value
        }
    }

    @ViewBuilder private var control: some View {
        switch option.kind {
        case .choice(let cs):
            Button {
                let i = cs.firstIndex { $0.id == value } ?? -1
                change(cs[(i + 1) % cs.count].id)
            } label: { Text(display).foregroundStyle(set ? Color.black : .white) }
            .buttonStyle(.plain)
            .contextMenu { ForEach(cs) { c in Button(c.title) { change(c.id) } } }
            .help("Click for the next choice; right-click for all")
        case .toggle:
            Button { change(value == "1" ? "0" : "1") } label: { Text(display).foregroundStyle(set ? Color.black : .white) }
                .buttonStyle(.plain)
        case .number, .text:
            if live {
                TextField("", text: Binding(get: { value }, set: change))
                    .textFieldStyle(.plain)
                    .foregroundStyle(set ? Color.black : .white)
                    .frame(width: min(option.isText ? 420 : 120, max(36, CGFloat(value.count) * 7.2 + 14)))
            } else {
                Text(display).foregroundStyle(set ? Color.black : .white)
            }
        case .secret:
            EmptyView()
        }
    }
}

/// A flat gold segment sliding along a hairline while a plan is made (no dots, no glow).
struct AskSweep: View {
    @State private var phase: CGFloat = 0

    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.08))
                Capsule().fill(Theme.gold).frame(width: g.size.width * 0.22)
                    .offset(x: (g.size.width * 1.22) * phase - g.size.width * 0.22)
            }
            .clipShape(Capsule())
        }
        .onAppear {
            withAnimation(IrisA11y.reduceMotion ? nil : .linear(duration: 1.1).repeatForever(autoreverses: false)) { phase = 1 }
        }
    }
}
