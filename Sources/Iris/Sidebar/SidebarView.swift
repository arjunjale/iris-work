import SwiftUI

@Observable
@MainActor
final class SidebarState {
    /// Logically shown (hot edge / pinned); flips first.
    var shown = false
    /// On screen: follows `shown` one turn later, animated (SidebarController).
    var presented = false
    var focusAdd = false
}

/// The sidebar card (DECISIONS I-14, I-18: reviewing outcomes and what to act
/// on): header (date + "N to act on", flat type, no logo — I-64), Outcomes (what
/// Iris did), Recent copies (one line → the island's Clipboard page), and the footer.
struct SidebarView: View {
    let state: SidebarState
    var model: SidebarModel = .shared
    var layout: SidebarLayout = .shared
    var onQuit: () -> Void = {}
    var onSettings: () -> Void = {}
    /// Snapshots only: ImageRenderer can't draw a ScrollView, TextField or AppKit view.
    var staticList = false

    var body: some View {
        let card = RoundedRectangle(cornerRadius: Theme.sidebarRadius, style: .continuous)
        VStack(spacing: 0) {
            header
            // Lifecycle (WP-B): a taken shortcut.
            if model.isLive && !staticList { LifecycleBannerArea(onSettings: onSettings) }
            if let notice = model.notice { noticeBar(notice) }
            Rectangle().fill(Theme.Glass.separator).frame(height: 0.5)
            if staticList {
                // What a scroll view at the top would show.
                Color.clear
                    .overlay(alignment: .top) { sections.fixedSize(horizontal: false, vertical: true) }
                    .clipped()
            } else {
                ScrollView(.vertical) { sections }.scrollIndicators(.never)
            }
            UndoCapsule(onGlass: true)
                .padding(.horizontal, Theme.Metric.gutter).padding(.bottom, Theme.Space.xs)
            footer
        }
        .frame(width: Theme.sidebarWidth)
        .frame(maxHeight: .infinity)
        .clipShape(card)
        .modifier(SidebarGlass(shape: card, isStatic: staticList))
        .environment(\.colorScheme, .dark)
        .environment(\.sidebarStatic, staticList)
    }

    private var sections: some View {
        VStack(alignment: .leading, spacing: Theme.Space.xs) {
            ForEach(SidebarSectionID.allCases) { id in section(id) }
            Color.clear.frame(height: Theme.Space.md)
        }
        .padding(.horizontal, Theme.Metric.gutter)
    }

    @ViewBuilder private func section(_ id: SidebarSectionID) -> some View {
        switch id {
        case .outcomes: OutcomesSection(model: model, layout: layout)
        case .clipboard: ClipboardSection(model: model, layout: layout)
        }
    }

    // MARK: Header

    /// Flat type only (owner: the orb "is awful, not modern"; I-64, B-24): the weekday
    /// and date on the left, the one number that matters on the right.
    private var header: some View {
        let toAct = model.actCount()
        return HStack(alignment: .top, spacing: Theme.Space.md) {
            VStack(alignment: .leading, spacing: 3) {
                Text(Date.now.formatted(.dateTime.weekday(.wide)))
                    .font(.system(size: 26, weight: .semibold)).tracking(-0.4)
                    .foregroundStyle(Theme.primary)
                Text(Date.now.formatted(.dateTime.month(.wide).day()))
                    .foregroundStyle(Theme.secondary)
                    .font(.system(size: 13.5, weight: .medium))
            }
            Spacer(minLength: 0)
            VStack(alignment: .trailing, spacing: 3) {
                Text(toAct == 0 ? "0" : "\(toAct)")
                    .font(.system(size: 26, weight: .semibold).monospacedDigit()).tracking(-0.4)
                    .foregroundStyle(toAct == 0 ? Theme.tertiary : Theme.gold)
                    .contentTransition(.numericText())
                Text(toAct == 0 ? "all clear" : "to act on")
                    .font(.system(size: 13.5, weight: .medium)).foregroundStyle(Theme.tertiary)
            }
            .animation(Theme.quick, value: toAct)
            .help("Failed actions in the last day")
        }
        .padding(.horizontal, Theme.Metric.textInset)
        .padding(.top, Theme.Space.lg)
        .padding(.bottom, Theme.Space.md)
    }

    private func noticeBar(_ text: String) -> some View {
        HStack(spacing: Theme.Space.xs) {
            Image(systemName: "info.circle.fill").font(.system(size: 12)).foregroundStyle(Theme.gold)
            Text(text).font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.secondary)
                .lineLimit(2).truncationMode(.middle)
            Spacer(minLength: Theme.Space.xxs)
            Button { model.dismissNotice() } label: {
                Image(systemName: "xmark").font(.system(size: 9.5, weight: .bold)).foregroundStyle(Theme.tertiary)
                    .frame(width: Theme.Metric.control, height: Theme.Metric.control).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.leading, Theme.Metric.textInset).padding(.trailing, Theme.Space.md)
        .padding(.bottom, Theme.Space.xs)
        .transition(.opacity)
    }

    // MARK: Footer

    private var footer: some View {
        HStack(spacing: Theme.Space.md) {
            KeyHint(key: "\u{2325} Space", label: "island")
            Spacer()
            HStack(spacing: Theme.Space.xxs) {
                footerButton("gearshape", help: "Iris Settings", action: onSettings)
                footerButton("power", help: "Quit Iris", action: onQuit)
            }
        }
        .padding(.leading, Theme.Metric.textInset).padding(.trailing, Theme.Space.md)
        .frame(height: 52)
        .overlay(alignment: .top) { Rectangle().fill(Theme.Glass.separator).frame(height: 0.5) }
    }

    private func footerButton(_ symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Theme.secondary)
                .frame(width: 32, height: 32).contentShape(Rectangle())
        }
        .buttonStyle(SidebarIconButtonStyle()).help(help)
    }
}

/// The card's surface: Liquid Glass, dark-tinted so white text reads over any
/// window behind it, with a hairline edge and a soft shadow outside the card
/// only (a shadow under glass would darken what the glass shows). Snapshots
/// (ImageRenderer can't draw glass) get a dark translucent stand-in.
struct SidebarGlass<S: InsettableShape>: ViewModifier {
    let shape: S
    var isStatic = false

    func body(content: Content) -> some View {
        Group {
            if isStatic {
                content.background(shape.fill(Color(white: 0.09).opacity(0.94)))
            } else {
                content
                    .background(shape.fill(Theme.Glass.smoke))
                    .glassEffect(.regular.tint(Theme.Glass.tint), in: shape)
            }
        }
        .overlay(shape.strokeBorder(Theme.Glass.edge, lineWidth: 0.5))
        .background(OuterShadow(shape: shape))
    }
}

/// A drop shadow drawn only outside `shape`.
struct OuterShadow<S: Shape>: View {
    let shape: S
    var body: some View {
        shape.fill(Color.black)
            .shadow(color: .black.opacity(0.45), radius: 28, x: -6, y: 10)
            .mask {
                Rectangle().padding(-120)
                    .overlay(shape.fill(Color.black).blendMode(.destinationOut))
                    .compositingGroup()
            }
            .allowsHitTesting(false)
    }
}

/// Icon buttons in the sidebar: a soft fill under the pointer and while pressed.
struct SidebarIconButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        IconButtonBody(configuration: configuration)
    }

    private struct IconButtonBody: View {
        let configuration: ButtonStyleConfiguration
        @State private var hovering = false
        var body: some View {
            configuration.label
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(configuration.isPressed ? Theme.Glass.fillStrong : hovering ? Theme.Glass.fill : .clear))
                .onHover { hovering = $0 }
        }
    }
}
