import AVFoundation
import Foundation
import SwiftData
import SwiftUI
import os

struct AudioRetranscriptionResult {
    let transcription: Transcription
    let enhancementFailure: String?
}

@MainActor
class AudioTranscriptionService: ObservableObject {
    @Published var isTranscribing = false
    @Published var currentError: TranscriptionError?

    private let modelContext: ModelContext
    private let enhancementService: AIEnhancementService?
    private let logger = Logger(subsystem: "com.prakashjoshipax.voiceink", category: "AudioTranscriptionService")
    private let serviceRegistry: TranscriptionServiceRegistry

    enum TranscriptionError: Error {
        case noAudioFile
        case transcriptionFailed
        case modelNotLoaded
        case invalidAudioFormat
    }

    init(modelContext: ModelContext, engine: VoiceInkEngine) {
        self.modelContext = modelContext
        self.enhancementService = engine.enhancementService
        self.serviceRegistry = TranscriptionServiceRegistry(
            modelProvider: engine.whisperModelManager, modelsDirectory: engine.whisperModelManager.modelsDirectory,
            modelContext: modelContext)
    }

    init(
        modelContext: ModelContext, serviceRegistry: TranscriptionServiceRegistry,
        enhancementService: AIEnhancementService?
    ) {
        self.modelContext = modelContext
        self.enhancementService = enhancementService
        self.serviceRegistry = serviceRegistry
    }

    func retranscribeAudio(from url: URL, using model: any TranscriptionModel, mode: ModeConfig? = nil) async throws
        -> AudioRetranscriptionResult
    {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw TranscriptionError.noAudioFile
        }

        isTranscribing = true
        currentError = nil
        defer { isTranscribing = false }

        do {
            let mode = mode ?? ModeManager.shared.currentEffectiveConfiguration
            let language = TranscriptionLanguageSupport.validLanguageOrFallback(
                mode?.selectedLanguage,
                for: model,
                realtimeEnabled: mode?.isRealtimeTranscriptionEnabled
            )
            let vocabulary = CustomVocabularyService.shared.loadSavedVocabulary(from: modelContext)
            let requestContext = TranscriptionRequestContext(
                language: language,
                prompt: model.provider == .whisper ? WhisperPrompt.resolvedPrompt(for: language) : nil,
                vocabulary: vocabulary,
                zoomTextPolishingEnabled: mode?.zoomTextPolishingEnabled ?? false
            )
            let modeName = (mode?.isEnabled == true) ? mode?.name : nil
            let modeEmoji = (mode?.isEnabled == true) ? mode?.icon.value : nil

            let transcriptionStart = Date()
            var text = try await AudioFileChunkTranscriber.transcribe(
                url, maximumSeconds: AudioFileChunkTranscriber.maximumSeconds(for: model.provider), language: language
            ) { chunk in
                try await self.serviceRegistry.transcribe(audioURL: chunk, model: model, context: requestContext)
            }
            let transcriptionDuration = Date().timeIntervalSince(transcriptionStart)
            let modelOutput = text
            text = TranscriptionOutputFilter.filter(text, language: language)
            text = text.trimmingCharacters(in: .whitespacesAndNewlines)
            text = try await vocabulary.correctTranscription(text)
            let formattingConfiguration = ModeRuntimeResolver.transcriptionFormattingConfiguration(mode: mode)

            if formattingConfiguration.isTextFormattingEnabled {
                text = ParagraphFormatter.format(text)
            }

            text = WordReplacementService.shared.applyReplacements(to: text, using: modelContext)

            let audioAsset = AVURLAsset(url: url)
            let duration = CMTimeGetSeconds(try await audioAsset.load(.duration))
            let recordingsDirectory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[
                0
            ]
            .appendingPathComponent("com.prakashjoshipax.VoiceInk")
            .appendingPathComponent("Recordings")

            let fileName = "retranscribed_\(UUID().uuidString).wav"
            let permanentURL = recordingsDirectory.appendingPathComponent(fileName)

            let transcription = Transcription(
                text: text, duration: duration, rawText: modelOutput, transcriptionModelName: model.displayName,
                transcriptionDuration: transcriptionDuration, modeName: modeName, modeEmoji: modeEmoji
            )
            var enhancementFailure: String?
            let enhancementConfiguration =
                enhancementService
                .flatMap { service in
                    service.getAIService().map { aiService in
                        ModeRuntimeResolver.currentEnhancementConfiguration(
                            mode: mode,
                            enhancementService: service,
                            aiService: aiService
                        )
                    }
                }

            // Apply AI enhancement if enabled
            if let enhancementService = enhancementService,
                let enhancementConfiguration,
                enhancementConfiguration.isEnabled,
                enhancementService.isConfigured(for: enhancementConfiguration)
            {
                transcription.aiEnhancementModelName = enhancementConfiguration.modelName
                    ?? enhancementConfiguration.provider?.defaultModel
                transcription.promptName = enhancementConfiguration.prompt?.title
                do {
                    let result = try await enhancementService.enhance(
                        text, configuration: enhancementConfiguration, vocabulary: vocabulary
                    )
                    transcription.enhancedText = result.text
                    transcription.promptName = result.promptName ?? transcription.promptName
                    transcription.enhancementDuration = result.duration
                    transcription.aiRequestSystemMessage = result.systemMessage
                    transcription.aiRequestUserMessage = result.userMessage
                } catch {
                    try Task.checkCancellation()
                    if error is CancellationError { throw error }
                    let description = EnhancementFailureFormatter.description(for: error)
                    transcription.enhancedText = EnhancementFailureFormatter.message(description: description)
                    enhancementFailure = description
                }
            }

            try Task.checkCancellation()
            try transcription.insertCompleted(withAudioAt: permanentURL, in: modelContext) {
                try FileManager.default.copyItem(at: url, to: permanentURL)
            }
            return AudioRetranscriptionResult(transcription: transcription, enhancementFailure: enhancementFailure)
        } catch {
            logger.error("❌ Transcription failed: \(error, privacy: .private)")
            currentError = .transcriptionFailed
            throw error
        }
    }
}
