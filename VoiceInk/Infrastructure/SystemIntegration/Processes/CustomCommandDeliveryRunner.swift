// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

struct CustomCommandDeliveryContext {
    let transcript: String
    let parameters: ScriptParameterValues?
    private let actionJSON: String?

    init(transcript: String, actionJSON: String? = nil) {
        self.actionJSON = actionJSON
        self.transcript = transcript
        self.parameters = nil
    }

    init(parameters: ScriptParameterValues) {
        self.actionJSON = nil
        self.transcript = parameters.json
        self.parameters = parameters
    }

    var standardInput: String {
        actionJSON ?? transcript
    }

    var environment: [String: String] {
        var env = parameters?.environment ?? [:]
        if let actionJSON { env["VOICEINK_PARAMS_JSON"] = actionJSON }
        env["VOICEINK_TRANSCRIPT"] = transcript
        return env
    }
}

struct CustomCommandDeliveryResult {
    let status: Int32
    let stdout: String
    let stderr: String
}

enum CustomCommandDeliveryError: Error, LocalizedError {
    case commandNotConfigured
    case appleShortcutNotAvailable
    case scriptFileNotFound(String)
    case scriptFileIsDirectory(String)
    case scriptFileNotExecutable(String)
    case outputTooLarge
    case incompleteOutput
    case invalidOutput
    case noTextToDeliver
    case launchFailed(String)
    case timeout(seconds: Double)
    case nonZeroExit(status: Int32, stderr: String)

    var errorDescription: String? {
        switch self {
        case .commandNotConfigured:
            return "尚未选择快捷指令，也未配置脚本文件或脚本代码。"
        case .appleShortcutNotAvailable:
            return "未找到系统快捷指令命令行工具（/usr/bin/shortcuts），无法运行快捷指令。"
        case .scriptFileNotFound(let path):
            return "找不到脚本文件：\(path)"
        case .scriptFileIsDirectory(let path):
            return "所选路径是文件夹而非脚本文件：\(path)"
        case .scriptFileNotExecutable(let path):
            return "无法识别该文件的运行方式，请为其添加可执行权限（chmod +x）或使用常见脚本扩展名：\(URL(fileURLWithPath: path).lastPathComponent)"
        case .outputTooLarge:
            return "返回内容超过 1 MiB，已停止接收结果，未自动键入或发送。"
        case .incompleteOutput:
            return "未能完整读取返回内容，已停止处理结果。"
        case .invalidOutput:
            return "返回内容不是有效的 UTF-8 文本，已停止处理结果。"
        case .noTextToDeliver:
            return "没有可交给脚本或快捷指令处理的识别文本。"
        case .launchFailed(let message):
            return "启动失败：\(message)"
        case .timeout(let seconds):
            return "执行超时（超过 \(Int(seconds)) 秒）。"
        case .nonZeroExit(let status, let stderr):
            let details = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            if details.isEmpty {
                return "执行失败（退出码 \(status)）。"
            }
            return "执行失败（退出码 \(status)）：\(String(details.prefix(300)))"
        }
    }
}

enum CustomCommandDeliveryRunner {
    static func run(
        customCommand: ModeCustomCommand,
        context: CustomCommandDeliveryContext,
        captureOutput: Bool = true
    ) async throws -> CustomCommandDeliveryResult {
        try await run(customCommand: customCommand, timeout: customCommand.timeLimit.timeout,
                      context: context, captureOutput: captureOutput)
    }

