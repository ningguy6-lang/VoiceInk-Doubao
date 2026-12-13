// SPDX-License-Identifier: GPL-3.0-or-later
// Added for this modified fork of Beingpax/VoiceInk on 2026-12-03.
// Licensed under the GNU General Public License v3.0 (see LICENSE).

import AppKit
import SwiftUI

@MainActor
final class VoiceCommandConfirmationViewModel: ObservableObject {
    @Published var spokenTranscript: String = ""
    @Published var summary: String = ""
    @Published var shell: VoiceCommandShell = .zsh
    @Published var command: String = ""
    @Published var aiReportedRisk: VoiceCommandRiskLevel = .low
    @Published var aiReason: String = ""
    @Published private(set) var session: ScriptDeliverySession?
    @Published private(set) var runningID: UUID?
    var isRunning: Bool { runningID != nil }
    @Published var executionResult: VoiceCommandExecutionResult?
    @Published var copiedCommandFeedback: Bool = false
    @Published var copiedOutputFeedback: Bool = false

    var riskAssessment: VoiceCommandRiskAssessment {
        VoiceCommandRiskAnalyzer.assess(
            command: command,
            shell: shell,
            aiReportedRisk: aiReportedRisk,
            aiReason: aiReason
        )
    }

    var canRun: Bool {
        session?.isCurrent == true && !isRunning && !command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var combinedOutputText: String {
        guard let result = executionResult else { return "" }
        let out = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        let err = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        if !out.isEmpty && !err.isEmpty {
            return "\(out)\n\n[stderr]\n\(err)"
        }
        return out.isEmpty ? err : out
    }

    func clear() {
        if let runningID { ScriptExecutionPool.shared.cancel(runningID) }
        runningID = nil
        session = nil
        spokenTranscript = ""
        command = ""
        summary = ""
        aiReason = ""
        executionResult = nil
    }

    func load(proposal: VoiceCommandProposal, session: ScriptDeliverySession) {
        clear()
        self.session = session
        spokenTranscript = proposal.spokenTranscript
        summary = proposal.summary
        shell = proposal.shell
        command = proposal.command
        aiReportedRisk = proposal.aiReportedRisk
        aiReason = proposal.aiReason
        executionResult = nil
        copiedCommandFeedback = false
        copiedOutputFeedback = false
    }

    func revokeApproval() {
        session = nil
    }

    func executeCommand() {
        guard canRun else { return }
        let commandToRun = command
        let selectedShell = shell
        let transcript = spokenTranscript

        executionResult = nil
        runningID = ScriptExecutionPool.shared.start(onFinish: { [weak self] id in
            if self?.runningID == id { self?.runningID = nil }
        }) { [weak self] id in
            guard let self, self.runningID == id else { return }
            guard self.session?.canRunVoiceCommand == true else {
                self.revokeApproval()
                NotificationManager.shared.showNotification(title: "录音或模式已变更，请重新录音。", type: .warning)
                return
            }
            let result = await VoiceCommandExecutor.run(
                command: commandToRun, shell: selectedShell, transcript: transcript
            )
            guard self.runningID == id else { return }
            self.executionResult = result
        }
        if runningID == nil {
            NotificationManager.shared.showNotification(title: ScriptExecutionPool.busyMessage, type: .warning)
        }
    }

    func copyCommand() {
        let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        guard ClipboardManager.copyToClipboard(trimmed) else { return }
        copiedCommandFeedback = true
        Task {
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            await MainActor.run { self.copiedCommandFeedback = false }
        }
    }

    func copyOutput() {
        let text = combinedOutputText
        guard !text.isEmpty else { return }
        guard ClipboardManager.copyToClipboard(text) else { return }
        copiedOutputFeedback = true
        Task {
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            await MainActor.run { self.copiedOutputFeedback = false }
        }
    }
}

@MainActor
final class VoiceCommandConfirmationController: NSObject, NSWindowDelegate {
    static let shared = VoiceCommandConfirmationController()

    private let viewModel = VoiceCommandConfirmationViewModel()
    private var panel: NSPanel?
    private var previousFrontmostApp: NSRunningApplication?

    private override init() { super.init() }

