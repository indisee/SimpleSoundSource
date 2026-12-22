import Foundation

/// A process that can produce sound.
public struct AudioSource: Identifiable, Equatable, Sendable {
    /// CoreAudio process object ID.
    public let id: UInt32
    public let pid: Int32
    public let key: SourceKey
    /// Name of the owning application, for example "Google Chrome".
    public let ownerName: String
    /// Used for the icon.
    public let ownerBundleURL: URL?
    /// Tells instances apart; nil when there is nothing better than the PID.
    public let detailLabel: String?
    public let isPlaying: Bool

    public init(
        id: UInt32,
        pid: Int32,
        key: SourceKey,
        ownerName: String,
        ownerBundleURL: URL?,
        detailLabel: String?,
        isPlaying: Bool
    ) {
        self.id = id
        self.pid = pid
        self.key = key
        self.ownerName = ownerName
        self.ownerBundleURL = ownerBundleURL
        self.detailLabel = detailLabel
        self.isPlaying = isPlaying
    }
}
