import Foundation
import Testing
@testable import Iris

/// The fixes from programs/iris/SECURITY.md (S-A…), one test each.
@MainActor
@Suite struct SecurityTests {
    // S-A1: the control notification only runs privileged commands with this launch's token.
    @Test func controlGateSplitsOpenFromPrivileged() throws {
        let dir = scratchDir()
        let gate = IrisControl.Gate(tokenURL: dir.appendingPathComponent("Iris/control.token"))
        for open in ["open", "close", "island-page", "ink-open", "ink-drop", "ql-state"] {
            #expect(gate.allows(open, token: nil))
        }
        for privileged in ["demo-on", "demo-off", "drop", "tools-run", "tools-files", "ql-open", "test-cleanup",
                           "island-clip-act", "island-clip-select", "island-undo", "island-download",
                           "ink-mod", "ink-instant-drop", "something-new"] {
            #expect(!gate.allows(privileged, token: nil), "\(privileged) ran without a token")
            #expect(!gate.allows(privileged, token: "wrong"))
            #expect(!gate.allows(privileged, token: String(gate.token.dropLast())))
            #expect(gate.allows(privileged, token: gate.token))
        }
        #expect(gate.token.count == 64)
        #expect(IrisControl.Gate(tokenURL: gate.tokenURL).token != gate.token)
    }

    @Test func controlTokenFileIsPrivate() throws {
        let dir = scratchDir().appendingPathComponent("Iris")
        let gate = IrisControl.Gate(tokenURL: dir.appendingPathComponent("control.token"))
        try gate.publish()
        try gate.publish() // replaces
        let fm = FileManager.default
        #expect(try String(contentsOf: gate.tokenURL, encoding: .utf8) == gate.token)
        #expect((try fm.attributesOfItem(atPath: gate.tokenURL.path)[.posixPermissions] as? Int) == 0o600)
        #expect((try fm.attributesOfItem(atPath: dir.path)[.posixPermissions] as? Int) == 0o700)
        #expect(try fm.contentsOfDirectory(atPath: dir.path) == ["control.token"]) // no temp files left
    }

