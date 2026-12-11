import AVFoundation
import Foundation

enum AudioFileChunkTranscriber {
    static func maximumSeconds(for provider: ModelProvider) -> Int {
        provider == .deepSeek ? 120 : 300
    }

    /// Recognize import and history files sequentially, retaining the original archive.
    static func transcribe(
        _ url: URL, maximumSeconds: Int, language: String,
        recognize: (URL) async throws -> String
    ) async throws -> String {
        try Task.checkCancellation()
        guard maximumSeconds > 0 else { throw AudioProcessor.AudioProcessingError.invalidAudioFile }
        var normalizedCopy: URL?
        defer { if let normalizedCopy { try? FileManager.default.removeItem(at: normalizedCopy) } }
        let input: AVAudioFile
        let workingURL: URL
        if let source = try? AVAudioFile(forReading: url, commonFormat: .pcmFormatInt16, interleaved: true),
           (source.fileFormat.commonFormat == .pcmFormatInt16 && source.fileFormat.channelCount == 1
                && source.fileFormat.sampleRate == AudioProcessor.AudioFormat.targetSampleRate)
                || Double(source.length) / source.processingFormat.sampleRate <= Double(maximumSeconds) {
            input = source
            workingURL = url
        } else {
            // Legacy history files may use a different rate, channel layout or container.
            workingURL = FileManager.default.temporaryDirectory.appendingPathComponent("voiceink-normalized-\(UUID()).wav")
            normalizedCopy = workingURL
            _ = try await AudioProcessor().prepareWAV(from: url, to: workingURL)
            input = try AVAudioFile(forReading: workingURL, commonFormat: .pcmFormatInt16, interleaved: true)
        }
        guard input.length > 0 else { throw AudioProcessor.AudioProcessingError.invalidAudioFile }
        let limit = AVAudioFramePosition(input.processingFormat.sampleRate * Double(maximumSeconds))
        if input.length <= limit {
            let text = try await recognize(workingURL)
            try Task.checkCancellation()
            return text
        }

        var text = ""
        var start: AVAudioFramePosition = 0
        while start < input.length {
            try Task.checkCancellation()
            let end = try nextBoundary(in: input, start: start, limit: limit)
            let file = FileManager.default.temporaryDirectory.appendingPathComponent("voiceink-chunk-\(UUID()).wav")
            defer { try? FileManager.default.removeItem(at: file) }
            try AudioFileSlicer.writeSlice(from: input, startFrame: start, frameCount: end - start, to: file)
            let part = try await recognize(file).trimmingCharacters(in: .whitespacesAndNewlines)
            try Task.checkCancellation()
            if let first = part.first, let last = text.last,
               needsSpace(after: last, before: first, language: language) {
                text.append(" ")
            }
            text.append(part)
            start = end
        }
        return text
    }

    private static func nextBoundary(
        in input: AVAudioFile, start: AVAudioFramePosition, limit: AVAudioFramePosition
    ) throws -> AVAudioFramePosition {
        guard input.length - start > limit else { return input.length }
        let rate = AVAudioFramePosition(input.processingFormat.sampleRate)
        // Leave at least one second for the last request when the source barely exceeds a limit.
        let end = min(start + limit, input.length - min(rate, limit / 2))
        let window = max(1, Int(rate / 50)) // 20 ms
        let searchFrames = Int(min(2 * rate, (end - start) / 4)) / window * window
        guard searchFrames >= window else { return end }
        let capacity = AVAudioFrameCount(min(searchFrames, 4096))
        guard let buffer = AVAudioPCMBuffer(pcmFormat: input.processingFormat, frameCapacity: capacity),
              let samples = buffer.int16ChannelData?[0] else { throw CocoaError(.fileReadUnknown) }
        let offset = end - AVAudioFramePosition(searchFrames)
        input.framePosition = offset

        var consumed = 0
        var energy: Int64 = 0
        var bestEnergy = Int64.max
        var bestWindowEnd = end
        while consumed < searchFrames {
            let count = min(capacity, AVAudioFrameCount(searchFrames - consumed))
            try input.read(into: buffer, frameCount: count)
            guard buffer.frameLength > 0 else { throw CocoaError(.fileReadCorruptFile) }
            for i in 0..<Int(buffer.frameLength) {
                let sample = Int64(samples[i])
                energy += sample * sample
                consumed += 1
                if consumed.isMultiple(of: window) {
                    if energy <= bestEnergy {
                        bestEnergy = energy
                        bestWindowEnd = offset + AVAudioFramePosition(consumed)
                    }
                    energy = 0
                }
            }
        }
        return bestWindowEnd == end ? end : bestWindowEnd - AVAudioFramePosition(window / 2)
    }

    private static func needsSpace(after last: Character, before first: Character, language: String) -> Bool {
        if [".", ",", "!", "?", ":", ";", "…"].contains(first) { return false }
        // Latin words can also occur in Chinese or Japanese transcripts, including auto-detected input.
        if last.isASCII && first.isASCII { return true }
        if ["zh", "yue", "ja"].contains(language.components(separatedBy: "-")[0]) { return false }
        let unspacedScripts = #"[\p{Han}\p{Hiragana}\p{Katakana}\u3000-\u303F\uFF01-\uFF60]"#
        return String([last, first]).range(of: unspacedScripts, options: .regularExpression) == nil
    }
}
