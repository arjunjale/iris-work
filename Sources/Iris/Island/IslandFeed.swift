import Foundation
import Observation

/// What the island shows besides its pages: what's moving (long local Tools jobs),
/// mirrored from `IrisServices.shared.transfers` by the controller. Snapshots fill it by
/// hand. Work edition: no inbox, alerts or remote jobs (there is no backend).
@MainActor
@Observable
final class IslandFeed {
    /// One row of "what's moving" (glance).
    struct Moving: Identifiable, Equatable {
        enum Source: Equatable { case convert }
        let id: String
        var source: Source
        var title: String
        var detail: String
        var progress: Double
    }

    /// Active jobs (TransferQueue.active).
    var transfers: [Transfer] = []

    var transferProgress: Double? {
        transfers.isEmpty ? nil : transfers.map(\.progress).reduce(0, +) / Double(transfers.count)
    }

    var moving: [Moving] {
        transfers.map { t in
            Moving(id: "t:\(t.id)", source: .convert, title: t.title, detail: t.destination ?? t.detail, progress: t.progress)
        }
    }
}

/// Calls `onChange` (on the main actor, next turn) whenever `read()` gives a
/// different value. Observation-based, so nothing polls. Keep it alive.
@MainActor
final class IslandWatch<T: Equatable> {
    private let read: @MainActor () -> T
    private let onChange: @MainActor (T) -> Void
    private var last: T

    init(_ read: @escaping @MainActor () -> T, onChange: @escaping @MainActor (T) -> Void) {
        self.read = read
        self.onChange = onChange
        last = read()
        arm()
    }

    private func arm() {
        withObservationTracking { _ = read() } onChange: { [weak self] in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.fire() } }
        }
    }

    private func fire() {
        let value = read()
        arm()
        if value != last { last = value; onChange(value) }
    }
}
