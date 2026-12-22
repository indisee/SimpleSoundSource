import Foundation
import SSSCore
import Testing

@testable import SSSAudio

private func procargs(count: Int32, path: String, padding: Int, strings: [String]) -> [UInt8] {
    var buffer = withUnsafeBytes(of: count) { Array($0) }
    buffer += Array(path.utf8) + [UInt8](repeating: 0, count: 1 + padding)
    for string in strings { buffer += Array(string.utf8) + [0] }
    return buffer
}

@Test func argumentsStopBeforeTheEnvironment() {
    let buffer = procargs(count: 3, path: "/bin/ed", padding: 5, strings: ["ed", "-project", "/p/My Project", "HOME=/h"])
    #expect(parseProcessArguments(buffer) == ["ed", "-project", "/p/My Project"])
}

@Test func emptyArgumentIsKept() {
    let buffer = procargs(count: 3, path: "/bin/ed", padding: 0, strings: ["ed", "", "x"])
    #expect(parseProcessArguments(buffer) == ["ed", "", "x"])
}

@Test func truncatedBuffersGiveNothing() {
    #expect(parseProcessArguments([]) == nil)
    #expect(parseProcessArguments([1, 0]) == nil)
    #expect(parseProcessArguments(procargs(count: 2, path: "/bin/ed", padding: 0, strings: ["ed"])) == nil)
    #expect(parseProcessArguments(Array(procargs(count: 1, path: "/bin/ed", padding: 0, strings: ["ed"]).dropLast())) == nil)
    #expect(parseProcessArguments(procargs(count: -1, path: "/bin/ed", padding: 0, strings: [])) == nil)
}

@Test func argumentsOfThisProcessCanBeRead() {
    #expect(processArguments(pid: getpid()) == CommandLine.arguments)
}

@Test func outermostApplicationIsFound() {
    let nested = "/Applications/Some Browser.app/Contents/Frameworks/Helper.app/Contents/MacOS/Helper"
    #expect(outermostApplicationPath(in: nested) == "/Applications/Some Browser.app")
    #expect(outermostApplicationPath(in: "/Applications/Player.APP/Contents/MacOS/Player") == "/Applications/Player.APP")
    #expect(outermostApplicationPath(in: "/usr/bin/afplay") == nil)
    #expect(outermostApplicationPath(in: "/opt/.app/tool") == nil)
    #expect(outermostApplicationPath(in: "/opt/my.apps/tool") == nil)
}

@Test func instanceIdentityPrefersARuleThenTheHelper() {
    let rules = [InstanceLabelRule(bundleIDPrefix: "com.example.editor", argument: "-project")]
    func identity(
        _ process: String?, _ owner: String, _ arguments: [String] = [], isOwner: Bool = false
    ) -> [String?] {
        let result = instanceIdentity(
            processBundleID: process, ownerBundleID: owner, processName: "Helper",
            executableName: "tool", isOwnerProcess: isOwner, arguments: arguments, rules: rules
        )
        return [result.detail, result.label]
    }
    let project = ["ed", "-project", "/p/MyProject"]
    #expect(identity("com.example.editor", "com.example.editor", project) == ["/p/MyProject", "MyProject"])
    #expect(identity("com.example.editor", "com.example.launcher", project) == ["/p/MyProject", "MyProject"])
    #expect(identity("com.example.browser.helper", "com.example.browser") == ["com.example.browser.helper", "Helper"])
    #expect(identity("com.example.browser", "com.example.browser") == [nil, nil])
    #expect(identity(nil, "com.example.terminal") == ["tool", "tool"])
    #expect(identity(nil, "com.example.player", isOwner: true) == [nil, nil])
    #expect(identity(nil, "com.example.editor", project) == ["/p/MyProject", "MyProject"])
}

@Test func aProgramStartedFromAnotherOneIsStillItself() {
    #expect(preferredOwner(own: "Editor", responsible: "Terminal") == "Editor")
}

@Test func aProcessOutsideAnyApplicationBelongsToTheResponsibleOne() {
    #expect(preferredOwner(own: nil, responsible: "Browser") == "Browser")
    #expect(preferredOwner(own: nil as String?, responsible: nil) == nil)
}
