import AppKit
import Foundation
import os

@MainActor
final class TranscriptionDelivery {
    private let logger = Logger(subsystem: "com.prakashjoshipax.voiceink", category: "TranscriptionDelivery")

    struct Request {
        let transcription: Transcription
        let text: String?
        let output: OutputRuntimeConfiguration
        let responseConfig: EnhancementRuntimeConfiguration?
        let responseError: String?
        let isAssistantFollowUp: Bool
        let sendAfterPaste: Bool
        let scriptSession: ScriptDeliverySession
        let scriptProposal: ScriptProposal?
    }

    struct Actions {
        let setState: (RecordingState) -> Void
        let dismiss: () async -> Void
        let sendFollowUp: (String, Transcription) async -> Void
        let showResponse: (String, String?) async -> Void
        let failResponse: (String) async -> Void
    }

    func deliver(_ request: Request, actions: Actions) async {
        guard request.transcription.transcriptionStatus == TranscriptionStatus.completed.rawValue else {
            await actions.dismiss()
            return
        }

        if request.isAssistantFollowUp {
            await deliverFollowUp(request, actions: actions)
            return
        }

        if request.output.outputMode == .respond {
            // A missing model must not turn a private question into text sent
            // to the foreground application.
            if request.responseConfig == nil {
                actions.setState(.idle)
                SoundManager.shared.playStopSound()
                await actions.dismiss()
                NotificationManager.shared.showNotification(
                    title: request.responseError ?? "未生成回复，请检查 AI 配置。", type: .warning
                )
                return
            }
            await deliverResponse(request, actions: actions)
            return
        }

        if request.output.outputMode == .voiceCommand {
            await deliverVoiceCommand(request, actions: actions)
            return
        }

        if request.output.outputMode == .customCommand {
            actions.setState(.idle)
            SoundManager.shared.playStopSound()
            await actions.dismiss()
            ScriptDeliveryCoordinator.submit(request)
            return
        }

        if let text = request.text {
            let sendKey = request.sendAfterPaste ? FinishAndSendSettings.selectedKey : request.output.autoSendKey
            await paste(text, sendKey: sendKey, actions: actions)
        } else {
            await actions.dismiss()
        }
    }

    private func deliverFollowUp(_ item: Request, actions: Actions) async {
        SoundManager.shared.playStopSound()

        guard let text = item.text?.trimmingCharacters(in: .whitespacesAndNewlines),
            !text.isEmpty
        else {
            return
        }

        actions.setState(.enhancing)
        await actions.sendFollowUp(text, item.transcription)
    }

    private func deliverResponse(_ item: Request, actions: Actions) async {
        SoundManager.shared.playStopSound()

        if let responseError = item.responseError {
            await actions.failResponse("Enhancement failed: \(responseError)")
        } else if let text = item.text,
            item.responseConfig != nil
        {
            await actions.showResponse(text, item.transcription.aiRequestSystemMessage)
        } else {
            await actions.failResponse("No response was generated.")
        }
    }

    private func deliverVoiceCommand(_ item: Request, actions: Actions) async {
        actions.setState(.idle)
        SoundManager.shared.playStopSound()
        await actions.dismiss()

        if let responseError = item.responseError {
            logger.error("Voice command skipped because AI generation failed: \(responseError, privacy: .private)")
            return
        }

        guard let enhancedText = item.transcription.enhancedText?.trimmingCharacters(in: .whitespacesAndNewlines),
            !enhancedText.isEmpty
        else {
            NotificationManager.shared.showNotification(
                title: "语音指令模式需要开启并配置 AI 后处理模型，未执行任何命令。",
                type: .warning
            )
            return
        }

        let proposal = VoiceCommandParser.parse(
            rawOutput: enhancedText,
            spokenTranscript: item.transcription.text
        )
        logger.notice(
            "Presenting voice command confirmation shell=\(proposal.shell.rawValue, privacy: .public) risk=\(proposal.effectiveAssessment.level.rawValue, privacy: .public) chars=\(proposal.command.count, privacy: .public)"
        )
        guard !Task.isCancelled, item.scriptSession.isCurrent else { return }
        VoiceCommandConfirmationController.shared.present(proposal: proposal, session: item.scriptSession)
    }

    private func paste(_ text: String, sendKey: FinishAndSendKey, actions: Actions) async {
        actions.setState(.idle)
        SoundManager.shared.playStopSound()
        await actions.dismiss()

        let appendSpace = UserDefaults.standard.bool(forKey: "AppendTrailingSpace")
        guard let pastedText = Self.pasteText(text, appendSpace: appendSpace) else { return }
        let pasteTask = CursorPaster.startPasteAtCursor(pastedText, sendKey: sendKey, transcriptionOnFailure: text)

        Task { @MainActor in
            let pasteOutcome = await pasteTask.value

            if sendKey.isEnabled && pasteOutcome.canSend {
                try? await Task.sleep(nanoseconds: 75_000_000)
                if let generation = pasteOutcome.autoLearnGeneration {
                    await AutoLearnService.shared.cancelForAutoSend(generation: generation)
                }
                if pasteOutcome.canSend { CursorPaster.performSendKey(sendKey) }
            }
        }
    }

    static func pasteText(_ text: String, appendSpace: Bool) -> String? {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return text + (appendSpace ? " " : "")
    }
}