    func present(proposal: VoiceCommandProposal, session: ScriptDeliverySession) {
        guard !viewModel.isRunning else {
            NotificationManager.shared.showNotification(title: "请等待上一条指令完成。", type: .warning)
            return
        }
        guard session.isCurrent else { return }
        previousFrontmostApp = nil
        let currentFrontmost = NSWorkspace.shared.frontmostApplication
        if currentFrontmost?.bundleIdentifier != Bundle.main.bundleIdentifier {
            previousFrontmostApp = currentFrontmost
        }

        viewModel.load(proposal: proposal, session: session)

        let window = ensurePanel()
        positionOnActiveScreen(window)
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    func discardPendingReview() {
        guard viewModel.session != nil else { return }
        if viewModel.isRunning || viewModel.executionResult != nil {
            viewModel.revokeApproval()
            previousFrontmostApp = nil
        } else {
            dismiss()
        }
    }

    func windowWillClose(_ notification: Notification) {
        dismiss()
    }

    func dismiss() {
        panel?.orderOut(nil)
        viewModel.clear()
        previousFrontmostApp = nil
    }

    func pasteOutputToPreviousApp() {
        let text = viewModel.combinedOutputText
        guard !text.isEmpty else { return }
        let targetApp = previousFrontmostApp
        let original = viewModel.session
        dismiss()

        Task { @MainActor in
            @MainActor func offerCopy() {
                NotificationManager.shared.showNotification(
                    title: "未能安全键入全部内容，请检查原输入位置。", type: .warning, duration: 10,
                    actionButton: ("复制", { _ = ClipboardManager.copyToClipboard(text) })
                )
            }
            guard text.utf16.count <= 4096, let original, original.isCurrent,
                  let target = await original.target?.value, let targetApp,
                  target.pid == targetApp.processIdentifier, !targetApp.isTerminated,
                  targetApp.activate(options: []) else { return offerCopy() }
            try? await Task.sleep(for: .milliseconds(140))
            guard original.isCurrent, await target.stillFocused() else { return offerCopy() }
            let outcome = await CursorPaster.startPasteAtCursor(text, targetCheck: {
                guard await target.stillFocused() else { return false }
                return original.isCurrent
            }).value
            if outcome.result != .commandPosted { offerCopy() }
        }
    }

    private func ensurePanel() -> NSPanel {
        if let panel {
            return panel
        }

        let contentView = VoiceCommandConfirmationView(
            viewModel: viewModel,
            onDismiss: { [weak self] in self?.dismiss() },
            onPasteOutput: { [weak self] in self?.pasteOutputToPreviousApp() }
        )

        let hostingController = NSHostingController(rootView: contentView)
        let newPanel = NSPanel(contentViewController: hostingController)
        newPanel.delegate = self
        newPanel.title = "语音指令确认"
        newPanel.styleMask = [.titled, .closable, .resizable, .fullSizeContentView]
        newPanel.titleVisibility = .hidden
        newPanel.titlebarAppearsTransparent = true
        newPanel.isMovableByWindowBackground = true
        newPanel.level = .floating
        newPanel.isFloatingPanel = true
        newPanel.hidesOnDeactivate = false
        newPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        newPanel.isReleasedWhenClosed = false
        newPanel.setContentSize(NSSize(width: 580, height: 490))
        newPanel.minSize = NSSize(width: 500, height: 400)

        self.panel = newPanel
        return newPanel
    }

    private func positionOnActiveScreen(_ window: NSPanel) {
        let mouseLocation = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouseLocation, $0.frame, false) } ?? NSScreen.main
        guard let visibleFrame = screen?.visibleFrame else {
            window.center()
            return
        }
        let size = window.frame.size
        let originX = visibleFrame.midX - size.width / 2
        let originY = visibleFrame.midY - size.height / 2 + 40
        window.setFrameOrigin(NSPoint(x: originX, y: max(visibleFrame.minY + 24, originY)))
    }
}

private struct VoiceCommandConfirmationView: View {
    @ObservedObject var viewModel: VoiceCommandConfirmationViewModel
    let onDismiss: () -> Void
    let onPasteOutput: () -> Void

    private var assessment: VoiceCommandRiskAssessment {
        viewModel.riskAssessment
    }

    private var riskColor: Color {
        switch assessment.level {
        case .low:
            return AppTheme.Status.positive
        case .medium:
            return AppTheme.Status.warningStrong
        case .high:
            return AppTheme.Status.error
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            headerSection
                .padding(.horizontal, 20)
                .padding(.top, 28)
                .padding(.bottom, 14)

            Divider()
                .opacity(0.55)

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if !viewModel.spokenTranscript.isEmpty {
                        spokenTranscriptCard
                    }

                    summaryAndRiskSection

                    commandEditorSection

                    if viewModel.isRunning || viewModel.executionResult != nil {
                        executionResultSection
                    }
                }
                .padding(20)
            }

            Divider()
                .opacity(0.55)

