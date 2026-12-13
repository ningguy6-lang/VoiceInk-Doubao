import AppKit
import Foundation
import OSLog
import SwiftData

@MainActor
final class TranscriptionAutoCleanupService {
    static let shared = TranscriptionAutoCleanupService()

    private let logger = Logger(subsystem: "com.prakashjoshipax.voiceink", category: "TranscriptionAutoCleanupService")
    private var modelContext: ModelContext?
    // Debug and Release share Recordings. Either process may still be writing an unindexed WAV.
    private let oldestRunningLaunch: Date

    private var recordingsDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("com.prakashjoshipax.VoiceInk")
            .appendingPathComponent("Recordings")
    }

    private init() {
        oldestRunningLaunch = VoiceInkLauncher.runningCopies.reduce(NSRunningApplication.current.launchDate ?? .distantPast) {
            min($0, $1.launchDate ?? .distantPast)
        }
    }

    func startMonitoring(modelContext: ModelContext) {
        self.modelContext = modelContext

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleTranscriptionCompleted(_:)),
            name: .transcriptionCompleted,
            object: nil
        )

        if UserDefaults.standard.bool(forKey: CleanupSettingsKeys.isTranscriptionCleanupEnabled) {
            let modelContainer = modelContext.container
            Task { [weak self] in
                let worker = await Self.makeWorker(modelContainer: modelContainer)
                guard let self else { return }
                await self.sweepOldTranscriptions(worker: worker)
                await self.cleanupOrphanAudioFiles(worker: worker)
            }
        }
    }

    func stopMonitoring() {
        NotificationCenter.default.removeObserver(self, name: .transcriptionCompleted, object: nil)
    }

    func runManualCleanup(modelContext: ModelContext) async {
        let worker = await Self.makeWorker(modelContainer: modelContext.container)
        await sweepOldTranscriptions(worker: worker)
    }

    @objc private func handleTranscriptionCompleted(_ notification: Notification) {
        let isEnabled = UserDefaults.standard.bool(forKey: CleanupSettingsKeys.isTranscriptionCleanupEnabled)
        guard isEnabled else { return }

        let minutes = UserDefaults.standard.integer(forKey: CleanupSettingsKeys.transcriptionRetentionMinutes)
        if minutes > 0 {
            if let modelContext = self.modelContext {
                let modelContainer = modelContext.container
                Task { [weak self] in
                    let worker = await Self.makeWorker(modelContainer: modelContainer)
                    await self?.sweepOldTranscriptions(worker: worker)
                }
            }
            return
        }

        guard let transcription = notification.object as? Transcription,
            let modelContext = self.modelContext
        else {
            logger.error("Invalid transcription or missing model context")
            return
        }

        let audioURL = transcription.audioFileURL.flatMap(URL.init(string:))
        modelContext.delete(transcription)

        do {
            try modelContext.save()
            if let audioURL {
                do {
                    try FileManager.default.removeItem(at: audioURL)
                } catch {
                    logger.error("Failed to delete audio file: \(error, privacy: .private)")
                }
            }
            NotificationCenter.default.post(name: .transcriptionDeleted, object: nil)
        } catch {
            logger.error("Failed to save after transcription deletion: \(error, privacy: .private)")
        }
    }

    private func sweepOldTranscriptions(worker: TranscriptionCleanupWorker) async {
        guard UserDefaults.standard.bool(forKey: CleanupSettingsKeys.isTranscriptionCleanupEnabled) else {
            return
        }

        let retentionMinutes = UserDefaults.standard.integer(forKey: CleanupSettingsKeys.transcriptionRetentionMinutes)
        let effectiveMinutes = max(retentionMinutes, 0)

        let cutoffDate = Date().addingTimeInterval(-TimeInterval(effectiveMinutes) * 60)

        do {
            let deletedCount = try await worker.sweepOldTranscriptions(before: cutoffDate, protectingPendingSince: oldestRunningLaunch)
            if deletedCount > 0 {
                logger.notice("Cleaned up \(deletedCount, privacy: .public) old transcription(s)")
                NotificationCenter.default.post(name: .transcriptionDeleted, object: nil)
            }
        } catch {
            logger.error("Failed during transcription cleanup: \(error, privacy: .private)")
        }
    }

    /// Deletes audio files in Recordings directory that have no corresponding Transcription record
    private func cleanupOrphanAudioFiles(worker: TranscriptionCleanupWorker) async {
        guard UserDefaults.standard.bool(forKey: CleanupSettingsKeys.isTranscriptionCleanupEnabled) else {
            return
        }

        do {
            let deletedCount = try await worker.cleanupOrphanAudioFiles(in: recordingsDirectory, before: oldestRunningLaunch)
            if deletedCount > 0 {
                logger.notice("Cleaned up \(deletedCount, privacy: .public) orphan audio file(s)")
            }
        } catch {
            logger.error("Failed during orphan audio cleanup: \(error, privacy: .private)")
        }
    }

    private nonisolated static func makeWorker(
        modelContainer: ModelContainer
    ) async -> TranscriptionCleanupWorker {
        await Task.detached(priority: .utility) {
            TranscriptionCleanupWorker(modelContainer: modelContainer)
        }.value
    }
}

@ModelActor
actor TranscriptionCleanupWorker {
    func sweepOldTranscriptions(before cutoffDate: Date, protectingPendingSince launch: Date) throws -> Int {
        let descriptor = FetchDescriptor<Transcription>(
            predicate: #Predicate<Transcription> { transcription in
                transcription.timestamp < cutoffDate && (transcription.timestamp < launch
                    || transcription.transcriptionStatus == nil || transcription.transcriptionStatus != "pending")
            }
        )
        let transcriptions = try modelContext.fetch(descriptor)

        guard !transcriptions.isEmpty else { return 0 }
        let audioURLs = transcriptions.compactMap { $0.audioFileURL.flatMap(URL.init(string:)) }
        for transcription in transcriptions { modelContext.delete(transcription) }
        try modelContext.save()
        for url in audioURLs {
            try? FileManager.default.removeItem(at: url)
        }
        return transcriptions.count
    }

    func cleanupOrphanAudioFiles(in recordingsDirectory: URL, before launch: Date) throws -> Int {
        guard FileManager.default.fileExists(atPath: recordingsDirectory.path) else { return 0 }
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .attributeModificationDateKey]
        let filesInDirectory = try FileManager.default.contentsOfDirectory(
            at: recordingsDirectory, includingPropertiesForKeys: Array(keys)
        )
        var descriptor = FetchDescriptor<Transcription>()
        descriptor.propertiesToFetch = [\.audioFileURL]

        let transcriptions = try modelContext.fetch(descriptor)
        let referencedFiles = Set(
            transcriptions.compactMap { transcription -> String? in
                guard let urlString = transcription.audioFileURL,
                    let url = URL(string: urlString)
                else { return nil }
                return url.lastPathComponent
            })

        var deletedCount = 0
        for fileURL in filesInDirectory where !referencedFiles.contains(fileURL.lastPathComponent) {
            do {
                let values = try fileURL.resourceValues(forKeys: keys)
                guard values.isRegularFile == true, SupportedMedia.isSupported(url: fileURL),
                    let lastChange = values.attributeModificationDate,
                    lastChange < launch else { continue }
                try FileManager.default.removeItem(at: fileURL)
                deletedCount += 1
            } catch {
                // Orphan cleanup is best-effort; continue with the remaining files.
            }
        }
        return deletedCount
    }
}
