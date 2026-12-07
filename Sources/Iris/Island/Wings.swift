import SwiftUI

/// Iris's own live activity: compact wings either side of the pill, drawn only
/// while macOS shows no live activity of its own. Left: a progress ring and its
/// percentage. Right: what it is (icon) and a count. The middle stays clear: the camera.
struct Wings: Equatable {
    enum Source: Equatable { case transfer, convert, paused, clipStack }

    /// 0...1, nil = no ring.
    var progress: Double?
    var progressSource: Source?
    /// Shown on the left instead of a ring.
    var leftText: String?
    var rightSymbol: String
    var rightText: String?
    var rightSource: Source

    /// Work the droplet handed off (a long instant action, B-152) that has no Transfers row
    /// (yet): a convert still in its first seconds.
    struct Background: Equatable {
        var symbol: String
        var count = 1
        /// The work's own progress when it has one.
        var progress: Double?

        static func merge(_ all: [Background]) -> Background? {
            guard let first = all.first else { return nil }
            return Background(symbol: first.symbol, count: all.reduce(0) { $0 + $1.count },
                              progress: all.count == 1 ? first.progress : nil)
        }
    }

    /// What to show: long local jobs (Tools runs) with their overall progress, then handed-off
    /// work. Nil = nothing active, no wings.
    static func make(transferProgress: Double?, transferCount: Int, background: Background? = nil) -> Wings? {
        if let p = transferProgress {
            return Wings(progress: unit(p), progressSource: .convert, leftText: nil,
                         rightSymbol: "wand.and.stars", rightText: transferCount > 1 ? "\(transferCount)" : nil,
                         rightSource: .convert)
        }
        guard let b = background else { return nil }
        // Flat: a ring when the work reports progress, else a short word; never a dot loader.
        return Wings(progress: b.progress.map(unit), progressSource: .convert, leftText: b.progress == nil ? "Working" : nil,
                     rightSymbol: b.symbol, rightText: b.count > 1 ? "\(b.count)" : nil, rightSource: .convert)
    }

    /// Iris is paused (I-93): only a small gray pause mark in the right wing, nothing else.
    static let paused = Wings(progress: nil, progressSource: nil, leftText: nil, rightSymbol: "pause.fill",
                              rightText: nil, rightSource: .paused)

    /// Each wing's width beside the pill: the paused mark needs only a short one (I-93).
    static func width(_ w: Wings?) -> CGFloat { w?.rightSource == .paused ? 30 : IslandModel.wingWidth }

    /// Progress as 0...1 (accepts 0...100 too).
    static func unit(_ p: Double) -> Double {
        let v = p > 1 ? p / 100 : p
        return min(1, max(0, v))
    }

    static func shortMinutes(_ m: Int) -> String { m < 100 ? "\(m)m" : "\(m / 60)h" }

    static func color(_ s: Source) -> Color {
        switch s {
        case .transfer: Theme.color(for: "Links")
        case .convert: Theme.color(for: "Personal")
        case .paused: Theme.tertiary
        case .clipStack: ClipStyle.teal // the paste stack (ClipStackPill, I-120)
        }
    }
}

struct WingsView: View {
    let wings: Wings
    /// The system pill's width: nothing is drawn over it.
    let cameraWidth: CGFloat
    let height: CGFloat

    var body: some View { activity }

    private var activity: some View {
        HStack(spacing: 0) {
            left.frame(width: Wings.width(wings) - 12, alignment: .leading)
            Spacer(minLength: cameraWidth)
            right.frame(width: Wings.width(wings) - 12, alignment: .trailing)
        }
        .padding(.horizontal, 7)
        .frame(height: height)
        .foregroundStyle(.white)
    }

    @ViewBuilder private var left: some View {
        if let p = wings.progress {
            HStack(spacing: 4) {
                ProgressRing(progress: p, tint: Wings.color(wings.progressSource ?? .transfer), lineWidth: 2.5)
                    .frame(width: 15, height: 15)
                Text("\(Int((p * 100).rounded()))%")
                    .font(.system(size: 11, weight: .semibold, design: .rounded).monospacedDigit())
                    .lineLimit(1).fixedSize()
            }
            .padding(.leading, 5)
        } else if let t = wings.leftText {
            Text(t).font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(Wings.color(wings.rightSource))
                .lineLimit(1).fixedSize().padding(.leading, 8)
        }
    }

    private var right: some View {
        HStack(spacing: 4) {
            Image(systemName: wings.rightSymbol).font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Wings.color(wings.rightSource))
            if let t = wings.rightText {
                Text(t).font(.system(size: 11, weight: .semibold, design: .rounded).monospacedDigit())
                    .lineLimit(1).fixedSize()
            }
        }
        .padding(.trailing, wings.rightSource == .paused ? 0 : 8)
    }
}

struct ProgressRing: View {
    let progress: Double
    var tint: Color = Theme.gold
    var lineWidth: CGFloat = 3
    var body: some View {
        ZStack {
            Circle().stroke(tint.opacity(0.22), lineWidth: lineWidth)
            Circle().trim(from: 0, to: max(0.02, progress))
                .stroke(tint, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .animation(.easeOut(duration: 0.35), value: progress)
    }
}

/// Three crisp gold beats around the pill when something new waits on you (a solid 1.5 pt
/// outline that grows and fades; no glow).
/// Invisible at rest; `trigger` changing starts it.
struct PulseRing: View {
    let trigger: Int

    private struct Beat { var opacity: Double = 0; var scale: Double = 1 }

    var body: some View {
        Capsule(style: .continuous)
            .strokeBorder(Theme.gold, lineWidth: 1.5)
            .keyframeAnimator(initialValue: Beat(), trigger: trigger) { content, beat in
                // Flat (owner's no-glow rule): a crisp gold outline that grows and fades, no shadow.
                content
                    .scaleEffect(x: 1 + (beat.scale - 1) * 0.5, y: beat.scale)
                    .opacity(beat.opacity)
            } keyframes: { _ in
                KeyframeTrack(\.opacity) {
                    CubicKeyframe(0.85, duration: 0.22); CubicKeyframe(0, duration: 0.6)
                    CubicKeyframe(0.7, duration: 0.22); CubicKeyframe(0, duration: 0.6)
                    CubicKeyframe(0.55, duration: 0.22); CubicKeyframe(0, duration: 0.7)
                }
                KeyframeTrack(\.scale) {
                    CubicKeyframe(1.0, duration: 0.01); CubicKeyframe(1.22, duration: 0.81)
                    CubicKeyframe(1.0, duration: 0.01); CubicKeyframe(1.22, duration: 0.81)
                    CubicKeyframe(1.0, duration: 0.01); CubicKeyframe(1.22, duration: 0.91)
                }
            }
    }
}
