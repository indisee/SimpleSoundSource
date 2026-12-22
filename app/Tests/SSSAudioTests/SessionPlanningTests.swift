import Foundation
import Testing

@testable import SSSAudio
@testable import SSSCore

private let editor = SourceKey(ownerBundleID: "com.example.editor", detail: nil)
private let player = SourceKey(ownerBundleID: "com.example.player", detail: nil)
private let muted = TapPlan.tap(muted: true, destinationUID: nil)

private func source(
    _ id: UInt32, _ key: SourceKey = editor, detailLabel: String? = nil, playing: Bool = true
) -> AudioSource {
    AudioSource(
        id: id, pid: Int32(id) + 1000, key: key, ownerName: "Editor", ownerBundleURL: nil,
        detailLabel: detailLabel, isPlaying: playing
    )
}

private func desired(
    _ sources: [AudioSource], _ routes: [SourceKey: Route], outputs: Set<String> = []
) -> [UInt32: TapPlan] {
    desiredSessions(sources: sources, routeFor: { routes[$0] ?? .normal }, availableOutputUIDs: outputs)
}

@Test func normalRouteNeedsNoSession() {
    #expect(desired([source(1)], [:]).isEmpty)
}

@Test func everySourceOfAKeyGetsASessionPlayingOrNot() {
    let sources = [source(1), source(2, playing: false), source(3, player)]
    #expect(desired(sources, [editor: .off]) == [1: muted, 2: muted])
}

@Test func missingDestinationStopsTheSession() {
    let routes = [editor: Route.device(uid: "headphones")]
    let before = desired([source(1)], routes, outputs: ["headphones"])
    #expect(before == [1: .tap(muted: true, destinationUID: "headphones")])
    let after = desired([source(1)], routes, outputs: ["speakers"])
    #expect(after.isEmpty)
    #expect(SessionChanges(from: before, to: after) == SessionChanges(stop: [1]))
}

@Test func missingSourceStopsOnlyItsOwnSession() {
    let before = desired([source(1), source(2)], [editor: .off])
    let after = desired([source(2)], [editor: .off])
    #expect(SessionChanges(from: before, to: after) == SessionChanges(stop: [1]))
}

@Test func newSourceStartsASession() {
    #expect(SessionChanges(from: [1: muted], to: [1: muted, 2: muted]) == SessionChanges(start: [2]))
}

@Test func changedRouteReplacesTheSession() {
    let outputs: Set = [virtualDeviceUID]
    let before = desired([source(1)], [editor: .recordOnly], outputs: outputs)
    let after = desired([source(1)], [editor: .recordAndSpeakers], outputs: outputs)
    #expect(SessionChanges(from: before, to: after) == SessionChanges(replace: [1]))
}

@Test func unchangedStateChangesNothing() {
    let before = desired([source(1)], [editor: .off])
    let after = desired([source(1, playing: false)], [editor: .off], outputs: ["headphones"])
    #expect(SessionChanges(from: before, to: after) == SessionChanges())
}

@Test func savedNameNeverContainsThePID() {
    func row(_ source: AudioSource?) -> Row {
        Row(id: "row", key: editor, name: "Editor (1001)", source: source, route: .off, degraded: false, isRunning: true)
    }
    #expect(nameToSave(for: row(source(1)), savedName: "Old") == "Editor")
    #expect(nameToSave(for: row(source(1, detailLabel: "Demo")), savedName: nil) == "Editor — Demo")
    #expect(nameToSave(for: row(nil), savedName: "Old") == "Old")
}

@Test func afterARestartEverySessionStartsFromTheNewIDs() {
    // An old ID now belongs to another program; stopping everything first leaves nothing to compare with.
    let after = desired([source(1, player), source(2)], [editor: .off])
    #expect(SessionChanges(from: [:], to: after) == SessionChanges(start: [2]))
}

@Test func aTapNeedsTheProcessTheIDWasReadFor() {
    #expect(isExpectedProcess(1001, current: 1001))
    // The ID now belongs to another process, or to none.
    #expect(!isExpectedProcess(1001, current: 2002))
    #expect(!isExpectedProcess(1001, current: nil))
    #expect(!isExpectedProcess(nil, current: nil))
}

@Test func failuresAreReportedByTheKeyOfTheirSource() {
    let sources = [source(1), source(2), source(3, player)]
    #expect(errorsByKey(failures: [:], sources: sources).isEmpty)
    // A key has an error if any of its sources failed; a failure of no listed source is dropped.
    let failures: [UInt32: TapError] = [1: .coreAudio(5), 9: .permissionDenied]
    #expect(errorsByKey(failures: failures, sources: sources) == [editor: .coreAudio(5)])
}

@MainActor @Test func routersKeepTheirMonitorAndOutputsAlive() {
    let suite = "org.simplesoundsource.tests.\(UUID().uuidString)"
    let store = RouteStore(defaults: UserDefaults(suiteName: suite)!)

    func check<Router>(_ make: (ProcessMonitor, OutputDevices) -> Router) {
        weak var monitor: ProcessMonitor?
        weak var outputs: OutputDevices?
        var router: Router?
        do {
            let (newMonitor, newOutputs) = (ProcessMonitor(), OutputDevices())
            (monitor, outputs) = (newMonitor, newOutputs)
            router = make(newMonitor, newOutputs)
        }
        #expect(router != nil)
        #expect(monitor != nil)
        #expect(outputs != nil)
        router = nil
        #expect(monitor == nil)
        #expect(outputs == nil)
    }
    check { RoutingEngine(store: store, monitor: $0, outputs: $1) }
    check { ProcessRoute(pid: -1, route: .normal, monitor: $0, outputs: $1) }
}
