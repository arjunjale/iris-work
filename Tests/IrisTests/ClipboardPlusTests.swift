import AppKit
import Foundation
import Testing
@testable import Iris

// Clipboard 2 (DECISIONS I-120…I-127, B-130…B-139). All data synthetic; nothing is pasted into a
// real app (a fake pasteboard and a key recorder), the owner's clipboard is never read.

@MainActor
final class FakePasteboard: PasteboardIO {
    var items: [[String: Data]] = []
    var changeCount = 0
    var log: [String] = []

    func snapshot(maxBytes: Int) -> PasteboardSnapshot? {
        let s = PasteboardSnapshot(items: items)
        return s.byteCount > maxBytes ? nil : s
    }

    func restore(_ s: PasteboardSnapshot) -> Int {
        items = s.items
        changeCount += 1
        log.append("restore")
        return changeCount
    }

    func write(_ p: ClipPayload) -> Int {
        switch p {
        case .text(let s, _): items = [["public.utf8-plain-text": Data(s.utf8)]]
        case .files(let u): items = u.map { ["public.file-url": Data($0.absoluteString.utf8)] }
        case .image(let d): items = [["public.png": d]]
        }
        changeCount += 1
        log.append("write \(p.text ?? "-")")
        return changeCount
    }

    var string: String? { items.first?["public.utf8-plain-text"].flatMap { String(data: $0, encoding: .utf8) } }
}

@MainActor
final class RecordingPoster: KeyPoster {
    var events: [String] = []
    weak var board: FakePasteboard?
    func paste(then done: @escaping () -> Void) {
        events.append("⌘V \(board?.string ?? "")")
        done()
    }
    func left(_ count: Int) { events.append("← ×\(count)") }
}

@MainActor
struct ClipboardPlusTests {
    // MARK: Paste stack + engine (I-120)

    private func engine() -> (ClipPasteEngine, FakePasteboard, RecordingPoster, () -> Void, () -> [Int]) {
        let pb = FakePasteboard()
        pb.items = [["public.utf8-plain-text": Data("what you had".utf8)]]
        let poster = RecordingPoster()
        poster.board = pb
        let e = ClipPasteEngine(pasteboard: pb, poster: poster)
        e.canPost = { true }
        var later: [() -> Void] = []
        e.schedule = { _, w in later.append(w) }
        var own: [Int] = []
        e.markOwn = { own.append($0) }
        return (e, pb, poster, { let l = later; later = []; l.forEach { $0() } }, { own })
    }

    @Test func stackPastesInOrderAndPutsTheClipboardBackOnce() {
        let (e, pb, poster, fire, own) = engine()
        let stack = ClipStack()
        stack.collecting = true
        for s in ["first", "second", "third"] { stack.append(ClipStackItem(payload: .text(s), kind: .text, preview: s)) }
        stack.append(ClipStackItem(payload: .text("third"), kind: .text, preview: "third")) // copied twice in a row: once
        #expect(stack.count == 3)
        stack.move(from: 2, to: 0) // reorder: third first
        #expect(stack.items.map(\.preview) == ["third", "first", "second"])

        while let next = stack.popNext() { e.paste(next.payload) }
        #expect(poster.events == ["⌘V third", "⌘V first", "⌘V second"])
        #expect(e.isHoldingOriginal)
        fire() // the three restores were scheduled; only the last one's generation runs
        #expect(pb.string == "what you had")
        #expect(pb.log.filter { $0 == "restore" }.count == 1)
        #expect(own().count == 4) // three writes + the restore: all Iris's own (no new clips)
        #expect(stack.isEmpty && stack.popNext() == nil)
    }

    @Test func plainPasteLeavesItAndNoAccessibilityOnlyCopies() {
        let (e, pb, poster, fire, _) = engine()
        e.paste(.text("keep me"), restore: false)
        fire()
        #expect(pb.string == "keep me" && poster.events == ["⌘V keep me"] && !e.isHoldingOriginal)
        e.canPost = { false }
        #expect(e.paste(.text("no ax")) == .copiedOnly)
        fire()
        #expect(pb.string == "no ax" && poster.events.count == 1)
    }

