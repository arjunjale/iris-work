import AppKit
import Observation
import ScreenCaptureKit

/// One capture, from the moment it exists until its card goes (I-112).
@MainActor @Observable
final class CaptureResult: Identifiable {
    let id = UUID()
    let mode: CaptureMode
    /// Iris's private copy (Application Support/Iris/Captures). Markup saves over it.
    private(set) var file: URL
    private(set) var image: CGImage
    /// Where Save (or auto-save) put it.
    var savedURL: URL?
    var shelfItemId: UUID?
    var copied = false
    /// What Text read (shown on the card when Settings says so).
    var text: String?
    /// What QR read.
    var codes: [String]?
    /// A short line about the last action ("Saved to Iris Captures").
    var message: String?
    var busy: String?
    var undoId: UUID?
    let createdAt = Date()

    init(mode: CaptureMode, file: URL, image: CGImage) {
        self.mode = mode
        self.file = file
        self.image = image
    }

    var pixelSize: String { "\(image.width) × \(image.height)" }

    /// The markup editor saved: new pixels, same file (and the saved copy follows).
    func replace(_ img: CGImage) { image = img }
}

/// Capture: modes, permission, files, the result card (DECISIONS I-110…I-117).
///
///   start(.area / .window / .screen / .scrolling)
///     → Screen Recording? (asked once, ever: I-116)
///     → freeze the displays (Iris excluded) → overlay → pick
///     → CGImage → Iris's private file → auto copy / save / Shelf → the card + ⌘Z undo.
@MainActor @Observable
final class CaptureCenter {
    static let shared = CaptureCenter()

    private(set) var busy = false
    private(set) var latest: CaptureResult?

    /// Wired at install: fold the island before the overlay comes.
    @ObservationIgnored var collapseIsland: () -> Void = {}
    /// Test hooks: no clipboard, no auto-save/Shelf, a scratch save folder (never persisted).
    @ObservationIgnored var testMode = false
    @ObservationIgnored var testSaveFolder: URL?
    @ObservationIgnored var settings: () -> CaptureSettings = { CaptureSettings.current() }
    @ObservationIgnored let card = CaptureCardController()

    func install() {
        let hk = HotKeyCenter.shared
        hk.setHandler(.captureArea) { [weak self] in self?.start(.area) }
        hk.setHandler(.captureWindow) { [weak self] in self?.start(.window) }
        hk.setHandler(.captureScreen) { [weak self] in self?.start(.screen) }
        hk.setHandler(.captureScroll) { [weak self] in self?.start(.scrolling) }
        CaptureTestHooks.install()
        DispatchQueue.global(qos: .utility).async { CaptureFiles.prune() }
    }

    // MARK: Start

    func start(_ mode: CaptureMode) {
        if busy {
            // The shortcut again while the overlay is up: cancel.
            CaptureOverlay.cancelCurrent()
            ScrollSession.current?.stop("shortcut")
            return
        }
        Task { await run(mode) }
    }

    /// Whether Iris may capture now. The first time ever, the one system prompt (and a card
    /// saying what to do); after that never again: the card opens System Settings.
    func ensurePermission() -> Bool {
        if CaptureEngine.hasPermission { return true }
        let shownNow = Permissions.shared.requestScreenRecordingOnce()
        DebugLog.write("capture: no screen recording permission (prompt shown now: \(shownNow))")
        return false
    }

