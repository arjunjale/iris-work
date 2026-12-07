import AppKit
import SwiftUI

// Clipboard 2's parts of the page (I-120…I-126): the mode switch, Pause and Collect in the
// camera row, the pinboards row, the paste stack (strip + detail) and snippets (list + detail).
// Flat solid colour on black, hairlines, no glows.

struct ClipModeSwitch: View {
    let mode: ClipPageMode
    let pick: (ClipPageMode) -> Void

    var body: some View {
        HStack(spacing: 2) {
            ForEach(ClipPageMode.allCases, id: \.self) { m in
                let on = m == mode
                Button { pick(m) } label: {
                    Text(m.title).font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(on ? Color.black : Theme.secondary)
                        .padding(.horizontal, 10).frame(height: 24)
                        .background(Capsule().fill(on ? Color.white.opacity(0.9) : .clear))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(on ? .isSelected : [])
                .help(m == .clips ? "Clips (⌘\\)" : "Snippets (⌘\\)")
            }
        }
        .padding(2)
        .background(Capsule().fill(Color.white.opacity(0.07)))
    }
}

/// Pause history (I-126): a pause glyph with a menu; while paused, an amber capsule that resumes.
struct ClipPauseButton: View {
    let handlers: IslandHandlers
    /// False during the opening spring: a look-alike glyph (a Menu and a TimelineView cost frames).
    var live = true

    var body: some View {
        let _ = PrefStore.shared.version
        if !live {
            Image(systemName: ClipboardPrefs.pausedUntil() == nil ? "pause.circle" : "pause.fill")
                .font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.tertiary)
        } else {
            timeline
        }
    }

    private var timeline: some View {
        TimelineView(.periodic(from: .now, by: 30)) { ctx in
            if let until = ClipboardPrefs.pausedUntil(now: ctx.date) {
                Button { handlers.clipCommand(.pause(nil)) } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "pause.fill").font(.system(size: 9.5, weight: .bold))
                        Text(label(until, now: ctx.date)).font(.system(size: 11.5, weight: .semibold)).lineLimit(1).fixedSize()
                    }
                    .foregroundStyle(Color.black)
                    .padding(.horizontal, 9).frame(height: 24)
                    .background(Capsule().fill(Theme.gold))
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .help("History is paused: nothing you copy is kept. Click to resume.")
            } else {
                Menu {
                    Button("Pause for 10 Minutes") { handlers.clipCommand(.pause(600)) }
                    Button("Pause for 1 Hour") { handlers.clipCommand(.pause(3600)) }
                    Button("Pause Until I Resume") { handlers.clipCommand(.pause(.infinity)) }
                } label: {
                    Image(systemName: "pause.circle").font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.tertiary)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Pause clipboard history")
                .accessibilityLabel("Pause clipboard history")
            }
        }
    }

    private func label(_ until: Date, now: Date) -> String {
        if until == .distantFuture || until.timeIntervalSince(now) > 86_400 * 365 { return "Paused" }
        let m = Int((until.timeIntervalSince(now) / 60).rounded(.up))
        return m >= 60 ? "Paused · \(m / 60) h" : "Paused · \(m) min"
    }
}

/// Collect (I-120): every copy joins the paste stack while it's on.
struct ClipCollectButton: View {
    let stack: ClipStack
    let handlers: IslandHandlers

