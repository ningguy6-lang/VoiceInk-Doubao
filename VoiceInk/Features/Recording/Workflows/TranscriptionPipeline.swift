import Foundation
import SwiftData
import os

/// Handles the full post-recording pipeline:
/// transcribe → filter → vocabulary-correct → format → word-replace → AI enhance → deliver → save
@MainActor
class TranscriptionPipeline {
    struct AssistantHooks {
        let isFollowUp: Bool
        let sendFollowUp: (String, Transcription) async -> Void
        let startResponse: (String, EnhancementRuntimeConfiguration) async -> Void
        let showResponse: (String, String?) async -> Void
        let failResponse: (String) async -> Void

        static let inactive = AssistantHooks(
            isFollowUp: false,
            sendFollowUp: { _, _ in },
            startResponse: { _, _ in },
            showResponse: { _, _ in },
            failResponse: { _ in }
        )
    }

    struct InstructionSplitInput {
        let splitTimestamp: TimeInterval?
        let leadingStreamingTask: Task<String, Error>?
        let leadingSession: TranscriptionSession?

        static let none = InstructionSplitInput(
            splitTimestamp: nil,
            leadingStreamingTask: nil,
            leadingSession: nil
        )

        @MainActor
        func cancelLeading() {
            leadingStreamingTask?.cancel()
            leadingSession?.cancel()
        }
    }

    private let modelContext: ModelContext
    private let serviceRegistry: TranscriptionServiceRegistry
    private let enhancementService: AIEnhancementService?
    private let delivery = TranscriptionDelivery()
    private let logger = Logger(subsystem: "com.prakashjoshipax.voiceink", category: "TranscriptionPipeline")

    init(
        modelContext: ModelContext,
        serviceRegistry: TranscriptionServiceRegistry,
        enhancementService: AIEnhancementService?
    ) {
        self.modelContext = modelContext
        self.serviceRegistry = serviceRegistry
        self.enhancementService = enhancementService
    }