    @Test func snippetCursorPressesLeft() {
        let (e, _, poster, _, _) = engine()
        e.paste(.text("Hi Ana, !"), cursorBack: 1)
        #expect(poster.events == ["⌘V Hi Ana, !", "← ×1"])
    }

    @Test func pasteAllJoinsTextWithTheSeparator() {
        let stack = ClipStack()
        stack.append(ClipStackItem(payload: .text("a"), kind: .text, preview: "a"))
        stack.append(ClipStackItem(payload: .files([URL(fileURLWithPath: "/tmp/iris-test-x")]), kind: .file, preview: "x"))
        stack.append(ClipStackItem(payload: .text("b"), kind: .text, preview: "b"))
        #expect(stack.joined(.comma) == "a, b" && stack.joined(.blankLine) == "a\n\nb" && stack.nonTextCount == 1)
        let id = stack.items[2].id
        stack.move(id, by: -2)
        #expect(stack.items.first?.preview == "b")
        #expect(stack.remove(id)?.preview == "b" && stack.count == 2)
    }

    @Test func realPasteboardSnapshotRoundTrips() throws {
        let pb = testPasteboard()
        defer { pb.releaseGlobally() }
        pb.clearContents()
        pb.declareTypes([.string, .init("com.example.iris-test")], owner: nil)
        pb.setString("synthetic original", forType: .string)
        pb.setData(Data([1, 2, 3]), forType: .init("com.example.iris-test"))
        let snap = try #require(pb.snapshot(maxBytes: 1 << 20))
        pb.write(.text("pasted", rtf: nil))
        #expect(pb.string(forType: .string) == "pasted")
        pb.restore(snap)
        #expect(pb.string(forType: .string) == "synthetic original" && pb.data(forType: .init("com.example.iris-test")) == Data([1, 2, 3]))
        #expect(pb.snapshot(maxBytes: 4) == nil) // too big: not kept
    }

    @Test func collectAppendsTheOwnersCopiesNotIrissOwn() throws {
        let pb = testPasteboard()
        defer { pb.releaseGlobally() }
        let w = ClipboardWatcher(pasteboard: pb, directory: scratchDir())
        w.frontmostApp = { ("com.example.editor", "Editor") }
        w.policy = { ClipboardPolicy() }
        func copy(_ s: String) { pb.clearContents(); pb.setString(s, forType: .string); w.check() }
        copy("before collecting")
        w.stack.collecting = true
        copy("row one")
        copy("row two")
        let first = try #require(w.history.last)
        w.copyAgain(first.id) // Iris's own change
        w.check()
        #expect(w.stack.items.map(\.preview) == ["row one", "row two"])
        w.stack.collecting = false
        copy("after")
        #expect(w.stack.count == 2)
    }

    // MARK: Snippets (I-122)

    @Test func placeholdersExpandWithAFixedClock() {
        var ctx = SnippetExpander.Context()
        ctx.clipboard = "PR #42"
        ctx.now = Date(timeIntervalSince1970: 1_796_660_400) // 2026-12-07 08:20 Pacific
        ctx.locale = Locale(identifier: "en_US_POSIX")
        ctx.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        ctx.inputs = ["Name": "Ana"]
        ctx.uuid = { UUID(uuidString: "00000000-0000-0000-0000-000000000042")! }
        let r = SnippetExpander.expand("Hi {input:Name}, see {clipboard} ({date:yyyy-MM-dd} {time:HH:mm}). {cursor}Thanks, {input:Name}! id={uuid} {{literal}} {unknown}", ctx)
        #expect(r.text == "Hi Ana, see PR #42 (2026-12-07 08:20). Thanks, Ana! id=00000000-0000-0000-0000-000000000042 {literal} {unknown}")
        #expect(r.cursorFromEnd == "Thanks, Ana! id=00000000-0000-0000-0000-000000000042 {literal} {unknown}".count)
        #expect(SnippetExpander.expand("{date}", ctx).text == "Dec 7, 2026")
        #expect(SnippetExpander.expand("no placeholders", ctx).cursorFromEnd == nil)
        #expect(SnippetExpander.inputNames("{input:A} {input: B } {input:A} {input:}") == ["A", "B"])
        #expect(SnippetExpander.usesClipboard("x {clipboard}") && !SnippetExpander.usesClipboard("x"))
        #expect(SnippetExpander.expand("{input:Missing}!", ctx).text == "!")
    }

