import AppKit
import Observation

/// Sees a drag anywhere on the Mac (polls the drag pasteboard while a mouse button
/// is down — how notch apps do it) and where the pointer is.
///
/// Idle cost is zero: a global + local `leftMouseDown` monitor is all that runs. While
/// the button is down a 30 Hz timer compares `NSPasteboard(name: .drag).changeCount`
/// with its value at mouse-down (a drag source writes the drag pasteboard when the drag
/// begins; a click doesn't). The timer stops when the button comes up. During a drag the
/// window server routes events to the drag session, so `leftMouseUp` may never reach a
/// monitor: the timer checks `NSEvent.pressedMouseButtons` instead.
@MainActor @Observable
final class DragWatcher {
    private(set) var isDragging = false
    private(set) var kinds: Set<DragKind> = []
    private(set) var pointer: NSPoint = .zero
    /// Added (I-46): ⌘ ⌥ ⇧ ⌃ held during the drag, polled with the pointer (30 Hz while the
    /// button is down; `NSEvent.modifierFlags` is the hardware state, no event tap or
    /// Accessibility needed). The droplet's caption follows it live.
    private(set) var modifiers: NSEvent.ModifierFlags = []
    /// Test hooks (`iris-ctl ink-mod`): pretend modifiers / dragged kinds for a pretend drag.
    var modifierOverride: NSEvent.ModifierFlags?
    var kindsOverride: Set<DragKind>?

    /// What the droplet acts on: the override, else what's held now.
    var effectiveModifiers: NSEvent.ModifierFlags { modifierOverride ?? modifiers }
    var effectiveKinds: Set<DragKind> { kindsOverride ?? kinds }

    /// The modifiers at the moment of a drop (read fresh, not the last poll).
    func dropModifiers() -> NSEvent.ModifierFlags {
        modifierOverride ?? modifierFlags().intersection(ActionModifier.relevant)
    }

    @ObservationIgnored let pasteboard: NSPasteboard
    /// Injected for tests.
    @ObservationIgnored var buttonDown: () -> Bool = { NSEvent.pressedMouseButtons & 1 != 0 }
    @ObservationIgnored var mouseLocation: () -> NSPoint = { NSEvent.mouseLocation }
    @ObservationIgnored var modifierFlags: () -> NSEvent.ModifierFlags = { NSEvent.modifierFlags }
    @ObservationIgnored private var monitors: [Any] = []
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var baseline = 0
    @ObservationIgnored private var classifiedCount = -1

    init(pasteboard: NSPasteboard = NSPasteboard(name: .drag)) {
        self.pasteboard = pasteboard
    }

    /// Added: is the watcher between a mouse-down and its mouse-up (polling)?
    var isPolling: Bool { timer != nil }

    func start() {
        guard monitors.isEmpty else { return }
        if let m = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDown, handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.mouseDown() }
        }) { monitors.append(m) }
        // Drags that start inside Iris's own panels (Shelf rows, Files).
        if let m = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown, handler: { [weak self] e in
            MainActor.assumeIsolated { self?.mouseDown() }
            return e
        }) { monitors.append(m) }
    }

    func stop() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors.removeAll()
        end()
    }

    /// A button went down: remember the drag pasteboard's count and poll until it's up.
    func mouseDown() {
        baseline = pasteboard.changeCount
        classifiedCount = -1
        guard timer == nil else { return }
        let t = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    /// One poll (the timer's body; tests call it directly).
    func tick() {
        guard buttonDown() else { end(); return }
        let count = pasteboard.changeCount
        guard count != baseline else { return }
        if count != classifiedCount {
            classifiedCount = count
            kinds = DropClassifier.payload(from: pasteboard, readFiles: false).kinds
        }
        if !isDragging { isDragging = true }
        let p = mouseLocation()
        if p != pointer { pointer = p }
        let m = modifierFlags().intersection(ActionModifier.relevant)
        if m != modifiers { modifiers = m }
    }

    private func end() {
        timer?.invalidate()
        timer = nil
        if isDragging {
            isDragging = false
            kinds = []
        }
        if !modifiers.isEmpty { modifiers = [] }
    }
}
