import AppKit
import Carbon.HIToolbox
import Foundation
import Testing
@testable import Iris

// ui3 (DECISIONS I-30…I-33). All data synthetic.

@MainActor
struct ClipboardPageTests {
    private func clip(_ kind: ClipItem.Kind, _ preview: String, ago: TimeInterval = 0, pinned: Date? = nil) -> ClipItem {
        ClipItem(id: UUID(), kind: kind, preview: preview, copiedAt: Date(timeIntervalSince1970: 1_000_000 - ago),
                 sourceApp: "Editor", pinnedAt: pinned)
    }

    // MARK: Transforms

    @Test func caseTrimAndCounts() {
        #expect(ClipTransform.upper.apply("hello World") == "HELLO WORLD")
        #expect(ClipTransform.lower.apply("Hello WORLD") == "hello world")
        #expect(ClipTransform.title.apply("the quick fox") == "The Quick Fox")
        #expect(ClipTransform.trim.apply("  two  \n lines \t\n\n") == "two\n lines")
        #expect(ClipTransform.trim.apply("clean") == nil) // changes nothing → not offered
        #expect(ClipTransform.upper.apply("ABC") == nil)
        let stats = ClipStats("one two\nthree")
        #expect(stats.words == 3 && stats.characters == 13 && stats.lines == 2)
        #expect(ClipStats("").lines == 0)
        #expect(ClipStats("a").summary == "1 word · 1 character · 1 line")
    }

    @Test func jsonPrettyAndMinify() throws {
        let pretty = try #require(ClipTransform.jsonPretty.apply(#"{"b":1,"a":[1,2],"url":"https://x.example.test/p"}"#))
        #expect(pretty.contains("\n") && pretty.contains(#""url" : "https://x.example.test/p""#))
        #expect(pretty.range(of: "\"a\"")!.lowerBound < pretty.range(of: "\"b\"")!.lowerBound) // sorted keys
        #expect(ClipTransform.jsonMinify.apply(pretty) == #"{"a":[1,2],"b":1,"url":"https://x.example.test/p"}"#)
        #expect(ClipTransform.jsonPretty.apply("{not json") == nil)
        #expect(ClipTransform.jsonPretty.apply("42") == nil) // only objects / arrays
        #expect(!ClipTransform.available(for: "plain words here").contains(.jsonPretty))
    }

    @Test func urlAndBase64() {
        #expect(ClipTransform.urlEncode.apply("a b&c=d/é") == "a%20b%26c%3Dd%2F%C3%A9")
        #expect(ClipTransform.urlDecode.apply("a%20b%26c") == "a b&c")
        #expect(ClipTransform.urlDecode.apply("no escapes") == nil)
        #expect(ClipTransform.base64Encode.apply("synthetic text") == "c3ludGhldGljIHRleHQ=")
        #expect(ClipTransform.base64Decode.apply("c3ludGhldGljIHRleHQ=") == "synthetic text")
        #expect(ClipTransform.base64Decode.apply("c3ludGhldGljIHRleHQ") == "synthetic text") // unpadded
        #expect(ClipTransform.base64Decode.apply("hello world") == nil)
        #expect(ClipTransform.base64Decode.apply("/wD/AP8A/wA=") == nil) // binary, not text
        let offered = ClipTransform.available(for: "c3ludGhldGljIHRleHQ=")
        #expect(offered.contains(.base64Decode) && offered.contains(.lower))
    }

    // MARK: Detection

    @Test func colorsCodeAndDomains() {
        let colors = ClipDetect.colors(in: "bg #1E90FF; fg #fff; border rgba(255, 0, 0, 0.5); id #1E90FF again; issue #12345")
        #expect(colors.map(\.hex) == ["#1E90FF", "#FFFFFF", "#FF0000"])
        #expect(colors[2].alpha == 0.5)
        #expect(ClipDetect.colors(in: "&#123; and a#fff").isEmpty)
        #expect(ClipDetect.colors(in: "#80FF0080").first?.alpha ?? 0 > 0.49)

        #expect(ClipDetect.looksLikeCode("func greet(_ name: String) -> String {\n    return \"Hi \\(name)\"\n}"))
        #expect(ClipDetect.looksLikeCode("import os\ndef main():\n    print(os.getcwd())"))
        #expect(ClipDetect.looksLikeCode("const x = items.filter(i => i.ok);\nexport default x;"))
        #expect(!ClipDetect.looksLikeCode("We met at three and talked about the plan for the week."))
        #expect(!ClipDetect.looksLikeCode("https://example.test/a?b=c&d=e"))

        #expect(ClipDetect.domain(of: "https://www.example.test/a/b") == "example.test")
        #expect(ClipDetect.domain(of: "not a link") == nil)
    }

