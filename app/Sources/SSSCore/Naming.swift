/// Display names by source id. Sources that share an application name get their
/// instance label, or the PID when there is no label or the label is shared too.
public func displayNames(for sources: [AudioSource]) -> [UInt32: String] {
    let ownerCounts = occurrences(of: sources.map(\.ownerName))
    let firstPass = sources.map { source -> (source: AudioSource, name: String) in
        guard ownerCounts[source.ownerName, default: 0] > 1 else {
            return (source, source.ownerName)
        }
        if let label = source.detailLabel {
            return (source, "\(source.ownerName) — \(label)")
        }
        return (source, "\(source.ownerName) (\(source.pid))")
    }
    let nameCounts = occurrences(of: firstPass.map(\.name))
    return Dictionary(
        firstPass.map { source, name in
            (source.id, nameCounts[name, default: 0] > 1 ? "\(name) (\(source.pid))" : name)
        },
        uniquingKeysWith: { first, _ in first }
    )
}

private func occurrences(of names: [String]) -> [String: Int] {
    names.reduce(into: [:]) { counts, name in counts[name, default: 0] += 1 }
}
