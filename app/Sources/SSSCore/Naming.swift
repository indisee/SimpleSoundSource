/// Display names by source id. A label that names the instance is always
/// shown, as in "Editor — MyProject". Other sources that share an application
/// name get their label, or the PID when there is no label or the result is
/// shared too.
public func displayNames(for sources: [AudioSource]) -> [UInt32: String] {
    let ownerCounts = occurrences(of: sources.map(\.ownerName))
    let firstPass = sources.map { source -> (source: AudioSource, name: String) in
        let shared = ownerCounts[source.ownerName, default: 0] > 1
        if let label = source.detailLabel, shared || source.labelNamesInstance {
            return (source, "\(source.ownerName) — \(label)")
        }
        return (source, shared ? "\(source.ownerName) (\(source.pid))" : source.ownerName)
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
