// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// One utterance can be a follow-up, an action, a split instruction or an
/// ordinary transcription. Selection capture belongs exclusively to the last two.
@MainActor
struct RecordingEnhancementStage {
    struct Outcome {
        var text: String?
        var responseConfig: EnhancementRuntimeConfiguration?
        var responseError: String?
        var proposal: ScriptProposal?
    }

    let service: AIEnhancementService?
    let output: OutputRuntimeConfiguration
    let selection: RecordingSelectionContext
    let session: ScriptDeliverySession
    let assistant: TranscriptionPipeline.AssistantHooks
    let vocabulary: RecordingVocabulary

    func apply(
        text: String, instruction: String?, transcription: Transcription,
        configuration: EnhancementRuntimeConfiguration?,
        instructionConfiguration: () -> EnhancementRuntimeConfiguration?,
        onStart: () -> Void, isCancelled: () -> Bool
    ) async throws -> Outcome {
        func checkActive() throws {
            guard !Task.isCancelled, !isCancelled(), session.isCurrent else { throw CancellationError() }
        }
        try checkActive()
        if assistant.isFollowUp { return Outcome(text: text) }
        if let planner = ScriptActionPlanner(output: output) {
            onStart()
            let start = Date()
            do {
                let result = try await planner.propose(
                    text: text, split: instruction != nil, mode: output.mode, configuration: configuration,
                    service: service, session: session, isCancelled: isCancelled
                )
                try checkActive()
                transcription.enhancementDuration = Date().timeIntervalSince(start)
                transcription.aiEnhancementModelName = result.model
                transcription.promptName = planner.title
                return Outcome(proposal: result.proposal)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                try checkActive()
                return Outcome(responseError: (error as? ScriptParameterError)?.message ?? "动作解析失败，本次未运行。")
            }
        }

        let resolved = instruction == nil ? configuration : instructionConfiguration()
        guard let service, let resolved, resolved.isEnabled,
              instruction != nil || service.isConfigured(for: resolved) else {
            if instruction != nil {
                let message = "请先在「AI 模型」中连接支持语音指令的通用模型。"
                transcription.enhancedText = message
                if output.outputMode == .paste || output.outputMode == .voiceCommand {
                    NotificationManager.shared.showNotification(title: message, type: .warning)
                }
                return Outcome(responseError: message)
            }
            if output.outputMode == .respond || output.requiresScriptPreprocessing {
                return Outcome(responseError: "请先配置 AI 处理模型和提示词。")
            }
            return Outcome(text: text)
        }

        if instruction == nil, Self.shouldSkip(text: text, configuration: resolved, output: output) {
            return Outcome(text: text)
        }
        try checkActive()
        onStart()
        let answerHere = output.outputMode == .respond
        if answerHere {
            await assistant.startResponse(transcription.text, resolved)
            try checkActive()
        }
        let selected = await selection.readIfAllowed(configuration: resolved, output: output)
        try checkActive()

        transcription.aiEnhancementModelName = resolved.modelName ?? resolved.provider?.defaultModel
        transcription.promptName = instruction == nil ? resolved.prompt?.title : "动态语音指令"
        var outcome = Outcome(responseConfig: answerHere ? resolved : nil)
        do {
            let result: AIEnhancementResult
            if let instruction {
                result = try await service.enhanceWithVoiceInstruction(
                    content: text, instruction: instruction, configuration: resolved,
                    selectedText: selected, vocabulary: vocabulary
                )
            } else {
                result = try await service.enhance(
                    text, configuration: resolved, selectedText: selected, vocabulary: vocabulary
                )
            }
            try checkActive()
            transcription.enhancedText = result.text
            transcription.promptName = result.promptName ?? transcription.promptName
            transcription.enhancementDuration = result.duration
            transcription.aiRequestSystemMessage = result.systemMessage
            transcription.aiRequestUserMessage = result.userMessage
            outcome.text = result.text
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            try checkActive()
            let description = EnhancementFailureFormatter.description(for: error)
            let message = EnhancementFailureFormatter.message(description: description)
            transcription.enhancedText = message
            outcome.responseError = output.outputMode == .customCommand ? "AI 预处理失败，本次未运行。" : description
            if output.outputMode == .paste || output.outputMode == .voiceCommand {
                NotificationManager.shared.showNotification(title: message, type: .warning)
            }
            if output.outputMode == .paste && instruction == nil { outcome.text = text }
        }
        return outcome
    }

    static func shouldSkip(
        text: String, configuration: EnhancementRuntimeConfiguration, output: OutputRuntimeConfiguration,
        defaults: UserDefaults = .standard
    ) -> Bool {
        guard output.outputMode == .paste, defaults.bool(forKey: "SkipShortEnhancement"),
              configuration.targetTranslationLanguage?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false
        else { return false }
        let threshold = defaults.integer(forKey: "ShortEnhancementWordThreshold")
        return WordCounter.hasAtMost(threshold > 0 ? threshold : 3, in: text)
    }
}