    var body: some View {
        let on = stack.collecting
        Button { handlers.clipCommand(.stackToggle) } label: {
            HStack(spacing: 5) {
                Image(systemName: "square.stack.3d.up\(on ? ".fill" : "")").font(.system(size: 10.5, weight: .bold))
                Text(on ? "Collecting · \(stack.count)" : stack.isEmpty ? "Collect" : "Stack · \(stack.count)")
                    .font(.system(size: 11.5, weight: .semibold)).lineLimit(1).fixedSize()
                    .contentTransition(.numericText())
            }
            .foregroundStyle(on ? Color.black : ClipStyle.teal)
            .padding(.horizontal, 10).frame(height: 24)
            .background(Capsule().fill(on ? ClipStyle.teal : ClipStyle.teal.opacity(0.14)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(on ? "Stop collecting (⌘K)" : "Collect: every copy joins the paste stack (⌘K)")
        .accessibilityLabel(on ? "Stop collecting copies" : "Collect copies into the paste stack")
    }
}

// MARK: - Pinboards row

struct ClipBoardsRow: View {
    let clipboard: ClipboardWatcher
    @Bindable var state: ClipPageState
    let handlers: IslandHandlers
    /// False during the opening spring: plain chips (no context menus or geometry yet).
    var live = true
    @FocusState private var renaming: Bool

    var body: some View {
        HStack(spacing: 6) {
            chip(id: nil, name: "All clips", color: nil, count: nil)
            ForEach(clipboard.boards.boards) { b in
                if state.renamingBoard == b.id {
                    renameField(b)
                } else if live {
                    chip(id: b.id, name: b.name, color: b.color, count: b.clips.count)
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(ClipPageState.space)) } action: {
                            state.chipFrames[b.id] = $0
                        }
                        .contextMenu { menu(b) }
                } else {
                    chip(id: b.id, name: b.name, color: b.color, count: b.clips.count)
                }
            }
            Button { handlers.clipCommand(.newBoard) } label: {
                Image(systemName: "plus").font(.system(size: 10.5, weight: .bold)).foregroundStyle(Theme.secondary)
                    .frame(width: 24, height: 24)
                    .background(Circle().fill(Color.white.opacity(0.06)))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help("New pinboard (with the selected clips)")
            .accessibilityLabel("New pinboard")
            Spacer(minLength: 0)
        }
        .frame(height: 24)
        .clipped()
    }

    private func chip(id: UUID?, name: String, color: Int?, count: Int?) -> some View {
        let on = state.board == id
        let target = id != nil && state.dropBoard == id
        let tint = color.map(ClipBoardDot.color) ?? Color.white
        return Button { handlers.clipCommand(.board(id)) } label: {
            HStack(spacing: 6) {
                if color != nil { Circle().fill(tint).frame(width: 8, height: 8) }
                Text(name).font(.system(size: 11.5, weight: .semibold)).lineLimit(1).fixedSize()
                if let count { Text("\(count)").font(.system(size: 11, weight: .semibold).monospacedDigit()).opacity(0.6) }
            }
            .foregroundStyle(on ? Color.black : Theme.secondary)
            .padding(.horizontal, 9).frame(height: 24)
            .background(Capsule().fill(on ? (color == nil ? Color.white.opacity(0.9) : tint) : Color.white.opacity(0.06)))
            .overlay(Capsule().strokeBorder(target ? tint : .clear, lineWidth: 1.5))
            .scaleEffect(target ? 1.08 : 1)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(id == nil ? "All clips" : "Pinboard \(name), \(count ?? 0) clips")
        .accessibilityAddTraits(on ? .isSelected : [])
        .help(id == nil ? "Every clip (⌥0)" : "Show “\(name)” · drop a clip here to add it")
    }

    private func renameField(_ b: Pinboard) -> some View {
        HStack(spacing: 6) {
            Circle().fill(ClipBoardDot.color(b.color)).frame(width: 8, height: 8)
            TextField("", text: $state.renameText)
                .textFieldStyle(.plain).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(.white)
                .frame(width: 110)
                .focused($renaming)
                .onSubmit { handlers.clipCommand(.commitRename) }
        }
        .padding(.horizontal, 9).frame(height: 24)
        .background(Capsule().fill(Color.white.opacity(0.1)))
        .overlay(Capsule().strokeBorder(ClipBoardDot.color(b.color), lineWidth: 1))
        .onAppear { DispatchQueue.main.async { renaming = true } }
    }

    @ViewBuilder private func menu(_ b: Pinboard) -> some View {
        Button("Rename…") { handlers.clipCommand(.beginRename(b.id)) }
        Menu("Colour") {
            ForEach(PinboardPalette.colors.indices, id: \.self) { i in
                Button(PinboardPalette.colors[i].name + (b.color == i ? " ✓" : "")) { handlers.clipCommand(.recolorBoard(b.id, i)) }
            }
        }
        Button("Move Left") { handlers.clipCommand(.moveBoard(b.id, -1)) }
        Button("Move Right") { handlers.clipCommand(.moveBoard(b.id, 1)) }
        Divider()
        Button("Copy as Text") { handlers.clipCommand(.exportBoard(b.id, .text)) }
        Button("Copy as JSON") { handlers.clipCommand(.exportBoard(b.id, .json)) }
        Divider()
        Button("Delete Pinboard", role: .destructive) { handlers.clipCommand(.deleteBoard(b.id)) }
    }
}

// MARK: - Paste stack

/// While collecting or while copies wait: what's next and the two pastes.
struct ClipStackStrip: View {
    let stack: ClipStack
    let state: ClipPageState
    let handlers: IslandHandlers

    var body: some View {
        HStack(spacing: 8) {
            Button { handlers.clipCommand(.stackShow(!state.showStack)) } label: {
                HStack(spacing: 6) {
                    Image(systemName: "square.stack.3d.up.fill").font(.system(size: 10.5, weight: .bold))
                    Text("Stack · \(stack.count)").font(.system(size: 12, weight: .semibold)).monospacedDigit()
                    Image(systemName: state.showStack ? "chevron.down" : "chevron.up").font(.system(size: 8.5, weight: .bold))
                }
                .foregroundStyle(ClipStyle.teal)
                .padding(.horizontal, 10).frame(height: 26)
                .background(Capsule().fill(ClipStyle.teal.opacity(0.14)))
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .help(state.showStack ? "Back to the clip" : "See and reorder the stack")
            if let next = stack.items.first {
                HStack(spacing: 4) {
                    Text("Next").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Theme.tertiary)
                    Text(next.preview).font(.system(size: 11.5, weight: .medium)).foregroundStyle(Theme.secondary).lineLimit(1)
                }
            } else {
                Text("Copy anything: it joins the stack").font(.system(size: 11.5)).foregroundStyle(Theme.tertiary)
            }
            Spacer(minLength: 4)
            if !stack.isEmpty {
                IslandButton(title: "Paste next" + (HotKeyCenter.shared.shortcut(.clipPasteNext).map { " \($0.display)" } ?? ""),
                             symbol: "arrow.turn.down.left", style: .primary) { handlers.clipCommand(.stackPasteNext) }
                    .help("Paste the first one into the app you were in (⌘J)")
                IslandButton(title: "All", symbol: "text.append") { handlers.clipCommand(.stackPasteAll) }
                    .help("Paste every text, joined (Settings › Clipboard › Paste all joins with)")
                ClipIconButton(symbol: "xmark", help: "Clear the stack (⌘Z undoes)") { handlers.clipCommand(.stackClear) }
            }
        }
        .lineLimit(1)
        .frame(height: 30)
    }
}

/// The stack in the detail pane: numbered, drag a row to reorder, ✕ to drop one.
struct ClipStackDetail: View {
    let stack: ClipStack
    @Bindable var state: ClipPageState
    let handlers: IslandHandlers
    static let pitch: CGFloat = 38

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.sm) {
            HStack(spacing: 8) {
                Text("Paste stack").font(.system(size: 15, weight: .semibold)).foregroundStyle(.white)
                Text(stack.collecting ? "Collecting" : "Not collecting").font(.system(size: 11, weight: .bold))
                    .foregroundStyle(stack.collecting ? ClipStyle.teal : Theme.tertiary)
                Spacer(minLength: 0)
                Text("Drag to reorder").font(.system(size: 11)).foregroundStyle(Theme.tertiary)
            }
            if stack.isEmpty {
                Text(stack.collecting ? "Copy things in the order you want to paste them." : "Press Collect (⌘K), then copy.")
                    .font(.system(size: 12.5)).foregroundStyle(Theme.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(0.035)))
            } else {
                ScrollView(.vertical) {
                    ZStack(alignment: .topLeading) {
                        ForEach(Array(stack.items.enumerated()), id: \.element.id) { i, item in
                            row(i, item)
                                .offset(y: offset(i, item))
                                .zIndex(state.stackDrag?.id == item.id ? 1 : 0)
                        }
                    }
                    .frame(height: CGFloat(stack.count) * Self.pitch, alignment: .topLeading)
                }
                .scrollIndicators(.never)
            }
        }
    }