    // MARK: Search, filters, order

    @Test func searchFiltersAndPinsFirst() {
        let a = clip(.text, "Synthetic grocery list", ago: 10)
        let b = clip(.link, "https://docs.example.test/guide", ago: 20)
        let c = clip(.text, "let total = values.reduce(0, +);\nreturn total;", ago: 30)
        let d = clip(.text, "palette #FF8800", ago: 40, pinned: Date(timeIntervalSince1970: 5))
        let e = clip(.image, "Image", ago: 50)
        let history = [a, b, c, d, e]
        let texts: [UUID: String] = [a.id: a.preview, b.id: b.preview, c.id: c.preview, d.id: d.preview]
        func visible(_ q: String, _ f: ClipFilter = .all) -> [UUID] {
            ClipSearch.visible(history, query: q, filter: f) { texts[$0] }.map(\.id)
        }
        #expect(visible("") == [d.id, a.id, b.id, c.id, e.id]) // pinned first
        #expect(visible("GROCERY") == [a.id])
        #expect(visible("docs guide") == [b.id])            // every word, any order
        #expect(visible("docs grocery").isEmpty)
        #expect(visible("editor").count == 5)                // the source app counts
        #expect(visible("image") == [e.id])                  // so does the kind
        #expect(visible("", .pinned) == [d.id])
        #expect(visible("", .links) == [b.id])
        #expect(visible("", .images) == [e.id])
        #expect(visible("", .code) == [c.id])
        #expect(visible("", .colors) == [d.id])
        #expect(visible("total", .code) == [c.id])
    }

