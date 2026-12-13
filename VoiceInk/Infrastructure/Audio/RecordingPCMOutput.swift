import Atomics
import AudioToolbox
import Foundation
import os

/// The WAV and its timeline belong to the recording, while resampling state belongs to one input route.
/// The recorder drains its serial processing queue before changing the route or closing this output.
final class RecordingPCMOutput {
    static let sampleRate = 16_000.0
    private let logger = Logger(subsystem: "com.prakashjoshipax.voiceink", category: "RecordingPCMOutput")
    private var file: ExtAudioFileRef?
    private let writtenFrames = ManagedAtomic<UInt64>(0)
    // The hardware queue reads this only after draining the serial audio processing queue.
    private(set) var hasNonzeroSamples = false
    private var buffer = [Int16]()
    private var inputFrames: Int64 = 0
    private var convertedFrames: Int64 = 0
    private var lastSample: Float = 0

    var isOpen: Bool { file != nil }
    var duration: TimeInterval { Double(writtenFrames.load(ordering: .acquiring)) / Self.sampleRate }

    func configureInput(maxFrames: UInt32, sampleRate: Double) {
        let capacity = Int(ceil(Double(maxFrames) * Self.sampleRate / sampleRate)) + 1
        if buffer.count < capacity { buffer = .init(repeating: 0, count: capacity) }
        resetInputPosition()
    }

    private func resetInputPosition() {
        inputFrames = 0
        convertedFrames = 0
        lastSample = 0
    }

    func open(at url: URL) throws {
        var format = AudioStreamBasicDescription(
            mSampleRate: Self.sampleRate, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 2, mFramesPerPacket: 1, mBytesPerFrame: 2, mChannelsPerFrame: 1,
            mBitsPerChannel: 16, mReserved: 0
        )
        var result: ExtAudioFileRef?
        var status = ExtAudioFileCreateWithURL(url as CFURL, kAudioFileWAVEType, &format, nil,
                                               AudioFileFlags.eraseFile.rawValue, &result)
        guard status == noErr, let result else { throw CoreAudioRecorderError.failedToCreateFile(status: status) }
        status = ExtAudioFileSetProperty(result, kExtAudioFileProperty_ClientDataFormat,
                                         UInt32(MemoryLayout.size(ofValue: format)), &format)
        guard status == noErr else {
            ExtAudioFileDispose(result)
            throw CoreAudioRecorderError.failedToSetFileFormat(status: status)
        }
        file = result
        writtenFrames.store(0, ordering: .releasing)
        hasNonzeroSamples = false
        resetInputPosition()
    }

    func close() {
        if let file { ExtAudioFileDispose(file) }
        file = nil
    }

    func append(inputSamples: UnsafePointer<Float>, frameCount: UInt32, inputChannels: UInt32,
                inputSampleRate: Double, onChunk: ((Data) -> Void)?) {
        guard let file, frameCount > 0 else { return }
        let end = inputFrames + Int64(frameCount)
        let convertedEnd = Int64(Double(end) * Self.sampleRate / inputSampleRate)
        let count = Int(convertedEnd - convertedFrames)
        guard count <= buffer.count else { return }
        let channels = Int(inputChannels)
        func mono(_ frame: Int) -> Float {
            if frame < 0 && inputFrames > 0 { return lastSample }
            let offset = max(0, frame) * channels
            if channels == 1 { return inputSamples[offset] }
            var sum: Float = 0
            for ch in 0..<channels { sum += inputSamples[offset + ch] }
            return sum / Float(channels)
        }
        // Test the exact 16-bit samples that go to disk. A single +/-1 is enough to keep
        // the recording, even after a route change or a long run of digital silence.
        var sampleBits: Int16 = 0
        for i in 0..<count {
            let sample: Float
            if inputSampleRate == Self.sampleRate {
                sample = mono(i)
            } else {
                // Anchor each output sample to its time across callbacks, including fractional frames.
                let position = Double(convertedFrames + Int64(i) + 1) * inputSampleRate / Self.sampleRate
                    - Double(inputFrames) - 1
                let lower = max(-1, min(Int(frameCount) - 1, Int(floor(position))))
                let a = mono(lower)
                let b = mono(min(lower + 1, Int(frameCount) - 1))
                sample = a + Float(position - Double(lower)) * (b - a)
            }
            buffer[i] = sample.isFinite ? Int16(max(-32768, min(32767, sample * 32767))) : 0
            sampleBits |= buffer[i]
        }
        lastSample = mono(Int(frameCount) - 1)
        inputFrames = end
        convertedFrames = convertedEnd
        guard count > 0 else { return }
        buffer.withUnsafeMutableBufferPointer { samples in
            let bytes = count * MemoryLayout<Int16>.stride
            var list = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(
                mNumberChannels: 1, mDataByteSize: UInt32(bytes), mData: samples.baseAddress))
            let status = ExtAudioFileWrite(file, UInt32(count), &list)
            if status == noErr {
                if sampleBits != 0 { hasNonzeroSamples = true }
                writtenFrames.wrappingIncrement(by: UInt64(count), ordering: .releasing)
            } else {
                logger.error("ExtAudioFileWrite failed: \(status, privacy: .public)")
            }
            if let onChunk { onChunk(Data(bytes: samples.baseAddress!, count: bytes)) }
        }
    }
}