            footerButtons
                .padding(.horizontal, 20)
                .padding(.vertical, 14)
        }
        .frame(minWidth: 500, minHeight: 400)
        .background(AppTheme.Surface.window)
    }

    private var headerSection: some View {
        HStack(spacing: 12) {
            Image(systemName: "terminal.fill")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 34, height: 34)
                .background(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(assessment.level == .high ? AppTheme.Status.error : ModeWorkflowKind.voiceCommand.tintColor)
                )

            VStack(alignment: .leading, spacing: 2) {
                Text("语音指令确认")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.primary)
                Text("确认命令内容与风险评估后再在本机执行")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            HStack(spacing: 6) {
                Circle()
                    .fill(riskColor)
                    .frame(width: 7, height: 7)
                Text(assessment.level.label)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(riskColor)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(
                Capsule()
                    .fill(riskColor.opacity(0.12))
            )
            .overlay(
                Capsule()
                    .strokeBorder(riskColor.opacity(0.35), lineWidth: 1)
            )
        }
    }

    private var spokenTranscriptCard: some View {
        VStack(alignment: .leading, spacing: 5) {
            Label("语音转写原文", systemImage: "waveform")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            Text(viewModel.spokenTranscript)
                .font(.system(size: 12.5))
                .foregroundStyle(.primary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(AppTheme.Surface.card)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(AppTheme.Border.subtle, lineWidth: 0.75)
        )
    }

    private var summaryAndRiskSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 7) {
                Image(systemName: "sparkles")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(AppTheme.Accent.primary)
                    .padding(.top, 2)
                Text(viewModel.summary)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if !assessment.reasons.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(assessment.reasons, id: \.self) { reason in
                        HStack(alignment: .top, spacing: 6) {
                            Image(
                                systemName: assessment.level == .high
                                    ? "exclamationmark.triangle.fill"
                                    : "info.circle.fill"
                            )
                            .font(.system(size: 11))
                            .foregroundStyle(riskColor)
                            .padding(.top, 2)
                            Text(reason)
                                .font(.caption)
                                .foregroundStyle(.primary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
                .background(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(riskColor.opacity(0.09))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(riskColor.opacity(0.30), lineWidth: 0.75)
                )
            }
        }
    }

    private var commandEditorSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("待执行命令（可直接编辑）")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)

                Spacer()

                Picker("", selection: $viewModel.shell) {
                    ForEach(VoiceCommandShell.allCases) { shell in
                        Text(shell.displayName).tag(shell)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .controlSize(.small)
                .frame(width: 190)
                .disabled(viewModel.isRunning)
            }

            PlainCodeTextEditor(
                text: $viewModel.command,
                fontSize: 12.5,
                isEditable: !viewModel.isRunning
            )
            .frame(minHeight: 104, maxHeight: 165)
            .background(AppTheme.Surface.control)
            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(AppTheme.Border.control.opacity(0.55), lineWidth: 1)
            )

            if viewModel.command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text("AI 未生成可执行命令，你可以手动填写后再执行，或按 Esc 取消。")
                    .font(.caption)
                    .foregroundStyle(AppTheme.Status.warningStrong)
            }
        }
    }

    private var executionResultSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            if viewModel.isRunning {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("正在本机执行命令（最长等待 30 秒）...")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(11)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(AppTheme.Surface.card)
                )
            } else if let result = viewModel.executionResult {
                HStack(spacing: 8) {
                    Image(systemName: result.succeeded ? "checkmark.circle.fill" : "xmark.octagon.fill")
                        .foregroundStyle(result.succeeded ? AppTheme.Status.positive : AppTheme.Status.error)

                    if result.timedOut {
                        Text("执行超时（已自动终止）")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(AppTheme.Status.error)
                    } else if result.succeeded {
                        Text(String(format: "执行成功 · %.2fs", result.duration))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(AppTheme.Status.positive)
                    } else {
                        Text(String(format: "执行失败（退出码 %d · %.2fs）", result.status, result.duration))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(AppTheme.Status.error)
                    }

                    Spacer()

                    if !viewModel.combinedOutputText.isEmpty {
                        Button(viewModel.copiedOutputFeedback ? "已复制" : "复制输出") {
                            viewModel.copyOutput()
                        }
                        .controlSize(.small)

                        Button("粘贴输出到原窗口") {
                            onPasteOutput()
                        }
                        .controlSize(.small)
                    }
                }

                let output = viewModel.combinedOutputText
                if output.isEmpty {
                    Text("（命令执行完毕，无终端文本输出）")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ScrollView {
                        Text(output)
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundStyle(result.succeeded ? Color.primary : AppTheme.Status.error)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 130)
                    .padding(10)
                    .background(AppTheme.Surface.control)
                    .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .strokeBorder(AppTheme.Border.control.opacity(0.45), lineWidth: 1)
                    )
                }
            }
        }
    }

    private var footerButtons: some View {
        HStack(spacing: 10) {
            AppActionButton(viewModel.isRunning ? "停止并关闭" : "取消") {
                onDismiss()
            }
            .keyboardShortcut(.escape, modifiers: [])

            Spacer()

            AppActionButton(viewModel.copiedCommandFeedback ? "已复制命令" : "复制命令") {
                viewModel.copyCommand()
            }
            .disabled(viewModel.command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

            if assessment.level == .high {
                AppActionButton(
                    viewModel.executionResult == nil ? "高风险 · 确认执行" : "高风险 · 再次执行",
                    kind: .destructive,
                    minWidth: 120
                ) {
                    viewModel.executeCommand()
                }
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(!viewModel.canRun)
            } else {
                AppActionButton(
                    viewModel.executionResult == nil ? "确认执行" : "再次执行",
                    kind: .primary,
                    minWidth: 104
                ) {
                    viewModel.executeCommand()
                }
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(!viewModel.canRun)
            }
        }
    }
}