    @Test func mergeJoinsOldestFirst() {
        let t0 = Date(timeIntervalSince1970: 100)
        #expect(ClipMerge.merged([(t0.addingTimeInterval(2), "third"), (t0, "first"), (t0.addingTimeInterval(1), "second")])
                == "first\nsecond\nthird")
        #expect(ClipMerge.merged([(t0, "only")]) == nil)
        #expect(ClipMerge.merged([(t0, ""), (t0, "x")]) == nil)
    }

    // MARK: The watcher: pins, limit, add, merge, delete + undo, rich text

    @Test func watcherPinsSurviveTheLimitAndClear() throws {
        let pb = testPasteboard()
        defer { pb.releaseGlobally() }
        let dir = scratchDir()
        let w = ClipboardWatcher(pasteboard: pb, directory: dir)
        w.policy = { ClipboardPolicy(enabled: true) } // history is opt-in at work
        w.frontmostApp = { ("com.example.editor", "Editor") }
        w.limit = 3
        func copy(_ s: String) { pb.clearContents(); pb.setString(s, forType: .string); w.check() }
        copy("synthetic one")
        let one = try #require(w.history.first)
        w.togglePinned([one.id])
        #expect(w.history.first { $0.id == one.id }?.isPinned == true)
        for i in 2...6 { copy("synthetic \(i)") }
        // 3 unpinned kept + the pin.
        #expect(w.history.count == 4 && w.history.contains { $0.id == one.id })
        #expect(ClipboardWatcher.overflow(w.history, limit: 2).count == 1)

        // Copying the pinned text again keeps the pin.
        copy("synthetic one")
        #expect(w.history.first?.isPinned == true && w.history.first?.preview == "synthetic one")

        w.clearUnpinned()
        #expect(w.history.count == 1 && w.history[0].isPinned)
        #expect(w.undoableCount == 3)
        w.undoRemove()
        #expect(w.history.count == 4)

        // Pins persist.
        let again = ClipboardWatcher(pasteboard: pb, directory: dir)
        again.policy = { ClipboardPolicy(enabled: true) } // history is opt-in at work
        #expect(again.history.filter(\.isPinned).count == 1)
        w.togglePinned(w.history.filter(\.isPinned).map(\.id))
        #expect(w.history.allSatisfy { !$0.isPinned })
    }

    @Test func watcherAddMergeDeleteUndo() throws {
        let pb = testPasteboard()
        defer { pb.releaseGlobally() }
        let w = ClipboardWatcher(pasteboard: pb, directory: scratchDir())
        w.policy = { ClipboardPolicy(enabled: true) } // history is opt-in at work
        w.frontmostApp = { ("com.example.editor", "Editor") }
        w.start()
        defer { w.stop() }
        func copy(_ s: String) { pb.clearContents(); pb.setString(s, forType: .string); w.check() }
        copy("alpha line")
        copy("beta line")
        let items = w.history
        let merged = try #require(ClipMerge.merged(items.map { ($0.copiedAt, w.text(of: $0.id) ?? "") }))
        let id = try #require(w.add(text: merged))
        #expect(w.history.first?.id == id && w.text(of: id) == "alpha line\nbeta line")
        #expect(pb.string(forType: .string) == "alpha line\nbeta line")
        w.check() // Iris's own copy: not captured again
        #expect(w.history.count == 3)
        #expect(w.add(text: merged) == id) // the same text again: the existing clip

        w.remove([id, items[0].id])
        #expect(w.history.count == 1 && w.undoableCount == 2)
        #expect(Set(w.undoRemove()) == [id, items[0].id])
        #expect(w.history.map(\.id) == [id] + items.map(\.id))
        #expect(w.text(of: id) != nil)
    }

    @Test func richTextCopiesBackUnlessPlain() throws {
        let pb = testPasteboard()
        defer { pb.releaseGlobally() }
        let w = ClipboardWatcher(pasteboard: pb, directory: scratchDir())
        w.policy = { ClipboardPolicy(enabled: true) } // history is opt-in at work
        w.frontmostApp = { ("com.example.editor", "Editor") }
        let rtf = try NSAttributedString(string: "bold synthetic").data(from: NSRange(location: 0, length: 14),
                                                                        documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf])
        pb.clearContents()
        pb.declareTypes([.rtf, .string], owner: nil)
        pb.setData(rtf, forType: .rtf)
        pb.setString("bold synthetic", forType: .string)
        w.check()
        let item = try #require(w.history.first)
        #expect(w.hasRichText(item.id))
        pb.clearContents()
        w.copyAgain(item.id)
        #expect(pb.data(forType: .rtf) != nil && pb.string(forType: .string) == "bold synthetic")
        w.copyAgain(item.id, plain: true)
        #expect(pb.data(forType: .rtf) == nil && pb.string(forType: .string) == "bold synthetic")
    }

    // MARK: Picture tiles

    @Test func pictureTilesAskForTheirFill() {
        #expect(ShelfThumbnail.isPicture(URL(fileURLWithPath: "/x/DSCF0001.RAF")))
        #expect(ShelfThumbnail.isPicture(URL(fileURLWithPath: "/x/IMG_1.HEIC")))
        #expect(ShelfThumbnail.isPicture(URL(fileURLWithPath: "/x/clip.mov")) && ShelfThumbnail.isMovie(URL(fileURLWithPath: "/x/clip.mov")))
        #expect(!ShelfThumbnail.isPicture(URL(fileURLWithPath: "/x/notes.pdf")))
        #expect(!ShelfThumbnail.isPicture(URL(fileURLWithPath: "/x/photos.jpg/", isDirectory: true)))
        // A 3:2 landscape: the short side must cover the 92 pt tile → a 138 pt box.
        #expect(ShelfThumbnail.requestSize(pixelSize: CGSize(width: 6000, height: 4000), isMovie: false) == CGSize(width: 138, height: 138))
        #expect(ShelfThumbnail.requestSize(pixelSize: CGSize(width: 1000, height: 1000), isMovie: false).width == 92)
        #expect(ShelfThumbnail.requestSize(pixelSize: nil, isMovie: true).width == 164)
        #expect(ShelfThumbnail.requestSize(pixelSize: CGSize(width: 10000, height: 500), isMovie: false).width == 368) // capped 4:1
    }

    // MARK: Quick Look keys

    @Test func quickLookHotKeysRegisterAndRelease() throws {
        let keys = HotKeys()
        let space = try #require(keys.register(keyCode: kVK_Space, modifiers: 0) {})
        let esc = keys.register(keyCode: kVK_Escape, modifiers: 0) {}
        #expect(keys.registeredCount == (esc == nil ? 1 : 2))
        keys.unregister(space)
        if let esc { keys.unregister(esc) }
        #expect(keys.registeredCount == 0)
        // Ids are unique across instances (one instance never swallows another's key).
        let other = HotKeys()
        let a = try #require(other.register(keyCode: kVK_ANSI_F, modifiers: cmdKey | optionKey | controlKey | shiftKey) {})
        let b = try #require(keys.register(keyCode: kVK_ANSI_G, modifiers: cmdKey | optionKey | controlKey | shiftKey) {})
        #expect(a != b)
        other.unregisterAll()
        keys.unregisterAll()
        #expect(other.registeredCount == 0 && keys.registeredCount == 0)
        // Nothing held while Quick Look is closed; ←/→ clamp like Finder.
        #expect(ShelfQuickLook.shared.heldKeys == 0)
        #expect(ShelfQuickLook.stepped(0, by: -1, count: 3) == 0 && ShelfQuickLook.stepped(1, by: 1, count: 3) == 2
                && ShelfQuickLook.stepped(2, by: 1, count: 3) == 2)
        #expect(ShelfQuickLook.level.rawValue == ShelfQuickLook.islandLevel.rawValue + 1)
    }
}
