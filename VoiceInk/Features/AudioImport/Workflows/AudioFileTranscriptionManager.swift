import Foundation
import SwiftData
import SwiftUI
import os

@MainActor
class AudioTranscriptionManager: ObservableObject {
    static let shared = AudioTranscriptionManager()

    // MARK: - Published State

    @Published var queue: [AudioFileQueueItem] = []
    @Published var isProcessingQueue = false
    @Published var lastCompletedItemId: UUID?

    // MARK: - Private

    private var processingTask: Task<Void, Never>?
    private var processingGeneration: UInt64 = 0
    private let audioProcessor = AudioProcessor()
    private let logger = Logger(subsystem: "com.prakashjoshipax.voiceink", category: "AudioTranscriptionManager")

    // MARK: - Queue Management

    /// Add one or more audio file URLs to the queue. Invalid files are silently skipped.
    func addToQueue(urls: [URL]) {
        for url in urls {
            guard FileManager.default.fileExists(atPath: url.path) else { continue }
            guard SupportedMedia.isSupported(url: url) else { continue }

            // Avoid adding the same file path twice if it's already pending/processing
            let path = url.standardizedFileURL.path
            if queue.contains(where: { $0.url.standardizedFileURL.path == path && !$0.status.isTerminal }) {
                continue
            }

            let item = AudioFileQueueItem(url: url)
            queue.append(item)
        }
    }

    /// Remove a pending item from the queue.
    func removeFromQueue(id: UUID) {
        guard let index = queue.firstIndex(where: { $0.id == id }) else { return }
        let item = queue[index]

        // Only allow removing pending items
        guard case .pending = item.status else { return }

        queue.remove(at: index)
    }

    /// Clear all items from the queue, cancelling any in-progress work.
    func clearAll() {
        cancelProcessing()
        queue.removeAll()
        lastCompletedItemId = nil
    }

    /// Retry a failed item by resetting it to pending and re-enqueuing.
    func retryItem(id: UUID) {
        guard let item = queue.first(where: { $0.id == id }),
            case .failed = item.status
        else { return }

        item.status = .pending
    }

    /// Start processing pending items in the queue sequentially.
    func startProcessing(modelContext: ModelContext, engine: VoiceInkEngine, mode: ModeConfig) {
        let registry = TranscriptionServiceRegistry(
            modelProvider: engine.whisperModelManager,
            modelsDirectory: engine.whisperModelManager.modelsDirectory,
            modelContext: modelContext
        )
        startProcessing(modelContext: modelContext, recordingsDirectory: engine.recordingsDirectory) { item, workingURL in
            try await self.transcribeItem(
                item, to: workingURL, modelContext: modelContext, engine: engine, mode: mode, serviceRegistry: registry
            )
        } cleanup: {
            await registry.cleanup()
        }
    }

    @discardableResult
    func startProcessing(
        modelContext: ModelContext, recordingsDirectory: URL,
        transcribe: @escaping @MainActor (AudioFileQueueItem, URL) async throws -> Transcription,
        cleanup: @escaping @MainActor () async -> Void = {}
    ) -> Task<Void, Never>? {
        guard !isProcessingQueue else { return nil }
        isProcessingQueue = true
        processingGeneration &+= 1
        let generation = processingGeneration

        let task = Task {
            while !Task.isCancelled, let item = nextPendingItem() {
                item.status = .processing(phase: .loading)
                do {
                    try await processItem(
                        item, in: modelContext, recordingsDirectory: recordingsDirectory, transcribe: transcribe
                    )
                } catch {
                    // Cancel already requeued this item. A retry may now own its status.
                    if Task.isCancelled { break }
                    if error is CancellationError {
                        item.status = .pending
                        break
                    }
                    logger.error("Transcription error: \(error, privacy: .private)")
                    item.status = .failed(message: error.localizedDescription)
                }
            }
            await cleanup()
            if processingGeneration == generation {
                isProcessingQueue = false
                processingTask = nil
            }
        }
        processingTask = task
        return task
    }

    func cancelProcessing() {
        processingGeneration &+= 1
        processingTask?.cancel()
        processingTask = nil
        isProcessingQueue = false

        // Reset any in-progress items back to pending
        for item in queue {
            if case .processing = item.status {
                item.status = .pending
            }
        }
    }

    var hasPendingItems: Bool {
        queue.contains {
            if case .pending = $0.status { return true }
            return false
        }
    }

    // MARK: - Private

    private func nextPendingItem() -> AudioFileQueueItem? {
        queue.first {
            if case .pending = $0.status { return true }
            return false
        }
    }

    private func processItem(
        _ item: AudioFileQueueItem, in modelContext: ModelContext, recordingsDirectory: URL,
        transcribe: @MainActor (AudioFileQueueItem, URL) async throws -> Transcription
    ) async throws {
        let files = FileManager.default
        let name = "transcribed_\(UUID().uuidString).wav"
        let workingURL = files.temporaryDirectory.appendingPathComponent(name)
        defer { try? files.removeItem(at: workingURL) }
        let transcription = try await transcribe(item, workingURL)
        try Task.checkCancellation()

        // Publish the finished WAV and its row together, after the last suspension point.
        let permanentURL = recordingsDirectory.appendingPathComponent(name)
        try transcription.insertCompleted(withAudioAt: permanentURL, in: modelContext) {
            try files.moveItem(at: workingURL, to: permanentURL)
        }
        item.transcription = transcription
        item.status = .completed
        lastCompletedItemId = item.id
    }