    /// Run the full pipeline for a given transcription record.
    /// - Parameters:
    ///   - transcription: The pending Transcription SwiftData object to populate and save.
    ///   - audioURL: The recorded audio file.
    ///   - transcriptionConfiguration: Mode-resolved transcription engine settings for this phase.
    ///   - session: An active streaming session if one was prepared, otherwise nil.
    ///   - vocabularyPreparation: Saved vocabulary plus any screen names ready by transcription completion.
    ///   - onStateChange: Called when the pipeline moves to a new recording state (e.g. `.enhancing`).
    ///   - shouldCancel: Returns true if the user requested cancellation.
    ///   - onCancel: Called when cancellation is detected to cancel active session state.
    ///   - onDismiss: Called when delivery should close the recorder panel.
    func run(
        transcription: Transcription,
        audioURL: URL,
        recordedDuration: TimeInterval? = nil,
        transcriptionConfiguration: TranscriptionRuntimeConfiguration,
        formattingConfiguration resolveFormattingConfiguration: @escaping () -> TranscriptionFormattingConfiguration,
        session: TranscriptionSession?,
        instructionSplit: InstructionSplitInput = .none,
        triggerWordModeSelection: @escaping (String) -> String? = { _ in nil },
        enhancementConfiguration: @escaping () -> EnhancementRuntimeConfiguration?,
        instructionEnhancementConfiguration: @escaping () -> EnhancementRuntimeConfiguration? = { nil },
        vocabularyPreparation: RecordingVocabularyPreparation,
        recordingContextSnapshot: () -> RecordingContextSnapshot? = { nil },
        cancelContextCapture: () -> Void = {},
        outputConfiguration: @escaping () -> OutputRuntimeConfiguration,
        sendAfterPaste: Bool = false,
        onStateChange: @escaping (RecordingState) -> Void,
        shouldCancel: () -> Bool,
        onCancel: @escaping () async -> Void,
        onDismiss: @escaping () async -> Void,
        assistant: AssistantHooks = .inactive
    ) async {
        var prefetchedSelectedTextTask: Task<String?, Never>?
        defer {
            prefetchedSelectedTextTask?.cancel()
            cancelContextCapture()
            vocabularyPreparation.finish()
        }
        let model = transcriptionConfiguration.model
        var finalText: String?
        var responseError: String?
        var outputForDelivery: OutputRuntimeConfiguration?
        var responseConfig: EnhancementRuntimeConfiguration?

        func finishCanceledTranscription() async {
            instructionSplit.cancelLeading()
            vocabularyPreparation.finish()
            await onCancel()

            let canceledDuration: TimeInterval?
            if transcription.duration > 0 {
                canceledDuration = nil
            } else {
                let duration = await AudioFileMetadata.duration(for: audioURL)
                canceledDuration = duration > 0 ? duration : nil
            }

            transcription.markAsCanceledTranscription(
                duration: canceledDuration,
                modelName: transcription.transcriptionModelName ?? model.displayName
            )

            do {
                try modelContext.save()
            } catch {
                logger.error("Failed to save canceled transcription: \(error, privacy: .public)")
            }
        }

        if shouldCancel() {
            await finishCanceledTranscription()
            return
        }

        do {
            // Overlap selected-text capture with transcription so AX/Copy lookup finishes
            // while ASR is in flight instead of adding serial latency afterward.
            if !assistant.isFollowUp, let enhancementService {
                let shouldPrefetchSelection: Bool
                if instructionSplit.splitTimestamp != nil {
                    shouldPrefetchSelection = instructionEnhancementConfiguration()?.useSelectedTextContext == true
                } else if let currentEnhancement = enhancementConfiguration(),
                    currentEnhancement.isEnabled,
                    currentEnhancement.useSelectedTextContext,
                    enhancementService.isConfigured(for: currentEnhancement)
                {
                    shouldPrefetchSelection = true
                } else {
                    shouldPrefetchSelection = false
                }
                if shouldPrefetchSelection {
                    prefetchedSelectedTextTask = Task { @MainActor in
                        await SelectedTextService.fetchSelectedText(isEnabled: true)
                    }
                }
            }

            let transcriptionVocabulary = vocabularyPreparation.current
            let transcriptionStart = Date()
            var text: String
            var splitInstructionText: String?

            if !assistant.isFollowUp, let splitTimestamp = instructionSplit.splitTimestamp {
                let (rawContent, rawInstruction) = try await transcribeSplitSegments(
                    audioURL: audioURL,
                    splitTimestamp: splitTimestamp,
                    model: model,
                    configuration: transcriptionConfiguration,
                    trailingSession: session,
                    instructionSplit: instructionSplit,
                    vocabulary: transcriptionVocabulary
                )
                let filteredContent = TranscriptionOutputFilter.filter(
                    rawContent, language: transcriptionConfiguration.language
                ).trimmingCharacters(in: .whitespacesAndNewlines)
                let filteredInstruction = TranscriptionOutputFilter.filter(
                    rawInstruction, language: transcriptionConfiguration.language
                ).trimmingCharacters(in: .whitespacesAndNewlines)

                text = filteredContent
                splitInstructionText = filteredInstruction.isEmpty ? nil : filteredInstruction
            } else if let leadingTask = instructionSplit.leadingStreamingTask {
                // Streaming-only model where user toggled split ON then OFF: merge both streams losslessly.
                async let trailingTextTask: String = {
                    if let session {
                        return try await session.transcribe(audioURL: audioURL, vocabulary: transcriptionVocabulary)
                    }
                    return ""
                }()
                let leadingRaw = try await leadingTask.value
                let trailingRaw = try await trailingTextTask
                let combined = [
                    leadingRaw.trimmingCharacters(in: .whitespacesAndNewlines),
                    trailingRaw.trimmingCharacters(in: .whitespacesAndNewlines),
                ].filter { !$0.isEmpty }.joined(separator: " ")
                text = TranscriptionOutputFilter.filter(combined, language: transcriptionConfiguration.language)
            } else {
                if let session {
                    text = try await session.transcribe(audioURL: audioURL, vocabulary: transcriptionVocabulary)
                } else {
                    text = try await serviceRegistry.transcribe(
                        audioURL: audioURL,
                        model: model,
                        context: transcriptionConfiguration.requestContext.withVocabulary(transcriptionVocabulary)
                    )
                }
                text = TranscriptionOutputFilter.filter(text, language: transcriptionConfiguration.language)
            }

            let vocabulary = vocabularyPreparation.finish()
            let transcriptionDuration = Date().timeIntervalSince(transcriptionStart)

            if shouldCancel() {
                await finishCanceledTranscription()
                return
            }

            text = text.trimmingCharacters(in: .whitespacesAndNewlines)

            if splitInstructionText == nil, !assistant.isFollowUp,
                let processedText = triggerWordModeSelection(text)
            {
                text = processedText
            }

            text = try await vocabulary.correctTranscription(text)
            if let rawInstruction = splitInstructionText {
                let correctedInstruction = try await vocabulary.correctTranscription(rawInstruction)
                let replacedInstruction = WordReplacementService.shared.applyReplacements(
                    to: correctedInstruction, using: modelContext
                ).trimmingCharacters(in: .whitespacesAndNewlines)
                splitInstructionText = replacedInstruction.isEmpty ? nil : replacedInstruction
            }

            if shouldCancel() {
                await finishCanceledTranscription()
                return
            }

            let formattingConfiguration = resolveFormattingConfiguration()
            let resolvedEnhancementConfiguration = enhancementConfiguration()
            let resolvedOutputConfiguration = outputConfiguration()
            let modeMetadata = metadata(
                for: formattingConfiguration.mode ?? resolvedEnhancementConfiguration?.mode
                    ?? resolvedOutputConfiguration.mode ?? transcriptionConfiguration.mode
            )

            if splitInstructionText == nil && formattingConfiguration.isTextFormattingEnabled {
                text = ParagraphFormatter.format(text)
            }

            text = WordReplacementService.shared.applyReplacements(to: text, using: modelContext)
            let cleanedText = text

            let actualDuration: TimeInterval
            if let recordedDuration, recordedDuration > 0 {
                actualDuration = recordedDuration
            } else {
                actualDuration = await AudioFileMetadata.duration(for: audioURL)
            }

            if let instructionSegment = splitInstructionText {
                transcription.text = cleanedText.isEmpty
                    ? "[指令] \(instructionSegment)"
                    : "\(cleanedText)\n\n[指令] \(instructionSegment)"
            } else {
                transcription.text = cleanedText
            }
            transcription.duration = actualDuration
            transcription.transcriptionModelName = model.displayName
            transcription.transcriptionDuration = transcriptionDuration
            transcription.modeName = modeMetadata.name
            transcription.modeEmoji = modeMetadata.emoji
            finalText = cleanedText

            if !assistant.isFollowUp, let instructionSegment = splitInstructionText {
                let resolvedInstructionConfig = instructionEnhancementConfiguration()
                let shouldRespondInRecorder =
                    resolvedOutputConfiguration.outputMode == .respond
                    && resolvedInstructionConfig != nil
                outputForDelivery = resolvedOutputConfiguration
                responseConfig = shouldRespondInRecorder ? resolvedInstructionConfig : nil

                if let enhancementService, let resolvedInstructionConfig {
                    if shouldCancel() {
                        await finishCanceledTranscription()
                        return
                    }
                    onStateChange(.enhancing)
                    do {
                        defer { cancelContextCapture() }
                        if Task.isCancelled || shouldCancel() {
                            await finishCanceledTranscription()
                            return
                        }
                        let needsSelectedText = resolvedInstructionConfig.useSelectedTextContext || cleanedText.isEmpty
                        let selectedText: String?
                        if needsSelectedText {
                            if let prefetchedSelectedTextTask {
                                selectedText = await prefetchedSelectedTextTask.value
                            } else {
                                selectedText = await SelectedTextService.fetchSelectedText(isEnabled: true)
                            }
                        } else {
                            prefetchedSelectedTextTask?.cancel()
                            selectedText = nil
                        }
                        if Task.isCancelled || shouldCancel() {
                            await finishCanceledTranscription()
                            return
                        }
                        if shouldRespondInRecorder {
                            await assistant.startResponse(transcription.text, resolvedInstructionConfig)
                        }
                        var contextSnapshot = recordingContextSnapshot() ?? RecordingContextSnapshot()
                        contextSnapshot.selectedText = selectedText
                        transcription.aiEnhancementModelName =
                            resolvedInstructionConfig.modelName
                            ?? resolvedInstructionConfig.provider?.defaultModel
                        transcription.promptName = "动态语音指令"
                        let result = try await enhancementService.enhanceWithVoiceInstruction(
                            content: cleanedText,
                            instruction: instructionSegment,
                            configuration: resolvedInstructionConfig,
                            contextSnapshot: contextSnapshot,
                            vocabulary: vocabulary
                        )
                        transcription.enhancedText = result.text
                        transcription.promptName = result.promptName ?? "动态语音指令"
                        transcription.enhancementDuration = result.duration
                        transcription.aiRequestSystemMessage = result.systemMessage
                        transcription.aiRequestUserMessage = result.userMessage
                        finalText = result.text
                    } catch {
                        let errorDescription = EnhancementFailureFormatter.description(for: error)
                        let failureMessage = EnhancementFailureFormatter.message(description: errorDescription)
                        transcription.enhancedText = failureMessage
                        responseError = errorDescription
                        finalText = nil
                        await MainActor.run {
                            NotificationManager.shared.showNotification(
                                title: failureMessage,
                                type: .warning
                            )
                        }
                        if shouldCancel() {
                            await finishCanceledTranscription()
                            return
                        }
                    }
                } else {
                    let missingMessage = "指令切分后处理需要连接至少一个通用大语言模型（如 DeepSeek、OpenAI、Gemini、Ollama），请先在「AI 模型」中配置。"
                    transcription.enhancedText = missingMessage
                    responseError = missingMessage
                    finalText = nil
                    await MainActor.run {
                        NotificationManager.shared.showNotification(
                            title: missingMessage,
                            type: .warning,
                            duration: 5.0
                        )
                    }
                }
            } else if !assistant.isFollowUp {
                let shouldRespondInRecorder =
                    resolvedOutputConfiguration.outputMode == .respond
                    && resolvedEnhancementConfiguration?.isEnabled == true
                    && resolvedEnhancementConfiguration.map { configuration in
                        enhancementService?.isConfigured(for: configuration) == true
                    } == true
                outputForDelivery = resolvedOutputConfiguration
                responseConfig = shouldRespondInRecorder ? resolvedEnhancementConfiguration : nil

                let isVoiceCommandMode =
                    resolvedOutputConfiguration.outputMode == .voiceCommand
                    && resolvedEnhancementConfiguration?.isEnabled == true
                let isTranslationMode =
                    resolvedEnhancementConfiguration?.isEnabled == true
                    && resolvedEnhancementConfiguration?.targetTranslationLanguage?
                        .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
                let isSkipShortEnhancementEnabled = UserDefaults.standard.bool(forKey: "SkipShortEnhancement")
                let savedThreshold = UserDefaults.standard.integer(forKey: "ShortEnhancementWordThreshold")
                let shortEnhancementWordThreshold = savedThreshold > 0 ? savedThreshold : 3
                let shouldSkipEnhancement =
                    !shouldRespondInRecorder && !isVoiceCommandMode && !isTranslationMode
                    && isSkipShortEnhancementEnabled
                    && WordCounter.count(in: text) <= shortEnhancementWordThreshold

                if let enhancementService,
                    let resolvedEnhancementConfiguration,
                    resolvedEnhancementConfiguration.isEnabled,
                    enhancementService.isConfigured(for: resolvedEnhancementConfiguration),
                    !shouldSkipEnhancement
                {
                    if shouldCancel() {
                        await finishCanceledTranscription()
                        return
                    }

                    onStateChange(.enhancing)
                    let textForAI = text
                    do {
                        defer { cancelContextCapture() }
                        if Task.isCancelled || shouldCancel() {
                            await finishCanceledTranscription()
                            return
                        }
                        let selectedText: String?
                        if resolvedEnhancementConfiguration.useSelectedTextContext {
                            if let prefetchedSelectedTextTask {
                                selectedText = await prefetchedSelectedTextTask.value
                            } else {
                                selectedText = await SelectedTextService.fetchSelectedText(isEnabled: true)
                            }
                        } else {
                            prefetchedSelectedTextTask?.cancel()
                            selectedText = nil
                        }
                        if Task.isCancelled || shouldCancel() {
                            await finishCanceledTranscription()
                            return
                        }
                        if shouldRespondInRecorder {
                            await assistant.startResponse(textForAI, resolvedEnhancementConfiguration)
                        }
                        if Task.isCancelled || shouldCancel() {
                            await finishCanceledTranscription()
                            return
                        }
                        // Pick up OCR that finished during selection capture or response setup,
                        // without waiting for it. Clipboard text remains the recording-start snapshot.
                        var contextSnapshot = recordingContextSnapshot() ?? RecordingContextSnapshot()
                        contextSnapshot.selectedText = selectedText
                        transcription.aiEnhancementModelName =
                            resolvedEnhancementConfiguration.modelName
                            ?? resolvedEnhancementConfiguration.provider?.defaultModel
                        transcription.promptName = resolvedEnhancementConfiguration.prompt?.title
                        let enhancementResult = try await enhancementService.enhance(
                            textForAI,
                            configuration: resolvedEnhancementConfiguration,
                            contextSnapshot: contextSnapshot,
                            vocabulary: vocabulary
                        )
                        transcription.enhancedText = enhancementResult.text
                        transcription.promptName =
                            enhancementResult.promptName ?? resolvedEnhancementConfiguration.prompt?.title
                        transcription.enhancementDuration = enhancementResult.duration
                        transcription.aiRequestSystemMessage = enhancementResult.systemMessage
                        transcription.aiRequestUserMessage = enhancementResult.userMessage
                        finalText = enhancementResult.text
                    } catch {
                        let errorDescription = EnhancementFailureFormatter.description(for: error)
                        let failureMessage = EnhancementFailureFormatter.message(description: errorDescription)
                        transcription.enhancedText = failureMessage
                        responseError = errorDescription
                        await MainActor.run {
                            NotificationManager.shared.showNotification(
                                title: failureMessage,
                                type: .warning
                            )
                        }
                        if shouldCancel() {
                            await finishCanceledTranscription()
                            return
                        }
                    }
                }
            }

            transcription.transcriptionStatus = TranscriptionStatus.completed.rawValue
        } catch {
            vocabularyPreparation.finish()
            let errorDescription = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription

            let shouldNotifyError: Bool
            if let nativeAppleError = error as? NativeAppleTranscriptionService.ServiceError {
                shouldNotifyError = nativeAppleError.shouldShowNotification
            } else {
                shouldNotifyError = error is StreamingTranscriptionError || error is CloudTranscriptionError
            }

            if shouldNotifyError {
                await MainActor.run {
                    NotificationManager.shared.showNotification(
                        title: errorDescription,
                        type: .error,
                        duration: 5.0
                    )
                }
            }

            transcription.text = String(format: String(localized: "Transcription Failed: %@"), errorDescription)
            transcription.transcriptionStatus = TranscriptionStatus.failed.rawValue
        }

        func saveTranscriptionAndPostCompletion() {
            var didInsertSessionMetric = false

            if transcription.transcriptionStatus == TranscriptionStatus.completed.rawValue {
                do {
                    didInsertSessionMetric = try SessionMetricRecorder.recordRecorderSession(
                        transcription: transcription,
                        model: model,
                        in: modelContext
                    )
                } catch {
                    logger.error("Failed to record session metric: \(error, privacy: .public)")
                }
            }

            do {
                try modelContext.save()
                if didInsertSessionMetric {
                    NotificationCenter.default.post(name: .sessionMetricsDidChange, object: nil)
                }
                NotificationCenter.default.post(name: .transcriptionCompleted, object: transcription)
            } catch {
                logger.error("Failed to save transcription: \(error, privacy: .public)")
            }
        }

        if shouldCancel() {
            await finishCanceledTranscription()
            return
        }

        await delivery.deliver(
            TranscriptionDelivery.Request(
                transcription: transcription,
                text: finalText,
                output: outputForDelivery ?? outputConfiguration(),
                responseConfig: responseConfig,
                responseError: responseError,
                isAssistantFollowUp: assistant.isFollowUp,
                sendAfterPaste: sendAfterPaste
            ),
            actions: TranscriptionDelivery.Actions(
                setState: onStateChange,
                dismiss: onDismiss,
                sendFollowUp: assistant.sendFollowUp,
                showResponse: assistant.showResponse,
                failResponse: assistant.failResponse
            )
        )

        saveTranscriptionAndPostCompletion()
    }

