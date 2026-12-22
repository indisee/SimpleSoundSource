/// UID of the loopback device provided by the driver.
public let virtualDeviceUID = "SimpleSoundSource:device:0"

/// Where the audio of a source goes.
public enum Route: Codable, Equatable, Sendable {
    case normal, off, recordOnly, recordAndSpeakers
    case device(uid: String)
    /// Like `device`, and the source also keeps playing on its normal output.
    case deviceAndSpeakers(uid: String)
}
