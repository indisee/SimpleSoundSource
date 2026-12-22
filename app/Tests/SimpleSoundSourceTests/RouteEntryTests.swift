import SSSCore
import Testing

@testable import SimpleSoundSource

private let devices = [
    (uid: "speakers", name: "Speakers"),
    (uid: virtualDeviceUID, name: "SimpleSoundSource"),
    (uid: "headphones", name: "Headphones"),
]

@Test func fixedDestinationsComeFirstInOrder() {
    let entries = routeEntries(devices: [], current: .normal)
    #expect(entries.map(\.title) == ["System output", "Muted", "SimpleSoundSource"])
    #expect(entries.map(\.route) == [.normal, .off, .recordOnly])
}

@Test func realDevicesFollowWithoutTheVirtualOne() {
    let entries = routeEntries(devices: devices, current: .normal)
    #expect(entries.dropFirst(3).map(\.title) == ["Speakers", "Headphones"])
    #expect(entries.dropFirst(3).map(\.route) == [.device(uid: "speakers"), .device(uid: "headphones")])
}

@Test func absentDeviceRouteIsListedAsUnavailable() {
    let entries = routeEntries(devices: devices, current: .device(uid: "gone"))
    #expect(entries.count == 6)
    #expect(entries.last == RouteEntry(route: .device(uid: "gone"), title: "Unavailable device"))
}

@Test func presentDeviceRouteAddsNoEntry() {
    let entries = routeEntries(devices: devices, current: .device(uid: "speakers"))
    #expect(!entries.map(\.title).contains("Unavailable device"))
}

@Test func everyEntryIsFoundAgainByItsID() {
    let entries = routeEntries(devices: devices, current: .device(uid: "gone"))
    #expect(Set(entries.map(\.id)).count == entries.count)
    for entry in entries {
        #expect(entry.id == RouteEntry.id(for: entry.route))
        #expect(entries.first { $0.id == entry.id }?.route == entry.route)
    }
}

@Test func deviceUIDCannotCollideWithAFixedEntry() {
    #expect(RouteEntry.id(for: .device(uid: "off")) != RouteEntry.id(for: .off))
}

@Test func aRouteThatAlsoPlaysSelectsItsDestination() {
    let entries = routeEntries(devices: devices, current: .deviceAndSpeakers(uid: "speakers"))
    #expect(!entries.map(\.title).contains("Unavailable device"))
    #expect(RouteEntry.id(for: .deviceAndSpeakers(uid: "speakers")) == RouteEntry.id(for: .device(uid: "speakers")))
    #expect(RouteEntry.id(for: .recordAndSpeakers) == RouteEntry.id(for: .recordOnly))
}

@Test func alsoPlayingIsKeptOrDroppedWithTheDestination() {
    #expect(route(to: .recordOnly, alsoOnSystemOutput: true) == .recordAndSpeakers)
    #expect(route(to: .recordAndSpeakers, alsoOnSystemOutput: false) == .recordOnly)
    #expect(route(to: .device(uid: "a"), alsoOnSystemOutput: true) == .deviceAndSpeakers(uid: "a"))
    #expect(route(to: .deviceAndSpeakers(uid: "a"), alsoOnSystemOutput: false) == .device(uid: "a"))
    #expect(route(to: .normal, alsoOnSystemOutput: true) == .normal)
    #expect(route(to: .off, alsoOnSystemOutput: true) == .off)
}

@Test func onlyDeviceDestinationsCanAlsoPlay() {
    #expect(!canAlsoPlayOnSystemOutput(.normal))
    #expect(!canAlsoPlayOnSystemOutput(.off))
    #expect(canAlsoPlayOnSystemOutput(.recordOnly))
    #expect(canAlsoPlayOnSystemOutput(.device(uid: "a")))
    #expect(alsoPlaysOnSystemOutput(.deviceAndSpeakers(uid: "a")))
    #expect(!alsoPlaysOnSystemOutput(.device(uid: "a")))
}
