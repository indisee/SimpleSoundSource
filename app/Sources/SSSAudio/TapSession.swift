import CoreAudio
import Foundation

public enum TapError: Error, Equatable {
    /// macOS refused to create taps at all. A missing permission usually shows no
    /// error: the tap then delivers silence, which this does not cover.
    case permissionDenied
    case coreAudio(OSStatus)
}

/// Copies the audio of a tap to the destination. The only place audio passes through.
///
/// The tap is the last input stream: an aggregate device lists the inputs of its
/// sub-devices first. Every stream is interleaved Float32. Output channels are
/// numbered across streams; those the tap does not have are silent. A destination
/// with a single output channel gets the average of the tap's left and right.
///
/// Runs on the real-time path: no allocation, locks or captured state.
func process(input: UnsafePointer<AudioBufferList>, output: UnsafeMutablePointer<AudioBufferList>) {
    let inputs = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
    let outputs = UnsafeMutableAudioBufferListPointer(output)

    var source: UnsafePointer<Float32>?
    var sourceChannels = 0
    var sourceFrames = 0
    if inputs.count > 0 {
        let tap = inputs[inputs.count - 1]
        if let data = tap.mData, tap.mNumberChannels > 0 {
            source = UnsafePointer(data.assumingMemoryBound(to: Float32.self))
            sourceChannels = Int(tap.mNumberChannels)
            sourceFrames = Int(tap.mDataByteSize) / (MemoryLayout<Float32>.stride * sourceChannels)
        }
    }

    var outputChannels = 0
    var index = 0
    while index < outputs.count {
        outputChannels += Int(outputs[index].mNumberChannels)
        index += 1
    }
    let mixesToMono = outputChannels == 1 && sourceChannels >= 2

    var firstChannel = 0
    index = 0
    while index < outputs.count {
        let buffer = outputs[index]
        index += 1
        let channels = Int(buffer.mNumberChannels)
        defer { firstChannel += channels }
        guard let data = buffer.mData, channels > 0 else { continue }
        memset(data, 0, Int(buffer.mDataByteSize))
        guard let source else { continue }

        let destination = data.assumingMemoryBound(to: Float32.self)
        let frames = min(sourceFrames, Int(buffer.mDataByteSize) / (MemoryLayout<Float32>.stride * channels))
        if mixesToMono && channels == 1 {
            var frame = 0
            while frame < frames {
                destination[frame] = (source[frame * sourceChannels] + source[frame * sourceChannels + 1]) * 0.5
                frame += 1
            }
            continue
        }
        let copied = min(channels, max(0, sourceChannels - firstChannel))
        var channel = 0
        while channel < copied {
            var frame = 0
            while frame < frames {
                destination[frame * channels + channel] = source[frame * sourceChannels + firstChannel + channel]
                frame += 1
            }
            channel += 1
        }
    }
}

/// The position of the tap among an aggregate device's input streams, or nil if
/// all of them belong to the destination.
func tapStreamIndex(inputStreams: Int, destinationInputStreams: Int) -> Int? {
    inputStreams > destinationInputStreams ? inputStreams - 1 : nil
}

/// One process, one tap, one private aggregate device.
final class TapSession {
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var ioProcID: AudioDeviceIOProcID?
    private let tapUUID = UUID()
    private let aggregateUID = UUID().uuidString

    /// A nil destination discards the audio.
    init(processObjectID: UInt32, muted: Bool, destinationUID: String?) throws(TapError) {
        do {
            try start(processObjectID: processObjectID, muted: muted, destinationUID: destinationUID)
        } catch {
            stop()
            throw error
        }
    }

    deinit {
        stop()
    }

    /// Every step runs even if an earlier one fails, for example because the process has exited.
    /// The objects are destroyed only if they are still this session's: after an audio server
    /// restart their IDs may belong to something else.
    func stop() {
        if let ioProcID {
            AudioDeviceStop(aggregateID, ioProcID)
            AudioDeviceDestroyIOProcID(aggregateID, ioProcID)
        }
        ioProcID = nil
        if aggregateID != kAudioObjectUnknown, aggregateID.string(of: kAudioDevicePropertyDeviceUID) == aggregateUID {
            AudioHardwareDestroyAggregateDevice(aggregateID)
        }
        aggregateID = AudioObjectID(kAudioObjectUnknown)
        if tapID != kAudioObjectUnknown, tapID.string(of: kAudioTapPropertyUID) == tapUUID.uuidString {
            AudioHardwareDestroyProcessTap(tapID)
        }
        tapID = AudioObjectID(kAudioObjectUnknown)
    }

