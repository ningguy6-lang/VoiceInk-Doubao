// SPDX-License-Identifier: GPL-3.0-or-later
// Added for this modified fork of Beingpax/VoiceInk on 2026-12-04.
// Licensed under the GNU General Public License v3.0 (see LICENSE).

import AVFoundation
import Foundation

struct SlicedAudioSegments {
    let leadingURL: URL?
    let trailingURL: URL?
    let totalDuration: TimeInterval

    func cleanupTemporaryFiles() {
        if let leadingURL {
            try? FileManager.default.removeItem(at: leadingURL)
        }
        if let trailingURL {
            try? FileManager.default.removeItem(at: trailingURL)
        }
    }
}

enum AudioFileSlicer {
    /// Splits a recorded PCM WAV file into leading (content) and trailing (instruction) WAV files
    /// at `splitAtSeconds`, skipping segments shorter than `minimumSegmentDuration`.
    static func sliceWAV(
        at sourceURL: URL,
        splitAtSeconds: TimeInterval,
        minimumSegmentDuration: TimeInterval = 0.15
    ) throws -> SlicedAudioSegments {
        if let fastResult = try? sliceRawPCMWAV(
            at: sourceURL,
            splitAtSeconds: splitAtSeconds,
            minimumSegmentDuration: minimumSegmentDuration
        ) {
            return fastResult
        }

        let inputFile = try AVAudioFile(forReading: sourceURL)
        let sampleRate = inputFile.processingFormat.sampleRate
        let totalFrames = inputFile.length
        guard sampleRate > 0, totalFrames > 0 else {
            return SlicedAudioSegments(leadingURL: nil, trailingURL: nil, totalDuration: 0)
        }

        let totalDuration = Double(totalFrames) / sampleRate
        let clampedSplitSeconds = min(max(0, splitAtSeconds), totalDuration)
        let splitFrame = AVAudioFramePosition((clampedSplitSeconds * sampleRate).rounded())
        let minFrames = AVAudioFramePosition((minimumSegmentDuration * sampleRate).rounded())

        let tempDir = FileManager.default.temporaryDirectory
        let baseName = "voiceink-split-\(UUID().uuidString)"

        let leadingURL: URL?
        if splitFrame >= minFrames {
            let url = tempDir.appendingPathComponent("\(baseName)-content.wav")
            try writeSlice(
                from: inputFile,
                startFrame: 0,
                frameCount: splitFrame,
                to: url
            )
            leadingURL = url
        } else {
            leadingURL = nil
        }

        let trailingFrames = totalFrames - splitFrame
        let trailingURL: URL?
        if trailingFrames >= minFrames {
            let url = tempDir.appendingPathComponent("\(baseName)-instruction.wav")
            try writeSlice(
                from: inputFile,
                startFrame: splitFrame,
                frameCount: trailingFrames,
                to: url
            )
            trailingURL = url
        } else {
            trailingURL = nil
        }

        return SlicedAudioSegments(
            leadingURL: leadingURL,
            trailingURL: trailingURL,
            totalDuration: totalDuration
        )
    }

    private static func writeSlice(
        from inputFile: AVAudioFile,
        startFrame: AVAudioFramePosition,
        frameCount: AVAudioFramePosition,
        to destinationURL: URL
    ) throws {
        guard frameCount > 0 else { return }

        let fileSettings = inputFile.fileFormat.settings
        let outputFile = try AVAudioFile(
            forWriting: destinationURL,
            settings: fileSettings,
            commonFormat: inputFile.processingFormat.commonFormat,
            interleaved: inputFile.processingFormat.isInterleaved
        )

        inputFile.framePosition = startFrame
        let chunkCapacity: AVAudioFrameCount = 16_384
        guard let buffer = AVAudioPCMBuffer(
            pcmFormat: inputFile.processingFormat,
            frameCapacity: chunkCapacity
        ) else {
            return
        }

        var remaining = frameCount
        while remaining > 0 {
            let framesToRead = AVAudioFrameCount(min(AVAudioFramePosition(chunkCapacity), remaining))
            try inputFile.read(into: buffer, frameCount: framesToRead)
            guard buffer.frameLength > 0 else { break }
            try outputFile.write(from: buffer)
            remaining -= AVAudioFramePosition(buffer.frameLength)
        }
    }

    // MARK: - Zero-Transcode PCM WAV Fast Path

    private struct PCMWAVLayout {
        let audioFormat: UInt16
        let channels: UInt16
        let sampleRate: UInt32
        let bitsPerSample: UInt16
        let blockAlign: UInt16
        let dataOffset: Int
        let dataLength: Int
    }

