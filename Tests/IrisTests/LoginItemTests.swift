import Foundation
import Testing
@testable import Iris

/// First launch from /Applications registers the login item once; never again after that.
@MainActor
@Suite struct LoginItemTests {
    @Test func offeredOnceFromApplicationsOnly() {
        let suite = "iris-tests-\(UUID().uuidString)"
        let d = UserDefaults(suiteName: suite)!
        defer { TestDefaults.remove(suite) }
        let s = IrisSettings(defaults: d)
        var registered = 0
        s.offerLaunchAtLoginOnce(bundlePath: "/Users/x/host/app/Iris/.build/Iris.app") { registered += 1 }
        #expect(registered == 0 && !d.bool(forKey: IrisSettings.Key.didOfferLoginItem))
        s.offerLaunchAtLoginOnce(bundlePath: "/Applications/Iris.app") { registered += 1 }
        #expect(registered == 1 && d.bool(forKey: IrisSettings.Key.didOfferLoginItem))
        // Turned off later (or the register failed): not offered again, even after a relaunch.
        IrisSettings(defaults: d).offerLaunchAtLoginOnce(bundlePath: "/Applications/Iris.app") { registered += 1 }
        #expect(registered == 1)
    }
}
