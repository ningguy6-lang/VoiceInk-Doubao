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
}