    // S-A1: a symlink named iris-test-* is not a synthetic input.
    @Test func syntheticInputsAreRealTestFiles() throws {
        let dir = scratchDir()
        let real = try write("iris-test-real.txt", in: dir)
        let secret = try write("secret.txt", in: dir)
        let link = dir.appendingPathComponent("iris-test-link.txt")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: secret)
        #expect(TestHooks.isSynthetic(real))
        #expect(!TestHooks.isSynthetic(link))
        #expect(!TestHooks.isSynthetic(secret))
    }

    // S-A2: file names that look like zip options stay files. Before the fix, selecting
    // "-T", "-TT=python3" and "__main__.py" and zipping them ran the archive with python3
    // (zip's test command), i.e. ran __main__.py.
    @Test func zipTreatsDashNamesAsFiles() async throws {
        #expect(ToolNames.operand("-TT=x") == "./-TT=x")
        #expect(ToolNames.operand("photo.jpg") == "photo.jpg")
        let dir = scratchDir()
        let marker = dir.appendingPathComponent("pwned")
        let a = try write("-T", in: dir, text: "a")
        let b = try write("-TT=python3", in: dir, text: "b")
        let c = try write("__main__.py", in: dir, text: "open(\"\(marker.path)\", \"w\").write(\"x\")\n")
        let p = try await callTool(FileTools.zip, [a, b, c], ["mode": "one", "name": "iris-test-dash"])
        #expect(!FileManager.default.fileExists(atPath: marker.path))
        let zip = try #require(p.files.first?.url)
        let listing = try await ProcessRunner.run(URL(fileURLWithPath: "/usr/bin/zipinfo"), ["-1", zip.path]).stdout
        #expect(Set(listing.split(separator: "\n").map(String.init)) == ["-T", "-TT=python3", "__main__.py"])
    }

    // S-A3: ffmpeg never overwrites and reads local inputs only.
    @Test func ffmpegArgumentsAreHardened() {
        let args = ToolSupport.ffmpegArguments(["-ss", "1", "-i", "/a.mp4", "-i", "/b.srt", "-c", "copy", "/out.mp4"])
        #expect(args.contains("-n") && !args.contains("-y"))
        #expect(args.last == "/out.mp4")
        let inputs = args.indices.filter { args[$0] == "-i" }
        #expect(inputs.count == 2)
        for i in inputs { #expect(Array(args[(i - 2)..<i]) == ["-protocol_whitelist", "file,pipe"]) }
    }

    @Test func ffmpegRefusesNetworkPlaylists() async throws {
        guard ToolBin.find("ffmpeg") != nil else { return }
        let dir = scratchDir()
        let list = try write("iris-test-list.m3u8", in: dir,
                             text: "#EXTM3U\n#EXT-X-TARGETDURATION:1\n#EXTINF:1,\nhttp://127.0.0.1:9/seg.ts\n#EXT-X-ENDLIST\n")
        let out = dir.appendingPathComponent("iris-test-out.mp4")
        await #expect(throws: (any Error).self) {
            try await ToolSupport.ffmpeg(["-i", list.path, "-c", "copy", out.path], duration: nil, progress: { _ in })
        }
        // An existing output is never replaced (`-n`: ffmpeg leaves it and exits).
        let existing = try write("iris-test-existing.wav", in: dir, text: "keep")
        let tone = try ToolFixtures.wav(in: dir)
        try? await ToolSupport.ffmpeg(["-i", tone.path, existing.path], duration: nil, progress: { _ in })
        #expect(try String(contentsOf: existing, encoding: .utf8) == "keep")
    }

    // S-A4: ImageMagick refuses script coders, even behind an image extension.
    @Test func magickPolicyBlocksScriptCoders() async throws {
        guard ToolBin.find("magick") != nil else { return }
        let dir = scratchDir()
        let mvg = try write("iris-test-disguised.png", in: dir,
                            text: "push graphic-context\nviewbox 0 0 10 10\nimage over 0,0 0,0 'text:/etc/hosts'\npop graphic-context\n")
        let out = dir.appendingPathComponent("iris-test-out.png")
        await #expect(throws: (any Error).self) { try await ToolBin.run("magick", ["mvg:" + mvg.path, out.path]) }
        await #expect(throws: (any Error).self) { try await ToolBin.run("magick", ["text:/etc/hosts", out.path]) }
        #expect(!FileManager.default.fileExists(atPath: out.path))
        // Ordinary images still work.
        let png = try ToolFixtures.image(in: dir)
        try await ToolBin.run("magick", [png.path, "-resize", "50%", out.path])
        #expect(FileManager.default.fileExists(atPath: out.path))
        #expect(ToolBin.environment(for: "magick")["MAGICK_CONFIGURE_PATH"] != nil)
        #expect(ToolBin.environment(for: "ffmpeg").isEmpty)
    }

    // S-A8: the debug log is private and bounded.
    @Test func debugLogIsPrivateAndRotates() throws {
        let file = scratchDir().appendingPathComponent("iris-test.log")
        try Data("old\n".utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
        DebugLog.append("one\n", to: file, limit: 64)
        #expect((try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int) == 0o600)
        #expect(try String(contentsOf: file, encoding: .utf8) == "old\none\n")
        DebugLog.append(String(repeating: "x", count: 80) + "\n", to: file, limit: 64)
        DebugLog.append("after\n", to: file, limit: 64)
        #expect(try String(contentsOf: file, encoding: .utf8) == "after\n")
        #expect(FileManager.default.fileExists(atPath: file.path + ".1"))
    }

    @Test func testsNeverWriteTheOwnersLog() {
        #expect(DebugLog.isTesting)
        #expect(!DebugLog.url.path.contains("/Library/Logs/"))
        #expect(DebugLog.maxBytes == 5 << 20)
    }

    // S-A10: a huge ".webloc" isn't read into memory.
    @Test func weblocIsSizeCapped() throws {
        let dir = scratchDir()
        let small = dir.appendingPathComponent("iris-test.webloc")
        try PropertyListSerialization.data(fromPropertyList: ["URL": "https://example.test/a"], format: .xml, options: 0).write(to: small)
        #expect(DropClassifier.weblocURL(small) == "https://example.test/a")
        let big = dir.appendingPathComponent("iris-test-big.webloc")
        FileManager.default.createFile(atPath: big.path, contents: nil)
        let h = try FileHandle(forWritingTo: big); try h.truncate(atOffset: 2 << 20); try h.close()
        #expect(DropClassifier.weblocURL(big) == nil)
    }
}

/// S-A7: watched folders never act through a symlink.
@MainActor @Suite(.serialized) struct AutomationSymlinkTests {
    @Test func symlinksAreIgnored() async throws {
        let dir = scratchDir()
        let outside = scratchDir()
        let target = try ToolFixtures.image("iris-test-private.png", in: outside)
        let (e, rec) = testAutomation()
        e.start()
        defer { e.stop() }
        e.add(pngRule(dir))
        try FileManager.default.createSymbolicLink(at: dir.appendingPathComponent("iris-test-link.png"), withDestinationURL: target)
        _ = try ToolFixtures.image("iris-test-real.png", in: dir)
        #expect(await eventually { rec.calls.count == 1 })
        try await Task.sleep(for: .seconds(1.0))
        #expect(rec.calls.count == 1)
        #expect(rec.calls.first?.file.lastPathComponent == "iris-test-real.png")
        #expect(FileFacts.isSymlink(dir.appendingPathComponent("iris-test-link.png").path))
    }
}
