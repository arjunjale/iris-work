import AppKit
import Foundation
import Testing
@testable import Iris

// Regression tests for the 2026-12-07 bug hunt (BUGS B-150…B-187, report
// reports/2026-12-07-bugfixes.md). Scratch folders, private defaults suites and fakes only.


// MARK: - Shelf (B-153, B-160, B-161, B-164, B-170)

@MainActor @Suite struct BugHuntShelfTests {
    func shelf() -> ShelfStore { let s = ShelfStore(directory: scratchDir()); s.makesThumbnails = false; return s }

    /// B-153: an owned file dropped back on the Shelf bumps its own item, never aliases it.
    @Test func ownedFileReAddedIsTheSameItem() throws {
        let s = shelf()
        let src = try write("iris-test-out.png", in: scratchDir())
        let owned = try #require(s.addOwnedFiles([src]).first)
        let path = try #require(owned.fileURL)
        let again = s.add(.files([path]))
        #expect(s.items.count == 1 && again.map(\.id) == [owned.id])
        // A file someone put inside another item's folder is a plain reference: removing it
        // never deletes the other item's file.
        let stray = path.deletingLastPathComponent().appendingPathComponent("iris-test-stray.txt")
        try Data("x".utf8).write(to: stray)
        let ref = try #require(s.add(.files([stray])).first)
        #expect(s.isOwned(owned) && !s.isOwned(ref))
        s.remove(ref.id)
        #expect(FileManager.default.fileExists(atPath: path.path) && FileManager.default.fileExists(atPath: stray.path))
    }

    /// B-164: same path → same file; a different name → different. (The case-sensitive branch
    /// needs a case-sensitive volume, which a unit test can't mount; it reads the volume key.)
    @Test func samePathRules() throws {
        let dir = scratchDir()
        let a = try write("iris-test-A.jpg", in: dir)
        let b = try write("iris-test-B.jpg", in: dir)
        #expect(ShelfStore.samePath(a, a))
        #expect(!ShelfStore.samePath(a, b))
        let caseSensitive = (try? dir.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey]))?.volumeSupportsCaseSensitiveNames == true
        let upper = dir.appendingPathComponent("IRIS-TEST-A.JPG")
        #expect(ShelfStore.samePath(a, upper) == !caseSensitive)
    }

    /// B-160: the availability check runs off the main thread and lands results afterwards.
    @Test func availabilityIsCheckedInTheBackground() async throws {
        let s = shelf()
        let dir = scratchDir()
        let gone = try write("iris-test-gone.txt", in: dir)
        let moved = try write("iris-test-moved.txt", in: dir)
        let items = s.add(.files([gone, moved]))
        try FileManager.default.removeItem(at: gone)
        let dest = dir.appendingPathComponent("iris-test-renamed.txt")
        try FileManager.default.moveItem(at: moved, to: dest)
        s.refreshAvailability()
        await s.availabilitySettled()
        let goneId = try #require(items.first { $0.title == "iris-test-gone.txt" }).id
        let movedId = try #require(items.first { $0.title == "iris-test-moved.txt" }).id
        #expect(s.missing == [goneId])
        #expect(s.item(movedId)?.fileURL?.lastPathComponent == "iris-test-renamed.txt")
    }

    /// B-161: the Keep stepper's value applies once it settles, once.
    @Test func capAppliesWhenSettled() async throws {
        var applied = 0
        let t = SettleTimer(delay: 0.15) { applied += 1 }
        for _ in 0..<5 { t.poke(); try await Task.sleep(for: .milliseconds(20)) }
        #expect(applied == 0)
        #expect(await waitUntil(2) { applied == 1 })
        try await Task.sleep(for: .milliseconds(250))
        #expect(applied == 1)
        t.poke(); t.flush()
        #expect(applied == 2)
    }

    /// B-161: pruning never removes a pinned item.
    @Test func pruneKeepsPinned() throws {
        let s = shelf()
        for i in 0..<5 { s.add(.text("iris-test \(i)")) }
        let pinned = s.items.last!.id
        s.setPinned(pinned, true)
        s.maxItems = 1
        s.prune()
        #expect(s.item(pinned) != nil)
    }

    /// B-170: a text item's Quick Look stand-in goes when the item does.
    @Test func quickLookStandInsAreRemoved() throws {
        let s = shelf()
        let item = try #require(s.add(.text("iris-test secret clip")).first)
        let url = try #require(ShelfQuickLook.previewURL(for: item, shelf: s))
        #expect(FileManager.default.fileExists(atPath: url.path))
        s.remove(item.id)
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }
}

