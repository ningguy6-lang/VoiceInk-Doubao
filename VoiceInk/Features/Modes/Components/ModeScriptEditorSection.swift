// SPDX-License-Identifier: GPL-3.0-or-later
// Added for this modified fork of Beingpax/VoiceInk on 2026-12-04.
// Licensed under the GNU General Public License v3.0 (see LICENSE).

import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct ModeScriptEditorSection: View {
    @Binding var sourceKind: CustomCommandSourceKind
    @Binding var inlineCommand: String
    @Binding var scriptFilePath: String
    @Binding var scriptArguments: String

    @State private var isDropTargeted = false
    @State private var importWarning: String?
    @State private var isTestRunnerExpanded = false
    @State private var testInputText = "测试文本：你好 VoiceInk"
    @State private var isRunningTest = false
    @State private var testResult: ScriptTestRunResult?

    private struct ScriptTestRunResult {
        let succeeded: Bool
        let summary: String
        let output: String
    }

    private var currentCustomCommand: ModeCustomCommand {
        ModeCustomCommand(
            sourceKind: sourceKind,
            command: inlineCommand,
            scriptFilePath: scriptFilePath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : scriptFilePath,
            scriptArguments: scriptArguments.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : scriptArguments
        )
    }

    private var resolvedFilePlan: Result<CustomCommandExecutionPlan, Error>? {
        let trimmed = scriptFilePath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return Result {
            try CustomCommandScriptFileResolver.resolve(
                filePath: trimmed,
                arguments: scriptArguments
            )
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("脚本来源", selection: $sourceKind) {
                ForEach(CustomCommandSourceKind.allCases) { kind in
                    Text(kind.title).tag(kind)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .onChange(of: sourceKind) { _, _ in
                importWarning = nil
                testResult = nil
            }

            switch sourceKind {
            case .scriptFile:
                scriptFileArea
            case .inlineScript:
                inlineScriptArea
            }

            if let importWarning {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(.orange)
                        .padding(.top, 1)
                    Text(importWarning)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Text("最终文本通过标准输入 stdin 与环境变量 $VOICEINK_TRANSCRIPT 传给脚本。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            testRunnerDisclosure
        }
    }

    // MARK: - Script File Mode

    @ViewBuilder
    private var scriptFileArea: some View {
        let trimmedPath = scriptFilePath.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedPath.isEmpty {
            emptyDropZone
        } else {
            selectedFileCard(path: trimmedPath)
        }
    }

    private var emptyDropZone: some View {
        VStack(spacing: 8) {
            Image(systemName: "doc.badge.gearshape")
                .font(.system(size: 22, weight: .medium))
                .foregroundStyle(isDropTargeted ? AppTheme.Accent.primary : .secondary)

            Text("选择本地脚本文件，或直接从 Finder 拖入此处")
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(.primary)

            Text("支持 .sh / .zsh / .bash / .py / .scpt / .applescript / .js / .rb 及可执行文件")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            Button {
                chooseScriptFileForLinking()
            } label: {
                Label("选择脚本文件…", systemImage: "folder")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .padding(.top, 2)
        }
        .padding(.vertical, 16)
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(isDropTargeted ? AppTheme.Accent.fill.opacity(0.6) : AppTheme.Surface.control)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(
                    isDropTargeted ? AppTheme.Accent.primary : AppTheme.Border.control.opacity(0.65),
                    style: StrokeStyle(lineWidth: isDropTargeted ? 1.5 : 1, dash: [5, 3])
                )
        )
        .onDrop(of: [UTType.fileURL], isTargeted: $isDropTargeted, perform: handleFileDrop)
    }

    private func selectedFileCard(path: String) -> some View {
        let expandedPath = NSString(string: path).expandingTildeInPath
        let fileURL = URL(fileURLWithPath: expandedPath)
        let abbreviatedPath = (expandedPath as NSString).abbreviatingWithTildeInPath
        let planResult = resolvedFilePlan

        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: expandedPath))
                    .resizable()
                    .frame(width: 28, height: 28)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(fileURL.lastPathComponent)
                            .font(.system(size: 13, weight: .semibold))
                            .lineLimit(1)

                        if case .success(let plan)? = planResult {
                            Text(plan.interpreterLabel)
                                .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                                .foregroundStyle(Color(nsColor: .systemTeal))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1.5)
                                .background(
                                    Capsule().fill(Color(nsColor: .systemTeal).opacity(0.14))
                                )
                        } else if case .failure? = planResult {
                            Text("不可执行")
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1.5)
                                .background(Capsule().fill(Color.red.opacity(0.85)))
                        }
                    }

                    Text(abbreviatedPath)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                Spacer(minLength: 4)
            }

            if case .failure(let error)? = planResult {
                Text((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 6) {
                Button("更换文件…") {
                    chooseScriptFileForLinking()
                }
                .controlSize(.small)

                Button("在 Finder 显示") {
                    if FileManager.default.fileExists(atPath: expandedPath) {
                        NSWorkspace.shared.activateFileViewerSelecting([fileURL])
                    }
                }
                .controlSize(.small)
                .disabled(!FileManager.default.fileExists(atPath: expandedPath))

                Button("导入代码编辑") {
                    convertLinkedFileToInline(at: fileURL)
                }
                .controlSize(.small)
                .disabled(!FileManager.default.fileExists(atPath: expandedPath))

                Spacer()

                Button(role: .destructive) {
                    scriptFilePath = ""
                    importWarning = nil
                    testResult = nil
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.borderless)
                .controlSize(.small)
                .help("移除已关联脚本文件")
            }

            Divider().opacity(0.5)

            VStack(alignment: .leading, spacing: 5) {
                TextField("可选附加参数（例如 --lang zh）", text: $scriptArguments)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12, design: .monospaced))

                if case .success(let plan)? = planResult {
                    Text("将执行：\(plan.previewCommand)")
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.tertiary)
                        .lineLimit(2)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(isDropTargeted ? AppTheme.Accent.fill.opacity(0.5) : AppTheme.Surface.control)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(
                    isDropTargeted ? AppTheme.Accent.primary : AppTheme.Border.control.opacity(0.55),
                    lineWidth: isDropTargeted ? 1.5 : 1
                )
        )
        .onDrop(of: [UTType.fileURL], isTargeted: $isDropTargeted, perform: handleFileDrop)
    }

    // MARK: - Inline Script Mode

    private var inlineScriptArea: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Button {
                    importFileContentsIntoInlineEditor()
                } label: {
                    Label("从文件导入…", systemImage: "square.and.arrow.down")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Menu {
                    ForEach(CustomCommandTemplate.allCases) { template in
                        Button(template.displayName) {
                            inlineCommand = template.command
                            importWarning = nil
                            testResult = nil
                        }
                    }
                } label: {
                    Label("内置模板", systemImage: "doc.on.doc")
                }
                .menuStyle(.button)
                .buttonStyle(.bordered)
                .controlSize(.small)

                Spacer()
            }

            PlainCodeTextEditor(text: $inlineCommand, fontSize: 12)
                .frame(minHeight: 100, maxHeight: 150)
                .background(AppTheme.Surface.control)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(AppTheme.Border.control.opacity(0.45), lineWidth: 1)
                )
        }
    }

    // MARK: - Test Runner

    private var testRunnerDisclosure: some View {
        ExpandableSettingsRow(
            title: "测试运行脚本",
            isExpanded: $isTestRunnerExpanded
        ) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    TextField("输入用于试跑的测试文本", text: $testInputText)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12))

                    Button {
                        runScriptTest()
                    } label: {
                        HStack(spacing: 4) {
                            if isRunningTest {
                                ProgressView()
                                    .controlSize(.small)
                            } else {
                                Image(systemName: "play.fill")
                                    .font(.system(size: 10))
                            }
                            Text(isRunningTest ? "运行中" : "试跑")
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(!currentCustomCommand.isConfigured || isRunningTest)
                }

                if let testResult {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 5) {
                            Image(systemName: testResult.succeeded ? "checkmark.circle.fill" : "xmark.circle.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(testResult.succeeded ? Color.green : Color.red)
                            Text(testResult.summary)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(testResult.succeeded ? Color.primary : Color.red)
                        }

                        if !testResult.output.isEmpty {
                            Text(testResult.output)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .lineLimit(5)
                                .textSelection(.enabled)
                                .padding(6)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .fill(AppTheme.Surface.subtle)
                                )
                        }
                    }
                }
            }
        }
    }

    // MARK: - Actions

    private func makeScriptOpenPanel(title: String, prompt: String) -> NSOpenPanel {
        let panel = NSOpenPanel()
        panel.title = title
        panel.prompt = prompt
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.resolvesAliases = true
        panel.treatsFilePackagesAsDirectories = false

        let existingTrimmed = scriptFilePath.trimmingCharacters(in: .whitespacesAndNewlines)
        if !existingTrimmed.isEmpty {
            let expanded = NSString(string: existingTrimmed).expandingTildeInPath
            let dir = URL(fileURLWithPath: expanded).deletingLastPathComponent()
            if FileManager.default.fileExists(atPath: dir.path) {
                panel.directoryURL = dir
            }
        }
        return panel
    }

    private func chooseScriptFileForLinking() {
        let panel = makeScriptOpenPanel(title: "选择本地脚本文件", prompt: "选择")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        scriptFilePath = url.path
        importWarning = nil
        testResult = nil
    }

    private func importFileContentsIntoInlineEditor() {
        let panel = makeScriptOpenPanel(title: "从文件导入脚本代码", prompt: "导入")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        loadFileContentIntoInline(at: url)
    }

    private func convertLinkedFileToInline(at url: URL) {
        if loadFileContentIntoInline(at: url) {
            sourceKind = .inlineScript
        }
    }

    @discardableResult
    private func loadFileContentIntoInline(at url: URL) -> Bool {
        do {
            let data = try Data(contentsOf: url)
            guard data.count <= 512 * 1024 else {
                importWarning = "文件超过 512 KB，建议切换到「脚本文件」模式直接关联运行。"
                return false
            }
            guard let text = String(data: data, encoding: .utf8) else {
                importWarning = "该文件不是纯文本脚本（例如编译后的 .scpt 二进制文件），请使用「脚本文件」模式直接关联运行。"
                return false
            }
            inlineCommand = text
            importWarning = nil
            testResult = nil
            return true
        } catch {
            importWarning = "读取脚本文件失败：\(error.localizedDescription)"
            return false
        }
    }

    private func handleFileDrop(providers: [NSItemProvider]) -> Bool {
        guard let provider = providers.first(where: { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) })
        else {
            return false
        }

        provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
            let droppedURL: URL?
            if let data = item as? Data {
                droppedURL = URL(dataRepresentation: data, relativeTo: nil)
            } else if let url = item as? URL {
                droppedURL = url
            } else if let str = item as? String {
                droppedURL = URL(string: str)
            } else {
                droppedURL = nil
            }

            guard let url = droppedURL, url.isFileURL else { return }
            DispatchQueue.main.async {
                var isDir: ObjCBool = false
                guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), !isDir.boolValue else {
                    importWarning = "请拖入单个脚本文件，而不是文件夹。"
                    return
                }
                scriptFilePath = url.path
                importWarning = nil
                testResult = nil
            }
        }
        return true
    }

    private func runScriptTest() {
        let command = currentCustomCommand
        let sample = testInputText
        isRunningTest = true
        testResult = nil
        let start = Date()

        Task {
            do {
                let result = try await CustomCommandDeliveryRunner.run(
                    customCommand: command,
                    timeout: 10,
                    context: CustomCommandDeliveryContext(transcript: sample)
                )
                let elapsedMs = max(1, Int(Date().timeIntervalSince(start) * 1000))
                let combinedOutput = [
                    result.stdout.trimmingCharacters(in: .whitespacesAndNewlines),
                    result.stderr.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        ? ""
                        : "[stderr]\n\(result.stderr.trimmingCharacters(in: .whitespacesAndNewlines))",
                ]
                .filter { !$0.isEmpty }
                .joined(separator: "\n")

                await MainActor.run {
                    isRunningTest = false
                    testResult = ScriptTestRunResult(
                        succeeded: true,
                        summary: "执行成功（退出码 0 · \(elapsedMs) ms）",
                        output: combinedOutput.isEmpty ? "（无标准输出）" : combinedOutput
                    )
                }
            } catch {
                let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                await MainActor.run {
                    isRunningTest = false
                    testResult = ScriptTestRunResult(
                        succeeded: false,
                        summary: "执行失败",
                        output: message
                    )
                }
            }
        }
    }
}
