import Foundation
import SSSCore
import Testing

/// A fresh `UserDefaults` suite per test.
final class RouteStoreTests {
    let suiteName = "SSSCoreTests.\(UUID().uuidString)"
    let defaults: UserDefaults
    let store: RouteStore

    init() throws {
        defaults = try #require(UserDefaults(suiteName: suiteName))
        store = RouteStore(defaults: defaults)
    }

    deinit {
        defaults.removePersistentDomain(forName: suiteName)
    }

    @Test func storeRoundTripsByExactKey() {
        store.setRoute(.recordOnly, for: SourceKey(ownerBundleID: "x", detail: nil), name: "X")
        #expect(store.route(for: SourceKey(ownerBundleID: "x", detail: nil)) == .recordOnly)
        #expect(store.route(for: SourceKey(ownerBundleID: "x", detail: "helper")) == .normal)
        store.setRoute(.off, for: SourceKey(ownerBundleID: "u", detail: "/p/MyProject"), name: "Editor — MyProject")
        #expect(store.route(for: SourceKey(ownerBundleID: "u", detail: "/p/Other")) == .normal)
        #expect(RouteStore(defaults: defaults).route(for: SourceKey(ownerBundleID: "u", detail: "/p/MyProject")) == .off)
        store.setRoute(.normal, for: SourceKey(ownerBundleID: "x", detail: nil), name: "X")
        #expect(store.saved[SourceKey(ownerBundleID: "x", detail: nil)] == nil)
    }

    @Test func deviceRouteAndNameSurviveReload() {
        let key = SourceKey(ownerBundleID: "x", detail: nil)
        store.setRoute(.device(uid: "usb"), for: key, name: "X")
        let reloaded = RouteStore(defaults: defaults)
        #expect(reloaded.saved == [key: .device(uid: "usb")])
        #expect(reloaded.savedNames == [key: "X"])
    }

    @Test func removalIsPersisted() {
        let key = SourceKey(ownerBundleID: "x", detail: nil)
        store.setRoute(.off, for: key, name: "X")
        store.setRoute(.normal, for: key, name: "X")
        let reloaded = RouteStore(defaults: defaults)
        #expect(reloaded.saved.isEmpty)
        #expect(reloaded.savedNames.isEmpty)
    }

    @Test func anUndecodableEntryDoesNotDropTheOthers() {
        let json = #"""
            [{"key":{"ownerBundleID":"x"},"route":{"recordOnly":{}},"name":"X"},
             {"key":{"ownerBundleID":"y"},"route":{"holographic":{}},"name":"Y"}]
            """#
        defaults.set(Data(json.utf8), forKey: "routes")
        let loaded = RouteStore(defaults: defaults)
        #expect(loaded.saved == [SourceKey(ownerBundleID: "x", detail: nil): .recordOnly])
        loaded.setRoute(.off, for: SourceKey(ownerBundleID: "z", detail: nil), name: "Z")
        #expect(RouteStore(defaults: defaults).saved.count == 2)
    }

    @Test func corruptedDataGivesAnEmptyStore() {
        defaults.set(Data("not json".utf8), forKey: "routes")
        let broken = RouteStore(defaults: defaults)
        #expect(broken.saved.isEmpty)
        broken.setRoute(.off, for: SourceKey(ownerBundleID: "x", detail: nil), name: "X")
        #expect(RouteStore(defaults: defaults).saved.count == 1)
    }
}
