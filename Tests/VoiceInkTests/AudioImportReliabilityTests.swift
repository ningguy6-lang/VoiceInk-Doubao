import AVFoundation
import Foundation
import SwiftData
import Testing
@testable import VoiceInk

struct AudioImportReliabilityTests {
    @Test @MainActor func cancelledAttemptFinishingAfterRetryCannotPublishAgain() async throws {
        let fixture = try ImportFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let started = AsyncStream.makeStream(of: Void.self)
        var releaseOldAttempt: CheckedContinuation<Void, Never>?
        var oldFile: URL?
        let manager = fixture.manager
        let old = try #require(manager.startProcessing(modelContext: fixture.context, recordingsDirectory: fixture.recordings) {
            _, url in
            oldFile = url
            try Data([1]).write(to: url)
            await withCheckedContinuation { continuation in
                releaseOldAttempt = continuation
                started.continuation.yield()
            }
            // Simulate a provider that returns a result after cancellation.
            return Transcription(text: "stale", duration: 1)
        })
        var iterator = started.stream.makeAsyncIterator()
        _ = await iterator.next()
        manager.cancelProcessing()
        #expect(manager.hasPendingItems)

        let retry = try #require(manager.startProcessing(modelContext: fixture.context, recordingsDirectory: fixture.recordings) {
            _, url in
            try Data([2]).write(to: url)
            return Transcription(text: "retry", duration: 1)
        })
        await retry.value
        releaseOldAttempt?.resume()
        await old.value

        let rows = try fixture.context.fetch(FetchDescriptor<Transcription>())
        #expect(rows.map(\.text) == ["retry"])
        #expect(rows.first?.transcriptionStatus == TranscriptionStatus.completed.rawValue)
        #expect(manager.queue.first?.status == .completed)
        #expect(manager.lastCompletedItemId == manager.queue.first?.id)
        let saved = try #require(rows.first?.audioFileURL.flatMap(URL.init(string:)))
        #expect(try Data(contentsOf: saved) == Data([2]))
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.recordings.path) == [saved.lastPathComponent])
        let discarded = try #require(oldFile)
        #expect(!FileManager.default.fileExists(atPath: discarded.path))
        #expect(try Data(contentsOf: fixture.source) == Data([0]))
    }

    @Test @MainActor func failureAndProviderCancellationReleaseWorkingFiles() async throws {
        let fixture = try ImportFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        var workingFiles: [URL] = []
        let manager = fixture.manager
        let first = try #require(manager.startProcessing(modelContext: fixture.context, recordingsDirectory: fixture.recordings) {
            _, url in
            workingFiles.append(url)
            try Data([3]).write(to: url)
            throw CocoaError(.fileReadCorruptFile)
        })
        await first.value
        let item = try #require(manager.queue.first)
        guard case .failed = item.status else { Issue.record("Expected a retryable import failure"); return }
        manager.retryItem(id: item.id)
        let second = try #require(manager.startProcessing(modelContext: fixture.context, recordingsDirectory: fixture.recordings) {
            _, url in
            workingFiles.append(url)
            try Data([4]).write(to: url)
            if workingFiles.count == 2 { throw CancellationError() }
            throw CocoaError(.fileReadCorruptFile)
        })
        await second.value
        #expect(!manager.isProcessingQueue)
        #expect(item.status == .pending)
        #expect(workingFiles.count == 2)
        #expect(workingFiles.allSatisfy { !FileManager.default.fileExists(atPath: $0.path) })
        #expect(try fixture.context.fetchCount(FetchDescriptor<Transcription>()) == 0)
    }

    @Test func stereoImportRetainsTheLastFramesAndRelativeVolume() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("input.caf")
        let output = root.appendingPathComponent("result.wav")
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2))
        // Two full output blocks followed by a partial block.
        let frames: AVAudioFrameCount = 3 * (2 * 16_384 + 311)
        do {
            let file = try AVAudioFile(forWriting: source, settings: format.settings)
            let input = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
            let channels = try #require(input.floatChannelData)
            input.frameLength = frames
            for i in 0..<Int(frames) {
                let value: Float = i < Int(frames) / 2 ? 0.125 : -0.5
                channels[0][i] = value
                channels[1][i] = value
            }
            try file.write(from: input)
        }
        let duration = try await AudioProcessor().prepareWAV(from: source, to: output)
        let result = try AVAudioFile(forReading: output)
        #expect(result.fileFormat.sampleRate == 16_000)
        #expect(result.fileFormat.channelCount == 1)
        #expect(result.fileFormat.commonFormat == .pcmFormatInt16)
        #expect(result.length == Int64(frames / 3))
        #expect(abs(duration - Double(result.length) / 16_000) < 0.0001)
        let samples = try #require(AVAudioPCMBuffer(pcmFormat: result.processingFormat, frameCapacity: AVAudioFrameCount(result.length)))
        try result.read(into: samples)
        let channel = try #require(samples.floatChannelData?[0])
        let tail = channel[Int(result.length) - 100]
        #expect(tail < -0.75)
        #expect(abs(channel[1_000] / tail + 0.25) < 0.005)
    }
}

@MainActor
private struct ImportFixture {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    var source: URL { root.appendingPathComponent("source.wav") }
    var recordings: URL { root.appendingPathComponent("Recordings") }
    let manager = AudioTranscriptionManager()
    let container: ModelContainer
    var context: ModelContext { container.mainContext }

    init() throws {
        container = try ModelContainer(for: Transcription.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data([0]).write(to: source)
        manager.addToQueue(urls: [source])
    }
}
