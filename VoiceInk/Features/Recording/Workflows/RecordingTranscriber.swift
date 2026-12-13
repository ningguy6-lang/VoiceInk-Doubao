// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

@MainActor
struct RecordingTranscriber {
    typealias InstructionSplitInput = TranscriptionPipeline.InstructionSplitInput
    let serviceRegistry: TranscriptionServiceRegistry

    struct Output {
        let raw: String
        let text: String
        let instruction: String?
        let duration: TimeInterval
    }

    func recognize(
        audioURL: URL, configuration: TranscriptionRuntimeConfiguration,
        session: TranscriptionSession?, instructionSplit: InstructionSplitInput,
        isFollowUp: Bool, vocabulary: RecordingVocabulary
    ) async throws -> Output {
        let model = configuration.model
        let transcriptionStart = Date()
        var text: String
        let modelOutput: String
        var splitInstructionText: String?

        if !isFollowUp, let splitTimestamp = instructionSplit.splitTimestamp {
            let (rawContent, rawInstruction) = try await transcribeSplitSegments(
                audioURL: audioURL,
                splitTimestamp: splitTimestamp,
                model: model,
                configuration: configuration,
                trailingSession: session,
                instructionSplit: instructionSplit,
                vocabulary: vocabulary
            )
            let filteredContent = TranscriptionOutputFilter.filter(
                rawContent, language: configuration.language
            ).trimmingCharacters(in: .whitespacesAndNewlines)
            let filteredInstruction = TranscriptionOutputFilter.filter(
                rawInstruction, language: configuration.language
            ).trimmingCharacters(in: .whitespacesAndNewlines)

            modelOutput = rawInstruction.isEmpty ? rawContent
                : (rawContent.isEmpty ? "" : rawContent + "\n\n") + "[指令] " + rawInstruction
            text = filteredContent
            splitInstructionText = filteredInstruction.isEmpty ? nil : filteredInstruction
        } else if let leadingTask = instructionSplit.leadingStreamingTask {
            // Streaming-only model where user toggled split ON then OFF: merge both streams losslessly.
            async let trailingTextTask: String = {
                if let session {
                    return try await session.transcribe(audioURL: audioURL, vocabulary: vocabulary)
                }
                return ""
            }()
            let leadingRaw = try await leadingTask.value
            let trailingRaw = try await trailingTextTask
            let combined = [
                leadingRaw.trimmingCharacters(in: .whitespacesAndNewlines),
                trailingRaw.trimmingCharacters(in: .whitespacesAndNewlines),
            ].filter { !$0.isEmpty }.joined(separator: " ")
            modelOutput = combined
            text = TranscriptionOutputFilter.filter(combined, language: configuration.language)
        } else {
            if let session {
                text = try await session.transcribe(audioURL: audioURL, vocabulary: vocabulary)
            } else {
                text = try await serviceRegistry.transcribe(
                    audioURL: audioURL,
                    model: model,
                    context: configuration.requestContext.withVocabulary(vocabulary)
                )
            }
            modelOutput = text
            text = TranscriptionOutputFilter.filter(text, language: configuration.language)
        }

        let transcriptionDuration = Date().timeIntervalSince(transcriptionStart)
        return Output(raw: modelOutput, text: text, instruction: splitInstructionText, duration: transcriptionDuration)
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

        @MainActor @Sendable func transcribe(_ url: URL?) async throws -> String {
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
}