// MARK: - Island, droplet, approvals (B-150, B-152)

@MainActor @Suite struct BugHuntIslandTests {
    /// B-152: a long job hands the droplet off: straight home, no done/error beat.
    @Test func handedOffGoesHome() {
        var f = InkFlow()
        _ = f.handle(.dragBegan(.file, home: .closed))
        _ = f.handle(.dropped(.file, download: false))
        _ = f.handle(.splatDone)
        #expect(f.stage == .busy)
        #expect(f.handle(.handedOff) == [.returnHome(.closed)] && f.stage == .idle)
        #expect(f.handle(.workDone(ok: true)) == [], "the late finish no longer drives the droplet")
    }

    /// B-152: the wait for an instant action is capped; quick work still returns its value.
    @Test func instantActionWaitIsCapped() async {
        let quick = Task { @MainActor in 42 }
        #expect(await IslandController.result(of: quick, within: 20) == 42)
        let slow = Task { @MainActor () -> Int in try? await Task.sleep(for: .seconds(60)); return 1 }
        let started = Date.now
        #expect(await IslandController.result(of: slow, within: 0.1) == nil)
        #expect(Date.now.timeIntervalSince(started) < 10, "capped, not the job's 60 s")
        slow.cancel()
    }

    /// B-152: handed-off work shows in the wings, below long Tools jobs.
    @Test func backgroundWorkInTheWings() {
        let bg = Wings.Background(symbol: "wand.and.stars")
        let w = Wings.make(transferProgress: nil, transferCount: 0, background: bg)
        #expect(w?.rightSource == .convert && w?.progress == nil && w?.leftText == "Working")
        let t = Wings.make(transferProgress: 0.5, transferCount: 1, background: bg)
        #expect(t?.progress == 0.5 && t?.leftText == nil)
        #expect(Wings.Background.merge([bg, bg])?.count == 2)
    }

}

// MARK: - Prefs, lifecycle, quit (B-155, B-156, B-175, B-182, B-184, B-185, B-186)

@MainActor @Suite struct BugHuntPrefsLifecycleTests {
    func suite() -> (UserDefaults, String) {
        let n = "iris-test-\(UUID().uuidString)"
        return (UserDefaults(suiteName: n)!, n)
    }

    /// B-155: Reset / Import reach QuietPrefs and Pause live, without writing anything back.
    @Test func quietPrefsAndPauseReload() {
        let (d, n) = suite()
        defer { TestDefaults.remove(n) }
        let q = QuietPrefs(defaults: d)
        q.hideFromRecordings = true
        q.quietWhenSharing = false
        IrisPrefs.resetAll(in: d, domain: n)
        q.reload()
        #expect(!q.hideFromRecordings && q.quietWhenSharing)
        #expect(IrisPrefs.storedKeys(d, domain: n).isEmpty, "a reset stays a reset")
        d.set(IslandDisplayMode.all.rawValue, forKey: QuietPrefs.Key.displayMode) // an import
        q.reload()
        #expect(q.displayMode == .all)

        let p = IrisPause(defaults: d)
        p.pause(.indefinitely)
        #expect(p.isPaused)
        IrisPrefs.resetAll(in: d, domain: n)
        p.reload()
        #expect(!p.isPaused)
        d.set(Date.now.addingTimeInterval(600), forKey: QuietPrefs.Key.pauseUntil)
        p.reload()
        #expect(p.isPaused)
        p.resume()
    }

    /// B-175: only undo entries that send something on commit delay the quit.
    @Test func onlyCommittingEntriesCount() {
        let u = UndoCenter()
        u.announce = { _ in }
        u.register("iris-test remove", scope: "shelf", undo: {})
        u.register("iris-test dismiss", scope: "inbox", commit: {}, undo: {})
        #expect(u.entries.filter(\.hasCommit).count == 1 && u.entries.count == 2)
        u.commitAll()
    }

    /// B-182: only what no notification announces needs the quiet poll; Permissions' poll rests.
    @Test func pollersRest() async {
        #expect(!QuietCenter.needsPolling([.paused]))
        #expect(QuietCenter.needsPolling([.paused, .sharing]))
        let os = FakePermissionOS()
        let p = Permissions(system: os.system)
        p.beginWatching()
        #expect(p.isPolling)
        p.suspendWatching()
        #expect(!p.isPolling && p.isWatching)
        p.resumeWatching()
        #expect(p.isPolling)
        p.endWatching()
        #expect(!p.isPolling)
    }

}



