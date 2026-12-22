import Foundation

/// Remembers the routes that differ from `.normal`.
public final class RouteStore {
    private struct Entry: Codable {
        let key: SourceKey
        let route: Route
        let name: String
    }

    /// Nil for an entry that cannot be decoded, so that it does not take the others with it.
    private struct StoredEntry: Decodable {
        let entry: Entry?

        init(from decoder: any Decoder) {
            entry = try? Entry(from: decoder)
        }
    }

    private static let defaultsKey = "routes"

    private let defaults: UserDefaults
    private var entries: [SourceKey: Entry]

    public init(defaults: UserDefaults) {
        self.defaults = defaults
        let stored = defaults.data(forKey: Self.defaultsKey)
            .flatMap { try? JSONDecoder().decode([StoredEntry].self, from: $0) }?
            .compactMap(\.entry) ?? []
        entries = Dictionary(stored.map { ($0.key, $0) }, uniquingKeysWith: { _, last in last })
    }

    /// The route saved under exactly this key, else `.normal`.
    public func route(for key: SourceKey) -> Route {
        entries[key]?.route ?? .normal
    }

    /// Setting `.normal` removes the entry.
    public func setRoute(_ route: Route, for key: SourceKey, name: String) {
        entries[key] = route == .normal ? nil : Entry(key: key, route: route, name: name)
        // Encoding strings and plain enums cannot fail.
        if let data = try? JSONEncoder().encode(Array(entries.values)) {
            defaults.set(data, forKey: Self.defaultsKey)
        }
    }

    public var saved: [SourceKey: Route] { entries.mapValues(\.route) }

    public var savedNames: [SourceKey: String] { entries.mapValues(\.name) }
}
