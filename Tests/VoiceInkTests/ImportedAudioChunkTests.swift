import AVFoundation
import Foundation
import SwiftData
import Testing
@testable import VoiceInk

struct ImportedAudioChunkTests {
    @Test func largeWAVUses64BitLengthsAndCancellationPreservesPriorOutput() async throws {
        let format = try #require(AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000,
                                                channels: 1, interleaved: true))
        let large = AudioProcessor.AudioFormat.wavSettings(for: format, frames: 2_200_000_000)
        #expect(large[AVAudioFileTypeKey] as? AudioFileTypeID == kAudioFileRF64Type)
        let original = try write([37])
        defer { try? FileManager.default.removeItem(at: original) }
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await AudioProcessor().prepareWAV(from: original, to: original)
        }
        await #expect(throws: CancellationError.self) { _ = try await task.value }
        #expect(try read(original) == [37])
    }

    @Test func chunkBoundariesPreserveEverySampleAndGlobalOrder() async throws {
        var samples = (0..<(80_000 + 37)).map { Int16(1_000 + $0 % 12_000) }
        for i in 25_000..<26_500 { samples[i] = 0 }
        let url = try write(samples)
        defer { try? FileManager.default.removeItem(at: url) }
        var parts = [[Int16]]()
        var previous: URL?
        let transcript = try await AudioFileChunkTranscriber.transcribe(url, maximumSeconds: 2, language: "auto") { part in
            #expect(part != url)
            if let previous { #expect(!FileManager.default.fileExists(atPath: previous.path)) }
            previous = part
            parts.append(try read(part))
            return ["第一段", "第二段", "第三段"][parts.count - 1]
        }
        #expect(parts.count == 3)
        #expect(parts.allSatisfy { !$0.isEmpty && $0.count <= 32_000 })
        #expect((25_000..<26_500).contains(parts[0].count))
        #expect(parts.flatMap { $0 }.elementsEqual(samples))
        #expect(transcript == "第一段第二段第三段")
        #expect(previous.map { !FileManager.default.fileExists(atPath: $0.path) } == true)
    }

    @Test func exactLimitPassesOriginalAndOneExtraFrameGetsAnIntactFinalSegment() async throws {
        #expect(AudioFileChunkTranscriber.maximumSeconds(for: .deepSeek) == 120)
        let original = try write([Int16](repeating: 7, count: 32_000))
        defer { try? FileManager.default.removeItem(at: original) }
        let short = try await AudioFileChunkTranscriber.transcribe(original, maximumSeconds: 2, language: "en") { part in
            #expect(part == original)
            return "as spoken"
        }
        #expect(short == "as spoken")

        let long = try write([Int16](repeating: 7, count: 32_000) + [-123])
        defer { try? FileManager.default.removeItem(at: long) }
        var lengths = [Int]()
        var lastSample: Int16?
        let joined = try await AudioFileChunkTranscriber.transcribe(long, maximumSeconds: 2, language: "en") { part in
            let pcm = try read(part)
            lengths.append(pcm.count)
            lastSample = pcm.last
            return lengths.count == 1 ? "first" : "second"
        }
        #expect(lengths == [16_001, 16_000])
        #expect(lastSample == -123)
        #expect(joined == "first second")
    }

    @Test func olderLongArchivesAreNormalizedBeforeChunking() async throws {
        let url = try write([Int16](repeating: 547, count: 24_000), rate: 8_000)
        defer { try? FileManager.default.removeItem(at: url) }
        var frames: Int64 = 0
        var calls = 0
        _ = try await AudioFileChunkTranscriber.transcribe(url, maximumSeconds: 2, language: "en") { part in
            let file = try AVAudioFile(forReading: part)
            #expect(part != url)
            #expect(file.fileFormat.sampleRate == 16_000)
            #expect(file.length <= 32_000)
            calls += 1
            frames += file.length
            return ""
        }
        #expect(calls == 2)
        #expect(frames == 48_000)
        #expect(try AVAudioFile(forReading: url).length == 24_000)
    }

    @Test func quietWindowSearchSurvivesShortReadsAfterSeeking() async throws {
        let samples = [Int16](repeating: 53, count: 23 * 16_000 + 19)
        let url = try write(samples)
        defer { try? FileManager.default.removeItem(at: url) }
        var lengths = [Int64]()
        _ = try await AudioFileChunkTranscriber.transcribe(url, maximumSeconds: 20, language: "en") { part in
            lengths.append(try AVAudioFile(forReading: part).length)
            return ""
        }
        #expect(lengths == [320_000, 48_019])
    }

    @Test func providerFailureAndCancellationCleanUpEveryCompletedOrInFlightSlice() async throws {
        let url = try write([Int16](repeating: 7, count: 80_037))
        defer { try? FileManager.default.removeItem(at: url) }
        var files = [URL]()
        await #expect(throws: CocoaError.self) {
            _ = try await AudioFileChunkTranscriber.transcribe(url, maximumSeconds: 2, language: "en") { part in
                files.append(part)
                if files.count == 2 { throw CocoaError(.fileReadUnknown) }
                return "first"
            }
        }
        #expect(files.count == 2)
        #expect(files.allSatisfy { !FileManager.default.fileExists(atPath: $0.path) })
        let task = Task {
            var urls = [URL]()
            do {
                _ = try await AudioFileChunkTranscriber.transcribe(url, maximumSeconds: 2, language: "en") { part in
                    urls.append(part)
                    withUnsafeCurrentTask { $0?.cancel() }
                    return "discard"
                }
                Issue.record("Expected cancellation between chunks")
            } catch is CancellationError {}
            return urls
        }
        let cancelled = try await task.value
        #expect(cancelled.count == 1)
        #expect(cancelled.allSatisfy { !FileManager.default.fileExists(atPath: $0.path) })
        #expect(FileManager.default.fileExists(atPath: url.path))
    }

    @Test @MainActor func failedMiddleChunkAndRetryPublishOneCompleteRecording() async throws {
        let source = try write([Int16](repeating: 1234, count: 80_037))
        let archive = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer {
            try? FileManager.default.removeItem(at: source)
            try? FileManager.default.removeItem(at: archive)
        }
        let container = try ModelContainer(for: Transcription.self,
                                          configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let context = container.mainContext
        let manager = AudioTranscriptionManager()
        manager.addToQueue(urls: [source])
        let item = try #require(manager.queue.first)
        var fail = true
        let process: @MainActor (AudioFileQueueItem, URL) async throws -> Transcription = { item, working in
            let duration = try await AudioProcessor().prepareWAV(from: item.url, to: working)
            var calls = 0
            let text = try await AudioFileChunkTranscriber.transcribe(working, maximumSeconds: 2, language: "en") { _ in
                calls += 1
                if fail && calls == 2 { throw CocoaError(.fileReadUnknown) }
                return String(calls)
            }
            return Transcription(text: text, duration: duration)
        }
        let first = try #require(manager.startProcessing(modelContext: context, recordingsDirectory: archive, transcribe: process))
        await first.value
        #expect(try context.fetchCount(FetchDescriptor<Transcription>()) == 0)
        #expect(!FileManager.default.fileExists(atPath: archive.path))
        manager.retryItem(id: item.id)
        fail = false
        let second = try #require(manager.startProcessing(modelContext: context, recordingsDirectory: archive, transcribe: process))
        await second.value
        let rows = try context.fetch(FetchDescriptor<Transcription>())
        #expect(rows.count == 1)
        let row = try #require(rows.first)
        #expect(row.text == "1 2 3")
        #expect(row.duration == Double(80_037) / 16_000)
        let saved = try #require(row.audioFileURL.flatMap(URL.init(string:)))
        #expect(try AVAudioFile(forReading: saved).length == 80_037)
        #expect(try FileManager.default.contentsOfDirectory(atPath: archive.path) == [saved.lastPathComponent])
    }

    private func write(_ samples: [Int16], rate: Double = 16_000) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).wav")
        let format = try #require(AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: rate,
                                                channels: 1, interleaved: true))
        let file = try AVAudioFile(forWriting: url, settings: format.settings, commonFormat: .pcmFormatInt16, interleaved: true)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: UInt32(samples.count)))
        buffer.frameLength = UInt32(samples.count)
        let channel = try #require(buffer.int16ChannelData?[0])
        samples.withUnsafeBufferPointer { channel.update(from: $0.baseAddress!, count: $0.count) }
        try file.write(from: buffer)
        return url
    }

    private func read(_ url: URL) throws -> [Int16] {
        let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatInt16, interleaved: true)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 4096))
        var samples = [Int16]()
        while samples.count < file.length {
            try file.read(into: buffer)
            try #require(buffer.frameLength > 0)
            samples.append(contentsOf: UnsafeBufferPointer(start: buffer.int16ChannelData?[0], count: Int(buffer.frameLength)))
        }
        return samples
    }
}
