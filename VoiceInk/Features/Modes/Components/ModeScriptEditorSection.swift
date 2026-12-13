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
    @Binding var appleShortcutName: String
    @Binding var appleShortcutOutputHandling: AppleShortcutOutputHandling
    @Binding var timeLimits: CommandTimeLimits
    let usesParameters: Bool
    let useReminder: () -> Void
    var isLibraryAction = false
    @State private var confirmReplacement = false

    @State private var isDropTargeted = false
    @State private var importWarning: String?
    @State private var isTestRunnerExpanded = false
    @State private var testInputText = "测试文本：你好 VoiceInk"
    @State private var runningTestID: UUID?
    private var isRunningTest: Bool { runningTestID != nil }
    @State private var testResult: ScriptTestRunResult?
    @State private var availableShortcuts: [String] = []
    @State private var isLoadingShortcuts = false
    @State private var shortcutsLoadError: String?
    @State private var hasLoadedShortcutsOnce = false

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
            scriptArguments: scriptArguments.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : scriptArguments,
            appleShortcutName: appleShortcutName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? nil : appleShortcutName,
            appleShortcutOutputHandling: appleShortcutOutputHandling,
            timeLimits: timeLimits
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
            Picker("执行方式", selection: $sourceKind) {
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
            case .appleShortcut:
                appleShortcutArea
            case .scriptFile:
                scriptFileArea
            case .inlineScript:
                if inlineCommand == ScriptReminder.source {
                    reminderArea
                } else {
                    inlineScriptArea
                }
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

            CommandTimeLimitPicker(source: sourceKind, limit: $timeLimits[sourceKind])
                .id(sourceKind)

            if !isLibraryAction && !usesParameters && !currentCustomCommand.isReminder {
                Text(
                    sourceKind == .appleShortcut
                        ? "最终文本会作为「快捷指令输入」传入，可直接使用这个变量接收。"
                        : "最终文本通过标准输入 stdin 与环境变量 $VOICEINK_TRANSCRIPT 传给脚本。"
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                testRunnerDisclosure
            }
        }
        .confirmationDialog("用语音提醒模板替换现有代码和参数？", isPresented: $confirmReplacement,
                            titleVisibility: .visible) {
            Button("替换为语音提醒", role: .destructive) { useReminder() }
            Button("取消", role: .cancel) {}
        }
        .task(id: sourceKind == .appleShortcut) {
            guard sourceKind == .appleShortcut, !hasLoadedShortcutsOnce else { return }
            await reloadAvailableShortcuts()
        }
    }

    // MARK: - Apple Shortcut Mode

    private var appleShortcutArea: some View {
        let trimmedName = appleShortcutName.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasMissingSavedSelection =
            !trimmedName.isEmpty && !availableShortcuts.isEmpty && !availableShortcuts.contains(trimmedName)

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "square.2.layers.3d.top.filled")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Color(nsColor: .systemIndigo))

                Text("本机快捷指令")
                    .font(.system(size: 12.5, weight: .semibold))

                if !availableShortcuts.isEmpty {
                    Text("\(availableShortcuts.count) 个")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(Capsule().fill(AppTheme.Surface.subtle))
                }

                Spacer(minLength: 4)

                Button {
                    Task { await reloadAvailableShortcuts() }
                } label: {
                    if isLoadingShortcuts {
                        ProgressView()
                            .controlSize(.mini)
                    } else {
                        Label("刷新", systemImage: "arrow.clockwise")
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(isLoadingShortcuts)

                Button {
                    AppleShortcutsService.openInShortcutsApp(named: trimmedName.isEmpty ? nil : trimmedName)
                } label: {
                    Label(trimmedName.isEmpty ? "打开 App" : "查看指令", systemImage: "arrow.up.right.square")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            if isLoadingShortcuts && availableShortcuts.isEmpty {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("正在读取本机「快捷指令」列表…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 2)
            } else if !availableShortcuts.isEmpty {
                Picker("选择快捷指令", selection: $appleShortcutName) {
                    Text("请选择要调用的快捷指令…").tag("")
                    if hasMissingSavedSelection {
                        Text("\(trimmedName)（当前列表未找到）").tag(appleShortcutName)
                    }
                    ForEach(availableShortcuts, id: \.self) { name in
                        Text(name).tag(name)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .frame(maxWidth: .infinity, alignment: .leading)
                .onChange(of: appleShortcutName) { _, _ in
                    testResult = nil
                }
            } else if shortcutsLoadError == nil && hasLoadedShortcutsOnce {
                Text("未检测到已创建的快捷指令，可在系统「快捷指令」App 中新建后点击刷新，或直接手动输入名称。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let shortcutsLoadError {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(.orange)
                        .padding(.top, 1)
                    Text(shortcutsLoadError)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if availableShortcuts.isEmpty || hasMissingSavedSelection {
                TextField("或手动输入快捷指令精确名称", text: $appleShortcutName)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12))
                    .onChange(of: appleShortcutName) { _, _ in
                        testResult = nil
                    }
            }

            Divider().opacity(0.5)

            HStack(spacing: 8) {
                Text("返回结果")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)

                Spacer(minLength: 8)

                Picker("返回结果", selection: $appleShortcutOutputHandling) {
                    ForEach(AppleShortcutOutputHandling.allCases) { handling in
                        Text(handling.title).tag(handling)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(AppTheme.Surface.control)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(AppTheme.Border.control.opacity(0.55), lineWidth: 1)
        )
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
                TextField(usesParameters ? "附加参数，例如 --title {{title}}" : "可选附加参数（例如 --lang zh）",
                          text: $scriptArguments)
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

    private var reminderArea: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("语音提醒", systemImage: "bell.badge.fill")
                .font(.body.weight(.semibold)).foregroundStyle(WorkspaceSurface.iris)
            Text("说出事项和时间，添加到系统「提醒事项」的默认列表。首次使用可能需要允许自动化。")
                .font(.callout).fixedSize(horizontal: false, vertical: true)
            HStack {
                DisclosureGroup("查看脚本") {
                    Text(ScriptReminder.source).font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 4)
                Button("改用自定义代码") { inlineCommand = "" }.buttonStyle(.link).fixedSize()
            }
            .font(.callout)
        }
        .padding(12)
        .background(WorkspaceSurface.iris.opacity(0.07), in: RoundedRectangle(cornerRadius: 9))
    }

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
                    Button("语音提醒（AI 提取参数）") {
                        if inlineCommand.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !usesParameters {
                            useReminder()
                        } else {
                            confirmReplacement = true
                        }
                    }
                    Divider()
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
            title: sourceKind == .appleShortcut ? "测试运行快捷指令" : "测试运行脚本",
            isExpanded: $isTestRunnerExpanded
        ) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    TextField("输入用于试跑的测试文本", text: $testInputText)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12))

                    Button {
                        if let runningTestID {
                            ScriptExecutionPool.shared.cancel(runningTestID)
                        } else {
                            runScriptTest()
                        }
                    } label: {
                        HStack(spacing: 4) {
                            if isRunningTest {
                                ProgressView()
                                    .controlSize(.small)
                            } else {
                                Image(systemName: "play.fill")
                                    .font(.system(size: 10))
                            }
                            Text(isRunningTest ? "停止" : "试跑")
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(!currentCustomCommand.isConfigured && !isRunningTest)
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
            guard (try url.resolvingSymlinksInPath().resourceValues(forKeys: [.isRegularFileKey])).isRegularFile == true else {
                importWarning = "请选择本地脚本文件。"
                return false
            }
            let file = try FileHandle(forReadingFrom: url)
            defer { try? file.close() }
            let data = try file.read(upToCount: 512 * 1024 + 1) ?? Data()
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

    private func reloadAvailableShortcuts() async {
        await MainActor.run {
            isLoadingShortcuts = true
            shortcutsLoadError = nil
        }

        do {
            let shortcuts = try await AppleShortcutsService.listShortcuts(timeout: 5)
            await MainActor.run {
                availableShortcuts = shortcuts
                hasLoadedShortcutsOnce = true
                isLoadingShortcuts = false
                shortcutsLoadError = nil
            }
        } catch {
            let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            await MainActor.run {
                hasLoadedShortcutsOnce = true
                isLoadingShortcuts = false
                shortcutsLoadError = message
            }
        }
    }

    private func runScriptTest() {
        guard !usesParameters, !currentCustomCommand.isReminder else { return }
        let command = currentCustomCommand
        let sample = testInputText
        testResult = nil
        let start = Date()

        runningTestID = ScriptExecutionPool.shared.start(onFinish: { id in
            if runningTestID == id { runningTestID = nil }
        }) { id in
            do {
                let result = try await ScriptExecutionPool.shared.runCommand(
                    command, id: id, context: .init(transcript: sample),
                    title: "试跑 · " + command.sourceKind.title, testing: true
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

                let emptyOutputPlaceholder =
                    command.sourceKind == .appleShortcut
                    ? (command.appleShortcutOutputHandling == .ignore
                        ? "（快捷指令已执行；当前设置为「仅运行」，未捕获返回文本）"
                        : "（快捷指令已执行，无返回文本）")
                    : "（无标准输出）"

                testResult = ScriptTestRunResult(
                    succeeded: true,
                    summary: "执行成功（退出码 0 · \(elapsedMs) ms）",
                    output: combinedOutput.isEmpty ? emptyOutputPlaceholder : combinedOutput
                )
            } catch is CancellationError {
                testResult = ScriptTestRunResult(succeeded: false, summary: "已停止", output: "已完成的操作不会撤销。")
            } catch {
                testResult = ScriptTestRunResult(succeeded: false, summary: "执行失败", output: error.localizedDescription)
            }
        }
        if runningTestID == nil {
            testResult = ScriptTestRunResult(succeeded: false, summary: "请稍后再试", output: ScriptExecutionPool.busyMessage)
        }
    }
}