    func run(_ mode: CaptureMode) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        let s = settings()
        card.close(animated: false)
        collapseIsland()
        guard ensurePermission() else { card.showPermission(); return }
        do {
            let content = try await CaptureEngine.content()
            guard let image = try await pick(mode, content: content, settings: s) else { return }
            await finish(image, mode: mode, settings: s)
        } catch let e as CaptureError where e == .cancelled {
            return
        } catch {
            DebugLog.write("capture: \(mode.rawValue) failed: \(error.localizedDescription)")
            if (error as NSError).domain == SCStreamErrorDomain, (error as NSError).code == SCStreamError.userDeclined.rawValue {
                card.showPermission()
            } else {
                card.showError(PlainError.describe(error))
            }
        }
    }

    private func pick(_ mode: CaptureMode, content: SCShareableContent, settings s: CaptureSettings) async throws -> CGImage? {
        if mode == .screen {
            guard let d = CaptureEngine.displayUnderPointer(content) else { throw CaptureError.nothing("No display to capture.") }
            return try await CaptureEngine.capture(d.sc, content: content, cursor: s.cursor)
        }
        // Freeze every display (Iris left out), then let the owner pick on the frozen picture.
        var frozen: [CaptureOverlay.Frozen] = []
        for d in CaptureEngine.displays(content) {
            guard let screen = d.screen else { continue }
            let img = try await CaptureEngine.capture(d.sc, content: content, cursor: s.cursor && mode == .area)
            frozen.append(.init(displayID: d.sc.displayID, screen: screen, image: img))
        }
        let picked = await CaptureOverlay.pick(mode: mode, frozen: frozen)
        switch picked {
        case .cancelled:
            return nil
        case .window(let id):
            return try await CaptureEngine.capture(window: id, content: content, shadow: s.windowShadow)
        case .rect(let displayID, let r):
            guard let f = frozen.first(where: { $0.displayID == displayID }) else { return nil }
            if mode == .scrolling {
                guard let d = content.displays.first(where: { $0.displayID == displayID }) else { return nil }
                return await scroll(d, screen: f.screen, rect: r, content: content, settings: s)
            }
            let scale = CGFloat(f.image.width) / f.screen.frame.width
            let px = CaptureGeometry.pixelRect(r, scale: scale, imageSize: CGSize(width: f.image.width, height: f.image.height))
            return f.image.cropping(to: px)
        }
    }

    func scroll(_ d: SCDisplay, screen: NSScreen, rect: CGRect, content: SCShareableContent, settings s: CaptureSettings,
                auto: Bool? = nil, mayMovePointer: Bool = true) async -> CGImage? {
        let session = ScrollSession(display: d, screen: screen, rect: rect, content: content, maxPixels: s.scrollMaxPixels,
                                    autoScroll: auto ?? AXIsProcessTrusted())
        session.mayMovePointer = mayMovePointer
        let r = await session.run()
        return r.image
    }

    // MARK: Finish

    /// Scale, write, auto actions, card, undo.
    @discardableResult
    func finish(_ raw: CGImage, mode: CaptureMode, settings s: CaptureSettings, scale: CGFloat? = nil) async -> CaptureResult? {
        var image = raw
        if !s.nativeScale {
            let k = scale ?? (NSScreen.islandScreen?.backingScaleFactor ?? 2)
            image = CaptureFiles.downscale(raw, by: k)
        }
        if s.sound { Self.shutter() }
        let name = CaptureFiles.name(for: mode, at: .now, ext: s.format.ext)
        let file: URL
        do {
            let data = try CaptureFiles.encode(image, as: s.format)
            file = try CaptureFiles.write(data, named: name, in: CaptureFiles.privateDir)
        } catch {
            card.showError(PlainError.describe(error))
            return nil
        }
        let r = CaptureResult(mode: mode, file: file, image: image)
        latest = r
        DebugLog.write("capture: \(mode.rawValue) \(r.pixelSize) → private file (\(s.format.rawValue))")
        if !testMode {
            if s.autoCopy { copy(r) }
            if s.autoSave { save(r, settings: s) }
            if s.autoShelf { shelve(r) }
        }
        r.message = autoLine(r, s)
        r.undoId = UndoCenter.shared.register("Captured \(mode.title.lowercased())", scope: "capture") { [weak self, r] in
            self?.discard(r)
        }
        card.show(r, settings: s)
        return r
    }

    private func autoLine(_ r: CaptureResult, _ s: CaptureSettings) -> String? {
        var parts: [String] = []
        if r.copied { parts.append("Copied") }
        if let u = r.savedURL { parts.append("Saved to \(u.deletingLastPathComponent().lastPathComponent)") }
        if r.shelfItemId != nil { parts.append("On the Shelf") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    // MARK: Actions (the card's buttons)

    func copy(_ r: CaptureResult) {
        if testMode {
            let pb = NSPasteboard(name: .init("com.example.iris.work.test.capture"))
            pb.clearContents()
            pb.writeObjects([r.file as NSURL])
        } else {
            CaptureFiles.copyToPasteboard(image: r.image, file: r.savedURL ?? r.file)
        }
        r.copied = true
        r.message = "Copied"
    }

    func save(_ r: CaptureResult, settings s: CaptureSettings? = nil) {
        if r.savedURL != nil { r.message = "Already saved"; return }
        let folder = testSaveFolder ?? (s ?? settings()).folder
        do {
            r.savedURL = try CaptureFiles.save(r.file, to: folder)
            r.message = "Saved to \(folder.lastPathComponent)"
            DebugLog.write("capture: saved (\(folder.lastPathComponent))")
        } catch {
            r.message = PlainError.describe(error)
        }
    }

    func shelve(_ r: CaptureResult) {
        if r.shelfItemId != nil { r.message = "Already on the Shelf"; return }
        guard let copy = try? CaptureFiles.temporaryCopy(r.file),
              let item = IrisServices.shared.shelf.addOwnedFiles([copy]).first else { r.message = "Couldn't add it to the Shelf"; return }
        r.shelfItemId = item.id
        r.message = "On the Shelf"
    }

    func readText(_ r: CaptureResult, show: Bool) async {
        r.busy = "Reading text…"
        defer { r.busy = nil }
        do {
            let t = try await CaptureVision.text(in: r.image)
            guard !t.isEmpty else { r.message = "No text found"; return }
            if show { r.text = t }
            if testMode { r.message = "Read \(t.split(separator: "\n").count) line(s)" }
            else { IrisPasteboard.copy(t); r.message = "Text copied" }
            DebugLog.write("capture: text read (\(t.count) chars)")
        } catch {
            DebugLog.write("capture: text failed: \(error.localizedDescription)")
            r.message = PlainError.describe(error)
        }
    }

    func readCodes(_ r: CaptureResult) async {
        r.busy = "Looking for codes…"
        defer { r.busy = nil }
        do {
            let c = try await CaptureVision.codes(in: r.image)
            r.codes = c
            r.message = c.isEmpty ? "No QR code or barcode" : (c.count == 1 ? "1 code" : "\(c.count) codes")
            DebugLog.write("capture: \(c.count) code(s) read")
        } catch {
            r.message = PlainError.describe(error)
        }
    }

    /// The markup editor saved new pixels over the capture (and over its saved copy).
    func replaced(_ r: CaptureResult, with img: CGImage, data: Data) {
        r.replace(img)
        if let saved = r.savedURL { try? CaptureFiles.overwrite(saved, with: data) }
        if r.copied, !testMode { CaptureFiles.copyToPasteboard(image: img, file: r.savedURL ?? r.file) }
        r.message = "Markup saved"
    }

    /// ⌘Z: the capture never happened (its files and Shelf item go; the card closes).
    func discard(_ r: CaptureResult) {
        let fm = FileManager.default
        try? fm.removeItem(at: r.file)
        if let s = r.savedURL { try? fm.removeItem(at: s) }
        if let id = r.shelfItemId { IrisServices.shared.shelf.remove(id) }
        if card.result === r { card.close() }
        if latest === r { latest = nil }
        DebugLog.write("capture: undone (files removed)")
    }

    func undo(_ r: CaptureResult) {
        if let id = r.undoId, UndoCenter.shared.undo(id) { return }
        discard(r)
    }

    static func shutter() {
        let path = "/System/Library/Components/CoreAudio.component/Contents/SharedSupport/SystemSounds/system/Screen Capture.aif"
        (NSSound(contentsOfFile: path, byReference: true) ?? NSSound(named: "Tink"))?.play()
    }

    func stateLine() -> String {
        let s = settings()
        let ids = [card.windowNumber, CaptureMarkupController.current?.windowNumber].compactMap { $0 }
        return "capture: permission=\(CaptureEngine.hasPermission) asked=\(IrisPrefs.bool(CapturePrefs.Key.askedScreenRecording)) ax=\(AXIsProcessTrusted()) busy=\(busy) testMode=\(testMode) card=\(card.isShown) windows=\(ids) latest=\(latest.map { "\($0.mode.rawValue) \($0.pixelSize) saved=\($0.savedURL != nil) shelf=\($0.shelfItemId != nil) text=\($0.text?.count ?? -1) codes=\($0.codes?.count ?? -1) msg=\($0.message ?? "-")" } ?? "none") format=\(s.format.rawValue) native=\(s.nativeScale) autoCopy=\(s.autoCopy) card=\(s.cardSeconds)s"
    }
}