    private func start(processObjectID: UInt32, muted: Bool, destinationUID: String?) throws(TapError) {
        let destinationInputs = try destinationUID.map(Self.inputStreamCount) ?? 0
        let description = CATapDescription(stereoMixdownOfProcesses: [processObjectID])
        description.uuid = tapUUID
        description.isPrivate = true
        description.muteBehavior = muted ? .mutedWhenTapped : .unmuted
        let status = AudioHardwareCreateProcessTap(description, &tapID)
        if status != noErr {
            throw Self.canCreateTaps() ? .coreAudio(status) : .permissionDenied
        }
        try checkFormat()

        let composition = composition(destinationUID: destinationUID)
        try check(AudioHardwareCreateAggregateDevice(composition as CFDictionary, &aggregateID))

        let block: AudioDeviceIOBlock =
            destinationUID == nil
            ? { _, _, _, _, _ in }
            : { _, input, _, output, _ in process(input: input, output: output) }
        let queue = DispatchQueue(label: "org.simplesoundsource.tap", qos: .userInteractive)
        try check(AudioDeviceCreateIOProcIDWithBlock(&ioProcID, aggregateID, queue, block))
        try enableOnlyTheTap(destinationInputs: destinationInputs)
        try check(AudioDeviceStart(aggregateID, ioProcID))
    }

    /// Whether a tap of no process at all can be created. If not, the cause is not the process.
    private static func canCreateTaps() -> Bool {
        let description = CATapDescription(stereoMixdownOfProcesses: [])
        description.isPrivate = true
        var id = AudioObjectID(kAudioObjectUnknown)
        guard AudioHardwareCreateProcessTap(description, &id) == noErr else { return false }
        AudioHardwareDestroyProcessTap(id)
        return true
    }

    private func composition(destinationUID: String?) -> [String: Any] {
        var composition: [String: Any] = [
            kAudioAggregateDeviceNameKey: "SimpleSoundSource tap",
            kAudioAggregateDeviceUIDKey: aggregateUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceTapListKey: [
                [kAudioSubTapUIDKey: tapUUID.uuidString, kAudioSubTapDriftCompensationKey: true]
            ],
            kAudioAggregateDeviceSubDeviceListKey: [[String: Any]](),
        ]
        if let destinationUID {
            composition[kAudioAggregateDeviceSubDeviceListKey] = [[kAudioSubDeviceUIDKey: destinationUID]]
            composition[kAudioAggregateDeviceMainSubDeviceKey] = destinationUID
        }
        return composition
    }

    /// `process` handles any channel count and rate, but only interleaved Float32.
    private func checkFormat() throws(TapError) {
        guard let format = tapID.value(of: kAudioTapPropertyFormat, initial: AudioStreamBasicDescription()),
            format.mFormatID == kAudioFormatLinearPCM,
            format.mFormatFlags & kAudioFormatFlagIsFloat != 0,
            format.mFormatFlags & kAudioFormatFlagIsNonInterleaved == 0,
            format.mBitsPerChannel == 32
        else { throw .coreAudio(kAudioDeviceUnsupportedFormatError) }
    }

    /// How many input streams a device has.
    private static func inputStreamCount(deviceUID: String) throws(TapError) -> Int {
        let devices = systemObjectID.objectIDs(of: kAudioHardwarePropertyDevices) ?? []
        guard let device = devices.first(where: { $0.string(of: kAudioDevicePropertyDeviceUID) == deviceUID }),
            let count = inputStreamCount(device)
        else { throw .coreAudio(kAudioHardwareBadDeviceError) }
        return count
    }

    private static func inputStreamCount(_ device: AudioObjectID) -> Int? {
        device.dataSize(of: kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeInput)
            .map { Int($0) / MemoryLayout<AudioStreamID>.stride }
    }

    /// Leaves only the tap's input stream on. Otherwise a destination that also
    /// has inputs, such as a headset, would have its microphone opened.
    /// Fails when the tap has no stream: the last one would then be the destination's own input.
    private func enableOnlyTheTap(destinationInputs: Int) throws(TapError) {
        guard let ioProcID, let count = Self.inputStreamCount(aggregateID),
            let tapIndex = tapStreamIndex(inputStreams: count, destinationInputStreams: destinationInputs)
        else { throw .coreAudio(kAudioHardwareBadStreamError) }
        guard count > 1 else { return }

        // A header followed by one UInt32 per stream.
        let flagsOffset = MemoryLayout<AudioHardwareIOProcStreamUsage>.offset(of: \.mStreamIsOn)!
        let byteCount = flagsOffset + count * MemoryLayout<UInt32>.stride
        let usage = UnsafeMutableRawPointer.allocate(
            byteCount: byteCount, alignment: MemoryLayout<AudioHardwareIOProcStreamUsage>.alignment)
        defer { usage.deallocate() }
        memset(usage, 0, byteCount)
        usage.storeBytes(of: unsafeBitCast(ioProcID, to: UnsafeMutableRawPointer.self), as: UnsafeMutableRawPointer.self)
        usage.storeBytes(
            of: UInt32(count), toByteOffset: MemoryLayout<AudioHardwareIOProcStreamUsage>.offset(of: \.mNumberStreams)!,
            as: UInt32.self)
        usage.storeBytes(of: 1, toByteOffset: flagsOffset + tapIndex * MemoryLayout<UInt32>.stride, as: UInt32.self)
        var address = propertyAddress(kAudioDevicePropertyIOProcStreamUsage, scope: kAudioObjectPropertyScopeInput)
        try check(AudioObjectSetPropertyData(aggregateID, &address, 0, nil, UInt32(byteCount), usage))
    }

    private func check(_ status: OSStatus) throws(TapError) {
        guard status != noErr else { return }
        throw status == kAudioDevicePermissionsError ? .permissionDenied : .coreAudio(status)
    }
}
