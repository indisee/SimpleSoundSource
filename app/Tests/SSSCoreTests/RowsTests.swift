import SSSCore
import Testing

@Test func rowsIncludePlayingSourcesAndSavedSilentOnes() {
    let p = source(id: 1, pid: 30, owner: "com.example.browser", name: "Browser")
    let q = source(id: 2, pid: 31, owner: "com.example.quiet", name: "Quiet", playing: false)
    let k = SourceKey(ownerBundleID: "com.example.editor", detail: "/p/MyProject")
    let rows = visibleRows(sources: [p, q], saved: [k: .off], savedNames: [k: "Editor — MyProject"], availableOutputUIDs: [])
    #expect(rows.map(\.name) == ["Browser", "Editor — MyProject"])
    #expect(rows[1].source == nil && rows[1].route == .off)
}

@Test func silentSourceWithSavedRouteIsListedOnce() {
    let q = source(id: 2, pid: 31, owner: "x", name: "X", playing: false)
    let rows = visibleRows(sources: [q], saved: [q.key: .recordOnly], savedNames: [q.key: "X"], availableOutputUIDs: [])
    #expect(rows.count == 1)
    #expect(rows[0].source == nil)
    #expect(rows[0].route == .recordOnly)
    #expect(rows[0].degraded)
}

@Test func ownerKeyDoesNotApplyToSourcesWithADetail() {
    let q = source(id: 2, pid: 31, owner: "x", name: "X", detail: "helper")
    let owner = SourceKey(ownerBundleID: "x", detail: nil)
    let rows = visibleRows(sources: [q], saved: [owner: .off], savedNames: [owner: "X"], availableOutputUIDs: [])
    #expect(Set(rows.map(\.key)) == [owner, q.key])
    #expect(rows.count == 2)
    #expect(rows.first { $0.key == q.key }?.route == .normal)
    #expect(rows.first { $0.key == owner }?.source == nil)
}

@Test func savedRowMayShareItsNameWithALiveRow() {
    let p = source(id: 1, pid: 30, owner: "editor", name: "Editor", detail: "/a/MyProject", label: "MyProject")
    let k = SourceKey(ownerBundleID: "editor", detail: "/b/MyProject")
    let rows = visibleRows(sources: [p], saved: [k: .off], savedNames: [k: "Editor"], availableOutputUIDs: [])
    #expect(rows.map(\.name) == ["Editor", "Editor"])
    #expect(Set(rows.map(\.id)).count == 2)
}

@Test func liveRowIDsFollowTheProcessAndSavedRowIDsTheKey() {
    let a = source(id: 1, pid: 30, owner: "foo", name: "Foo")
    let b = source(id: 2, pid: 31, owner: "foo", name: "Foo")
    let k = SourceKey(ownerBundleID: "bar", detail: nil)
    let rows = visibleRows(sources: [a, b], saved: [k: .off], savedNames: [k: "Bar"], availableOutputUIDs: [])
    let again = visibleRows(sources: [b, a], saved: [k: .off], savedNames: [k: "Bar"], availableOutputUIDs: [])
    #expect(rows == again)
    #expect(Set(rows.map(\.id)).count == 3)
}

@Test func rowsAreSortedByNameIgnoringCaseAndHiddenSourcesDoNotAffectNames() {
    let b = source(id: 1, pid: 30, owner: "b", name: "beta")
    let a = source(id: 2, pid: 31, owner: "a", name: "Alpha")
    let c = source(id: 3, pid: 32, owner: "c", name: "Gamma")
    let hidden = source(id: 4, pid: 33, owner: "c", name: "Gamma", playing: false)
    let rows = visibleRows(sources: [c, b, hidden, a], saved: [:], savedNames: [:], availableOutputUIDs: [])
    #expect(rows.map(\.name) == ["Alpha", "beta", "Gamma"])
}

private func processesOfOneInstance(playing: [Bool]) -> [AudioSource] {
    playing.enumerated().map { index, isPlaying in
        source(
            id: UInt32(index + 1), pid: Int32(30 + index), owner: "editor", name: "Editor",
            detail: "/p/MyProject", label: "MyProject", playing: isPlaying
        )
    }
}

private func rowsWithSavedOff(_ sources: [AudioSource]) -> [Row] {
    let key = SourceKey(ownerBundleID: "editor", detail: "/p/MyProject")
    return visibleRows(
        sources: sources, saved: [key: .off], savedNames: [key: "Editor — MyProject"], availableOutputUIDs: []
    )
}

@Test func onlyThePlayingProcessOfASavedKeyIsListed() {
    let sources = processesOfOneInstance(playing: [false, true, false])
    let rows = rowsWithSavedOff(sources)
    #expect(rows.count == 1)
    #expect(rows.first?.source == sources[1])
    #expect(rows.first?.route == .off)
}

@Test func silentProcessesOfASavedKeyShareOneRow() {
    let rows = rowsWithSavedOff(processesOfOneInstance(playing: [false, false, false]))
    #expect(rows.count == 1)
    #expect(rows.first?.source == nil)
    #expect(rows.first?.name == "Editor — MyProject")
    #expect(rows.first?.route == .off)
}

@Test func playingProcessesOfASavedKeyAreToldApartByPID() {
    let rows = rowsWithSavedOff(processesOfOneInstance(playing: [true, false, true]))
    #expect(rows.map(\.name) == ["Editor — MyProject (30)", "Editor — MyProject (32)"])
    #expect(rows.allSatisfy { $0.route == .off })
}

@Test func nothingToShowGivesNoRows() {
    #expect(visibleRows(sources: [], saved: [:], savedNames: [:], availableOutputUIDs: []).isEmpty)
}

@Test func aSavedRouteIsRunningOnlyWhileItsProgramIs() {
    let key = SourceKey(ownerBundleID: "editor", detail: nil)
    let silent = AudioSource(
        id: 1, pid: 1, key: key, ownerName: "Editor", ownerBundleURL: nil, detailLabel: nil, isPlaying: false)
    let running = visibleRows(sources: [silent], saved: [key: .off], savedNames: [:], availableOutputUIDs: [])
    let closed = visibleRows(sources: [], saved: [key: .off], savedNames: [:], availableOutputUIDs: [])
    #expect(running.map(\.isRunning) == [true])
    #expect(closed.map(\.isRunning) == [false])
}
