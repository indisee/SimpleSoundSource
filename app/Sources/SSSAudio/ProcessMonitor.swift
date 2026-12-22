import AppKit
import Combine
import CoreAudio
import SSSCore

/// The processes known to the audio system, kept up to date.
@MainActor public final class ProcessMonitor: ObservableObject {
    @Published public private(set) var sources: [AudioSource] = []

    /// What is looked up once per process object.
    private struct Process {
        let pid: Int32
        let key: SourceKey
        let ownerName: String
        let ownerBundleURL: URL
        let detailLabel: String?
        let labelNamesInstance: Bool
    }

    private var processes: [AudioObjectID: Process] = [:]
    private var playingListeners: [AudioObjectID: [PropertyListener]] = [:]
    private var listListener: PropertyListener?

    public init() {
        reset()
    }

    /// Starts over with new listeners and nothing remembered. Needed after the
    /// audio server restarts: it drops listeners and may reuse object IDs.
    func reset() {
        processes = [:]
        playingListeners = [:]
        listListener = PropertyListener(systemObjectID, kAudioHardwarePropertyProcessObjectList) { [weak self] in
            self?.refresh()
        }
        refresh()
    }

    /// Stops watching for changes.
    public func stop() {
        listListener = nil
        playingListeners = [:]
    }

    private func refresh() {
        let ids = systemObjectID.objectIDs(of: kAudioHardwarePropertyProcessObjectList) ?? []
        let present = Set(ids)
        processes = processes.filter { present.contains($0.key) }
        playingListeners = playingListeners.filter { present.contains($0.key) }

        var result: [AudioSource] = []
        for id in ids {
            guard let pid = id.value(of: kAudioProcessPropertyPID, initial: pid_t(-1)), pid > 0, pid != getpid()
            else {
                processes[id] = nil
                continue
            }
            // Listen before reading, so that no change falls between the two.
            if listListener != nil, playingListeners[id] == nil {
                playingListeners[id] = watchPlaying(id)
            }
            if processes[id]?.pid != pid {
                processes[id] = Self.describe(id, pid: pid)
            }
            guard let process = processes[id],
                let running = id.value(of: kAudioProcessPropertyIsRunningOutput, initial: UInt32(0))
            else {
                processes[id] = nil
                continue
            }
            result.append(AudioSource(
                id: id, pid: pid, key: process.key, ownerName: process.ownerName,
                ownerBundleURL: process.ownerBundleURL, detailLabel: process.detailLabel,
                labelNamesInstance: process.labelNamesInstance, isPlaying: running != 0
            ))
        }
        if result != sources {
            sources = result
        }
    }

    /// Listeners for everything that can mean `IsRunningOutput` changed. macOS
    /// posts no notification for that property itself, only for `IsRunning` and
    /// for the output devices of the process.
    private func watchPlaying(_ id: AudioObjectID) -> [PropertyListener] {
        let properties = [
            (kAudioProcessPropertyIsRunningOutput, kAudioObjectPropertyScopeGlobal),
            (kAudioProcessPropertyIsRunning, kAudioObjectPropertyScopeGlobal),
            (kAudioProcessPropertyDevices, kAudioObjectPropertyScopeOutput),
        ]
        return properties.compactMap { selector, scope in
            PropertyListener(id, selector, scope: scope) { [weak self] in
                self?.refresh()
            }
        }
    }

    private static func describe(_ id: AudioObjectID, pid: Int32) -> Process? {
        let reported = id.string(of: kAudioProcessPropertyBundleID).flatMap { $0.isEmpty ? nil : $0 }
        let running = NSRunningApplication(processIdentifier: pid)
        let bundleID = reported ?? running?.bundleIdentifier
        guard let owner = owningApplication(pid: pid, processBundleID: bundleID) else { return nil }
        let path = executablePath(pid: pid)
        let executableName = path.map { ($0 as NSString).lastPathComponent }
        // The application itself: its bundle's main executable, or a bare executable that owns itself.
        let isOwnerProcess = path == owner.url.path || path == Bundle(url: owner.url)?.executableURL?.path
        let identity = instanceIdentity(
            processBundleID: bundleID,
            ownerBundleID: owner.bundleID,
            processName: running?.localizedName ?? executableName,
            executableName: executableName,
            isOwnerProcess: isOwnerProcess,
            arguments: processArguments(pid: pid) ?? [],
            rules: builtInLabelRules
        )
        return Process(
            pid: pid, key: SourceKey(ownerBundleID: owner.bundleID, detail: identity.detail),
            ownerName: owner.name, ownerBundleURL: owner.url, detailLabel: identity.label,
            labelNamesInstance: identity.namesInstance
        )
    }
}