    static func run(
        customCommand: ModeCustomCommand,
        timeout: TimeInterval?,
        context: CustomCommandDeliveryContext,
        captureOutput: Bool = true
    ) async throws -> CustomCommandDeliveryResult {
        try Task.checkCancellation()
        if customCommand.parameterSchema != nil || context.parameters != nil || customCommand.isReminder {
            guard let parameters = context.parameters, customCommand.parameterSchema == parameters.schema,
                  try customCommand.validatedParameters(parameters.values) == parameters else {
                throw ScriptParameterError("未收到通过校验的参数，已停止运行。")
            }
        }
        switch customCommand.sourceKind {
        case .appleShortcut:
            return try await runAppleShortcut(
                customCommand: customCommand,
                timeout: timeout,
                context: context,
                captureOutput: captureOutput
            )
        case .scriptFile:
            guard let path = customCommand.trimmedScriptFilePath else {
                throw CustomCommandDeliveryError.commandNotConfigured
            }
            let plan = try CustomCommandScriptFileResolver.resolve(
                filePath: path,
                arguments: customCommand.trimmedScriptArguments,
                parameters: context.parameters
            )
            return try await run(plan: plan, timeout: timeout, context: context, captureOutput: captureOutput)
        case .inlineScript:
            return try await run(command: customCommand.command, timeout: timeout, context: context, captureOutput: captureOutput)
        }
    }

    private static func runAppleShortcut(
        customCommand: ModeCustomCommand,
        timeout: TimeInterval?,
        context: CustomCommandDeliveryContext,
        captureOutput: Bool = true
    ) async throws -> CustomCommandDeliveryResult {
        try Task.checkCancellation()
        guard let shortcutName = customCommand.trimmedAppleShortcutName else {
            throw CustomCommandDeliveryError.commandNotConfigured
        }
        guard AppleShortcutsService.isAvailable else {
            throw CustomCommandDeliveryError.appleShortcutNotAvailable
        }

        let fm = FileManager.default
        let directory = fm.temporaryDirectory.appendingPathComponent("voiceink-shortcut-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: directory) }
        let input = directory.appendingPathComponent("input.txt")
        try Data(context.standardInput.utf8).write(to: input, options: .withoutOverwriting)
        let output = captureOutput && customCommand.appleShortcutOutputHandling != .ignore
            ? directory.appendingPathComponent("output.txt") : nil
        let arguments = AppleShortcutsService.buildRunArguments(
            shortcutName: shortcutName, inputFilePath: input.path, outputFilePath: output?.path
        )
        // Shortcuts receives only the input file. Never treat the CLI's own
        // status messages as the text returned by a shortcut.
        let result = try await CommandProcess(
            executable: URL(fileURLWithPath: AppleShortcutsService.shortcutsBinaryPath),
            arguments: arguments, captureOutput: false,
            environment: { ShellCommandEnvironment.systemEnvironment() }
        ).run(timeout: timeout)
        guard let output, fm.fileExists(atPath: output.path) else { return result }
        try Task.checkCancellation()
        let text = try CommandOutputCollector.readResult(at: output)
        return CustomCommandDeliveryResult(status: result.status, stdout: text, stderr: result.stderr)
    }

    static func run(
        command: String,
        timeout: TimeInterval?,
        context: CustomCommandDeliveryContext,
        captureOutput: Bool = true
    ) async throws -> CustomCommandDeliveryResult {
        try Task.checkCancellation()
        let trimmedCommand = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedCommand.isEmpty else {
            throw CustomCommandDeliveryError.commandNotConfigured
        }

        let plan = CustomCommandExecutionPlan(
            executableURL: URL(fileURLWithPath: "/bin/zsh"),
            arguments: ["-lc", trimmedCommand],
            workingDirectoryURL: nil,
            additionalEnvironment: [:],
            interpreterLabel: "zsh",
            previewCommand: trimmedCommand
        )
        return try await run(plan: plan, timeout: timeout, context: context, captureOutput: captureOutput)
    }

    private static func run(
        plan: CustomCommandExecutionPlan,
        timeout: TimeInterval?,
        context: CustomCommandDeliveryContext,
        captureOutput: Bool
    ) async throws -> CustomCommandDeliveryResult {
        let env = context.environment.merging(plan.additionalEnvironment) { _, new in new }
        return try await CommandProcess(
            executable: plan.executableURL, arguments: plan.arguments,
            directory: plan.workingDirectoryURL, input: context.standardInput,
            captureOutput: captureOutput,
            environment: { ShellCommandEnvironment.commandEnvironment(additionalEnvironment: env) }
        ).run(timeout: timeout)
    }
}
