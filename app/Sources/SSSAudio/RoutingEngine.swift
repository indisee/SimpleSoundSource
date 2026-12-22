import Combine
import CoreAudio
import SSSCore

/// The tap every live source needs, by process object ID. Sources to be left alone are omitted.
func desiredSessions(
    sources: [AudioSource], routeFor: (SourceKey) -> Route, availableOutputUIDs: Set<String>
) -> [UInt32: TapPlan] {
    var result: [UInt32: TapPlan] = [:]
    for source in sources {
        let plan = tapPlan(for: routeFor(source.key), availableOutputUIDs: availableOutputUIDs).plan
        if plan != TapPlan.none {
            result[source.id] = plan
        }
    }
    return result
}

/// What turns the running sessions into the desired ones, by process object ID.
struct SessionChanges: Equatable {
    var start: Set<UInt32> = []
    var replace: Set<UInt32> = []
    var stop: Set<UInt32> = []
}

extension SessionChanges {
    init(from running: [UInt32: TapPlan], to desired: [UInt32: TapPlan]) {
        start = Set(desired.keys).subtracting(running.keys)
        stop = Set(running.keys).subtracting(desired.keys)
        replace = Set(running.filter { id, plan in desired[id].map { $0 != plan } ?? false }.keys)
    }
}

/// Whether a process object still stands for the process it was listed as. After an audio
/// server restart an ID may belong to another process before the list is read again.
func isExpectedProcess(_ expected: Int32?, current: Int32?) -> Bool {
    expected != nil && expected == current
}

/// The sessions that failed, by the key of their source.
func errorsByKey(failures: [UInt32: TapError], sources: [AudioSource]) -> [SourceKey: TapError] {
    var errors: [SourceKey: TapError] = [:]
    for source in sources {
        if let error = failures[source.id] {
            errors[source.key] = error
        }
    }
    return errors
}

/// The name to remember a row's route under. Row names may contain a PID, so they are not used
/// for live sources.
func nameToSave(for row: Row, savedName: String?) -> String {
    guard let source = row.source else { return savedName ?? row.name }
    return source.detailLabel.map { "\(source.ownerName) — \($0)" } ?? source.ownerName
}

/// The running tap sessions.
@MainActor private final class SessionPool {
    private var sessions: [UInt32: (session: TapSession, plan: TapPlan)] = [:]

    /// Returns the sessions that could not be started. They are tried again on the next call.
    /// `sources` tells which process each ID was read for; an ID that now belongs to another
    /// one is left alone.
    func update(to desired: [UInt32: TapPlan], sources: [AudioSource]) -> [UInt32: TapError] {
        let pids = Dictionary(sources.map { ($0.id, $0.pid) }, uniquingKeysWith: { _, last in last })
        let changes = SessionChanges(from: sessions.mapValues(\.plan), to: desired)
        for id in changes.stop.union(changes.replace) {
            sessions.removeValue(forKey: id)?.session.stop()
        }
        var errors: [UInt32: TapError] = [:]
        for id in changes.start.union(changes.replace) {
            guard let plan = desired[id], case .tap(let muted, let destinationUID) = plan else { continue }
            let current = id.value(of: kAudioProcessPropertyPID, initial: pid_t(-1))
            guard isExpectedProcess(pids[id], current: current) else { continue }
            do throws(TapError) {
                let session = try TapSession(processObjectID: id, muted: muted, destinationUID: destinationUID)
                sessions[id] = (session, plan)
            } catch {
                errors[id] = error
            }
        }
        return errors
    }
}

/// Keeps every live source on its saved route. Sources without one are not touched.
@MainActor public final class RoutingEngine: ObservableObject {
    @Published public private(set) var rows: [Row] = []
    @Published public private(set) var errors: [SourceKey: TapError] = [:]

    private let store: RouteStore
    private let pool = SessionPool()
    private var sources: [AudioSource] = []
    private var availableOutputUIDs: Set<String> = []
    private var watcher: AudioWatcher?
    private var isStopped = false