    private func offset(_ i: Int, _ item: ClipStackItem) -> CGFloat {
        let base = CGFloat(i) * Self.pitch
        guard let d = state.stackDrag else { return base }
        if d.id == item.id { return base + d.dy }
        // Rows the dragged one passes make room.
        guard let from = stack.items.firstIndex(where: { $0.id == d.id }) else { return base }
        let to = target(from: from, dy: d.dy)
        if from < i, i <= to { return base - Self.pitch }
        if to <= i, i < from { return base + Self.pitch }
        return base
    }

    private func target(from: Int, dy: CGFloat) -> Int {
        min(stack.count - 1, max(0, from + Int((dy / Self.pitch).rounded())))
    }

    private func row(_ i: Int, _ item: ClipStackItem) -> some View {
        let dragging = state.stackDrag?.id == item.id
        return HStack(spacing: 10) {
            Text("\(i + 1)").font(.system(size: 11.5, weight: .bold, design: .rounded).monospacedDigit())
                .foregroundStyle(i == 0 ? Color.black : ClipStyle.teal)
                .frame(width: 20, height: 20)
                .background(Circle().fill(i == 0 ? ClipStyle.teal : ClipStyle.teal.opacity(0.14)))
            Image(systemName: ClipStyle.symbol(ClipItem(id: item.id, kind: item.kind, preview: "", copiedAt: .now), code: false))
                .font(.system(size: 10.5, weight: .bold)).foregroundStyle(Theme.tertiary)
            Text(item.preview).font(.system(size: 12.5, weight: .medium)).foregroundStyle(.white).lineLimit(1)
            Spacer(minLength: 0)
            Button { handlers.clipCommand(.stackRemove(item.id)) } label: {
                Image(systemName: "xmark").font(.system(size: 9.5, weight: .bold)).foregroundStyle(Theme.tertiary)
                    .frame(width: 22, height: 22).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Take it out of the stack")
        }
        .padding(.horizontal, 10)
        .frame(height: Self.pitch - 4)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.white.opacity(dragging ? 0.14 : 0.05)))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(dragging ? ClipStyle.teal : .clear, lineWidth: 1))
        .contentShape(Rectangle())
        // A plain gesture, not a system drag: the island never melts for it.
        .gesture(DragGesture(minimumDistance: 3)
            .onChanged { v in state.stackDrag = (item.id, v.translation.height) }
            .onEnded { v in
                if let from = stack.items.firstIndex(where: { $0.id == item.id }) {
                    let to = target(from: from, dy: v.translation.height)
                    withAnimation(Theme.quick) {
                        stack.move(from: from, to: to)
                        state.stackDrag = nil
                    }
                } else {
                    state.stackDrag = nil
                }
            })
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(i + 1): \(item.preview)")
        .accessibilityAction(named: "Move up") { handlers.clipCommand(.stackMove(item.id, -1)) }
        .accessibilityAction(named: "Move down") { handlers.clipCommand(.stackMove(item.id, 1)) }
    }
}

