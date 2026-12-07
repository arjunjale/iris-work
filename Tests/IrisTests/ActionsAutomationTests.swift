import AppKit
import Foundation
import Testing
@testable import Iris

// Instant actions (I-46) and watched folders (I-47). Everything on temp folders this
// test makes; never the owner's Desktop / Downloads, never the app's own defaults.

@MainActor func testPrefs() -> ActionPrefs {
    ActionPrefs(defaults: UserDefaults(suiteName: "iris-actions-test-\(UUID().uuidString)")!)
}

// MARK: - Modifier → action

@MainActor @Suite struct InstantActionMappingTests {
    @Test func heldModifierPrecedence() {
        #expect(ActionModifier.held([]) == nil)
        #expect(ActionModifier.held([.capsLock, .function]) == nil)
        #expect(ActionModifier.held([.option]) == .option)
        #expect(ActionModifier.held([.shift, .command]) == .command)
        #expect(ActionModifier.held([.control, .option]) == .option)
        #expect(ActionModifier.held([.control, .shift]) == .shift)
    }

    @Test func defaults() {
        let p = testPrefs()
        #expect(p.instantEnabled)
        #expect(p.action(for: .command) == .tool("files.zip"))
        #expect(p.action(for: .option) == .convert)
        #expect(p.action(for: .shift) == .tool("image.strip"))
        #expect(p.action(for: .control) == .airdrop)
        #expect(p.instantAction(for: []) == nil) // no modifier: the default routing (I-28)
        #expect(p.instantAction(for: [.option]) == .convert)
        #expect(p.convertPreset(for: .image)?.toolId == "image.compress")
        #expect(p.convertPreset(for: .video) == ToolPreset(toolId: "video.compress", values: ["codec": "h264", "quality": "balanced", "height": "1080"]))
        #expect(p.convertPreset(for: .pdf)?.toolId == "pdf.compress")
        #expect(p.convertPreset(for: .audio) == nil)
        #expect(p.rules.isEmpty && !p.automationPaused)
    }

    @Test func mappingIsConfigurableAndPersists() {
        let suite = "iris-actions-test-\(UUID().uuidString)"
        let p = ActionPrefs(defaults: UserDefaults(suiteName: suite)!)
        p.setAction(.tool("image.resize", ["size": "1280"]), for: .command)
        p.setAction(.none, for: .shift)
        p.setConvertPreset(nil, for: .pdf)
        let q = ActionPrefs(defaults: UserDefaults(suiteName: suite)!)
        #expect(q.action(for: .command) == .tool("image.resize", ["size": "1280"]))
        #expect(q.instantAction(for: [.shift]) == nil)
        #expect(q.convertPreset(for: .pdf) == nil) // "none" survives the built-in default
        q.instantEnabled = false
        #expect(q.instantAction(for: [.command]) == nil)
        q.resetModifierActions()
        #expect(q.action(for: .shift) == .tool("image.strip"))
        #expect(ActionPrefs.actionChoices.contains(.tool("image.compress")))
        #expect(ActionPrefs.actionChoices.allSatisfy { $0.tool == nil || $0.tool?.tool != nil })
    }

    @Test func specsRoundTrip() throws {
        let specs: [IrisActionSpec] = [.none, .shelf, .convert, .tool("image.compress", ["format": "png"], toShelf: true),
                                       .move(to: "~/Documents/x"), .airdrop]
        let data = try JSONEncoder.iris.encode(specs)
        #expect(try JSONDecoder.iris.decode([IrisActionSpec].self, from: data) == specs)
        #expect(IrisActionSpec.shelf.dropTarget == .shelf && IrisActionSpec.convert.dropTarget == nil)
        #expect(IrisActionSpec.tool("image.compress", toShelf: true).title == "Compress image → Shelf")
    }
}

// MARK: - The droplet's caption

