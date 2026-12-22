// Checks the virtual device end to end: plays a tone into its output and
// measures what arrives at its input. The system default device is not touched.
//
//   swift scripts/loopback-check.swift               play a tone and measure it
//   swift scripts/loopback-check.swift --listen 5    only measure, for 5 seconds
//
// Prints peak=<value>. Without --listen, exits 0 when the peak is between 0.4
// and 0.6. Reading the input needs the microphone permission.

import CoreAudio
import Foundation
import Synchronization

let deviceUID = "SimpleSoundSource:device:0"
let toneFrequency = 1000.0
let toneAmplitude: Float = 0.5
let toneSeconds = 2.5

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("loopback-check: \(message)\n".utf8))
    exit(1)
}

func check(_ status: OSStatus, _ action: String) {
    if status != noErr { fail("\(action) failed with error \(status)") }
}

func findDevice(uid: String) -> AudioDeviceID? {
    var address = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyTranslateUIDToDevice,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain)
    var uidRef = uid as CFString
    var device = AudioDeviceID(kAudioObjectUnknown)
    var size = UInt32(MemoryLayout<AudioDeviceID>.size)
    let status = withUnsafePointer(to: &uidRef) {
        AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &address,
            UInt32(MemoryLayout<CFString>.size), $0, &size, &device)
    }
    check(status, "looking up the device")
    return device == kAudioObjectUnknown ? nil : device
}

func nominalSampleRate(of device: AudioDeviceID) -> Double {
    var address = AudioObjectPropertyAddress(
        mSelector: kAudioDevicePropertyNominalSampleRate,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain)
    var rate = 0.0
    var size = UInt32(MemoryLayout<Double>.size)
    check(
        AudioObjectGetPropertyData(device, &address, 0, nil, &size, &rate),
        "reading the sample rate")
    return rate
}

/// State shared with the I/O callback, which is the only writer.
final class Loop: Sendable {
    private let peakBits = Atomic<UInt32>(0)
    private let framesPlayed = Atomic<Int>(0)

    /// Highest absolute sample value seen so far.
    var peak: Float { Float(bitPattern: peakBits.load(ordering: .relaxed)) }

    // The two functions below run on the I/O thread: no allocation, no locks.

    func measure(_ buffers: UnsafeMutableAudioBufferListPointer) {
        var highest = peak
        for buffer in buffers {
            guard let samples = buffer.mData?.assumingMemoryBound(to: Float.self) else { continue }
            for index in 0..<Int(buffer.mDataByteSize) / MemoryLayout<Float>.size {
                highest = max(highest, abs(samples[index]))
            }
        }
        peakBits.store(highest.bitPattern, ordering: .relaxed)
    }

    /// Each buffer holds interleaved frames of `mNumberChannels` channels.
    func play(into buffers: UnsafeMutableAudioBufferListPointer, amplitude: Float, rate: Double) {
        let start = framesPlayed.load(ordering: .relaxed)
        var frames = 0
        for buffer in buffers {
            let channels = Int(buffer.mNumberChannels)
            guard channels > 0, let samples = buffer.mData?.assumingMemoryBound(to: Float.self)
            else { continue }
            frames = Int(buffer.mDataByteSize) / (MemoryLayout<Float>.size * channels)
            for frame in 0..<frames {
                let phase = 2 * Double.pi * toneFrequency * Double(start + frame) / rate
                let sample = amplitude * Float(sin(phase))
                for channel in 0..<channels {
                    samples[frame * channels + channel] = sample
                }
            }
        }
        framesPlayed.store(start + frames, ordering: .relaxed)
    }
}

/// Run one I/O callback on the device and return the input peak.
func run(device: AudioDeviceID, amplitude: Float, seconds: Double) -> Float {
    let loop = Loop()
    let rate = nominalSampleRate(of: device)
    // Sendable, so it is not tied to the main thread it is created on.
    let callback: @Sendable (
        UnsafePointer<AudioTimeStamp>, UnsafePointer<AudioBufferList>,
        UnsafePointer<AudioTimeStamp>, UnsafeMutablePointer<AudioBufferList>,
        UnsafePointer<AudioTimeStamp>
    ) -> Void = { _, input, _, output, _ in
        loop.measure(
            UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input)))
        loop.play(
            into: UnsafeMutableAudioBufferListPointer(output), amplitude: amplitude, rate: rate)
    }
    var procID: AudioDeviceIOProcID?
    // No queue: the callback runs directly on the device's I/O thread.
    check(
        AudioDeviceCreateIOProcIDWithBlock(&procID, device, nil, callback),
        "creating the I/O callback")
    check(AudioDeviceStart(device, procID), "starting the device")
    Thread.sleep(forTimeInterval: seconds)
    check(AudioDeviceStop(device, procID), "stopping the device")
    if let procID {
        check(AudioDeviceDestroyIOProcID(device, procID), "removing the I/O callback")
    }
    return loop.peak
}

// Arguments

var listenSeconds: Double?
let arguments = CommandLine.arguments.dropFirst()
if arguments.count == 2, arguments.first == "--listen",
    let seconds = arguments.last.flatMap(Double.init), seconds > 0, seconds.isFinite
{
    listenSeconds = seconds
} else if !arguments.isEmpty {
    fail("usage: loopback-check.swift [--listen <seconds>]")
}

guard let device = findDevice(uid: deviceUID) else {
    fail("device \(deviceUID) not found; is the driver installed?")
}

let peak = run(
    device: device,
    amplitude: listenSeconds == nil ? toneAmplitude : 0,
    seconds: listenSeconds ?? toneSeconds)
print("peak=\(peak)")
if listenSeconds == nil {
    if peak == 0 {
        FileHandle.standardError.write(
            Data(
                """
                hint: the terminal may lack microphone permission \
                (System Settings > Privacy & Security > Microphone)

                """.utf8))
    }
    if !(0.4...0.6).contains(peak) { exit(1) }
}