    /// Parses RIFF/WAVE `fmt ` and `data` chunks for standard uncompressed PCM WAV files (format tag 1).
    private static func parseRawPCMWAV(_ data: Data) -> PCMWAVLayout? {
        guard data.count >= 44 else { return nil }
        return data.withUnsafeBytes { raw -> PCMWAVLayout? in
            guard raw[0] == 0x52, raw[1] == 0x49, raw[2] == 0x46, raw[3] == 0x46,  // "RIFF"
                raw[8] == 0x57, raw[9] == 0x41, raw[10] == 0x56, raw[11] == 0x45   // "WAVE"
            else { return nil }

            func readUInt16LE(at offset: Int) -> UInt16 {
                UInt16(raw[offset]) | (UInt16(raw[offset + 1]) << 8)
            }
            func readUInt32LE(at offset: Int) -> UInt32 {
                UInt32(raw[offset])
                    | (UInt32(raw[offset + 1]) << 8)
                    | (UInt32(raw[offset + 2]) << 16)
                    | (UInt32(raw[offset + 3]) << 24)
            }

            var audioFormat: UInt16 = 0
            var channels: UInt16 = 0
            var sampleRate: UInt32 = 0
            var bitsPerSample: UInt16 = 0
            var blockAlign: UInt16 = 0
            var foundFmt = false
            var dataOffset = 0
            var dataLength = 0
            var foundData = false

            var cursor = 12
            while cursor + 8 <= raw.count {
                let c0 = raw[cursor], c1 = raw[cursor + 1], c2 = raw[cursor + 2], c3 = raw[cursor + 3]
                let chunkSize = Int(readUInt32LE(at: cursor + 4))
                let chunkStart = cursor + 8
                guard chunkSize >= 0, chunkStart + chunkSize <= raw.count else { break }

                if c0 == 0x66, c1 == 0x6D, c2 == 0x74, c3 == 0x20, chunkSize >= 16 {  // "fmt "
                    audioFormat = readUInt16LE(at: chunkStart)
                    channels = readUInt16LE(at: chunkStart + 2)
                    sampleRate = readUInt32LE(at: chunkStart + 4)
                    blockAlign = readUInt16LE(at: chunkStart + 12)
                    bitsPerSample = readUInt16LE(at: chunkStart + 14)
                    foundFmt = true
                } else if c0 == 0x64, c1 == 0x61, c2 == 0x74, c3 == 0x61 {  // "data"
                    dataOffset = chunkStart
                    dataLength = chunkSize
                    foundData = true
                    if foundFmt { break }
                }
                cursor = chunkStart + chunkSize + (chunkSize & 1)
            }

            guard foundFmt, foundData, audioFormat == 1, channels > 0, sampleRate > 0, blockAlign > 0 else {
                return nil
            }
            return PCMWAVLayout(
                audioFormat: audioFormat,
                channels: channels,
                sampleRate: sampleRate,
                bitsPerSample: bitsPerSample,
                blockAlign: blockAlign,
                dataOffset: dataOffset,
                dataLength: dataLength
            )
        }
    }

    private static func sliceRawPCMWAV(
        at sourceURL: URL,
        splitAtSeconds: TimeInterval,
        minimumSegmentDuration: TimeInterval
    ) throws -> SlicedAudioSegments? {
        let sourceData = try Data(contentsOf: sourceURL, options: .mappedIfSafe)
        guard let layout = parseRawPCMWAV(sourceData) else { return nil }

        let bytesPerFrame = Int(layout.blockAlign)
        let totalFrames = layout.dataLength / bytesPerFrame
        guard totalFrames > 0 else {
            return SlicedAudioSegments(leadingURL: nil, trailingURL: nil, totalDuration: 0)
        }

        let sampleRate = Double(layout.sampleRate)
        let totalDuration = Double(totalFrames) / sampleRate
        let clampedSplit = min(max(0, splitAtSeconds), totalDuration)
        let splitFrame = Int((clampedSplit * sampleRate).rounded())
        let minFrames = Int((minimumSegmentDuration * sampleRate).rounded())

        let tempDir = FileManager.default.temporaryDirectory
        let baseName = "voiceink-split-\(UUID().uuidString)"

        let leadingURL: URL?
        if splitFrame >= minFrames {
            let url = tempDir.appendingPathComponent("\(baseName)-content.wav")
            let byteCount = splitFrame * bytesPerFrame
            let pcmSlice = sourceData.subdata(in: layout.dataOffset..<(layout.dataOffset + byteCount))
            try buildPCMWAVData(layout: layout, pcmBytes: pcmSlice).write(to: url, options: .atomic)
            leadingURL = url
        } else {
            leadingURL = nil
        }

        let trailingFrames = totalFrames - splitFrame
        let trailingURL: URL?
        if trailingFrames >= minFrames {
            let url = tempDir.appendingPathComponent("\(baseName)-instruction.wav")
            let startByte = layout.dataOffset + splitFrame * bytesPerFrame
            let byteCount = trailingFrames * bytesPerFrame
            let pcmSlice = sourceData.subdata(in: startByte..<(startByte + byteCount))
            try buildPCMWAVData(layout: layout, pcmBytes: pcmSlice).write(to: url, options: .atomic)
            trailingURL = url
        } else {
            trailingURL = nil
        }

        return SlicedAudioSegments(
            leadingURL: leadingURL,
            trailingURL: trailingURL,
            totalDuration: totalDuration
        )
    }

