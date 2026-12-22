import Foundation
import Testing

@testable import SimpleSoundSource

/// The AppleScript these tests run only builds strings or raises an error: nothing is
/// executed with privileges. The install command runs only against a temporary folder,
/// with the audio server restart cut off.
private func evaluate(_ expression: String) throws -> String {
    var error: NSDictionary?
    let script = try #require(NSAppleScript(source: "return \(expression)"))
    let result = script.executeAndReturnError(&error)
    #expect(error == nil)
    return try #require(result.stringValue)
}

/// What a shell makes of a word.
private func shellWord(_ word: String) throws -> String {
    let process = Process()
    let pipe = Pipe()
    process.executableURL = URL(filePath: "/bin/sh")
    process.arguments = ["-c", "printf %s \(word)"]
    process.standardOutput = pipe
    try process.run()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return String(decoding: data, as: UTF8.self)
}

private let installed = "/Library/Audio/Plug-Ins/HAL/SimpleSoundSource.driver"
private let commandStart = "rm -rf '\(installed).new' && cp -R "
private let commandEnd =
    " '\(installed).new' && rm -rf '\(installed)' && mv '\(installed).new' '\(installed)' && killall coreaudiod"

/// Runs the install command against `folder` in place of the system's plug-in folder,
/// without the restart, and returns the exit status.
private func runInstall(from embedded: URL, into folder: URL) throws -> Int32 {
    var command = try evaluate(
        installCommandExpression(embeddedDriverPath: embedded.path, pluginFolder: folder.path + "/"))
    let restart = " && killall coreaudiod"
    try #require(command.hasSuffix(restart))
    command.removeLast(restart.count)
    try #require(!command.contains("killall") && !command.contains("/Library/Audio"))

    let process = Process()
    process.executableURL = URL(filePath: "/bin/sh")
    process.arguments = ["-c", command]
    process.standardError = Pipe()
    try process.run()
    process.waitUntilExit()
    return process.terminationStatus
}

private func makeBundle(_ bundle: URL, version: String) throws {
    let contents = bundle.appending(path: "Contents")
    try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
    try PropertyListSerialization.data(fromPropertyList: ["CFBundleVersion": version], format: .xml, options: 0)
        .write(to: contents.appending(path: "Info.plist"))
}

@Test func stateComparesTheTwoVersions() {
    #expect(driverState(installed: nil, embedded: "2") == .notInstalled)
    #expect(driverState(installed: "2", embedded: "2") == .installed)
    #expect(driverState(installed: "1", embedded: "2") == .outdated)
    #expect(driverState(installed: "3", embedded: "2") == .outdated)
    // The installed bundle is there, but its version cannot be read.
    #expect(driverState(installed: "", embedded: "2") == .outdated)
}

@Test func withoutAnEmbeddedDriverOnlyPresenceCounts() {
    #expect(driverState(installed: nil, embedded: nil) == .notInstalled)
    #expect(driverState(installed: "1", embedded: nil) == .installed)
    #expect(driverState(installed: "", embedded: nil) == .installed)
}

@Test func installAndUpdateNeedAnEmbeddedDriver() {
    #expect(driverAction(for: .installed, hasEmbeddedDriver: true) == .remove)
    #expect(driverAction(for: .notInstalled, hasEmbeddedDriver: true) == .install)
    #expect(driverAction(for: .outdated, hasEmbeddedDriver: true) == .update)
    #expect(driverAction(for: .installed, hasEmbeddedDriver: false) == .remove)
    #expect(driverAction(for: .notInstalled, hasEmbeddedDriver: false) == nil)
    #expect(driverAction(for: .outdated, hasEmbeddedDriver: false) == nil)
}

@Test func versionIsReadFromTheBundle() throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let bundle = folder.appending(path: "Test.driver")
    #expect(bundleVersion(at: bundle) == nil)

    let contents = bundle.appending(path: "Contents")
    try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
    #expect(bundleVersion(at: bundle) == "")

    let plist = contents.appending(path: "Info.plist")
    try Data("not a property list {".utf8).write(to: plist)
    #expect(bundleVersion(at: bundle) == "")

    try PropertyListSerialization.data(fromPropertyList: ["CFBundleVersion": "7"], format: .xml, options: 0)
        .write(to: plist)
    #expect(bundleVersion(at: bundle) == "7")
}

@Test func installScriptRunsTheCommandAsAdministrator() {
    let path = "/tmp/a \"b\"/SimpleSoundSource.driver"
    #expect(
        installScript(embeddedDriverPath: path)
            == "do shell script \(installCommandExpression(embeddedDriverPath: path)) with administrator privileges")
    #expect(installScript(embeddedDriverPath: path).contains(#"quoted form of "/tmp/a \"b\"/"#))
}

@Test func uninstallScriptIsFixed() {
    #expect(
        uninstallScript
            == #"do shell script "rm -rf '/Library/Audio/Plug-Ins/HAL/SimpleSoundSource.driver' '/Library/Audio/Plug-Ins/HAL/SimpleSoundSource.driver.new' && killall coreaudiod" with administrator privileges"#
    )
}

/// NSAppleScript fails when two scripts run at once, so the tests that run one take turns.
@Suite(.serialized) struct DriverScriptTests {
    @Test(arguments: [
        "/Applications/Simple.app/Contents/Resources/SimpleSoundSource.driver",
        "/tmp/with space/SimpleSoundSource.driver",
        "/tmp/it's/SimpleSoundSource.driver",
        "/tmp/say \"hi\"/SimpleSoundSource.driver",
        "/tmp/back\\slash \\\" $HOME `id`/SimpleSoundSource.driver",
    ])
    func installCommandHandsTheShellTheExactPath(path: String) throws {
        let command = try evaluate(installCommandExpression(embeddedDriverPath: path))
        #expect(command.hasPrefix(commandStart))
        #expect(command.hasSuffix(commandEnd))
        let word = String(command.dropFirst(commandStart.count).dropLast(commandEnd.count))
        #expect(try shellWord(word) == path)
    }

    @Test(arguments: [false, true])
    func installReplacesTheDriver(hasLeftover: Bool) throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let embedded = root.appending(path: "app/SimpleSoundSource.driver")
        let folder = root.appending(path: "HAL")
        let target = folder.appending(path: "SimpleSoundSource.driver")
        try makeBundle(embedded, version: "2")
        try makeBundle(target, version: "1")
        if hasLeftover {
            try makeBundle(folder.appending(path: "SimpleSoundSource.driver.new"), version: "0")
        }

        #expect(try runInstall(from: embedded, into: folder) == 0)
        #expect(bundleVersion(at: target) == "2")
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["SimpleSoundSource.driver"])
        #expect(try FileManager.default.contentsOfDirectory(atPath: target.path) == ["Contents"])
    }

    @Test func failedCopyKeepsTheInstalledDriver() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appending(path: "HAL")
        let target = folder.appending(path: "SimpleSoundSource.driver")
        try makeBundle(target, version: "1")

        #expect(try runInstall(from: root.appending(path: "missing.driver"), into: folder) != 0)
        #expect(bundleVersion(at: target) == "1")
    }

    @Test func cancelledPasswordPromptIsNotAnError() async throws {
        #expect(try await runAppleScript("error number -128") == false)
        #expect(try await runAppleScript("return 1") == true)
    }

    @Test func otherScriptFailuresAreReported() async {
        await #expect(throws: DriverScriptError(message: "boom")) {
            try await runAppleScript(#"error "boom" number 5"#)
        }
    }
}
