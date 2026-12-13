// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import os

@MainActor
enum ScriptDeliveryCoordinator {
    private static let logger = Logger(subsystem: "com.prakashjoshipax.voiceink", category: "ScriptDelivery")

    static func submit(_ request: TranscriptionDelivery.Request) {
        let session = request.scriptSession
        guard session.isCurrent, !Task.isCancelled else { return }
        guard let mode = request.output.mode, session.canRun(mode) else {
            warn("模式或动作已变更，请重新录音。")
            return
        }
        guard request.responseError == nil else {
            warn(request.responseError ?? "AI 处理失败，本次未运行。")
            return
        }
        if mode.activeActionLibrary != nil {
            guard case .selected(let selection) = request.scriptProposal, selection.isCurrent(in: mode) else {
                warn("没有找到合适的动作，本次未运行。")
                return
            }
            let action = selection.action
            let job = Job(session: session, mode: mode, command: action.command, actionName: action.name)
            if !action.confirm, let valid = try? selection.prepare() {
                job.submit(valid)
            } else {
                // Incomplete or expired parameters always need human review.
                job.confirm(selection.proposal)
            }
            return
        }
        guard let command = request.output.customCommand, command.isConfigured, command == mode.customCommand else {
            warn(CustomCommandDeliveryError.commandNotConfigured.localizedDescription)
            return
        }
        if let schema = command.parameterSchema {
            guard case .parameters(let proposal) = request.scriptProposal, proposal.schema == schema else {
                warn("未获得可确认的参数，本次未运行。")
                return
            }
            Job(session: session, mode: mode, command: command).confirm(proposal)
            return
        }
        guard request.scriptProposal == nil else {
            warn("参数类型已变更，请重新录音。")
            return
        }
        let text: String
        do {
            text = try request.output.fixedScriptInput(text: request.text, enhanced: request.transcription.enhancedText)
        } catch {
            warn(error.localizedDescription)
            return
        }
        let sendKey = request.sendAfterPaste ? FinishAndSendSettings.selectedKey : .none
        Job(session: session, mode: mode, command: command, sendKey: sendKey).submit(.init(transcript: text))
    }

    private static func warn(_ message: String) {
        NotificationManager.shared.showNotification(title: message, type: .warning, duration: 5)
    }

    @MainActor private struct Job {
        let session: ScriptDeliverySession
        let mode: ModeConfig
        let command: ModeCustomCommand
        var sendKey: FinishAndSendKey = .none
        var actionName: String?

        func confirm(_ proposal: ScriptParameterProposal) {
            ScriptParameterConfirmationController.shared.present(
                command: command, proposal: proposal, actionName: actionName, onConfirm: submit
            )
        }

        func submit(_ context: CustomCommandDeliveryContext) {
            guard session.canRun(mode) else {
                warn("录音或动作已变更，请重新录音。")
                return
            }
            guard ScriptExecutionPool.shared.start({ id in
                await run(context, id: id)
            }) != nil else {
                warn(ScriptExecutionPool.busyMessage)
                return
            }
        }

        private func run(_ context: CustomCommandDeliveryContext, id: UUID) async {
            do {
                try session.requireCurrentMode(mode)
                let result = try await ScriptExecutionPool.shared.runCommand(
                    command, id: id, context: context, title: actionName ?? mode.name
                )
                try Task.checkCancellation()
                try await finish(result)
            } catch is CancellationError {
                if session.isCurrent { warn("已停止等待，已完成的操作不会撤销。") }
            } catch {
                // Stderr, paths and provider messages can contain the transcript.
                // Only expose bounded failure categories on the desktop.
                logger.error("Command failed source=\(command.sourceKind.rawValue, privacy: .public)")
                warn(failureMessage(error))
            }
        }

        private func failureMessage(_ error: Error) -> String {
            guard let error = error as? CustomCommandDeliveryError else {
                return (error as? ScriptParameterError)?.message ?? "未能完成动作，请检查配置。"
            }
            switch error {
            case .nonZeroExit(let status, let details):
                if command.isReminder && details.contains("-1743") {
                    return "请在系统设置的「隐私与安全性 → 自动化」中允许 VoiceInk 操作提醒事项。"
                }
                return "执行失败（退出码 \(status)）。请在工作台检查动作。"
            case .launchFailed, .scriptFileNotFound, .scriptFileIsDirectory, .scriptFileNotExecutable:
                return "无法启动动作，请检查脚本路径和运行权限。"
            default: return error.localizedDescription
            }
        }

        private func finish(_ result: CustomCommandDeliveryResult) async throws {
            if command.isReminder {
                NotificationManager.shared.showNotification(title: "已添加到提醒事项", type: .success)
            } else if command.sourceKind == .appleShortcut, command.appleShortcutOutputHandling != .ignore {
                let text = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else {
                    NotificationManager.shared.showNotification(title: "快捷指令已执行，未返回文本。", type: .info)
                    return
                }
                if command.appleShortcutOutputHandling == .copyOutput {
                    offerCopy(text, title: "快捷指令已返回文本")
                } else {
                    try await deliverResult(text)
                }
            } else if let actionName {
                NotificationManager.shared.showNotification(title: "已运行「\(actionName)」", type: .success)
            } else if sendKey.isEnabled {
                try await Task.sleep(for: .milliseconds(150))
                guard let target = await session.target?.value, await mayType(into: target) else {
                    warn("输入位置已变化或无法确认，已暂停自动发送。")
                    return
                }
                CursorPaster.performSendKey(sendKey)
            }
        }

        private func mayType(into target: ScriptOutputTarget) async -> Bool {
            guard session.canRun(mode), await target.stillFocused() else { return false }
            return session.canRun(mode)
        }

        private func deliverResult(_ text: String) async throws {
            // Direct typing is paced. Extremely long results should not occupy
            // the keyboard for minutes, even when the captured text fits in RAM.
            guard text.utf16.count <= 4096 else {
                offerCopy(text, title: "返回内容较长，请手动复制")
                return
            }
            guard let target = await session.target?.value, await mayType(into: target) else {
                offerCopy(text, title: "无法确认原输入位置，未自动键入")
                return
            }
            let appendSpace = UserDefaults.standard.bool(forKey: "AppendTrailingSpace")
            let task = CursorPaster.startPasteAtCursor(
                text + (appendSpace ? " " : ""), sendKey: sendKey, targetCheck: { await mayType(into: target) }
            )
            let outcome = await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
            try Task.checkCancellation()
            guard outcome.result == .commandPosted else {
                offerCopy(text, title: "未能完整键入，请检查原输入框")
                return
            }
            if sendKey.isEnabled {
                try await Task.sleep(for: .milliseconds(150))
                guard await mayType(into: target), outcome.canSend else {
                    warn("输入位置已变化，已暂停自动发送。")
                    return
                }
                CursorPaster.performSendKey(sendKey)
            }
        }

        private func offerCopy(_ text: String, title: String) {
            guard !Task.isCancelled else { return }
            NotificationManager.shared.showNotification(
                title: title, type: .info, duration: 10,
                actionButton: ("复制", { _ = ClipboardManager.copyToClipboard(text) })
            )
        }
    }
}
