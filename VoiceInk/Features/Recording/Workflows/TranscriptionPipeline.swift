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
        vocabulary: RecordingVocabulary,
        outputConfiguration: @escaping () -> OutputRuntimeConfiguration,
        sendAfterPaste: Bool = false,
        onStateChange: @escaping (RecordingState) -> Void,
        shouldCancel: () -> Bool,
        onCancel: @escaping () async -> Void,
        onDismiss: @escaping () async -> Void,
        assistant: AssistantHooks = .inactive
    ) async {
        let model = transcriptionConfiguration.model
        var enhancement = RecordingEnhancementStage.Outcome()
        var outputForDelivery: OutputRuntimeConfiguration?

        func finishCanceledTranscription() async {
            instructionSplit.cancelLeading()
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
                logger.error("Failed to save canceled transcription: \(error, privacy: .private)")
            }
        }

        if Task.isCancelled || shouldCancel() {
            await finishCanceledTranscription()
            return
        }

        let scriptSession = ScriptDeliverySession(id: transcription.id, output: outputConfiguration(),
                                                  sendAfterPaste: sendAfterPaste)
        let selectionContext = RecordingSelectionContext()

        do {
            let recognized = try await RecordingTranscriber(serviceRegistry: serviceRegistry).recognize(
                audioURL: audioURL, configuration: transcriptionConfiguration, session: session,
                instructionSplit: instructionSplit, isFollowUp: assistant.isFollowUp, vocabulary: vocabulary
            )
            var text = recognized.text
            var splitInstructionText = recognized.instruction
            let modelOutput = recognized.raw
            let transcriptionDuration = recognized.duration

            if Task.isCancelled || shouldCancel() {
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

            if Task.isCancelled || shouldCancel() {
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
            transcription.rawText = Transcription.storedRawText(modelOutput, processedText: transcription.text)
            transcription.duration = actualDuration
            transcription.transcriptionModelName = model.displayName
            transcription.transcriptionDuration = transcriptionDuration
            transcription.modeName = modeMetadata.name
            transcription.modeEmoji = modeMetadata.emoji
            outputForDelivery = resolvedOutputConfiguration
            let stage = RecordingEnhancementStage(
                service: enhancementService, output: resolvedOutputConfiguration,
                selection: selectionContext, session: scriptSession, assistant: assistant, vocabulary: vocabulary
            )
            enhancement = try await stage.apply(
                text: cleanedText, instruction: splitInstructionText, transcription: transcription,
                configuration: resolvedEnhancementConfiguration,
                instructionConfiguration: instructionEnhancementConfiguration,
                onStart: { onStateChange(.enhancing) }, isCancelled: shouldCancel
            )
            transcription.transcriptionStatus = TranscriptionStatus.completed.rawValue
        } catch is CancellationError {
            await finishCanceledTranscription()
            return
        } catch {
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
            transcription.rawText = nil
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
                    logger.error("Failed to record session metric: \(error, privacy: .private)")
                }
            }

            do {
                try modelContext.save()
                if didInsertSessionMetric {
                    NotificationCenter.default.post(name: .sessionMetricsDidChange, object: nil)
                }
                NotificationCenter.default.post(name: .transcriptionCompleted, object: transcription)
            } catch {
                logger.error("Failed to save transcription: \(error, privacy: .private)")
            }
        }

        if Task.isCancelled || shouldCancel() {
            await finishCanceledTranscription()
            return
        }

        await delivery.deliver(
            TranscriptionDelivery.Request(
                transcription: transcription,
                text: enhancement.text,
                output: outputForDelivery ?? outputConfiguration(),
                responseConfig: enhancement.responseConfig,
                responseError: enhancement.responseError,
                isAssistantFollowUp: assistant.isFollowUp,
                sendAfterPaste: sendAfterPaste,
                scriptSession: scriptSession,
                scriptProposal: enhancement.proposal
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

    private func metadata(for mode: ModeConfig?) -> (name: String?, emoji: String?) {
        guard let mode, mode.isEnabled else {
            return (nil, nil)
        }

        return (mode.name, mode.icon.value)
    }
}