@MainActor @Suite struct DropletCaptionTests {
    @Test func captionNamesTheHeldModifiersAction() {
        let p = testPrefs()
        #expect(DropletCaption.melting(kind: .file, modifiers: [], dragKinds: [.file], prefs: p) == "Drop to keep")
        #expect(DropletCaption.melting(kind: .magnet, modifiers: [], dragKinds: [.magnet], prefs: p) == "Drop to keep")
        #expect(DropletCaption.melting(kind: .file, modifiers: [.command], dragKinds: [.file], prefs: p) == "⌘ Compress (zip)")
        #expect(DropletCaption.melting(kind: .file, modifiers: [.option], dragKinds: [.file, .image], prefs: p) == "⌥ Compress image")
        #expect(DropletCaption.melting(kind: .file, modifiers: [.option], dragKinds: [.file, .video], prefs: p) == "⌥ Compress video")
        #expect(DropletCaption.melting(kind: .file, modifiers: [.option], dragKinds: [.file, .image, .pdf], prefs: p) == "⌥ Convert")
        #expect(DropletCaption.melting(kind: .file, modifiers: [.shift], dragKinds: [.file], prefs: p) == "⇧ Remove metadata")
        #expect(DropletCaption.melting(kind: .file, modifiers: [.control], dragKinds: [.file], prefs: p) == "⌃ AirDrop")
        p.setAction(.none, for: .shift)
        #expect(DropletCaption.melting(kind: .file, modifiers: [.shift], dragKinds: [.file], prefs: p) == "Drop to keep")
        p.setAction(.tool("image.resize"), for: .shift)
        #expect(DropletCaption.melting(kind: .file, modifiers: [.shift], dragKinds: [.image], prefs: p) == "⇧ Resize")
    }

    @Test func captionFollowsModifiersLiveDuringADrag() throws {
        let p = testPrefs()
        let pb = testPasteboard()
        defer { pb.releaseGlobally() }
        let w = DragWatcher(pasteboard: pb)
        var flags: NSEvent.ModifierFlags = []
        w.buttonDown = { true }
        w.mouseLocation = { .zero }
        w.modifierFlags = { flags }
        func caption() -> String {
            DropletCaption.melting(kind: .file, modifiers: w.effectiveModifiers, dragKinds: w.effectiveKinds, prefs: p)
        }
        pb.clearContents()
        pb.writeObjects([try ToolFixtures.image("iris-test-a.png", in: scratchDir()) as NSURL])
        w.tick()
        #expect(w.isDragging && caption() == "Drop to keep")
        flags = [.command, .capsLock]
        w.tick()
        #expect(w.modifiers == [.command] && caption() == "⌘ Compress (zip)")
        flags = [.option]
        w.tick()
        #expect(caption() == "⌥ Compress image")
        flags = []
        w.tick()
        #expect(caption() == "Drop to keep")
        // A drop reads the modifiers fresh (not the last poll).
        flags = [.shift]
        #expect(w.dropModifiers() == [.shift])
        w.modifierOverride = [.command]
        #expect(w.dropModifiers() == [.command] && caption() == "⌘ Compress (zip)")
        w.modifierOverride = nil
        w.buttonDown = { false }
        w.tick()
        #expect(!w.isDragging && w.modifiers.isEmpty)
    }
}

// MARK: - Running specs

@MainActor func testRunner(prefs: ActionPrefs, shelf: ShelfStore? = nil) -> (ActionRunner, OutcomeLog) {
    let r = ActionRunner()
    let log = OutcomeLog(fileURL: nil)
    let engine = testEngine(shelf: shelf)
    r.engine = { engine }
    r.outcomes = { log }
    r.prefs = { prefs }
    r.actions = { nil }
    r.airdrop = { _ in true }
    return (r, log)
}

