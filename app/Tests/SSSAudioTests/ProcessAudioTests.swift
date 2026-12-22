import CoreAudio
import Testing

@testable import SSSAudio

/// Runs `process` on interleaved buffers. A nil input is a stream that is switched off.
private func run(
    input: [(channels: Int, samples: [Float]?)], output: [(channels: Int, frames: Int)]
) -> [[Float]] {
    let inputList = AudioBufferList.allocate(maximumBuffers: max(input.count, 1))
    let outputList = AudioBufferList.allocate(maximumBuffers: max(output.count, 1))
    inputList.count = input.count
    outputList.count = output.count
    var storage: [UnsafeMutableBufferPointer<Float>] = []
    defer {
        storage.forEach { $0.deallocate() }
        free(inputList.unsafeMutablePointer)
        free(outputList.unsafeMutablePointer)
    }
    for (index, buffer) in input.enumerated() {
        guard let samples = buffer.samples else {
            inputList[index] = AudioBuffer(mNumberChannels: UInt32(buffer.channels), mDataByteSize: 0, mData: nil)
            continue
        }
        let memory = UnsafeMutableBufferPointer<Float>.allocate(capacity: samples.count)
        _ = memory.initialize(from: samples)
        storage.append(memory)
        inputList[index] = AudioBuffer(memory, numberOfChannels: buffer.channels)
    }
    let outputs = output.enumerated().map { index, buffer in
        let memory = UnsafeMutableBufferPointer<Float>.allocate(capacity: buffer.channels * buffer.frames)
        memory.initialize(repeating: 99)
        storage.append(memory)
        outputList[index] = AudioBuffer(memory, numberOfChannels: buffer.channels)
        return memory
    }
    process(input: UnsafePointer(inputList.unsafePointer), output: outputList.unsafeMutablePointer)
    return outputs.map { Array($0) }
}

@Test func equalChannelCountsAreCopied() {
    #expect(run(input: [(2, [1, 2, 3, 4])], output: [(2, 2)]) == [[1, 2, 3, 4]])
}

@Test func extraOutputChannelsAreSilent() {
    #expect(run(input: [(2, [1, 2, 3, 4])], output: [(4, 2)]) == [[1, 2, 0, 0, 3, 4, 0, 0]])
}

@Test func extraInputChannelsAreDropped() {
    #expect(run(input: [(4, [1, 2, 3, 4, 5, 6, 7, 8])], output: [(2, 2)]) == [[1, 2, 5, 6]])
}

@Test func monoDestinationGetsTheAverageOfLeftAndRight() {
    #expect(run(input: [(2, [1, 2, 3, 5])], output: [(1, 2)]) == [[1.5, 4]])
    #expect(run(input: [(1, [7, 7]), (2, [1, 2, 3, 5])], output: [(1, 3)]) == [[1.5, 4, 0]])
    // A mono tap has nothing to mix.
    #expect(run(input: [(1, [1, 3])], output: [(1, 2)]) == [[1, 3]])
}

@Test func outputChannelsContinueAcrossStreams() {
    let output = run(input: [(2, [1, 2, 3, 4])], output: [(1, 2), (2, 2), (1, 2)])
    #expect(output == [[1, 3], [2, 0, 4, 0], [0, 0]])
}

@Test func onlyTheTapStreamIsCopied() {
    // The destination's own input streams come before the tap.
    #expect(run(input: [(1, [7, 7]), (2, [1, 2, 3, 4])], output: [(2, 2)]) == [[1, 2, 3, 4]])
    #expect(run(input: [(1, nil), (2, [1, 2, 3, 4])], output: [(2, 2)]) == [[1, 2, 3, 4]])
}

@Test func theTapStreamFollowsTheDestinationInputs() {
    #expect(tapStreamIndex(inputStreams: 1, destinationInputStreams: 0) == 0)
    #expect(tapStreamIndex(inputStreams: 3, destinationInputStreams: 2) == 2)
    #expect(tapStreamIndex(inputStreams: 1, destinationInputStreams: 1) == nil)
    #expect(tapStreamIndex(inputStreams: 0, destinationInputStreams: 0) == nil)
}

@Test func missingFramesAreSilent() {
    #expect(run(input: [(2, [1, 2])], output: [(2, 2)]) == [[1, 2, 0, 0]])
    #expect(run(input: [(2, nil)], output: [(2, 1)]) == [[0, 0]])
    #expect(run(input: [], output: [(2, 1)]) == [[0, 0]])
}
