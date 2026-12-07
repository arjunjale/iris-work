import AppKit
import Foundation
import PDFKit
import Testing
@testable import Iris

// All data here is synthetic (made-up names, example.test hosts).

private func torrentData() -> Data {
    func b(_ s: String) -> String { "\(s.utf8.count):\(s)" }
    let info = "d\(b("length"))i12e\(b("name"))\(b("sample.bin"))\(b("piece length"))i16384e\(b("pieces"))\(b(String(repeating: "B", count: 20)))e"
    return Data("d\(b("announce"))\(b("udp://tracker.example.test:1337"))\(b("info"))\(info)e".utf8)
}

// MARK: - Classification

@Suite struct ClassificationTests {
    @Test func files() throws {
        let dir = scratchDir()
        let folder = dir.appendingPathComponent("Trip", isDirectory: true)
        try write("a.RAF", in: folder)
        let cases: [(String, Set<DragKind>)] = [
            ("x.raf", [.file, .raw]), ("x.ARW", [.file, .raw]), ("x.dng", [.file, .raw]), ("x.cr3", [.file, .raw]),
            ("x.nef", [.file, .raw]), ("x.jpg", [.file, .image]), ("x.heic", [.file, .image]), ("x.png", [.file, .image]),
            ("x.mov", [.file, .video]), ("x.mp4", [.file, .video]), ("x.pdf", [.file, .pdf]), ("x.html", [.file, .html]),
            ("x.htm", [.file, .html]), ("x.stl", [.file, .stl]), ("x.3mf", [.file, .stl]), ("x.step", [.file, .stl]),
            ("x.obj", [.file, .stl]), ("x.txt", [.file]),
        ]
        for (name, expected) in cases {
            let url = try write(name, in: dir)
            #expect(DropClassifier.kinds(forFile: url, isDirectory: false) == expected, "\(name)")
        }
        let p = DropClassifier.payload(fileURLs: [folder, dir.appendingPathComponent("x.raf")], string: "Trip")
        #expect(p.kinds == [.folder, .file, .raw])
        #expect(p.fileURLs.count == 2 && p.text == nil) // Finder's file-name string is ignored
        #expect(DropTarget.shelf.accepts(p.kinds) && DropTarget.convert.accepts(p.kinds))
    }

    @Test func torrentAndWebloc() throws {
        let dir = scratchDir()
        let t = dir.appendingPathComponent("sample.torrent")
        try torrentData().write(to: t)
        let plist = try PropertyListSerialization.data(fromPropertyList: ["URL": "https://www.youtube.com/watch?v=abc123"],
                                                       format: .xml, options: 0)
        let w = dir.appendingPathComponent("clip.webloc")
        try plist.write(to: w)

        // Work edition: a .torrent is just a file (no downloader); a .webloc is its link.
        let p = DropClassifier.payload(fileURLs: [t, w], string: nil)
        #expect(p.fileURLs == [t])
        #expect(p.links == ["https://www.youtube.com/watch?v=abc123"])
        #expect(p.kinds.contains(.videoPage) && p.kinds.contains(.torrent))
        #expect(DropTarget.shelf.accepts(p.kinds))

        // While dragging (no file reads) a torrent is just a .torrent kind.
        let drag = DropClassifier.payload(fileURLs: [t], string: nil, readFiles: false)
        #expect(drag.kinds == [.torrent] && drag.fileURLs == [t])
    }

    @Test func linksAndText() {
        #expect(DropClassifier.classifyLink("https://youtu.be/xyz") == .videoPage)
        #expect(DropClassifier.classifyLink("https://m.youtube.com/watch?v=1") == .videoPage)
        #expect(DropClassifier.classifyLink("https://old.reddit.com/r/x") == .videoPage)
        #expect(DropClassifier.classifyLink("https://notyoutube.com/x") == .link)
        #expect(DropClassifier.classifyLink("https://files.example.test/a.zip") == .link)
        #expect(DropClassifier.classifyLink("magnet:?xt=urn:btih:abcd") == .magnet)
        #expect(DropClassifier.classifyLink("ftp://example.test") == nil)

        let links = DropClassifier.payload(fileURLs: [], string: "https://a.example.test/1\nhttps://vimeo.com/2\nhttps://a.example.test/1")
        #expect(links.links == ["https://a.example.test/1", "https://vimeo.com/2"] && links.kinds == [.link, .videoPage])
        let text = DropClassifier.payload(fileURLs: [], string: "see https://a.example.test/1 tomorrow")
        #expect(text.text == "see https://a.example.test/1 tomorrow" && text.links.isEmpty && text.kinds == [.text])
        let web = DropClassifier.payload(fileURLs: [], webURLs: [URL(string: "https://a.example.test/page")!], string: "Page title")
        #expect(web.links == ["https://a.example.test/page"] && web.text == nil)
    }

    @MainActor @Test func fromPasteboard() throws {
        let pb = testPasteboard()
        defer { pb.releaseGlobally() }
        let dir = scratchDir()
        let f = try write("model.stl", in: dir)
        pb.clearContents()
        pb.writeObjects([f as NSURL])
        let p = DropPayload.from(pb)
        #expect(p.fileURLs.map(\.lastPathComponent) == ["model.stl"] && p.kinds == [.file, .stl])
        #expect(DropTarget.shelf.accepts(p.kinds) && !DropTarget.convert.accepts(p.kinds))

        pb.clearContents()
        pb.setString("magnet:?xt=urn:btih:feed", forType: .string)
        #expect(DropPayload.from(pb).kinds == [.magnet])
    }
}

// MARK: - DragWatcher

@MainActor @Suite struct DragWatcherTests {
    @Test func detectsDragOnlyWhilePressed() throws {
        let pb = testPasteboard()
        defer { pb.releaseGlobally() }
        let w = DragWatcher(pasteboard: pb)
        var down = true
        w.buttonDown = { down }
        w.mouseLocation = { NSPoint(x: 10, y: 20) }

        w.mouseDown()
        #expect(w.isPolling)
        w.tick()
        #expect(!w.isDragging) // a click: the drag pasteboard didn't change

        pb.clearContents()
        pb.writeObjects([try write("a.pdf", in: scratchDir()) as NSURL])
        w.tick()
        #expect(w.isDragging && w.kinds == [.file, .pdf] && w.pointer == NSPoint(x: 10, y: 20))

        down = false
        w.tick()
        #expect(!w.isDragging && w.kinds.isEmpty && !w.isPolling) // idle: no timer
    }
}

// MARK: - Shelf

@MainActor @Suite struct ShelfTests {
    func makeShelf(_ dir: URL) -> ShelfStore {
        let s = ShelfStore(directory: dir)
        s.makesThumbnails = false
        return s
    }

    @Test func referencesOriginalsAndPersists() async throws {
        let src = scratchDir(), store = scratchDir()
        let file = try write("notes.pdf", in: src, bytes: 4096)
        let shelf = makeShelf(store)
        let added = shelf.add(DropPayload(fileURLs: [file], links: ["https://a.example.test"], text: "hello\nworld"), group: "Work")
        #expect(added.count == 3 && shelf.items.count == 3 && shelf.groups == ["Work"])
        // Never copied: the item IS the original.
        let ref = try #require(shelf.items.first { $0.kind == .file }?.fileURL)
        #expect(ref == file && shelf.copying.isEmpty && shelf.totalBytes == 0)
        #expect(!FileManager.default.fileExists(atPath: store.appendingPathComponent("files").path))
        #expect(shelf.kinds(for: added[0].id) == [.file, .pdf])
        #expect(shelf.items.first { $0.kind == .text }?.title == "hello")

        shelf.move(added[1].id, toGroup: nil)
        let again = makeShelf(store) // relaunch
        #expect(Set(again.items.map(\.id)) == Set(added.map(\.id)))
        #expect(again.items.first { $0.id == added[1].id }?.group == nil)

        // Renamed: the bookmark follows it.
        let renamed = src.appendingPathComponent("lease.pdf")
        try FileManager.default.moveItem(at: file, to: renamed)
        #expect(again.resolvedURL(for: added[0].id)?.lastPathComponent == "lease.pdf")
        // Deleted: missing, but kept until removed.
        try FileManager.default.removeItem(at: renamed)
        #expect(again.resolvedURL(for: added[0].id) == nil && again.missing.contains(added[0].id))
        #expect(again.items.count == 3)

        // Removing never touches an original.
        let keep = try write("keep.txt", in: src, text: "x")
        let k = try #require(again.add(.files([keep])).first)
        again.remove(k.id)
        #expect(FileManager.default.fileExists(atPath: keep.path))
    }

    @Test func prunesOldestByCount() async throws {
        let shelf = makeShelf(scratchDir())
        shelf.maxItems = 3
        for i in 0..<5 { shelf.add(.text("note \(i)")) }
        #expect(shelf.items.map(\.text) == ["note 4", "note 3", "note 2"])
    }

    @Test func oldCopiesMigrateBackToOriginals() throws {
        let src = scratchDir(), store = scratchDir()
        let original = try write("photo.jpg", in: src, bytes: 100)
        // An index from before 2026-12-07: the item pointed at Iris's copy.
        let id = UUID()
        let copyDir = store.appendingPathComponent("files/\(id.uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: copyDir, withIntermediateDirectories: true)
        let copy = copyDir.appendingPathComponent("photo.jpg")
        try FileManager.default.copyItem(at: original, to: copy)
        let item = ShelfItem(id: id, kind: .image, title: "photo.jpg", fileURL: copy, addedAt: .now, originalURL: original)
        struct E: Codable { let item: ShelfItem; let bytes: Int64 }
        struct I: Codable { var version = 1; var items: [E] }
        try JSONEncoder.iris.encode(I(items: [E(item: item, bytes: 100)])).write(to: store.appendingPathComponent("index.json"))
        let shelf = makeShelf(store)
        #expect(shelf.item(id)?.fileURL == original)
        #expect(!FileManager.default.fileExists(atPath: copy.path)) // moved to the Trash
        #expect(FileManager.default.fileExists(atPath: original.path))
    }

    @Test func ownedFilesAreMoved() throws {
        let src = scratchDir()
        let out = try write("out.txt", in: src, text: "x")
        let shelf = makeShelf(scratchDir())
        let items = shelf.addOwnedFiles([out], group: "Converted")
        #expect(items.count == 1 && !FileManager.default.fileExists(atPath: out.path))
        #expect(FileManager.default.fileExists(atPath: items[0].fileURL!.path) && shelf.copying.isEmpty)
    }
}

// MARK: - Transfers

// MARK: - Clipboard

@MainActor @Suite struct ClipboardTests {
    @Test func classification() {
        func kind(_ s: String) -> ClipItem.Kind? { ClipboardWatcher.classify(string: s, fileURLs: [], hasImage: false)?.0 }
        #expect(kind("https://files.example.test/x") == .link)
        #expect(kind("https://www.youtube.com/watch?v=zz") == .videoPage)
        #expect(kind("magnet:?xt=urn:btih:abc&dn=Sample") == .magnet)
        #expect(ClipboardWatcher.classify(string: "magnet:?xt=urn:btih:abc&dn=Sample", fileURLs: [], hasImage: false)?.1 == "Sample")
        #expect(kind("123 Example Street, Springfield, IL 62701") == .address)
        #expect(kind("42 Sample Ave") == .address)
        #expect(kind("We met at 3 and talked about the plan for the week.") == .text)
        #expect(kind("12 monkeys") == .text)
        #expect(kind("") == nil)
        #expect(ClipboardWatcher.classify(string: nil, fileURLs: [], hasImage: true)?.0 == .image)
        #expect(ClipboardWatcher.classify(string: "a.pdf", fileURLs: [URL(fileURLWithPath: "/tmp/a.pdf")], hasImage: false)?.0 == .file)
    }

    @Test func skipsConcealedTransientAndPasswordManagers() {
        #expect(ClipboardWatcher.shouldSkip(types: ["public.utf8-plain-text", "org.nspasteboard.ConcealedType"], frontmostBundleId: nil))
        #expect(ClipboardWatcher.shouldSkip(types: ["public.utf8-plain-text", "org.nspasteboard.TransientType"], frontmostBundleId: nil))
        #expect(ClipboardWatcher.shouldSkip(types: ["public.utf8-plain-text"], frontmostBundleId: "com.1password.1password"))
        #expect(!ClipboardWatcher.shouldSkip(types: ["public.utf8-plain-text"], frontmostBundleId: "com.apple.Safari"))
    }

    @Test func captureHistoryAndPersistence() async throws {
        let pb = testPasteboard()
        defer { pb.releaseGlobally() }
        let dir = scratchDir()
        let w = ClipboardWatcher(pasteboard: pb, directory: dir)
        w.frontmostApp = { ("com.example.editor", "Editor") }
        w.policy = { ClipboardPolicy(enabled: true) }
        w.start()
        defer { w.stop() }

        // A concealed copy (a password) is never read.
        pb.clearContents()
        pb.declareTypes([.string, .init("org.nspasteboard.ConcealedType")], owner: nil)
        pb.setString("hunter2-synthetic", forType: .string)
        w.check()
        #expect(w.history.isEmpty)

        pb.clearContents()
        pb.setString("magnet:?xt=urn:btih:abc&dn=Sample", forType: .string)
        w.check()
        #expect(w.history.first?.kind == .magnet && w.history.first?.sourceApp == "Editor")

        pb.clearContents()
        pb.setString("https://vimeo.com/123", forType: .string)
        w.check()
        #expect(w.history.first?.kind == .videoPage)

        pb.clearContents()
        pb.setString("123 Example Street, Springfield, IL 62701", forType: .string)
        w.check()
        #expect(w.history.first?.kind == .address)

        // Copying the same thing again moves it to the top, no duplicate.
        pb.clearContents()
        pb.setString("https://vimeo.com/123", forType: .string)
        w.check()
        #expect(w.history.count == 3 && w.history[0].kind == .videoPage)

        // copyAgain writes the full content back and isn't re-captured.
        let magnet = try #require(w.history.first { $0.kind == .magnet })
        w.copyAgain(magnet.id)
        #expect(pb.string(forType: .string) == "magnet:?xt=urn:btih:abc&dn=Sample")
        w.check()
        #expect(w.history.count == 3 && w.history[0].id == magnet.id)

        // Persisted locally with owner-only permissions.
        let file = dir.appendingPathComponent("history.json")
        let perms = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
        #expect(perms == 0o600)
        let again = ClipboardWatcher(pasteboard: pb, directory: dir)
        again.policy = { ClipboardPolicy(enabled: true) } // history is opt-in at work
        #expect(again.history.map(\.id) == w.history.map(\.id))
        #expect(again.text(of: magnet.id) == "magnet:?xt=urn:btih:abc&dn=Sample")

        w.limit = 2
        pb.clearContents()
        pb.setString("one more synthetic note", forType: .string)
        w.check()
        #expect(w.history.count == 2)
    }
}

// MARK: - Quick converts (Converters is gone: one vocabulary, I-100)

@MainActor @Suite struct QuickConvertTests {
    @Test func applicablePerKind() {
        #expect(QuickConvert.applicable(to: [.file, .image]).map(\.id) == ["default", "jpeg", "resize", "strip", "ocr", "zip", "checksum"])
        #expect(QuickConvert.applicable(to: [.file, .video]).map(\.id) == ["default", "strip", "video", "zip", "checksum"])
        #expect(QuickConvert.applicable(to: [.file, .pdf]).map(\.id) == ["default", "merge", "ocr-pdf", "zip", "checksum"])
        #expect(QuickConvert.applicable(to: [.folder]).map(\.id) == ["zip", "checksum"])
        #expect(QuickConvert.applicable(to: [.link]).isEmpty)
        #expect(QuickConvert.applicable(to: []).count == QuickConvert.all.count)
    }

    @Test func everyPresetIsARealToolWithKnownOptions() {
        for q in QuickConvert.all {
            #expect(q.spec.resultsToShelf == true) // Drop page converts land on the Shelf (as before)
            guard let p = q.preset else { #expect(q.spec.kind == .convert); continue }
            let tool = try? #require(ToolRegistry.tool(p.toolId))
            #expect(tool != nil, "\(q.id) → \(p.toolId)")
            if let tool {
                let ids = Set(tool.options.map(\.id))
                #expect(Set(p.values.keys).isSubset(of: ids), "\(q.id) sets unknown options")
                #expect(q.spec.kind == .tool && q.spec.tool == p)
            }
        }
    }

    @Test func defaultConvertGroupsFilesByKind() {
        let prefs = ActionPrefs(defaults: UserDefaults(suiteName: "iris-qc-\(UUID().uuidString)")!)
        let dir = scratchDir()
        let png = dir.appendingPathComponent("a.png"), mov = dir.appendingPathComponent("b.mov"), txt = dir.appendingPathComponent("c.txt")
        let groups = IrisActions.convertGroups([png, mov, txt], quick: nil, prefs: prefs)
        // The same presets ⌥ uses on the droplet (ActionPrefs › convert defaults); text isn't converted.
        #expect(groups.map(\.0.toolId) == ["image.compress", "video.compress"])
        #expect(groups.map { $0.1.map(\.lastPathComponent) } == [["a.png"], ["b.mov"]])
        // A chosen quick convert takes every file.
        let zip = try? #require(QuickConvert.named("zip"))
        #expect(IrisActions.convertGroups([png, mov], quick: zip, prefs: prefs).map(\.1.count) == [2])
    }

    @Test func processCancellationTerminates() async throws {
        let started = Date.now
        let task = Task { try await ProcessRunner.run(URL(fileURLWithPath: "/bin/sleep"), ["20"]) }
        try await Task.sleep(for: .milliseconds(200))
        task.cancel()
        await #expect(throws: CancellationError.self) { _ = try await task.value }
        #expect(Date.now.timeIntervalSince(started) < 5)
    }
}

// MARK: - Actions

@MainActor
func makeActions() -> (IrisActions, TransferQueue, ShelfStore) {
    let shelf = ShelfStore(directory: scratchDir()); shelf.makesThumbnails = false
    let q = TransferQueue()
    let engine = testEngine(shelf: shelf)
    engine.transfers = { q }
    let a = IrisActions()
    a.shelf = shelf; a.transfers = q
    a.tools = { engine }
    a.actionPrefs = { ActionPrefs(defaults: UserDefaults(suiteName: "iris-actions-\(UUID().uuidString)")!) }
    a.copyToClipboard = { _ in }
    a.openURL = { _ in }
    return (a, q, shelf)
}

@MainActor @Suite struct ActionTests {
    @Test func shelfAndUndo() async throws {
        let (a, _, shelf) = makeActions()
        let r = await a.perform(DropPayload(links: ["https://a.example.test"], text: "note"), on: .shelf)
        #expect(shelf.items.count == 2)
        await a.undo(r.id)
        #expect(shelf.items.isEmpty)
    }

    @Test func undoExpires() async throws {
        let (a, _, shelf) = makeActions()
        a.undoWindow = 0.05
        let r = await a.perform(.text("keep me"), on: .shelf)
        try await Task.sleep(for: .milliseconds(100))
        await a.undo(r.id)
        #expect(shelf.items.count == 1)
    }

    @Test func convertRunsInBackgroundAndUndoCancels() async throws {
        let (a, q, shelf) = makeActions()
        let f = try write("data.bin", in: scratchDir(), text: "abc")
        let r = await a.perform(.files([f]), on: .convert, convert: QuickConvert.named("checksum"))
        #expect(!r.failed && r.undoUntil != nil && r.detail?.contains("On this Mac") == true)
        // Through the Tools engine, onto the Shelf (group "Tools").
        #expect(await waitUntil { shelf.items.contains { $0.title.hasSuffix(".txt") } })
        #expect(shelf.items.first?.group == ToolEngine.shelfGroup)
        _ = q

        // A quick convert that can't take the files says so in plain words.
        let bad = await a.perform(.files([f]), on: .convert, convert: QuickConvert.named("merge"))
        #expect(bad.failed && bad.detail?.contains("Tools page") == true)
    }
}