    private func transcribeItem(
        _ item: AudioFileQueueItem, to workingURL: URL,
        modelContext: ModelContext, engine: VoiceInkEngine, mode: ModeConfig, serviceRegistry: TranscriptionServiceRegistry
    ) async throws -> Transcription {
        guard
            let transcriptionConfiguration = ModeRuntimeResolver.transcriptionConfiguration(
                mode: mode,
                transcriptionModelManager: engine.transcriptionModelManager
            )
        else {
            throw TranscriptionError.noModelSelected
        }
        let currentModel = transcriptionConfiguration.model

        // Phase: Processing Audio
        item.status = .processing(phase: .processingAudio)

        let accessing = item.url.startAccessingSecurityScopedResource()
        defer { if accessing { item.url.stopAccessingSecurityScopedResource() } }

        let duration = try await audioProcessor.prepareWAV(from: item.url, to: workingURL)
        try Task.checkCancellation()

        // Phase: Transcribing
        item.status = .processing(phase: .transcribing)
        let vocabulary = CustomVocabularyService.shared.loadSavedVocabulary(from: modelContext)
        let transcriptionStart = Date()
        let context = transcriptionConfiguration.requestContext.withVocabulary(vocabulary)
        var text = try await AudioFileChunkTranscriber.transcribe(
            workingURL, maximumSeconds: AudioFileChunkTranscriber.maximumSeconds(for: currentModel.provider),
            language: transcriptionConfiguration.language
        ) { chunk in
            try await serviceRegistry.transcribe(audioURL: chunk, model: currentModel, context: context)
        }
        try Task.checkCancellation()
        let transcriptionDuration = Date().timeIntervalSince(transcriptionStart)
        let modelOutput = text
        text = TranscriptionOutputFilter.filter(text, language: transcriptionConfiguration.language)
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        text = try await vocabulary.correctTranscription(text)

        let modeMetadata = transcriptionConfiguration.metadata
        let formattingConfiguration = ModeRuntimeResolver.transcriptionFormattingConfiguration(mode: mode)

        if formattingConfiguration.isTextFormattingEnabled {
            text = ParagraphFormatter.format(text)
        }

        text = WordReplacementService.shared.applyReplacements(to: text, using: modelContext)
        let cleanedText = text
        try Task.checkCancellation()

        // Handle enhancement if enabled
        let enhancementConfiguration = engine.enhancementService
            .flatMap { enhancementService in
                enhancementService.getAIService().map { aiService in
                    ModeRuntimeResolver.currentEnhancementConfiguration(
                        mode: mode,
                        enhancementService: enhancementService,
                        aiService: aiService
                    )
                }
            }

        if let enhancementService = engine.enhancementService,
            let enhancementConfiguration,
            enhancementConfiguration.isEnabled,
            enhancementService.isConfigured(for: enhancementConfiguration)
        {
            item.status = .processing(phase: .enhancing)
            do {
                let enhancementResult = try await enhancementService.enhance(
                    text,
                    configuration: enhancementConfiguration,
                    vocabulary: vocabulary
                )
                return Transcription(
                    text: cleanedText,
                    duration: duration,
                    rawText: modelOutput,
                    enhancedText: enhancementResult.text,
                    transcriptionModelName: currentModel.displayName,
                    aiEnhancementModelName: enhancementConfiguration.modelName
                        ?? enhancementConfiguration.provider?.defaultModel,
                    promptName: enhancementResult.promptName
                        ?? enhancementConfiguration.prompt?.title,
                    transcriptionDuration: transcriptionDuration,
                    enhancementDuration: enhancementResult.duration,
                    aiRequestSystemMessage: enhancementResult.systemMessage,
                    aiRequestUserMessage: enhancementResult.userMessage,
                    modeName: modeMetadata.name,
                    modeEmoji: modeMetadata.emoji
                )
            } catch {
                try Task.checkCancellation()
                if error is CancellationError { throw error }
                let failureMessage = EnhancementFailureFormatter.message(for: error)
                return Transcription(
                    text: cleanedText,
                    duration: duration,
                    rawText: modelOutput,
                    enhancedText: failureMessage,
                    transcriptionModelName: currentModel.displayName,
                    aiEnhancementModelName: enhancementConfiguration.modelName
                        ?? enhancementConfiguration.provider?.defaultModel,
                    promptName: enhancementConfiguration.prompt?.title,
                    transcriptionDuration: transcriptionDuration,
                    modeName: modeMetadata.name,
                    modeEmoji: modeMetadata.emoji
                )
            }
        } else {
            return Transcription(
                text: cleanedText,
                duration: duration,
                rawText: modelOutput,
                transcriptionModelName: currentModel.displayName,
                promptName: nil,
                transcriptionDuration: transcriptionDuration,
                modeName: modeMetadata.name,
                modeEmoji: modeMetadata.emoji
            )
        }
    }
}

enum TranscriptionError: Error, LocalizedError {
    case noModelSelected
    case transcriptionCancelled

    var errorDescription: String? {
        switch self {
        case .noModelSelected:
            return String(localized: "No transcription model selected")
        case .transcriptionCancelled:
            return String(localized: "Transcription was cancelled")
        }
    }
}