// MARK: - Snippets

struct ClipSnippetList: View {
    let store: SnippetStore
    let query: String
    let state: ClipPageState
    let handlers: IslandHandlers

    var body: some View {
        let list = store.matching(query)
        if list.isEmpty {
            VStack(spacing: Theme.Space.xs) {
                Image(systemName: "text.badge.plus").font(.system(size: 22, weight: .semibold)).foregroundStyle(Theme.tertiary)
                Text(query.isEmpty ? "Saved text with blanks: {date}, {clipboard}, {input:Name}, {cursor}…"
                     : "No snippets match “\(query)”")
                    .font(.system(size: 12.5, weight: .medium)).foregroundStyle(Theme.secondary).multilineTextAlignment(.center)
                    .padding(.horizontal, Theme.Space.sm)
                IslandButton(title: "New snippet", symbol: "plus") { handlers.clipCommand(.snippetNew) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(0.035)))
        } else {
            let selected = list.first { $0.id == state.snippet }?.id ?? list.first?.id
            ScrollView(.vertical) {
                VStack(spacing: 2) {
                    ForEach(list) { s in
                        row(s, selected: s.id == selected)
                            .onTapGesture(count: 2) { handlers.clipCommand(.snippetSelect(s.id)); handlers.clipCommand(.snippetPaste) }
                            .onTapGesture { handlers.clipCommand(.snippetSelect(s.id)) }
                    }
                }
                .padding(.vertical, 2)
            }
            .scrollIndicators(.never)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }

    private func row(_ s: Snippet, selected: Bool) -> some View {
        HStack(spacing: 10) {
            RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.gold.opacity(0.16)).frame(width: 30, height: 30)
                .overlay(Image(systemName: "text.quote").font(.system(size: 12, weight: .bold)).foregroundStyle(Theme.gold))
            VStack(alignment: .leading, spacing: 1) {
                Text(s.name).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(.white).lineLimit(1)
                Text(s.body.split(whereSeparator: \.isNewline).joined(separator: " "))
                    .font(.system(size: 11, weight: .medium)).foregroundStyle(Theme.tertiary).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .frame(height: 46)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(selected ? Color.white.opacity(0.13) : .clear))
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityHint("Return pastes it")
    }
}

struct ClipSnippetDetail: View {
    let store: SnippetStore
    let query: String
    @Bindable var state: ClipPageState
    let handlers: IslandHandlers
    let sample: Bool
    @FocusState private var focus: Int?

