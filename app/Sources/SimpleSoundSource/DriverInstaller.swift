import Combine
import Foundation
import SSSAudio

enum DriverState: Equatable { case installed, notInstalled, outdated }

/// What the footer offers to do with the driver.
enum DriverAction: Equatable {
    case install, update, remove

    var title: String {
        switch self {
        case .install: "Install"
        case .update: "Update"
        case .remove: "Remove"
        }
    }
}

struct DriverScriptError: LocalizedError, Equatable {
    let message: String

    var errorDescription: String? { message }
}

private let driverName = "SimpleSoundSource.driver"
private let pluginFolder = "/Library/Audio/Plug-Ins/HAL/"
private let installedDriverURL = URL(filePath: pluginFolder + driverName)
private let stagedName = driverName + ".new"
private let removeCommand = "rm -rf '\(pluginFolder)\(driverName)' '\(pluginFolder)\(stagedName)'"
private let restartCommand = "killall coreaudiod"

/// `installed` is nil when there is no installed bundle, `embedded` when the app carries none.
func driverState(installed: String?, embedded: String?) -> DriverState {
    guard let installed else { return .notInstalled }
    guard let embedded else { return .installed }
    return installed == embedded ? .installed : .outdated
}

func driverAction(for state: DriverState, hasEmbeddedDriver: Bool) -> DriverAction? {
    switch state {
    case .installed: .remove
    case .notInstalled: hasEmbeddedDriver ? .install : nil
    case .outdated: hasEmbeddedDriver ? .update : nil
    }
}

/// The `CFBundleVersion` of a bundle: nil if there is no bundle, empty if it cannot be read.
/// Reads the file each time, because `Bundle` caches what it has read.
func bundleVersion(at bundle: URL) -> String? {
    guard FileManager.default.fileExists(atPath: bundle.path) else { return nil }
    let plist = NSDictionary(contentsOf: bundle.appending(path: "Contents/Info.plist"))
    return plist?["CFBundleVersion"] as? String ?? ""
}

/// The AppleScript expression for the install command. The embedded path goes in as a
/// string literal and reaches the shell through `quoted form of`; `pluginFolder` is put in
/// single quotes as it is, and is a parameter only for the tests.
/// The bundle is copied next to the installed one, which stays if the copy fails, and then
/// takes its place: copying over a signed bundle can break its signature.
func installCommandExpression(embeddedDriverPath path: String, pluginFolder: String = pluginFolder) -> String {
    let literal = path
        .replacingOccurrences(of: "\\", with: "\\\\")
        .replacingOccurrences(of: "\"", with: "\\\"")
    let target = "'\(pluginFolder)\(driverName)'"
    let staged = "'\(pluginFolder)\(stagedName)'"
    return "\"rm -rf \(staged) && cp -R \" & quoted form of \"\(literal)\""
        + " & \" \(staged) && rm -rf \(target) && mv \(staged) \(target) && \(restartCommand)\""
}

func installScript(embeddedDriverPath path: String) -> String {
    privilegedScript(installCommandExpression(embeddedDriverPath: path))
}

let uninstallScript = privilegedScript("\"\(removeCommand) && \(restartCommand)\"")

private func privilegedScript(_ commandExpression: String) -> String {
    "do shell script \(commandExpression) with administrator privileges"
}

/// The password prompt and the script stay on this queue, away from the main thread.
private let scriptQueue = DispatchQueue(label: "org.simplesoundsource.app.driver-script")

/// Runs an AppleScript off the main thread. Returns false if the user cancelled.
func runAppleScript(_ source: String) async throws -> Bool {
    try await withCheckedThrowingContinuation { continuation in
        scriptQueue.async {
            var error: NSDictionary?
            let script = NSAppleScript(source: source)
            script?.executeAndReturnError(&error)
            if script != nil, error == nil {
                continuation.resume(returning: true)
            } else if error?[NSAppleScript.errorNumber] as? Int == -128 {
                continuation.resume(returning: false)
            } else {
                let message = error?[NSAppleScript.errorMessage] as? String
                continuation.resume(throwing: DriverScriptError(message: message ?? "The script failed"))
            }
        }
    }
}

/// Installs and removes the driver bundle the app carries.
@MainActor final class DriverInstaller: ObservableObject {
    @Published private(set) var state = DriverState.notInstalled
    /// An install or removal is under way.
    @Published private(set) var isBusy = false
    /// Why the last install or removal failed.
    @Published private(set) var errorMessage: String?

    private let embeddedDriverURL: URL?
    private var deviceChanges: AnyCancellable?

    var hasEmbeddedDriver: Bool { Self.version(ofEmbedded: embeddedDriverURL) != nil }

    var action: DriverAction? { driverAction(for: state, hasEmbeddedDriver: hasEmbeddedDriver) }

    /// The device list changes when the audio server restarts, so it is also when to look again.
    init(outputs: OutputDevices) {
        embeddedDriverURL = Self.bundledDriverURL
        refresh()
        deviceChanges = outputs.$devices.sink { [weak self] _ in self?.refresh() }
    }

    /// The state on disk, for callers that need no updates.
    static func currentState() -> DriverState {
        driverState(
            installed: bundleVersion(at: installedDriverURL),
            embedded: version(ofEmbedded: bundledDriverURL))
    }

    /// Also used for update.
    func install() async throws {
        guard let embeddedDriverURL else { return }
        try await run(installScript(embeddedDriverPath: embeddedDriverURL.path))
    }

    func uninstall() async throws {
        try await run(uninstallScript)
    }

    private func run(_ script: String) async throws {
        guard !isBusy else { return }
        isBusy = true
        errorMessage = nil
        // Also after a failure: the command may have stopped half way.
        defer {
            isBusy = false
            refresh()
        }
        do {
            _ = try await runAppleScript(script)
        } catch {
            errorMessage = error.localizedDescription
            throw error
        }
    }

    private func refresh() {
        let current = driverState(
            installed: bundleVersion(at: installedDriverURL),
            embedded: Self.version(ofEmbedded: embeddedDriverURL))
        if current != state {
            state = current
        }
    }

    private static var bundledDriverURL: URL? {
        Bundle.main.resourceURL?.appendingPathComponent(driverName)
    }

    /// Nil when there is no usable embedded driver, as under `swift run`.
    private static func version(ofEmbedded url: URL?) -> String? {
        guard let version = url.flatMap(bundleVersion), !version.isEmpty else { return nil }
        return version
    }
}