    private static func buildPCMWAVData(layout: PCMWAVLayout, pcmBytes: Data) -> Data {
        var wav = Data(capacity: 44 + pcmBytes.count)
        let dataSize = UInt32(pcmBytes.count)
        let riffSize = UInt32(36) &+ dataSize
        let byteRate = layout.sampleRate * UInt32(layout.blockAlign)

        func appendLE16(_ v: UInt16) {
            var le = v.littleEndian
            withUnsafeBytes(of: &le) { wav.append(contentsOf: $0) }
        }
        func appendLE32(_ v: UInt32) {
            var le = v.littleEndian
            withUnsafeBytes(of: &le) { wav.append(contentsOf: $0) }
        }

        wav.append(contentsOf: [0x52, 0x49, 0x46, 0x46])  // "RIFF"
        appendLE32(riffSize)
        wav.append(contentsOf: [0x57, 0x41, 0x56, 0x45])  // "WAVE"
        wav.append(contentsOf: [0x66, 0x6D, 0x74, 0x20])  // "fmt "
        appendLE32(16)
        appendLE16(layout.audioFormat)
        appendLE16(layout.channels)
        appendLE32(layout.sampleRate)
        appendLE32(byteRate)
        appendLE16(layout.blockAlign)
        appendLE16(layout.bitsPerSample)
        wav.append(contentsOf: [0x64, 0x61, 0x74, 0x61])  // "data"
        appendLE32(dataSize)
        wav.append(pcmBytes)
        return wav
    }

    /// Fast O(1) WAV header duration lookup (<0.05ms, avoids AVURLAsset CoreMedia probing).
    static func fastWAVDurationSeconds(at url: URL) -> TimeInterval? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let header = try? handle.read(upToCount: 4096), header.count >= 44 else { return nil }
        return header.withUnsafeBytes { raw -> TimeInterval? in
            guard raw[0] == 0x52, raw[1] == 0x49, raw[2] == 0x46, raw[3] == 0x46,
                raw[8] == 0x57, raw[9] == 0x41, raw[10] == 0x56, raw[11] == 0x45
            else { return nil }
            func readUInt32LE(at offset: Int) -> UInt32 {
                UInt32(raw[offset])
                    | (UInt32(raw[offset + 1]) << 8)
                    | (UInt32(raw[offset + 2]) << 16)
                    | (UInt32(raw[offset + 3]) << 24)
            }
            var byteRate: UInt32 = 0
            var cursor = 12
            while cursor + 8 <= raw.count {
                let c0 = raw[cursor], c1 = raw[cursor + 1], c2 = raw[cursor + 2], c3 = raw[cursor + 3]
                let chunkSize = Int(readUInt32LE(at: cursor + 4))
                let chunkStart = cursor + 8
                if c0 == 0x66, c1 == 0x6D, c2 == 0x74, c3 == 0x20, chunkSize >= 16, chunkStart + 12 <= raw.count {
                    byteRate = readUInt32LE(at: chunkStart + 8)
                } else if c0 == 0x64, c1 == 0x61, c2 == 0x74, c3 == 0x61 {
                    guard byteRate > 0, chunkSize >= 0 else { return nil }
                    return Double(chunkSize) / Double(byteRate)
                }
                guard chunkSize >= 0, chunkStart + chunkSize <= raw.count else { break }
                cursor = chunkStart + chunkSize + (chunkSize & 1)
            }
            return nil
        }
    }
}