    @Test func snippetStorePersistsPrivatelyAndSearches() throws {
        let dir = scratchDir()
        let url = dir.appendingPathComponent("snippets.json")
        let s = SnippetStore(url: url)
        let a = s.add(name: "", body: "Standup notes\n{date}")
        #expect(a.name == "Standup notes")
        let b = s.add(name: "Reply", body: "Thanks for the review")
        s.markUsed(b.id)
        #expect(s.ordered.first?.id == b.id && s.matching("review").map(\.id) == [b.id])
        s.update(a.id, name: "Standup", body: "Yesterday {input:Y}")
        let again = SnippetStore(url: url)
        #expect(again.snippet(a.id)?.body == "Yesterday {input:Y}" && again.snippet(b.id)?.useCount == 1)
        let perms = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
        #expect(perms == 0o600)
        let gone = try #require(again.remove(a.id))
        again.restore(gone)
        #expect(again.snippets.count == 2)
    }

    // MARK: Pinboards (I-121)

    @Test func pinboardCRUDPersistsAndExports() throws {
        let url = scratchDir().appendingPathComponent("pinboards.json")
        let store = PinboardStore(url: url)
        #expect(store.boards.isEmpty)
        let work = store.create(name: "Work")
        let home = store.create(name: "Work") // unique names
        #expect(home.name == "Work 2" && work.color != home.color)
        store.rename(home.id, to: "Home")
        store.recolor(home.id, to: 9) // wraps into the palette
        let c1 = UUID(), c2 = UUID()
        #expect(store.add([c1, c2], to: work.id) == 2 && store.add([c1], to: work.id) == 0)
        store.add([c1], to: home.id)
        #expect(store.boards(containing: c1).count == 2)
        store.move(home.id, by: -1)
        #expect(store.boards.map(\.name) == ["Home", "Work"])
        store.remove([c1], from: work.id)
        let reread = PinboardStore(url: url)
        #expect(reread.boards.map(\.name) == ["Home", "Work"] && reread.board(work.id)?.clips == [c2])
        #expect(reread.board(home.id)?.color == 1)
        let (gone, at) = try #require(reread.delete(work.id))
        reread.restore(gone, at: at)
        #expect(reread.boards.map(\.id) == [home.id, work.id])
        reread.prune(keeping: [c1])
        #expect(reread.board(work.id)?.clips.isEmpty == true)

        let t0 = Date(timeIntervalSince1970: 1_000)
        let clips = [PinboardExportClip(kind: .text, text: "alpha", copiedAt: t0, sourceApp: "Notes"),
                     PinboardExportClip(kind: .file, files: ["/tmp/iris-test-a.txt"], copiedAt: t0),
                     PinboardExportClip(kind: .text, text: "sk-secret", copiedAt: t0, masked: "Token •••• cret")]
        #expect(PinboardStore.export(home, clips: clips, as: .text) == "alpha\n\n/tmp/iris-test-a.txt\n\nToken •••• cret\n")
        let json = PinboardStore.export(reread.board(home.id)!, clips: clips, as: .json, now: t0)
        let obj = try #require(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        #expect(obj["format"] as? String == "com.example.iris.work.pinboard" && obj["name"] as? String == "Home")
        let out = try #require(obj["clips"] as? [[String: Any]])
        #expect(out.count == 3 && out[2]["text"] as? String == "Token •••• cret" && out[2]["hidden"] as? Bool == true)
        #expect(!json.contains("sk-secret"))
    }