@MainActor @Suite struct ActionRunnerTests {
    @Test func convertPutsResultsNextToTheOriginalAndLogsThem() async throws {
        let dir = scratchDir()
        let png = try ToolFixtures.image("iris-test-shot.png", in: dir)
        let (runner, log) = testRunner(prefs: testPrefs())
        let r = await runner.run(.convert, on: .files([png]))
        #expect(r.ok, "\(r.caption)")
        #expect(r.outputs.map(\.lastPathComponent) == ["iris-test-shot (compressed).jpg"])
        #expect(r.outputs.first?.deletingLastPathComponent().standardizedFileURL == dir.standardizedFileURL)
        #expect(FileManager.default.fileExists(atPath: png.path)) // the original is only read
        #expect(log.items.first?.kind == .convert && log.items.first?.state == .done)
    }

    @Test func convertSkipsKindsWithoutADefault() async throws {
        let dir = scratchDir()
        let txt = try write("iris-test-notes.txt", in: dir, text: "hello")
        let (runner, log) = testRunner(prefs: testPrefs())
        let r = await runner.run(.convert, on: .files([txt]))
        #expect(!r.ok && r.caption == "Nothing to convert in that")
        #expect(log.items.first?.state == .failed)
    }

    @Test func pngCompressPresetMakesAPalettePNG() async throws {
        let dir = scratchDir()
        let png = try ToolFixtures.image("iris-test-shot.png", in: dir)
        let (runner, _) = testRunner(prefs: testPrefs())
        let r = await runner.run(.tool("image.compress", ["format": "png", "quality": "72"]), on: .files([png]))
        #expect(r.ok, "\(r.caption)")
        let out = try #require(r.outputs.first)
        #expect(out.lastPathComponent == "iris-test-shot (compressed).png")
        #expect(pixelSize(out) == CGSize(width: 640, height: 480))
    }

    @Test func moveNeverReplaces() async throws {
        let src = scratchDir(), dest = scratchDir()
        let a = try write("iris-test-a.bin", in: src)
        _ = try write("iris-test-a.bin", in: dest, text: "already here")
        let (runner, _) = testRunner(prefs: testPrefs())
        let r = await runner.run(.move(to: dest.path), on: .files([a]), label: "Rule")
        #expect(r.ok)
        #expect(!FileManager.default.fileExists(atPath: a.path))
        #expect(try String(contentsOf: dest.appendingPathComponent("iris-test-a.bin"), encoding: .utf8) == "already here")
        #expect(r.outputs.count == 1 && r.outputs[0].lastPathComponent != "iris-test-a.bin")
    }

}

// MARK: - Watched folders: matching

@Suite struct WatchRuleMatchingTests {
    @Test func filters() {
        let ext = WatchFilter(extensions: ["stl", ".3MF"])
        #expect(ext.matches(name: "part.STL", isDirectory: false))
        #expect(ext.matches(name: "plate.3mf", isDirectory: false))
        #expect(!ext.matches(name: "part.step", isDirectory: false))
        let shots = WatchFilter(extensions: ["png"], nameGlob: "Screenshot*, Screen Shot*")
        #expect(shots.matches(name: "Screenshot 2026-12-07 at 10.15.22.png", isDirectory: false))
        #expect(shots.matches(name: "screen shot 1.PNG", isDirectory: false))
        #expect(!shots.matches(name: "Screenshot 2026.jpg", isDirectory: false))
        #expect(!shots.matches(name: "photo.png", isDirectory: false))
        let images = WatchFilter(types: ["public.image"])
        #expect(images.matches(name: "a.heic", isDirectory: false) && images.matches(name: "b.png", isDirectory: false))
        #expect(!images.matches(name: "c.pdf", isDirectory: false))
        let any = WatchFilter()
        #expect(any.matches(name: "whatever", isDirectory: false))
        #expect(!any.matches(name: "Folder", isDirectory: true))
        #expect(WatchFilter(includeFolders: true).matches(name: "Folder", isDirectory: true))
    }

