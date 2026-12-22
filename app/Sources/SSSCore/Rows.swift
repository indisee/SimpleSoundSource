import Foundation

/// One line of the source list.
public struct Row: Identifiable, Equatable {
    public let id: String
    public let key: SourceKey
    public let name: String
    /// Nil for a saved route with no playing source.
    public let source: AudioSource?
    public let route: Route
    /// The route cannot be applied because its destination is not available.
    public let degraded: Bool
    /// False for a saved route whose program is not running.
    public let isRunning: Bool
}

/// Playing sources, plus one row for every saved route that none of them uses,
/// sorted by name. A program may have several silent processes under one key, so
/// those are never listed one by one.
public func visibleRows(
    sources: [AudioSource],
    saved: [SourceKey: Route],
    savedNames: [SourceKey: String],
    availableOutputUIDs: Set<String>
) -> [Row] {
    let saved = saved.filter { $0.value != .normal }
    var unmatched = saved
    var live: [(source: AudioSource, route: Route)] = []
    for source in sources where source.isPlaying {
        unmatched[source.key] = nil
        live.append((source, saved[source.key] ?? .normal))
    }

    // A program with a saved route can be running without playing anything.
    let runningKeys = Set(sources.map(\.key))

    func row(id: String, key: SourceKey, name: String, source: AudioSource?, route: Route) -> Row {
        Row(
            id: id, key: key, name: name, source: source, route: route,
            degraded: tapPlan(for: route, availableOutputUIDs: availableOutputUIDs).degraded,
            isRunning: runningKeys.contains(key)
        )
    }

    // Only listed sources take part in disambiguation.
    let names = displayNames(for: live.map(\.source))
    var rows = live.map { source, route in
        row(
            id: "process:\(source.id)", key: source.key,
            name: names[source.id] ?? source.ownerName, source: source, route: route
        )
    }
    rows += unmatched.map { key, route in
        row(
            id: "saved:\(key.ownerBundleID)" + (key.detail.map { "\u{0}\($0)" } ?? ""), key: key,
            name: savedNames[key] ?? key.ownerBundleID, source: nil, route: route
        )
    }
    return rows.sorted {
        switch $0.name.caseInsensitiveCompare($1.name) {
        case .orderedAscending: true
        case .orderedDescending: false
        case .orderedSame: $0.id < $1.id
        }
    }
}
