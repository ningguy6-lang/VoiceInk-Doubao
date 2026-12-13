import Accelerate
import AVFoundation
import Foundation
import os

final class AudioProcessor {
    private let blockFrames: AVAudioFrameCount = 16_384
    private let logger = Logger(subsystem: "com.prakashjoshipax.voiceink", category: "AudioProcessor")

    struct AudioFormat {
        static let targetSampleRate: Double = 16000.0
        static let targetChannels: UInt32 = 1
        static let targetBitDepth: UInt32 = 16

        static func wavSettings(for format: AVAudioFormat, frames: AVAudioFramePosition) -> [String: Any] {
            var settings = format.settings
            // Core Audio reserves space before the PCM data. RIFF has 32-bit chunk lengths.
            let bytesPerFrame = Int64(format.streamDescription.pointee.mBytesPerFrame)
            if bytesPerFrame > 0 && frames > (Int64(UInt32.max) - 65_536) / bytesPerFrame {
                settings[AVAudioFileTypeKey] = kAudioFileRF64Type
            } else {
                settings[AVAudioFileTypeKey] = kAudioFileWAVEType
            }
            return settings
        }
    }

    enum AudioProcessingError: LocalizedError {
        case invalidAudioFile
        case conversionFailed
        case exportFailed
        case unsupportedFormat
        case sampleExtractionFailed

        var errorDescription: String? {
            switch self {
            case .invalidAudioFile:
                return String(localized: "The audio file is invalid or corrupted")
            case .conversionFailed:
                return String(localized: "Failed to convert the audio format")
            case .exportFailed:
                return String(localized: "Failed to export the processed audio")
            case .unsupportedFormat:
                return String(localized: "The audio format is not supported")
            case .sampleExtractionFailed:
                return String(localized: "Failed to extract audio samples")
            }
        }
    }