    @Test func oldPinsMigrateOntoAPinnedPinboardOnce() throws {
        let pb = testPasteboard()
        defer { pb.releaseGlobally() }
        let dir = scratchDir()
        // An older build's history: pins, and no pinboards.json.
        do {
            let w = ClipboardWatcher(pasteboard: pb, directory: dir)
            w.policy = { ClipboardPolicy(enabled: true) } // history is opt-in at work
            w.frontmostApp = { (nil, "Editor") }
            for s in ["one", "two", "three"] { pb.clearContents(); pb.setString("synthetic \(s)", forType: .string); w.check() }
        }
        try FileManager.default.removeItem(at: dir.appendingPathComponent("pinboards.json"))
        let historyURL = dir.appendingPathComponent("history.json")
        var raw = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: historyURL)) as? [[String: Any]])
        for i in [0, 2] {
            var item = raw[i]["item"] as! [String: Any]
            item["pinnedAt"] = Date(timeIntervalSince1970: 1_000_000 + Double(i)).formatted(.iso8601)
            raw[i]["item"] = item
        }
        try JSONSerialization.data(withJSONObject: raw).write(to: historyURL)

        let w = ClipboardWatcher(pasteboard: pb, directory: dir)
        w.policy = { ClipboardPolicy(enabled: true) } // history is opt-in at work
        #expect(w.boards.migratedPins == 2)
        let board = try #require(w.boards.boards.first)
        #expect(w.boards.boards.count == 1 && board.name == "Pinned" && board.clips.count == 2)
        #expect(Set(board.clips) == Set(w.history.filter(\.isPinned).map(\.id)))
        // Not again on the next launch.
        let again = ClipboardWatcher(pasteboard: pb, directory: dir)
        again.policy = { ClipboardPolicy(enabled: true) } // history is opt-in at work
        #expect(again.boards.migratedPins == 0 && again.boards.boards.count == 1)
    }

    @Test func pinnedMeansOnAPinboard() throws {
        let pb = testPasteboard()
        defer { pb.releaseGlobally() }
        let w = ClipboardWatcher(pasteboard: pb, directory: scratchDir())
        w.policy = { ClipboardPolicy(enabled: true) } // history is opt-in at work
        w.frontmostApp = { (nil, "Editor") }
        w.limit = 1
        func copy(_ s: String) { pb.clearContents(); pb.setString(s, forType: .string); w.check() }
        copy("synthetic a"); copy("synthetic b")
        let b = try #require(w.history.first)
        let work = w.boards.create(name: "Work")
        w.pin([b.id], on: work.id)
        #expect(w.history.first { $0.id == b.id }?.isPinned == true)
        copy("synthetic c"); copy("synthetic d")
        #expect(w.history.contains { $0.id == b.id }) // a pinboard's clip never falls off
        w.limit = 50
        w.togglePinned([b.id]) // unpin: off every pinboard
        #expect(w.boards.board(work.id)?.clips.isEmpty == true)
        w.pin([b.id], on: work.id)
        let (gone, i, unpinned) = try #require(w.deleteBoard(work.id))
        #expect(w.history.first { $0.id == b.id }?.isPinned == false && unpinned.count == 1)
        w.restoreBoard(gone, at: i, unpinned: unpinned)
        #expect(w.history.first { $0.id == b.id }?.isPinned == true && w.boards.board(work.id)?.clips == [b.id])
        #expect(w.export(board: work.id, as: .text) == "synthetic b\n")
        // Filter by pinboard.
        #expect(ClipSearch.visible(w, query: "", filter: .all, board: work.id).map(\.id) == [b.id])
    }

    // MARK: Secrets (I-125)

    @Test func secretPatterns() {
        let fake = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJ0123456789"
        let hits = [
            "AKIA" + "ABCDEFGHIJKLMNOP",
            "ghp_" + String(fake.prefix(36)),
            "xoxb-" + "123456789012-abcdefghij",
            "sk_live_" + String(fake.prefix(24)),
            "AIza" + String(fake.prefix(35)),
            "sk-ant-api03-" + fake,
            "sk-proj-" + fake,
            "-----BEGIN OPENSSH " + "PRIVATE KEY-----\nb3BlbnNzaC1rZXktdjEAAAAA\n-----END OPENSSH " + "PRIVATE KEY-----", // split: secret scanners
            "eyJhbGciOiJIUzI1NiJ9" + ".eyJzdWIiOiIxMjM0NTY3ODkwIn0" + ".dozjgNryP4J3jVmNHl0w5N_XgL0n3I9PlFUP0THsR8U",
            "postgres://iris:SyntheticPass99@db.example.test:5432/app",
            "API_KEY=\"" + String(fake.prefix(24)) + "\"",
            "Authorization: Bearer " + String(fake.prefix(30)),
            "Zq8Lw2Rt9Xv4Kp7Mn3Bc6Hd1Fj5Gs0Ty8Ue2Wa4Qx", // a random-looking token
        ]
        for h in hits { #expect(ClipSecrets.detect(h) != nil, "missed: \(h.prefix(12))") }
        let misses = [
            "The quick brown fox jumps over the lazy dog, twice.",
            "https://docs.example.test/guides/iris-clipboard?ref=sample",
            "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855", // a SHA-256
            "123e4567-e89b-12d3-a456-426614174000",
            "c3ludGhldGljIHRleHQgZm9yIHRoZSBkZW1v", // Base64 of readable text
            "com.example.application.identifier.long.name",
            "password",
            "func greet(_ name: String) -> String { return name }",
            "/Users/someone/Library/Application Support/Iris/Clipboard",
        ]
        for m in misses { #expect(ClipSecrets.detect(m) == nil, "flagged: \(m.prefix(20))") }
        #expect(ClipSecrets.masked("ghp_abcdWXYZ", kind: "GitHub token") == "GitHub token •••• WXYZ")
    }

    @Test func secretsAreSkippedOrHidden() throws {
        let pb = testPasteboard()
        defer { pb.releaseGlobally() }
        let w = ClipboardWatcher(pasteboard: pb, directory: scratchDir())
        w.frontmostApp = { (nil, "Terminal") }
        var policy = ClipboardPolicy()
        w.policy = { policy }
        func copy(_ s: String) { pb.clearContents(); pb.setString(s, forType: .string); w.check() }
        let token = "ghp_" + "abcdefghijklmnopqrstuvwxyzABCDEFGHIJ"
        copy(token)
        #expect(w.history.isEmpty && w.skippedSecrets == 1)
        policy.secrets = .masked
        copy(token + " ")
        let item = try #require(w.history.first)
        #expect(item.preview == "GitHub token •••• GHIJ" && w.secretKind(item.id) == "GitHub token")
        #expect(w.searchText(of: item.id) == nil)
        #expect(ClipSearch.visible(w, query: "ghp_abc", filter: .all, board: nil).isEmpty)
        #expect(ClipSearch.visible(w, query: "GitHub", filter: .all, board: nil).count == 1)
        #expect(w.text(of: item.id)?.hasPrefix("ghp_") == true) // still pastes for real
        policy.secrets = .keep
        copy("AKIA" + "ABCDEFGHIJKLMNOP")
        #expect(w.history.count == 2 && w.secretKind(w.history[0].id) == nil)
    }

    // MARK: Pause, excluded apps, expiry (I-126)

    @Test func pauseAndExpiry() {
        let pb = testPasteboard()
        defer { pb.releaseGlobally() }
        let w = ClipboardWatcher(pasteboard: pb, directory: scratchDir())
        w.policy = { ClipboardPolicy(enabled: true) } // history is opt-in at work
        w.frontmostApp = { ("com.example.editor", "Editor") }
        var policy = ClipboardPolicy()
        policy.pausedUntil = .now.addingTimeInterval(600)
        w.policy = { policy }
        pb.clearContents(); pb.setString("while paused", forType: .string); w.check()
        #expect(w.history.isEmpty)
        policy.pausedUntil = nil
        pb.clearContents(); pb.setString("after the pause", forType: .string); w.check()
        #expect(w.history.count == 1)

        let suite = "iris-clip-pause-\(UUID().uuidString)"
        let d = UserDefaults(suiteName: suite)!
        defer { TestDefaults.remove(suite) }
        let now = Date(timeIntervalSince1970: 2_000_000)
        ClipboardPrefs.pause(for: 600, d, now: now)
        #expect(ClipboardPrefs.pausedUntil(d, now: now) == now.addingTimeInterval(600))
        #expect(ClipboardPrefs.pausedUntil(d, now: now.addingTimeInterval(601)) == nil) // ends by itself
        ClipboardPrefs.pause(for: .infinity, d, now: now)
        #expect(ClipboardPrefs.pausedUntil(d, now: now.addingTimeInterval(1e7)) != nil)
        ClipboardPrefs.pause(for: nil, d)
        #expect(ClipboardPrefs.pausedUntil(d) == nil)
        #expect(ClipboardWatcher.shouldSkip(types: ["public.utf8-plain-text"], frontmostBundleId: "com.apple.Passwords"))
        #expect(ClipboardWatcher.shouldSkip(types: ["public.utf8-plain-text"], frontmostBundleId: "com.bitwarden.desktop"))
        #expect(ClipboardWatcher.shouldSkip(types: ["public.utf8-plain-text"], frontmostBundleId: "com.apple.keychainaccess"))
    }

    // MARK: Paste as, link titles (I-124)

    @Test func pasteAsFormats() {
        #expect(ClipPasteAs.markdownLink.apply("https://docs.example.test/a(b)", title: "The [Guide]") == "[The \\[Guide\\]](https://docs.example.test/a%28b%29)")
        #expect(ClipPasteAs.markdownLink.apply("https://www.example.test/x") == "[example.test](https://www.example.test/x)")
        #expect(ClipPasteAs.markdownLink.apply("not a link") == nil)
        #expect(ClipPasteAs.quoted.apply("one\n\ntwo") == "> one\n>\n> two")
        #expect(ClipPasteAs.slug.apply("  Héllo, Wörld! — 2026 ") == "hello-world-2026")
        #expect(ClipPasteAs.slug.apply("!!!") == nil)
        #expect(ClipPasteAs.jsonEscaped.apply("say \"hi\"\n\\path\t/x") == #"say \"hi\"\n\\path\t/x"#)
        #expect(ClipPasteAs.plain.apply("same") == "same")
        #expect(ClipPasteAs.available(for: .text).contains(.slug) && !ClipPasteAs.available(for: .text).contains(.markdownLink))
        #expect(ClipPasteAs.available(for: .image).isEmpty)
    }

    @Test func linkTitlesComeWithTheCopy() throws {
        #expect(ClipLinkTitle.fromHTML(#"<meta charset="utf-8"><a href="https://ex.test/p?a=1&amp;b=2">Synthetic &amp; <b>Page</b></a>"#,
                                       link: "https://ex.test/p?a=1&b=2") == "Synthetic & Page")
        #expect(ClipLinkTitle.fromHTML(#"<a href="https://other.test">x</a>"#, link: "https://ex.test") == nil)
        let pb = testPasteboard()
        defer { pb.releaseGlobally() }
        let w = ClipboardWatcher(pasteboard: pb, directory: scratchDir())
        w.frontmostApp = { (nil, "Safari") }
        w.policy = { ClipboardPolicy() }
        pb.clearContents()
        pb.declareTypes([.string, .init("public.url-name")], owner: nil)
        pb.setString("https://docs.example.test/iris", forType: .string)
        pb.setString("Iris Clipboard Guide", forType: .init("public.url-name"))
        w.check()
        let item = try #require(w.history.first)
        #expect(item.kind == .link && w.title(of: item.id) == "Iris Clipboard Guide")
        #expect(ClipSearch.visible(w, query: "clipboard guide", filter: .all, board: nil).count == 1)
    }

    // MARK: OCR (I-123)

    @Test func imagesAreReadAndSearchable() async throws {
        let pb = testPasteboard()
        defer { pb.releaseGlobally() }
        let w = ClipboardWatcher(pasteboard: pb, directory: scratchDir())
        w.policy = { ClipboardPolicy(enabled: true) } // history is opt-in at work
        w.frontmostApp = { (nil, "Preview") }
        w.ocr.enabled = { true }
        let img = NSImage(size: NSSize(width: 900, height: 240), flipped: false) { r in
            NSColor.white.setFill(); r.fill()
            ("INVOICE 4821 SYNTHETIC" as NSString).draw(at: NSPoint(x: 40, y: 90), withAttributes: [
                .font: NSFont.systemFont(ofSize: 64, weight: .bold), .foregroundColor: NSColor.black])
            return true
        }
        pb.clearContents()
        pb.writeObjects([img])
        w.check()
        let item = try #require(w.history.first)
        #expect(item.kind == .image)
        await w.ocr.idle()
        let text = try #require(w.recognizedText(of: item.id))
        #expect(text.uppercased().contains("4821"))
        #expect(ClipSearch.visible(w, query: "invoice 4821", filter: .images, board: nil).map(\.id) == [item.id])
        // Kept in the record: a relaunch doesn't read it again.
        let again = ClipboardWatcher(pasteboard: pb, directory: w.directory)
        again.policy = { ClipboardPolicy(enabled: true) } // history is opt-in at work
        #expect(again.recognizedText(of: item.id) == text)
    }

    @Test func ocrQueueRunsOneAtATimeAndCanBeOff() async {
        let ocr = ClipOCR()
        ocr.recognize = { url in url.lastPathComponent }
        var got: [String] = []
        ocr.onResult = { _, t in got.append(t) }
        ocr.enabled = { true }
        for n in ["a.png", "b.png", "c.png"] { ocr.enqueue(UUID(), URL(fileURLWithPath: "/tmp/\(n)")) }
        await ocr.idle()
        #expect(got == ["a.png", "b.png", "c.png"])
        ocr.enabled = { false }
        ocr.enqueue(UUID(), URL(fileURLWithPath: "/tmp/d.png"))
        #expect(ocr.pending == 0)
    }

    // MARK: B-130 / B-131: caps that settle, image de-duplication, a byte cap, orphans

    @Test func capsApplyOnlyOnceTheStepperSettles() {
        let d = ClipTrimDebounce()
        var later: [() -> Void] = []
        d.timer = { _, w in later.append(w) }
        var runs = 0
        for _ in 0..<5 { d.schedule { runs += 1 } } // 200 → 150 → … → 10 → back
        #expect(runs == 0 && d.isPending)
        later.forEach { $0() } // only the newest generation runs
        #expect(runs == 1 && !d.isPending)
        d.schedule { runs += 1 }
        d.flush()
        #expect(runs == 2)
    }

    @Test func sameImageIsOneClipAndOneFile() throws {
        let pb = testPasteboard()
        defer { pb.releaseGlobally() }
        let dir = scratchDir()
        let w = ClipboardWatcher(pasteboard: pb, directory: dir)
        w.policy = { ClipboardPolicy(enabled: true) } // history is opt-in at work
        w.frontmostApp = { (nil, "Preview") }
        w.ocr.enabled = { false }
        func copyImage(_ color: NSColor) {
            let img = NSImage(size: NSSize(width: 64, height: 64), flipped: false) { r in color.setFill(); r.fill(); return true }
            let png = NSBitmapImageRep(data: img.tiffRepresentation!)!.representation(using: .png, properties: [:])!
            pb.clearContents(); pb.setData(png, forType: .png); w.check()
        }
        copyImage(.systemRed)
        copyImage(.systemBlue)
        copyImage(.systemRed) // the same picture again: moves to the top
        #expect(w.history.count == 2)
        let images = dir.appendingPathComponent("images")
        #expect(try FileManager.default.contentsOfDirectory(atPath: images.path).count == 2)
        let top = try #require(w.history.first)
        #expect(FileManager.default.fileExists(atPath: try #require(w.imageURL(of: top.id)).path))
        // An orphan left by a crash goes at start.
        try Data([0]).write(to: images.appendingPathComponent("orphan.png"))
        w.removeOrphanFiles()
        #expect(try FileManager.default.contentsOfDirectory(atPath: images.path).count == 2)
    }

    @Test func byteCapDropsOldestUnpinnedFirst() {
        func clip(_ ago: TimeInterval, pinned: Bool = false) -> ClipItem {
            ClipItem(id: UUID(), kind: .image, preview: "Image", copiedAt: Date(timeIntervalSince1970: 1_000 - ago),
                     sourceApp: nil, pinnedAt: pinned ? .now : nil)
        }
        let h = [clip(1), clip(2, pinned: true), clip(3), clip(4)] // newest first
        let size: [UUID: Int64] = [h[0].id: 40, h[1].id: 100, h[2].id: 30, h[3].id: 30]
        #expect(ClipboardWatcher.overBudget(h, bytes: { size[$0] ?? 0 }, maxBytes: 200).isEmpty)
        #expect(ClipboardWatcher.overBudget(h, bytes: { size[$0] ?? 0 }, maxBytes: 175) == [h[3].id])
        #expect(ClipboardWatcher.overBudget(h, bytes: { size[$0] ?? 0 }, maxBytes: 160) == [h[3].id, h[2].id])
        // Never the pinned one, even when it alone is over.
        #expect(ClipboardWatcher.overBudget(h, bytes: { size[$0] ?? 0 }, maxBytes: 50) == [h[3].id, h[2].id, h[0].id])
    }

    // MARK: The manual list (I-127)

    @Test func manualListLayout() {
        #expect(ClipListLayout.contentHeight(0) == 0 && ClipListLayout.contentHeight(3) == 3 * 48 - 2)
        #expect(ClipListLayout.visibleRange(count: 200, scroll: 0, height: 300) == 0..<8)
        #expect(ClipListLayout.visibleRange(count: 200, scroll: 480, height: 300) == 9..<18)
        #expect(ClipListLayout.index(atY: 47, scroll: 0, count: 10) == nil) // the gap
        #expect(ClipListLayout.index(atY: 50, scroll: 96, count: 10) == 3)
        #expect(ClipListLayout.scroll(toShow: 10, current: 0, height: 300) == CGFloat(228)) // bottom 526 − 300 + 2
        #expect(ClipListLayout.scroll(toShow: 0, current: 200, height: 300) == 0)
        #expect(ClipListLayout.scroll(toShow: 3, current: 100, height: 300) == 100)
    }

    // MARK: Wings precedence (I-120 with I-39)

    @Test func stackWingsComeAfterMovingThingsBeforeMusic() {
        let stack = IrisServices.shared.clipboard.stack
        let was = (stack.collecting, stack.items)
        defer { stack.collecting = was.0; stack.replaceAll(was.1) }
        stack.collecting = false
        stack.replaceAll([])
        let moving = Wings.make(transferProgress: 0.5, transferCount: 1)
        #expect(ClipStackPill.wings(over: nil) == nil && ClipStackPill.wings(over: moving) == moving)
        stack.collecting = true
        stack.append(ClipStackItem(payload: .text("x"), kind: .text, preview: "x"))
        #expect(ClipStackPill.wings(over: moving) == moving)
        let w = ClipStackPill.wings(over: nil)
        #expect(w?.rightSource == .clipStack && w?.rightText == "1")
    }
}
