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
    @Published var isRunning: Bool = false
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
        !isRunning && !command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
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

    func load(proposal: VoiceCommandProposal) {
        spokenTranscript = proposal.spokenTranscript
        summary = proposal.summary
        shell = proposal.shell
        command = proposal.command
        aiReportedRisk = proposal.aiReportedRisk
        aiReason = proposal.aiReason
        isRunning = false
        executionResult = nil
        copiedCommandFeedback = false
        copiedOutputFeedback = false
    }

    func executeCommand() {
        guard canRun else { return }
        let commandToRun = command
        let selectedShell = shell
        let transcript = spokenTranscript

        isRunning = true
        executionResult = nil

        Task {
            let result = await VoiceCommandExecutor.run(
                command: commandToRun,
                shell: selectedShell,
                transcript: transcript,
                timeout: 30
            )
            await MainActor.run {
                self.isRunning = false
                self.executionResult = result
            }
        }
    }

    func copyCommand() {
        let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(trimmed, forType: .string)
        copiedCommandFeedback = true
        Task {
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            await MainActor.run { self.copiedCommandFeedback = false }
        }
    }

    func copyOutput() {
        let text = combinedOutputText
        guard !text.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        copiedOutputFeedback = true
        Task {
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            await MainActor.run { self.copiedOutputFeedback = false }
        }
    }
}

@MainActor
final class VoiceCommandConfirmationController {
    static let shared = VoiceCommandConfirmationController()

    private let viewModel = VoiceCommandConfirmationViewModel()
    private var panel: NSPanel?
    private var previousFrontmostApp: NSRunningApplication?

    private init() {}

    func present(proposal: VoiceCommandProposal) {
        let currentFrontmost = NSWorkspace.shared.frontmostApplication
        if currentFrontmost?.bundleIdentifier != Bundle.main.bundleIdentifier {
            previousFrontmostApp = currentFrontmost
        }

        viewModel.load(proposal: proposal)

        let window = ensurePanel()
        positionOnActiveScreen(window)
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    func dismiss() {
        panel?.orderOut(nil)
    }

    func pasteOutputToPreviousApp() {
        let text = viewModel.combinedOutputText
        guard !text.isEmpty else { return }
        let targetApp = previousFrontmostApp
        dismiss()

        Task { @MainActor in
            if let targetApp, !targetApp.isTerminated {
                targetApp.activate(options: [])
                try? await Task.sleep(nanoseconds: 140_000_000)
            }
            _ = CursorPaster.startPasteAtCursor(text)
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
        newPanel.setContentSize(NSSize(width: 560, height: 470))
        newPanel.minSize = NSSize(width: 480, height: 380)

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
            return .green
        case .medium:
            return .orange
        case .high:
            return .red
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            headerSection

            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if !viewModel.spokenTranscript.isEmpty {
                        spokenTranscriptCard
                    }

                    summaryAndRiskSection

                    commandEditorSection

                    if viewModel.isRunning || viewModel.executionResult != nil {
                        executionResultSection
                    }
                }
            }

            Divider()

            footerButtons
        }
        .padding(18)
        .frame(minWidth: 480, minHeight: 380)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var headerSection: some View {
        HStack(spacing: 10) {
            Image(systemName: "terminal.fill")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 30, height: 30)
                .background(
                    RoundedRectangle(cornerRadius: 8)
                        .fill(assessment.level == .high ? Color.red : Color.accentColor)
                )

            VStack(alignment: .leading, spacing: 2) {
                Text("语音指令确认")
                    .font(.headline)
                Text("请确认下方命令无误后再执行")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            HStack(spacing: 5) {
                Circle()
                    .fill(riskColor)
                    .frame(width: 7, height: 7)
                Text(assessment.level.label)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(riskColor)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(
                Capsule()
                    .fill(riskColor.opacity(0.12))
            )
            .overlay(
                Capsule()
                    .stroke(riskColor.opacity(0.35), lineWidth: 1)
            )
        }
        .padding(.top, 8)
    }

    private var spokenTranscriptCard: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("语音转写原文")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            Text(viewModel.spokenTranscript)
                .font(.system(size: 12.5))
                .foregroundStyle(.primary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
    }

    private var summaryAndRiskSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: "sparkles")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .padding(.top, 2)
                Text(viewModel.summary)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if !assessment.reasons.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(assessment.reasons, id: \.self) { reason in
                        HStack(alignment: .top, spacing: 6) {
                            Image(systemName: assessment.level == .high ? "exclamationmark.triangle.fill" : "info.circle.fill")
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
                .padding(9)
                .background(
                    RoundedRectangle(cornerRadius: 7)
                        .fill(riskColor.opacity(0.08))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 7)
                        .stroke(riskColor.opacity(0.28), lineWidth: 1)
                )
            }
        }
    }

    private var commandEditorSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("待执行命令（可先编辑）")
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

            TextEditor(text: $viewModel.command)
                .font(.system(size: 12.5, design: .monospaced))
                .frame(minHeight: 96, maxHeight: 160)
                .scrollContentBackground(.hidden)
                .padding(8)
                .background(Color(nsColor: .textBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 7))
                .overlay(
                    RoundedRectangle(cornerRadius: 7)
                        .stroke(Color.secondary.opacity(0.3), lineWidth: 1)
                )
                .disabled(viewModel.isRunning)

            if viewModel.command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text("AI 未生成可执行命令，你可以手动填写后再执行，或直接取消。")
                    .font(.caption)
                    .foregroundStyle(.orange)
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
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 8)
                        .fill(Color(nsColor: .controlBackgroundColor))
                )
            } else if let result = viewModel.executionResult {
                HStack(spacing: 8) {
                    Image(systemName: result.succeeded ? "checkmark.circle.fill" : "xmark.octagon.fill")
                        .foregroundStyle(result.succeeded ? .green : .red)

                    if result.timedOut {
                        Text("执行超时（已自动终止）")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.red)
                    } else if result.succeeded {
                        Text(String(format: "执行成功 · %.2fs", result.duration))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.green)
                    } else {
                        Text(String(format: "执行失败（退出码 %d · %.2fs）", result.status, result.duration))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.red)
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
                            .foregroundStyle(result.succeeded ? Color.primary : Color.red)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 130)
                    .padding(8)
                    .background(Color(nsColor: .textBackgroundColor))
                    .clipShape(RoundedRectangle(cornerRadius: 7))
                    .overlay(
                        RoundedRectangle(cornerRadius: 7)
                            .stroke(Color.secondary.opacity(0.25), lineWidth: 1)
                    )
                }
            }
        }
    }

    private var footerButtons: some View {
        HStack(spacing: 10) {
            Button("取消") {
                onDismiss()
            }
            .keyboardShortcut(.escape, modifiers: [])

            Spacer()

            Button(viewModel.copiedCommandFeedback ? "已复制命令" : "复制命令") {
                viewModel.copyCommand()
            }
            .disabled(viewModel.command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

            if assessment.level == .high {
                Button(viewModel.executionResult == nil ? "高风险 · 确认执行" : "高风险 · 再次执行") {
                    viewModel.executeCommand()
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(!viewModel.canRun)
            } else {
                Button(viewModel.executionResult == nil ? "确认执行" : "再次执行") {
                    viewModel.executeCommand()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(!viewModel.canRun)
            }
        }
    }
}