    func prepareWAV(from source: URL, to destination: URL) async throws -> TimeInterval {
        try Task.checkCancellation()
        guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: AudioFormat.targetSampleRate,
                                         channels: AudioFormat.targetChannels, interleaved: false),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: blockFrames) else {
            throw AudioProcessingError.unsupportedFormat
        }

        // Measure one gain for the entire recording. Both passes reuse the same fixed-size buffer.
        var peak: Float = 0
        var frameCount: Int64 = 0
        let measure: (UnsafeBufferPointer<Float>) throws -> Void = { samples in
            let magnitude = vDSP.maximumMagnitude(samples)
            if magnitude.isFinite {
                peak = max(peak, magnitude)
            } else {
                for sample in samples where sample.isFinite { peak = max(peak, abs(sample)) }
            }
            frameCount += Int64(samples.count)
        }
        let useAssetReader: Bool
        do {
            try readUsingAudioFile(source, buffer: buffer, consume: measure)
            guard frameCount > 0 else { throw AudioProcessingError.sampleExtractionFailed }
            useAssetReader = false
        } catch {
            try Task.checkCancellation()
            logger.debug("Retrying audio import with AVAssetReader: \(error, privacy: .private)")
            frameCount = 0
            peak = 0
            try await readUsingAssetReader(source, buffer: buffer, consume: measure)
            useAssetReader = true
        }
        guard frameCount > 0 else { throw AudioProcessingError.sampleExtractionFailed }
        try Task.checkCancellation()

        guard let pcm = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: AudioFormat.targetSampleRate,
                                      channels: AudioFormat.targetChannels, interleaved: true),
              let output = AVAudioPCMBuffer(pcmFormat: pcm, frameCapacity: blockFrames),
              let channel = output.int16ChannelData?[0] else { throw AudioProcessingError.unsupportedFormat }
        let files = FileManager.default
        let temporary = destination.deletingLastPathComponent().appendingPathComponent("\(UUID().uuidString).wav")
        defer { try? files.removeItem(at: temporary) }
        do {
            let file = try AVAudioFile(forWriting: temporary, settings: AudioFormat.wavSettings(for: pcm, frames: frameCount),
                                       commonFormat: .pcmFormatInt16, interleaved: true)
            defer { file.close() }
            let divisor = peak > 0 ? peak : 1
            var written: Int64 = 0
            let write: (UnsafeBufferPointer<Float>) throws -> Void = { samples in
                for i in samples.indices {
                    let value = samples[i].isFinite ? max(-1, min(1, samples[i] / divisor)) : 0
                    channel[i] = Int16(value * Float(Int16.max))
                }
                output.frameLength = AVAudioFrameCount(samples.count)
                try file.write(from: output)
                written += Int64(samples.count)
            }
            if useAssetReader {
                try await readUsingAssetReader(source, buffer: buffer, consume: write)
            } else {
                try readUsingAudioFile(source, buffer: buffer, consume: write)
            }
            guard written == frameCount else { throw AudioProcessingError.conversionFailed }
        }
        try Task.checkCancellation()
        if files.fileExists(atPath: destination.path) {
            _ = try files.replaceItemAt(destination, withItemAt: temporary)
        } else {
            try files.moveItem(at: temporary, to: destination)
        }
        return Double(frameCount) / AudioFormat.targetSampleRate
    }

    private func readUsingAudioFile(
        _ url: URL, buffer: AVAudioPCMBuffer, consume: (UnsafeBufferPointer<Float>) throws -> Void
    ) throws {
        var input: ExtAudioFileRef?
        guard ExtAudioFileOpenURL(url as CFURL, &input) == noErr, let input else {
            throw AudioProcessingError.invalidAudioFile
        }
        defer { ExtAudioFileDispose(input) }

        guard let channel = buffer.floatChannelData?[0] else { throw AudioProcessingError.unsupportedFormat }
        var description = buffer.format.streamDescription.pointee
        guard ExtAudioFileSetProperty(input, kExtAudioFileProperty_ClientDataFormat,
                                      UInt32(MemoryLayout.size(ofValue: description)), &description) == noErr else {
            throw AudioProcessingError.conversionFailed
        }

        // One converter maintains its resampling state through EOF, including the final partial block.
        while true {
            try Task.checkCancellation()
            var frames = blockFrames
            buffer.frameLength = frames
            guard ExtAudioFileRead(input, &frames, buffer.mutableAudioBufferList) == noErr else {
                throw AudioProcessingError.conversionFailed
            }
            if frames == 0 { break }
            try consume(UnsafeBufferPointer(start: channel, count: Int(frames)))
        }
    }

    private func readUsingAssetReader(
        _ url: URL, buffer: AVAudioPCMBuffer, consume: (UnsafeBufferPointer<Float>) throws -> Void
    ) async throws {
        guard let channel = buffer.floatChannelData?[0] else { throw AudioProcessingError.unsupportedFormat }
        let asset = AVURLAsset(url: url)
        // Match the legacy behavior of processing one stream by using the
        // primary audio track rather than attempting to mix multiple tracks.
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else {
            throw AudioProcessingError.invalidAudioFile
        }

        let reader = try AVAssetReader(asset: asset)
        let outputSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: AudioFormat.targetSampleRate,
            AVNumberOfChannelsKey: AudioFormat.targetChannels,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: outputSettings)
        output.alwaysCopiesSampleData = false

        guard reader.canAdd(output) else {
            throw AudioProcessingError.conversionFailed
        }
        reader.add(output)

        guard reader.startReading() else {
            throw reader.error ?? AudioProcessingError.sampleExtractionFailed
        }

        defer { if reader.status == .reading { reader.cancelReading() } }
        while true {
            let hasPacket = try autoreleasepool { () throws -> Bool in
                try Task.checkCancellation()
                guard let sampleBuffer = output.copyNextSampleBuffer() else { return false }
                guard CMSampleBufferGetNumSamples(sampleBuffer) > 0 else { return true }
                try validateAssetReaderOutputFormat(sampleBuffer)
                guard let block = CMSampleBufferGetDataBuffer(sampleBuffer) else {
                    throw AudioProcessingError.sampleExtractionFailed
                }
                let bytes = CMBlockBufferGetDataLength(block)
                let stride = MemoryLayout<Float>.stride
                guard bytes % stride == 0 else { throw AudioProcessingError.sampleExtractionFailed }
                var offset = 0
                while offset < bytes {
                    try Task.checkCancellation()
                    let count = min(Int(buffer.frameCapacity) * stride, bytes - offset)
                    guard CMBlockBufferCopyDataBytes(block, atOffset: offset, dataLength: count,
                                                     destination: channel) == kCMBlockBufferNoErr else {
                        throw AudioProcessingError.sampleExtractionFailed
                    }
                    try consume(UnsafeBufferPointer(start: channel, count: count / stride))
                    offset += count
                }
                return true
            }
            if !hasPacket { break }
        }
        guard reader.status == .completed else {
            throw reader.error ?? AudioProcessingError.sampleExtractionFailed
        }
    }

    private func validateAssetReaderOutputFormat(_ sampleBuffer: CMSampleBuffer) throws {
        guard
            let formatDescription = CMSampleBufferGetFormatDescription(sampleBuffer),
            let streamDescription = CMAudioFormatDescriptionGetStreamBasicDescription(formatDescription)
        else {
            throw AudioProcessingError.sampleExtractionFailed
        }

        let format = streamDescription.pointee
        let isFloat = (format.mFormatFlags & kAudioFormatFlagIsFloat) != 0
        let isBigEndian = (format.mFormatFlags & kAudioFormatFlagIsBigEndian) != 0
        let isNonInterleaved = (format.mFormatFlags & kAudioFormatFlagIsNonInterleaved) != 0

        guard
            format.mFormatID == kAudioFormatLinearPCM,
            abs(format.mSampleRate - AudioFormat.targetSampleRate) < 1.0,
            format.mChannelsPerFrame == AudioFormat.targetChannels,
            format.mBitsPerChannel == 32,
            isFloat,
            !isBigEndian,
            // Interleaving only changes the byte layout for multi-channel
            // audio; mono is identical either way, so don't reject it.
            format.mChannelsPerFrame == 1 || !isNonInterleaved
        else {
            throw AudioProcessingError.conversionFailed
        }
    }
}
