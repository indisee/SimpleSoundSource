import SSSCore
import Testing

@Test func uniqueNamesStayPlainAndDuplicatesGetDetail() {
    let a = source(id: 1, pid: 7, owner: "com.google.Chrome", name: "Google Chrome", label: "Helper")
    let b = source(id: 2, pid: 8, owner: "editor", name: "Editor", detail: "/p/MyProject", label: "MyProject")
    let c = source(id: 3, pid: 9, owner: "editor", name: "Editor", detail: "/p/Other", label: "Other")
    let d = source(id: 4, pid: 10, owner: "foo", name: "Foo")
    let e = source(id: 5, pid: 11, owner: "foo", name: "Foo")
    let names = displayNames(for: [a, b, c, d, e])
    #expect(names[a.id] == "Google Chrome")
    #expect(names[b.id] == "Editor — MyProject")
    #expect(names[c.id] == "Editor — Other")
    #expect(names[d.id] == "Foo (10)")
    #expect(names[e.id] == "Foo (11)")
}

@Test func sharedNameAndLabelAlsoGetThePID() {
    let a = source(id: 1, pid: 20, owner: "editor", name: "Editor", label: "MyProject")
    let b = source(id: 2, pid: 21, owner: "editor", name: "Editor", label: "MyProject")
    let c = source(id: 3, pid: 22, owner: "editor", name: "Editor", label: "Other")
    let names = displayNames(for: [a, b, c])
    #expect(names[a.id] == "Editor — MyProject (20)")
    #expect(names[b.id] == "Editor — MyProject (21)")
    #expect(names[c.id] == "Editor — Other")
}

@Test func noSourcesGiveNoNames() {
    #expect(displayNames(for: []).isEmpty)
}

@Test func aSingleInstanceKeepsItsLabel() {
    let a = AudioSource(
        id: 1, pid: 7, key: SourceKey(ownerBundleID: "editor", detail: "/p/MyProject"), ownerName: "Editor",
        ownerBundleURL: nil, detailLabel: "MyProject", labelNamesInstance: true, isPlaying: true)
    #expect(displayNames(for: [a])[a.id] == "Editor — MyProject")
}