    public init(store: RouteStore, monitor: ProcessMonitor, outputs: OutputDevices) {
        self.store = store
        watcher = AudioWatcher(monitor: monitor, outputs: outputs, pool: pool) {
            [weak self] sources, availableOutputUIDs in
            self?.sources = sources
            self?.availableOutputUIDs = availableOutputUIDs
            self?.recompute()
        }
    }

    public func setRoute(_ route: Route, for row: Row) {
        store.setRoute(route, for: row.key, name: nameToSave(for: row, savedName: store.savedNames[row.key]))
        recompute()
    }

    /// Returns every source to normal output, for good. Saved routes are kept.
    public func stopAll() {
        isStopped = true
        watcher = nil
        _ = pool.update(to: [:], sources: [])
    }

    private func recompute() {
        guard !isStopped else { return }
        let desired = desiredSessions(
            sources: sources, routeFor: store.route(for:), availableOutputUIDs: availableOutputUIDs)
        let errors = errorsByKey(failures: pool.update(to: desired, sources: sources), sources: sources)
        if errors != self.errors {
            self.errors = errors
        }
        let rows = visibleRows(
            sources: sources, saved: store.saved, savedNames: store.savedNames,
            availableOutputUIDs: availableOutputUIDs)
        if rows != self.rows {
            self.rows = rows
        }
    }
}

/// Routes a single process without saving anything, for the command line.
@MainActor public final class ProcessRoute {
    /// Why the route is not applied, if it failed.
    public private(set) var error: TapError?

    private let pool = SessionPool()
    private var watcher: AudioWatcher?

    public init(pid: Int32, route: Route, monitor: ProcessMonitor, outputs: OutputDevices) {
        watcher = AudioWatcher(monitor: monitor, outputs: outputs, pool: pool) {
            [weak self] sources, availableOutputUIDs in
            guard let self else { return }
            let desired = desiredSessions(
                sources: sources.filter { $0.pid == pid }, routeFor: { _ in route },
                availableOutputUIDs: availableOutputUIDs)
            error = pool.update(to: desired, sources: sources).values.first
        }
    }

    /// Returns the process to normal output.
    public func stop() {
        watcher = nil
        _ = pool.update(to: [:], sources: [])
    }
}

/// Reports sources and output UIDs, now and on every change, and keeps both objects alive.
/// After an audio server restart it stops all sessions and re-reads everything first.
@MainActor private final class AudioWatcher {
    private let monitor: ProcessMonitor
    private let outputs: OutputDevices
    private let pool: SessionPool
    private let handler: @MainActor ([AudioSource], Set<String>) -> Void
    private var subscription: AnyCancellable?
    private var restartListener: PropertyListener?

    init(
        monitor: ProcessMonitor, outputs: OutputDevices, pool: SessionPool,
        handler: @escaping @MainActor ([AudioSource], Set<String>) -> Void
    ) {
        self.monitor = monitor
        self.outputs = outputs
        self.pool = pool
        self.handler = handler
        listenForRestart()
        subscribe()
    }

    private func listenForRestart() {
        restartListener = PropertyListener(systemObjectID, kAudioHardwarePropertyServiceRestarted) { [weak self] in
            self?.restart()
        }
    }

    /// Nothing is reported until both objects are re-read: old object IDs may
    /// belong to other processes now.
    private func restart() {
        subscription = nil
        _ = pool.update(to: [:], sources: [])
        listenForRestart()
        monitor.reset()
        outputs.reset()
        subscribe()
    }

    /// Reports the current values at once. Later values are passed along because
    /// `@Published` announces a change before the property has its new value.
    private func subscribe() {
        subscription = monitor.$sources.combineLatest(outputs.$devices).sink { [handler] sources, devices in
            // Both objects change on the main actor only.
            MainActor.assumeIsolated { handler(sources, Set(devices.map(\.uid))) }
        }
    }
}