    @Test func partialAndTemporaryNames() {
        for n in [".Screenshot 2026.png", "movie.mkv.crdownload", "a.part", "b.download", "~$report.docx", "c.tmp",
                  "file.txt~", "x.icloud", ".DS_Store", "video.mp4.ytdl"] {
            #expect(PartialFiles.isPartial(n), "\(n)")
        }
        for n in ["Screenshot 2026.png", "movie.mkv", "part.stl", "x.torrent"] { #expect(!PartialFiles.isPartial(n), "\(n)") }
    }

    @Test func folderContainment() {
        #expect(AutomationEngine.contains(folder: "/a/b", path: "/a/b/c.png", deep: false))
        #expect(!AutomationEngine.contains(folder: "/a/b", path: "/a/b/d/c.png", deep: false))
        #expect(AutomationEngine.contains(folder: "/a/b", path: "/a/b/d/c.png", deep: true))
        #expect(!AutomationEngine.contains(folder: "/a/b", path: "/a/bc/x.png", deep: true))
    }

    @Test func settleNeedsAStillFileForTheWholeWindow() {
        var t = SettleTracker()
        let t0 = Date(timeIntervalSince1970: 1_000)
        let a = FileFacts.Snapshot(size: 10, modified: 1, isDirectory: false)
        let b = FileFacts.Snapshot(size: 20, modified: 2, isDirectory: false)
        do { let r = t.observe("/x", a, now: t0, settle: 2); #expect(!r) }                       // first look
        do { let r = t.observe("/x", a, now: t0.addingTimeInterval(1), settle: 2); #expect(!r) }  // still, not long enough
        do { let r = t.observe("/x", b, now: t0.addingTimeInterval(2.5), settle: 2); #expect(!r) } // grew: starts over
        do { let r = t.observe("/x", b, now: t0.addingTimeInterval(4.0), settle: 2); #expect(!r) }
        do { let r = t.observe("/x", b, now: t0.addingTimeInterval(4.6), settle: 2); #expect(r) }  // 2.1 s still → ready
        #expect(t.pending.isEmpty)
        let empty = FileFacts.Snapshot(size: 0, modified: 1, isDirectory: false)
        do { let r = t.observe("/e", empty, now: t0, settle: 1); #expect(!r) }
        do { let r = t.observe("/e", empty, now: t0.addingTimeInterval(60), settle: 1); #expect(!r) } // empty never counts
        do { let r = t.observe("/e", nil, now: t0.addingTimeInterval(61), settle: 1); #expect(!r) }   // gone: forgotten
        #expect(t.pending.isEmpty)
    }

    @Test func identitySurvivesRenames() throws {
        let dir = scratchDir()
        let a = try write("a.bin", in: dir)
        let id = FileFacts.identity(a.path)
        let b = dir.appendingPathComponent("b.bin")
        try FileManager.default.moveItem(at: a, to: b)
        #expect(id != nil && FileFacts.identity(b.path) == id)
        #expect(FileFacts.canonical(b.path) == FileFacts.canonical(FileFacts.canonicalFolder(dir.path) + "/b.bin"))
    }
}

// MARK: - Watched folders: the engine on real FSEvents (temp folders only)

@MainActor
final class RecordingRunner {
    var calls: [(spec: IrisActionSpec, file: URL, size: Int64)] = []
    var makeOutput = false

    func run(_ spec: IrisActionSpec, _ payload: DropPayload, _ label: String) async -> ActionRunResult {
        let f = payload.fileURLs[0]
        let size = (try? FileManager.default.attributesOfItem(atPath: f.path)[.size] as? Int64) ?? -1
        calls.append((spec, f, size))
        var outputs: [URL] = []
        if makeOutput {
            // Like a tool writing "x (compressed).png" next to the original: must never loop.
            let out = f.deletingLastPathComponent().appendingPathComponent("\(ToolNames.stem(f)) (compressed).png")
            try? Data(repeating: 7, count: 32).write(to: out)
            outputs = [out]
        }
        return ActionRunResult(ok: true, caption: "done", outputs: outputs)
    }
}

@MainActor func testAutomation(_ prefs: ActionPrefs = testPrefs()) -> (AutomationEngine, RecordingRunner) {
    let e = AutomationEngine(prefs: prefs, stateURL: nil)
    let rec = RecordingRunner()
    e.runner = { spec, payload, label in await rec.run(spec, payload, label) }
    e.ignoreOwnWrites = false // the test writes from this process
    e.latency = 0.05
    return (e, rec)
}

@MainActor func eventually(_ seconds: Double = 10, _ cond: () -> Bool) async -> Bool {
    let end = Date.now.addingTimeInterval(seconds)
    while Date.now < end {
        if cond() { return true }
        try? await Task.sleep(for: .milliseconds(50))
    }
    return cond()
}

@MainActor func pngRule(_ dir: URL, settle: Double = 0.3) -> WatchRule {
    WatchRule(name: "PNGs", enabled: true, folder: dir.path, filter: WatchFilter(extensions: ["png"]),
              action: .shelf, settleSeconds: settle)
}

@MainActor @Suite(.serialized) struct AutomationEngineTests {
    @Test func presetsAreOffByDefault() {
        let (e, _) = testAutomation()
        e.start()
        defer { e.stop() }
        #expect(e.rules.isEmpty && !e.paused)
        #expect(e.watching.isEmpty) // no stream at all
        #expect(e.presets.map(\.id) == ["screenshots-compress-shelf", "downloads-heic"])
        for p in e.presets {
            #expect(!e.isPresetEnabled(p.id))
            #expect(!p.makeRule().enabled && p.makeRule().presetId == p.id)
        }
        #expect(AutomationPresets.heic.makeRule().action == .tool("image.convert", ["format": "jpeg"]))
        #expect(AutomationPresets.screenshots.makeRule().action.resultsToShelf == true)
        #expect(ActionPrefs(defaults: UserDefaults(suiteName: "iris-fresh-\(UUID().uuidString)")!).rules.isEmpty)
    }

    @Test func presetToggleAddsThenDisables() {
        let (e, _) = testAutomation()
        e.setPreset("downloads-heic", enabled: true)
        #expect(e.isPresetEnabled("downloads-heic") && e.rules.count == 1)
        e.setPreset("downloads-heic", enabled: false)
        #expect(!e.isPresetEnabled("downloads-heic") && e.rules.count == 1 && !e.rules[0].enabled)
        e.remove(e.rules[0].id)
        #expect(e.rules.isEmpty)
    }

    @Test func runsANewFileOnceAndRemembersItAcrossRenamesAndEdits() async throws {
        let dir = scratchDir()
        let (e, rec) = testAutomation()
        e.start()
        defer { e.stop() }
        let rule = pngRule(dir)
        e.add(rule)
        #expect(e.watching.count == 1)
        let a = try ToolFixtures.image("iris-test-a.png", in: dir)
        #expect(await eventually { rec.calls.count == 1 })
        #expect(rec.calls.first?.spec == .shelf)
        #expect(e.lastRun(for: rule.id)?.ok == true && e.runs(for: rule.id).count == 1)
        #expect(e.hasProcessed(a.path, rule: rule.id))
        // Renamed in place, then edited: the same file (identity), never again.
        let b = dir.appendingPathComponent("iris-test-b.png")
        try FileManager.default.moveItem(at: a, to: b)
        let h = try FileHandle(forWritingTo: b); try h.seekToEnd(); try h.write(contentsOf: Data([1, 2, 3])); try h.close()
        try await Task.sleep(for: .seconds(1.2))
        #expect(rec.calls.count == 1)
        // Not a PNG: ignored.
        _ = try write("iris-test-c.txt", in: dir, text: "x")
        try await Task.sleep(for: .seconds(0.8))
        #expect(rec.calls.count == 1 && e.pendingCount == 0)
    }

    @Test func waitsUntilTheFileStopsGrowing() async throws {
        let dir = scratchDir()
        let (e, rec) = testAutomation()
        e.start()
        defer { e.stop() }
        e.add(pngRule(dir, settle: 0.6))
        let url = dir.appendingPathComponent("iris-test-growing.png")
        FileManager.default.createFile(atPath: url.path, contents: Data(repeating: 1, count: 100))
        let h = try FileHandle(forWritingTo: url)
        for _ in 0..<10 {
            try await Task.sleep(for: .milliseconds(150))
            try h.seekToEnd(); try h.write(contentsOf: Data(repeating: 2, count: 1000))
        }
        try h.close()
        #expect(rec.calls.isEmpty) // still being written a moment ago
        #expect(await eventually { rec.calls.count == 1 })
        #expect(rec.calls.first?.size == Int64(100 + 10 * 1000)) // ran on the finished file
    }

    @Test func partialDownloadsRunOnlyOnceRenamed() async throws {
        let dir = scratchDir()
        let (e, rec) = testAutomation()
        e.start()
        defer { e.stop() }
        e.add(WatchRule(name: "Any", enabled: true, folder: dir.path, action: .shelf, settleSeconds: 0.3))
        let part = try write("iris-test-big.png.crdownload", in: dir, bytes: 4096)
        _ = try write(".iris-test-hidden.png", in: dir)
        try await Task.sleep(for: .seconds(1.0))
        #expect(rec.calls.isEmpty)
        try FileManager.default.moveItem(at: part, to: dir.appendingPathComponent("iris-test-big.png"))
        #expect(await eventually { rec.calls.count == 1 })
        #expect(rec.calls.first?.file.lastPathComponent == "iris-test-big.png")
    }

    @Test func onlyNewFilesSkipsWhatWasThere() async throws {
        let dir = scratchDir()
        _ = try ToolFixtures.image("iris-test-old.png", in: dir)
        try await Task.sleep(for: .seconds(1.5))
        let (e, rec) = testAutomation()
        e.start()
        defer { e.stop() }
        e.add(pngRule(dir))
        try await Task.sleep(for: .seconds(0.8))
        #expect(rec.calls.isEmpty) // there before the rule: not new
        _ = try ToolFixtures.image("iris-test-new.png", in: dir)
        #expect(await eventually { rec.calls.count == 1 })
        #expect(rec.calls.first?.file.lastPathComponent == "iris-test-new.png")
    }

    @Test func existingFilesRunOnceWhenOnlyNewIsOff() async throws {
        let dir = scratchDir()
        _ = try ToolFixtures.image("iris-test-old.png", in: dir)
        let (e, rec) = testAutomation()
        e.start()
        defer { e.stop() }
        var r = pngRule(dir)
        r.onlyNewFiles = false
        e.add(r)
        #expect(await eventually { rec.calls.count == 1 })
        e.setEnabled(r.id, false)
        e.setEnabled(r.id, true) // re-scan: already processed
        try await Task.sleep(for: .seconds(0.8))
        #expect(rec.calls.count == 1)
    }

    @Test func outputsNeverTriggerARule() async throws {
        let dir = scratchDir()
        let (e, rec) = testAutomation()
        rec.makeOutput = true
        e.start()
        defer { e.stop() }
        e.add(pngRule(dir))
        _ = try ToolFixtures.image("iris-test-shot.png", in: dir)
        #expect(await eventually { rec.calls.count == 1 })
        try await Task.sleep(for: .seconds(1.2))
        #expect(rec.calls.count == 1) // "iris-test-shot (compressed).png" was made by the rule
        #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent("iris-test-shot (compressed).png").path))
    }

    @Test func pauseStopsWatchingAndSkipsWhatArrivedMeanwhile() async throws {
        let dir = scratchDir()
        let (e, rec) = testAutomation()
        e.start()
        defer { e.stop() }
        e.add(pngRule(dir))
        e.paused = true
        #expect(e.watching.isEmpty)
        _ = try ToolFixtures.image("iris-test-during.png", in: dir)
        try await Task.sleep(for: .seconds(1.5))
        e.paused = false
        #expect(e.watching.count == 1)
        try await Task.sleep(for: .seconds(0.8))
        #expect(rec.calls.isEmpty)
        _ = try ToolFixtures.image("iris-test-after.png", in: dir)
        #expect(await eventually { rec.calls.count == 1 })
        #expect(rec.calls.first?.file.lastPathComponent == "iris-test-after.png")
    }
}