    private func transcribeSplitSegments(
        audioURL: URL,
        splitTimestamp: TimeInterval,
        model: any TranscriptionModel,
        configuration: TranscriptionRuntimeConfiguration,
        trailingSession: TranscriptionSession?,
        instructionSplit: InstructionSplitInput,
        vocabulary: RecordingVocabulary
    ) async throws -> (content: String, instruction: String) {
        if let leadingTask = instructionSplit.leadingStreamingTask {
            async let trailingTextTask: String = {
                if let trailingSession {
                    return try await trailingSession.transcribe(audioURL: audioURL, vocabulary: vocabulary)
                }
                return ""
            }()
            let leadingText = try await leadingTask.value
            let trailingText = try await trailingTextTask
            return (leadingText, trailingText)
        }

        // Cancel any single-segment streaming session since we transcribe the two clean WAV slices in parallel.
        trailingSession?.cancel()

        let segments = try await Task.detached(priority: .userInitiated) {
            try AudioFileSlicer.sliceWAV(at: audioURL, splitAtSeconds: splitTimestamp)
        }.value
        defer { segments.cleanupTemporaryFiles() }

        let requestContext = configuration.requestContext.withVocabulary(vocabulary)
        let registry = serviceRegistry

        @MainActor func transcribe(_ url: URL?) async throws -> String {
            guard let url else { return "" }
            return try await registry.transcribe(audioURL: url, model: model, context: requestContext)
        }

        if model.provider == .fluidAudio, FluidAudioModelManager.isNemotronModel(named: model.name) {
            // Both slices use one stateful decoder whose file entry point calls reset() and finish().
            let leading = try await transcribe(segments.leadingURL)
            let trailing = try await transcribe(segments.trailingURL)
            return (leading, trailing)
        }
        async let leadingTranscript = transcribe(segments.leadingURL)
        async let trailingTranscript = transcribe(segments.trailingURL)
        return try await (leadingTranscript, trailingTranscript)
    }

    private func metadata(for mode: ModeConfig?) -> (name: String?, emoji: String?) {
        guard let mode, mode.isEnabled else {
            return (nil, nil)
        }

        return (mode.name, mode.icon.value)
    }
}
