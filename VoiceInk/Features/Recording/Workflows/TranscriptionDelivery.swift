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

        if request.output.outputMode == .respond,
            request.responseConfig != nil || request.responseError != nil
        {
            await deliverResponse(request, actions: actions)
            return
        }

        if request.output.outputMode == .voiceCommand {
            await deliverVoiceCommand(request, actions: actions)
            return
        }

        if request.output.outputMode == .customCommand {
            await deliverCustomCommand(request, actions: actions)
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
            logger.error("Voice command skipped because AI generation failed: \(responseError, privacy: .public)")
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
        VoiceCommandConfirmationController.shared.present(proposal: proposal)
    }

    private func deliverCustomCommand(_ item: Request, actions: Actions) async {
        guard let text = item.text else {
            notifyCustomCommandFailure(CustomCommandDeliveryError.noTextToDeliver)
            SoundManager.shared.playStopSound()
            await actions.dismiss()
            return
        }

        guard let customCommand = item.output.customCommand,
            customCommand.isConfigured
        else {
            notifyCustomCommandFailure(CustomCommandDeliveryError.commandNotConfigured)
            SoundManager.shared.playStopSound()
            await actions.dismiss()
            return
        }

        let commandText = deliverableText(from: text)
        let finishAndSendKey: FinishAndSendKey = item.sendAfterPaste ? FinishAndSendSettings.selectedKey : .none
        SoundManager.shared.playStopSound()
        await actions.dismiss()

        Task {
            await runCustomCommand(customCommand: customCommand, commandText: commandText, finishAndSendKey: finishAndSendKey)
        }
    }

    private func runCustomCommand(
        customCommand: ModeCustomCommand,
        commandText: String,
        finishAndSendKey: FinishAndSendKey
    ) async {
        let startTime = Date()
        logger.notice("Custom command started source=\(customCommand.sourceKind.rawValue, privacy: .public)")

        let timeout: TimeInterval = customCommand.sourceKind == .appleShortcut ? 30 : 15

        do {
            let result = try await CustomCommandDeliveryRunner.run(
                customCommand: customCommand,
                timeout: timeout,
                context: CustomCommandDeliveryContext(transcript: commandText)
            )

            let duration = Date().timeIntervalSince(startTime)
            let stdoutBytes = result.stdout.utf8.count
            let stderrBytes = result.stderr.utf8.count

            if !result.stdout.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                logger.notice(
                    "Custom command stdout bytes=\(stdoutBytes, privacy: .public): \(result.stdout, privacy: .public)")
            }

            if !result.stderr.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                logger.notice(
                    "Custom command succeeded with stderr duration=\(Self.formattedDuration(duration), privacy: .public)s stdoutBytes=\(stdoutBytes, privacy: .public) stderrBytes=\(stderrBytes, privacy: .public): \(result.stderr, privacy: .public)"
                )
            } else {
                logger.notice(
                    "Custom command succeeded duration=\(Self.formattedDuration(duration), privacy: .public)s stdoutBytes=\(stdoutBytes, privacy: .public) stderrBytes=\(stderrBytes, privacy: .public)"
                )
            }

            if customCommand.sourceKind == .appleShortcut {
                await handleAppleShortcutResult(
                    result,
                    outputHandling: customCommand.appleShortcutOutputHandling,
                    finishAndSendKey: finishAndSendKey
                )
            } else if finishAndSendKey.isEnabled {
                // Let the target app finish pasting before sending.
                try await Task.sleep(nanoseconds: 150_000_000)
                CursorPaster.performSendKey(finishAndSendKey)
            }
        } catch {
            notifyCustomCommandFailure(error, duration: Date().timeIntervalSince(startTime))
        }
    }

    private func handleAppleShortcutResult(
        _ result: CustomCommandDeliveryResult,
        outputHandling: AppleShortcutOutputHandling,
        finishAndSendKey: FinishAndSendKey
    ) async {
        let outputText = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)

        switch outputHandling {
        case .ignore:
            if finishAndSendKey.isEnabled {
                try? await Task.sleep(nanoseconds: 150_000_000)
                CursorPaster.performSendKey(finishAndSendKey)
            }

        case .pasteOutput:
            guard !outputText.isEmpty else {
                NotificationManager.shared.showNotification(
                    title: "快捷指令已执行，但未返回可粘贴的文本。",
                    type: .info,
                    duration: 2.5
                )
                return
            }

            let appendSpace = UserDefaults.standard.bool(forKey: "AppendTrailingSpace")
            let pastedText = outputText + (appendSpace ? " " : "")
            let pasteTask = CursorPaster.startPasteAtCursor(pastedText, sendKey: finishAndSendKey)
            let pasteOutcome = await pasteTask.value

            if finishAndSendKey.isEnabled && pasteOutcome.result.didPostPasteCommand {
                try? await Task.sleep(nanoseconds: 150_000_000)
                if let generation = pasteOutcome.autoLearnGeneration {
                    await AutoLearnService.shared.cancelForAutoSend(generation: generation)
                }
                CursorPaster.performSendKey(finishAndSendKey)
            }

        case .copyOutput:
            guard !outputText.isEmpty else {
                NotificationManager.shared.showNotification(
                    title: "快捷指令已执行，但未返回可复制的文本。",
                    type: .info,
                    duration: 2.5
                )
                return
            }

            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(outputText, forType: .string)
            NotificationManager.shared.showNotification(
                title: "快捷指令返回结果已复制到剪贴板",
                type: .success,
                duration: 2.5
            )
        }
    }

    private func notifyCustomCommandFailure(_ error: Error, duration: TimeInterval? = nil) {
        let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        if let duration {
            logger.error(
                "Custom command failed duration=\(Self.formattedDuration(duration), privacy: .public)s: \(message, privacy: .public)"
            )
        } else {
            logger.error("Custom command failed: \(message, privacy: .public)")
        }
        NotificationManager.shared.showNotification(
            title: message,
            type: .error,
            duration: 5.0
        )
    }

    private static func formattedDuration(_ duration: TimeInterval) -> String {
        String(format: "%.3f", duration)
    }

    private func paste(_ text: String, sendKey: FinishAndSendKey, actions: Actions) async {
        let textToPaste = deliverableText(from: text)
        let appendSpace = UserDefaults.standard.bool(forKey: "AppendTrailingSpace")
        let pastedText = textToPaste + (appendSpace ? " " : "")
        actions.setState(.idle)
        SoundManager.shared.playStopSound()
        await actions.dismiss()

        let pasteTask = CursorPaster.startPasteAtCursor(pastedText, sendKey: sendKey)

        Task { @MainActor in
            let pasteOutcome = await pasteTask.value

            if sendKey.isEnabled && pasteOutcome.result.didPostPasteCommand {
                try? await Task.sleep(nanoseconds: 150_000_000)
                if let generation = pasteOutcome.autoLearnGeneration {
                    await AutoLearnService.shared.cancelForAutoSend(generation: generation)
                }
                CursorPaster.performSendKey(sendKey)
            }
        }
    }

    private func deliverableText(from text: String) -> String {
        text
    }
}
