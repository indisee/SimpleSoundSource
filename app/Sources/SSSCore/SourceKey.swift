/// The stable identity under which a route is remembered.
public struct SourceKey: Codable, Hashable, Sendable {
    public let ownerBundleID: String
    /// Value from a labeling rule, or a helper's own bundle id.
    public let detail: String?

    public init(ownerBundleID: String, detail: String?) {
        self.ownerBundleID = ownerBundleID
        self.detail = detail
    }
}