    var body: some View {
        let list = store.matching(query)
        if let s = list.first(where: { $0.id == state.snippet }) ?? list.first {
            let names = SnippetExpander.inputNames(s.body)
            VStack(alignment: .leading, spacing: Theme.Space.sm) {
                HStack(spacing: 8) {
                    Text(s.name).font(.system(size: 15, weight: .semibold)).foregroundStyle(.white).lineLimit(1)
                    Spacer(minLength: 0)
                    if s.useCount > 0 {
                        Text("Used \(s.useCount)×").font(.system(size: 11, weight: .medium)).foregroundStyle(Theme.tertiary)
                    }
                }
                ScrollView(.vertical) {
                    Text(Self.highlighted(s.body))
                        .font(.system(size: 12.5, design: .monospaced))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                }
                .scrollIndicators(.never)
                .frame(maxHeight: .infinity)
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(0.05)))
                if !names.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(Array(names.enumerated()), id: \.offset) { i, name in
                            HStack(spacing: 8) {
                                Text(name).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Theme.gold)
                                    .frame(width: 90, alignment: .trailing).lineLimit(1)
                                TextField("", text: Binding(get: { state.inputs[name] ?? "" }, set: { state.inputs[name] = $0 }),
                                          prompt: Text(i == 0 && state.inputFocus == nil ? "↩ fills these in" : "").foregroundStyle(Theme.tertiary))
                                    .textFieldStyle(.plain).font(.system(size: 12.5)).foregroundStyle(.white)
                                    .padding(.horizontal, 8).frame(height: 26)
                                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.white.opacity(0.07)))
                                    .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous)
                                        .strokeBorder(state.inputFocus == i ? Theme.gold : .clear, lineWidth: 1))
                                    .focused($focus, equals: i)
                            }
                        }
                    }
                }
                HStack(spacing: 6) {
                    IslandButton(title: "Paste", symbol: "arrow.turn.down.left", style: .primary) { handlers.clipCommand(.snippetPaste) }
                        .help("Into the app you were in (↩)")
                    IslandButton(title: "Copy", symbol: "doc.on.doc") { handlers.clipCommand(.snippetCopy) }
                        .help("Copy it filled in (⌥↩)")
                    Spacer(minLength: 0)
                    if !sample {
                        ClipIconButton(symbol: "pencil", help: "Edit in Settings (⌘E)") { handlers.clipCommand(.snippetEdit) }
                    }
                    ClipIconButton(symbol: "plus", help: "New snippet (⌘N)") { handlers.clipCommand(.snippetNew) }
                    ClipIconButton(symbol: "trash", help: "Delete (⌘⌫)", tint: Theme.overdue) { handlers.clipCommand(.snippetDelete) }
                }
            }
            .onChange(of: state.inputFocus) { _, f in focus = f }
            .onChange(of: focus) { _, f in if let f { state.inputFocus = f } }
            .onAppear { focus = state.inputFocus }
        } else {
            Color.clear
        }
    }

    /// The body with its placeholders in gold.
    static func highlighted(_ body: String) -> AttributedString {
        var out = AttributedString()
        var rest = Substring(body)
        while let open = rest.firstIndex(of: "{") {
            var plain = AttributedString(String(rest[..<open]))
            plain.foregroundColor = .white.opacity(0.9)
            out += plain
            if let close = rest[open...].firstIndex(of: "}"),
               SnippetExpander.names.contains(String(rest[rest.index(after: open)..<close]).split(separator: ":").first.map(String.init)?.lowercased() ?? "") {
                var ph = AttributedString(String(rest[open...close]))
                ph.foregroundColor = Theme.gold
                out += ph
                rest = rest[rest.index(after: close)...]
            } else {
                var b = AttributedString("{")
                b.foregroundColor = .white.opacity(0.9)
                out += b
                rest = rest[rest.index(after: open)...]
            }
        }
        var tail = AttributedString(String(rest))
        tail.foregroundColor = .white.opacity(0.9)
        out += tail
        return out
    }
}
