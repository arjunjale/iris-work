import Foundation
import Testing
@testable import Iris

@Suite struct LinkScanTests {
    @Test func linksInText() {
        #expect(LinkScan.links(in: "see https://a.test/x and magnet:?xt=1 <http://b.test> https://a.test/x") ==
                ["https://a.test/x", "magnet:?xt=1", "http://b.test"])
    }
}

@MainActor
@Suite struct SettingsTests {
    @Test func defaults() {
        let suite = "iris-tests-\(UUID().uuidString)"
        let d = UserDefaults(suiteName: suite)!
        defer { TestDefaults.remove(suite) }
        let s = IrisSettings(defaults: d)
        #expect(s.hotEdgeEnabled && s.topEdgeStripEnabled)
        s.hotEdgeEnabled = false
        #expect(IrisSettings(defaults: d).hotEdgeEnabled == false)
    }

    /// Plan §6: the work edition starts with clipboard history OFF.
    @Test func clipboardHistoryIsOptIn() {
        let suite = "iris-tests-\(UUID().uuidString)"
        let d = UserDefaults(suiteName: suite)!
        defer { TestDefaults.remove(suite) }
        #expect(ClipboardPolicy.current(d).enabled == false)
    }

    @Test func coreHasNoBackend() {
        let core = IrisCore(settings: IrisSettings(defaults: UserDefaults(suiteName: "iris-tests-\(UUID().uuidString)")!),
                            persistence: InMemoryPersistence())
        #expect(core.capabilities == .workEdition)
    }
}

/// The persistence seam (Core/Persistence.swift): both implementations round-trip, and
/// OutcomeLog keeps its records through it.
@MainActor
@Suite struct PersistenceTests {
    struct Rec: Codable, Equatable { var name: String; var at: Date }

    @Test func jsonFilesRoundTripWithPrivateModes() throws {
        let dir = scratchDir().appendingPathComponent("store", isDirectory: true)
        let p = JSONFilePersistence(directory: dir)
        #expect(try p.load([Rec].self, key: "recs") == nil)
        let recs = [Rec(name: "a", at: Date(timeIntervalSince1970: 1_000_000))]
        try p.save(recs, key: "recs")
        #expect(try p.load([Rec].self, key: "recs") == recs)
        let file = try FileManager.default.attributesOfItem(atPath: p.url(for: "recs").path)
        let folder = try FileManager.default.attributesOfItem(atPath: dir.path)
        #expect((file[.posixPermissions] as? Int) == 0o600)
        #expect((folder[.posixPermissions] as? Int) == 0o700)
        try p.remove(key: "recs")
        #expect(try p.load([Rec].self, key: "recs") == nil)
    }

    @Test func inMemoryRoundTrips() throws {
        let p = InMemoryPersistence()
        try p.save(["x": 1], key: "k")
        #expect(try p.load([String: Int].self, key: "k") == ["x": 1])
        #expect(p.keys == ["k"])
    }

    @Test func outcomesGoThroughThePersistence() throws {
        let p = InMemoryPersistence()
        let log = OutcomeLog(persistence: p)
        log.record(Outcome(id: UUID(), key: "k1", kind: .convert, state: .done, title: "Converted a.heic", at: .now))
        let again = OutcomeLog(persistence: p)
        #expect(again.items.map(\.key) == ["k1"])
        #expect(p.keys == [OutcomeLog.storageKey])
    }
}
