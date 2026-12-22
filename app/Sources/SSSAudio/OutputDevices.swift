import Combine
import CoreAudio
import Foundation

public struct OutputDevice: Identifiable, Equatable, Sendable {
    public let id: UInt32
    public let uid: String
    public let name: String
}

/// The devices audio can be sent to, kept up to date.
@MainActor public final class OutputDevices: ObservableObject {
    /// Real outputs and the virtual device; private aggregates are left out.
    @Published public private(set) var devices: [OutputDevice] = []

    public var uids: Set<String> { Set(devices.map(\.uid)) }

    private var listListener: PropertyListener?

    public init() {
        reset()
    }

    /// Starts over with a new listener. Needed after the audio server restarts, which drops listeners.
    func reset() {
        listListener = PropertyListener(systemObjectID, kAudioHardwarePropertyDevices) { [weak self] in
            self?.refresh()
        }
        refresh()
    }

    /// Stops watching for changes.
    public func stop() {
        listListener = nil
    }

    private func refresh() {
        let ids = systemObjectID.objectIDs(of: kAudioHardwarePropertyDevices) ?? []
        let result = ids.compactMap(Self.outputDevice)
        if result != devices {
            devices = result
        }
    }

    private static func outputDevice(_ id: AudioObjectID) -> OutputDevice? {
        guard let streams = id.dataSize(of: kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeOutput),
            streams > 0,
            !isPrivateAggregate(id),
            let uid = id.string(of: kAudioDevicePropertyDeviceUID),
            let name = id.string(of: kAudioObjectPropertyName)
        else { return nil }
        return OutputDevice(id: id, uid: uid, name: name)
    }

    private static func isPrivateAggregate(_ id: AudioObjectID) -> Bool {
        guard id.value(of: kAudioDevicePropertyTransportType, initial: UInt32(0)) == kAudioDeviceTransportTypeAggregate,
            let composition = id.object(of: kAudioAggregateDevicePropertyComposition, as: NSDictionary.self)
        else { return false }
        return (composition[kAudioAggregateDeviceIsPrivateKey] as? NSNumber)?.boolValue == true
    }
}
