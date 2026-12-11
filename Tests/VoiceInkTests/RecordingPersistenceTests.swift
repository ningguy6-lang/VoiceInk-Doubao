import Foundation
import SwiftData
import Testing
@testable import VoiceInk

@MainActor
struct RecordingPersistenceTests {
    @Test func retentionProtectsActiveRowsAndStillCleansLegacyHistory() async throws {
        let container = try ModelContainer(for: Transcription.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let sessionStart = Date(timeIntervalSinceReferenceDate: 1_000)
        let active = Transcription(text: "", duration: 0)
        let interrupted = Transcription(text: "", duration: 0)
        let legacy = Transcription(text: "legacy", duration: 1)
        let completed = Transcription(text: "complete", duration: 1, transcriptionStatus: .completed)
        interrupted.timestamp = sessionStart.addingTimeInterval(-1)
        legacy.transcriptionStatus = nil
        let activeID = active.id
        for row in [active, interrupted, legacy, completed] { container.mainContext.insert(row) }
        try container.mainContext.save()

        let worker = TranscriptionCleanupWorker(modelContainer: container)
        let count = try await worker.sweepOldTranscriptions(before: .distantFuture, protectingPendingSince: sessionStart)
        #expect(count == 3)
        #expect(try ModelContext(container).fetch(FetchDescriptor<Transcription>()).map(\.id) == [activeID])
    }

    @Test func orphanSweepProtectsOpenRecordingsAndOnlyDeletesUnreferencedAudio() async throws {
        let container = try ModelContainer(for: Transcription.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let worker = TranscriptionCleanupWorker(modelContainer: container)
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let subdirectory = root.appendingPathComponent("folder.wav")
        try files.createDirectory(at: subdirectory, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: root) }
        let unindexed = root.appendingPathComponent("recording.wav")
        let indexed = root.appendingPathComponent("saved.wav")
        let other = root.appendingPathComponent("notes.txt")
        for url in [unindexed, indexed, other] { try Data([1, 0]).write(to: url) }
        container.mainContext.insert(Transcription(text: "saved", duration: 1, audioFileURL: indexed.absoluteString))
        try container.mainContext.save()

        let duringRecording = try await worker.cleanupOrphanAudioFiles(in: root, before: .distantPast)
        #expect(duringRecording == 0)
        #expect(files.fileExists(atPath: unindexed.path))
        let afterRestart = try await worker.cleanupOrphanAudioFiles(in: root, before: .distantFuture)
        #expect(afterRestart == 1)
        #expect(!files.fileExists(atPath: unindexed.path))
        #expect([indexed, other, subdirectory].allSatisfy { files.fileExists(atPath: $0.path) })
    }

    @Test func aRejectedHistorySaveDiscardsOnlyTheNewAudioCopy() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: root) }
        let db = root.appendingPathComponent("history.store")
        do {
            let initial = try ModelContainer(for: Transcription.self, configurations: ModelConfiguration(url: db))
            initial.mainContext.insert(Transcription(text: "existing", duration: 1))
            try initial.mainContext.save()
        }
        let container = try ModelContainer(for: Transcription.self, configurations: ModelConfiguration(url: db, allowsSave: false))
        let source = root.appendingPathComponent("source.wav")
        let destination = root.appendingPathComponent("recordings/copy.wav")
        try Data([1, 2]).write(to: source)
        let result = Transcription(text: "retry", duration: 1)
        #expect(throws: (any Error).self) {
            try result.insertCompleted(withAudioAt: destination, in: container.mainContext) {
                try files.copyItem(at: source, to: destination)
            }
        }
        #expect(!files.fileExists(atPath: destination.path))
        #expect(try Data(contentsOf: source) == Data([1, 2]))
        #expect(try ModelContext(container).fetch(FetchDescriptor<Transcription>()).map(\.text) == ["existing"])
    }
}
