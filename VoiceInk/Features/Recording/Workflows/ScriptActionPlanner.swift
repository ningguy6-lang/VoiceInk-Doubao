// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

enum ScriptProposal {
    case selected(VoiceActionSelection)
    case parameters(ScriptParameterProposal)
}

/// Only one branch can own the utterance. A failed selection can never be
/// reinterpreted as input to an inactive, previously configured script.
enum ScriptActionPlanner {
    case select(VoiceActionLibrary)
    case extract(ModeCustomCommand, ScriptParameterSchema)

    init?(output: OutputRuntimeConfiguration) {
        guard output.outputMode == .customCommand else { return nil }
        if let library = output.mode?.activeActionLibrary {
            self = .select(library)
        } else if let command = output.customCommand, let schema = command.parameterSchema {
            self = .extract(command, schema)
        } else {
            return nil
        }
    }

    var title: String {
        switch self {
        case .select: "智能动作"
        case .extract: "AI 提取参数"
        }
    }

    @MainActor
    func propose(
        text: String, split: Bool, mode: ModeConfig?, configuration: EnhancementRuntimeConfiguration?,
        service: AIEnhancementService?, session: ScriptDeliverySession, isCancelled: () -> Bool
    ) async throws -> (proposal: ScriptProposal, model: String) {
        guard !split else { throw ScriptParameterError("调用动作时请一次说完，不要使用指令切分。本次未运行。") }
        guard !ScriptParameterConfirmationController.shared.hasPendingReview else {
            throw ScriptParameterError("请先处理上一次的参数，本次未运行。")
        }
        guard let mode, let configuration, configuration.isEnabled, let provider = configuration.provider,
              provider.rawValue == mode.selectedAIProvider, let ai = service?.getAIService() else {
            throw ScriptParameterError("请检查脚本、参数和 AI 服务商设置，本次未运行。")
        }
        guard !isCancelled(), !Task.isCancelled, session.isCurrent else { throw CancellationError() }
        try session.requireCurrentMode(mode)
        let proposal: ScriptProposal
        switch self {
        case .select(let library):
            let router = try await VoiceActionRouter.prepared(library: library, text: text)
            proposal = .selected(try await router.select(ai: ai, provider: provider, model: configuration.modelName) {
                guard !isCancelled(), session.isCurrent else { throw CancellationError() }
                try session.requireCurrentMode(mode)
            })
        case .extract(let command, let schema):
            guard command.isConfigured, command.parameterProblem == nil else {
                throw ScriptParameterError("请检查脚本和参数设置，本次未运行。")
            }
            let request = try ScriptParameterRequest(schema: schema, transcript: text)
            proposal = .parameters(try await request.extract(using: ai, provider: provider, model: configuration.modelName))
        }
        guard !isCancelled(), !Task.isCancelled, session.isCurrent else { throw CancellationError() }
        try session.requireCurrentMode(mode)
        return (proposal, configuration.modelName ?? provider.defaultModel)
    }
}

extension OutputRuntimeConfiguration {
    /// A fixed script that explicitly requests AI preprocessing must never
    /// receive the original dictation because of a short-text skip or missing model.
    var requiresScriptPreprocessing: Bool {
        outputMode == .customCommand && mode?.isAIEnhancementEnabled == true
            && mode?.activeActionLibrary == nil && customCommand?.parameterSchema == nil
    }

    func fixedScriptInput(text: String?, enhanced: String?) throws -> String {
        guard outputMode == .customCommand, mode?.activeActionLibrary == nil,
              customCommand != nil, customCommand?.parameterSchema == nil else {
            throw ScriptParameterError("未获得动作参数，本次未运行。")
        }
        let candidate = requiresScriptPreprocessing ? enhanced : text
        guard let candidate, !candidate.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            if requiresScriptPreprocessing {
                throw ScriptParameterError("未获得 AI 预处理结果，请检查模型配置。本次未运行。")
            }
            throw CustomCommandDeliveryError.noTextToDeliver
        }
        return candidate
    }
}
