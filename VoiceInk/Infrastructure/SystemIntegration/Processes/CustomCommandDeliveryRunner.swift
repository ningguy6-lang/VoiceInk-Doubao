import Darwin
import Foundation
import os

struct CustomCommandDeliveryContext {
    let transcript: String

    var standardInput: String {
        transcript
    }

    var environment: [String: String] {
        [
            "VOICEINK_TRANSCRIPT": transcript
        ]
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

struct CustomCommandExecutionPlan: Equatable {
    let executableURL: URL
    let arguments: [String]
    let workingDirectoryURL: URL?
    let additionalEnvironment: [String: String]
    let interpreterLabel: String
    let previewCommand: String
    var passesStandardInput: Bool = true
}

enum CustomCommandScriptFileResolver {
    static let supportedExtensions: Set<String> = [
        "sh", "zsh", "bash", "command", "py", "scpt", "applescript", "jxa", "js", "mjs", "rb", "pl",
    ]

    static func resolve(
        filePath rawPath: String,
        arguments rawArguments: String? = nil,
        fileManager: FileManager = .default
    ) throws -> CustomCommandExecutionPlan {
        let trimmedPath = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPath.isEmpty else {
            throw CustomCommandDeliveryError.commandNotConfigured
        }

        let expandedPath = NSString(string: trimmedPath).expandingTildeInPath
        let fileURL = URL(fileURLWithPath: expandedPath).standardizedFileURL
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: fileURL.path, isDirectory: &isDirectory) else {
            throw CustomCommandDeliveryError.scriptFileNotFound(fileURL.path)
        }
        guard !isDirectory.boolValue else {
            throw CustomCommandDeliveryError.scriptFileIsDirectory(fileURL.path)
        }

        let parsedArgs = splitArguments(rawArguments ?? "")
        let ext = fileURL.pathExtension.lowercased()
        let isExecutable = fileManager.isExecutableFile(atPath: fileURL.path)
        let shebang = readShebang(at: fileURL)

        let executableURL: URL
        let runnerArgs: [String]
        let interpreterLabel: String

        if isExecutable && (shebang != nil || ext.isEmpty || ext == "command") {
            executableURL = fileURL
            runnerArgs = parsedArgs
            interpreterLabel = shebang.map { "直接执行 (\($0))" } ?? "直接执行"
        } else {
            switch ext {
            case "zsh":
                executableURL = URL(fileURLWithPath: "/bin/zsh")
                runnerArgs = [fileURL.path] + parsedArgs
                interpreterLabel = "zsh"
            case "bash":
                executableURL = URL(fileURLWithPath: "/bin/bash")
                runnerArgs = [fileURL.path] + parsedArgs
                interpreterLabel = "bash"
            case "sh", "command":
                executableURL = URL(fileURLWithPath: "/bin/zsh")
                runnerArgs = [fileURL.path] + parsedArgs
                interpreterLabel = "zsh"
            case "py":
                executableURL = URL(fileURLWithPath: "/usr/bin/env")
                runnerArgs = ["python3", fileURL.path] + parsedArgs
                interpreterLabel = "python3"
            case "scpt", "applescript":
                executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
                runnerArgs = [fileURL.path] + parsedArgs
                interpreterLabel = "osascript"
            case "jxa":
                executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
                runnerArgs = ["-l", "JavaScript", fileURL.path] + parsedArgs
                interpreterLabel = "osascript (JXA)"
            case "js", "mjs":
                executableURL = URL(fileURLWithPath: "/usr/bin/env")
                runnerArgs = ["node", fileURL.path] + parsedArgs
                interpreterLabel = "node"
            case "rb":
                executableURL = URL(fileURLWithPath: "/usr/bin/env")
                runnerArgs = ["ruby", fileURL.path] + parsedArgs
                interpreterLabel = "ruby"
            case "pl":
                executableURL = URL(fileURLWithPath: "/usr/bin/env")
                runnerArgs = ["perl", fileURL.path] + parsedArgs
                interpreterLabel = "perl"
            default:
                if isExecutable {
                    executableURL = fileURL
                    runnerArgs = parsedArgs
                    interpreterLabel = "直接执行"
                } else if let shebangTokens = parseShebangCommand(from: fileURL) {
                    executableURL = URL(fileURLWithPath: shebangTokens.executable)
                    runnerArgs = shebangTokens.arguments + [fileURL.path] + parsedArgs
                    interpreterLabel = URL(fileURLWithPath: shebangTokens.executable).lastPathComponent
                } else {
                    throw CustomCommandDeliveryError.scriptFileNotExecutable(fileURL.path)
                }
            }
        }

        let previewParts = ([executableURL.path] + runnerArgs).map(shellEscapedPreview)
        return CustomCommandExecutionPlan(
            executableURL: executableURL,
            arguments: runnerArgs,
            workingDirectoryURL: fileURL.deletingLastPathComponent(),
            additionalEnvironment: ["VOICEINK_SCRIPT_PATH": fileURL.path],
            interpreterLabel: interpreterLabel,
            previewCommand: previewParts.joined(separator: " ")
        )
    }

    static func splitArguments(_ input: String) -> [String] {
        var result: [String] = []
        var current = ""
        var quote: Character? = nil
        var isEscaping = false

        for ch in input {
            if isEscaping {
                current.append(ch)
                isEscaping = false
                continue
            }
            if ch == "\\" && quote != "'" {
                isEscaping = true
                continue
            }
            if let activeQuote = quote {
                if ch == activeQuote {
                    quote = nil
                } else {
                    current.append(ch)
                }
                continue
            }
            if ch == "\"" || ch == "'" {
                quote = ch
                continue
            }
            if ch.isWhitespace {
                if !current.isEmpty {
                    result.append(current)
                    current = ""
                }
                continue
            }
            current.append(ch)
        }

        if isEscaping {
            current.append("\\")
        }
        if !current.isEmpty {
            result.append(current)
        }
        return result
    }

    private static func readShebang(at url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: 256),
            let text = String(data: data, encoding: .utf8),
            text.hasPrefix("#!")
        else {
            return nil
        }
        let firstLine = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        let trimmed = firstLine.dropFirst(2).trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func parseShebangCommand(from url: URL) -> (executable: String, arguments: [String])? {
        guard let line = readShebang(at: url) else { return nil }
        let parts = splitArguments(line)
        guard let first = parts.first, first.hasPrefix("/") else { return nil }
        return (first, Array(parts.dropFirst()))
    }

    private static func shellEscapedPreview(_ token: String) -> String {
        if token.contains(where: { $0.isWhitespace || $0 == "\"" || $0 == "'" }) {
            let escaped = token.replacingOccurrences(of: "'", with: "'\\''")
            return "'\(escaped)'"
        }
        return token
    }
}

enum CustomCommandDeliveryRunner {
    private static let logger = Logger(
        subsystem: "com.prakashjoshipax.voiceink", category: "CustomCommandDeliveryRunner")

    static func run(
        customCommand: ModeCustomCommand,
        timeout: TimeInterval,
        context: CustomCommandDeliveryContext
    ) async throws -> CustomCommandDeliveryResult {
        switch customCommand.sourceKind {
        case .appleShortcut:
            return try await runAppleShortcut(
                customCommand: customCommand,
                timeout: timeout,
                context: context
            )
        case .scriptFile:
            guard let path = customCommand.trimmedScriptFilePath else {
                throw CustomCommandDeliveryError.commandNotConfigured
            }
            let plan = try CustomCommandScriptFileResolver.resolve(
                filePath: path,
                arguments: customCommand.trimmedScriptArguments
            )
            return try await run(plan: plan, timeout: timeout, context: context)
        case .inlineScript:
            return try await run(command: customCommand.command, timeout: timeout, context: context)
        }
    }

    private static func runAppleShortcut(
        customCommand: ModeCustomCommand,
        timeout: TimeInterval,
        context: CustomCommandDeliveryContext
    ) async throws -> CustomCommandDeliveryResult {
        guard let shortcutName = customCommand.trimmedAppleShortcutName else {
            throw CustomCommandDeliveryError.commandNotConfigured
        }
        guard AppleShortcutsService.isAvailable else {
            throw CustomCommandDeliveryError.appleShortcutNotAvailable
        }

        let fm = FileManager.default
        let token = UUID().uuidString
        let inputURL = fm.temporaryDirectory.appendingPathComponent("voiceink-shortcut-in-\(token).txt")
        do {
            try context.transcript.write(to: inputURL, atomically: true, encoding: .utf8)
        } catch {
            throw CustomCommandDeliveryError.launchFailed("无法创建快捷指令输入文件：\(error.localizedDescription)")
        }
        defer { try? fm.removeItem(at: inputURL) }

        let shouldCaptureOutput = customCommand.appleShortcutOutputHandling != .ignore
        let outputURL: URL? =
            shouldCaptureOutput
            ? fm.temporaryDirectory.appendingPathComponent("voiceink-shortcut-out-\(token).txt")
            : nil
        defer {
            if let outputURL {
                try? fm.removeItem(at: outputURL)
            }
        }

        let arguments = AppleShortcutsService.buildRunArguments(
            shortcutName: shortcutName,
            inputFilePath: inputURL.path,
            outputFilePath: outputURL?.path
        )
        let plan = CustomCommandExecutionPlan(
            executableURL: URL(fileURLWithPath: AppleShortcutsService.shortcutsBinaryPath),
            arguments: arguments,
            workingDirectoryURL: nil,
            additionalEnvironment: [:],
            interpreterLabel: "shortcuts",
            previewCommand: ([AppleShortcutsService.shortcutsBinaryPath] + arguments).joined(separator: " "),
            passesStandardInput: false
        )

        let result = try await run(plan: plan, timeout: timeout, context: context)

        if let outputURL,
            fm.fileExists(atPath: outputURL.path),
            let outputData = try? Data(contentsOf: outputURL),
            let outputText = String(data: outputData, encoding: .utf8)
        {
            return CustomCommandDeliveryResult(
                status: result.status,
                stdout: outputText,
                stderr: result.stderr
            )
        }

        return result
    }

    static func run(
        command: String,
        timeout: TimeInterval,
        context: CustomCommandDeliveryContext
    ) async throws -> CustomCommandDeliveryResult {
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
        return try await run(plan: plan, timeout: timeout, context: context)
    }

    private static func run(
        plan: CustomCommandExecutionPlan,
        timeout: TimeInterval,
        context: CustomCommandDeliveryContext
    ) async throws -> CustomCommandDeliveryResult {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                execute(
                    plan: plan,
                    timeout: timeout,
                    context: context,
                    continuation: continuation
                )
            }
        }
    }

    private static func execute(
        plan: CustomCommandExecutionPlan,
        timeout: TimeInterval,
        context: CustomCommandDeliveryContext,
        continuation: CheckedContinuation<CustomCommandDeliveryResult, Error>
    ) {
        let process = Process()
        process.executableURL = plan.executableURL
        process.arguments = plan.arguments
        if let workingDirectoryURL = plan.workingDirectoryURL {
            process.currentDirectoryURL = workingDirectoryURL
        }
        var env = context.environment
        for (key, value) in plan.additionalEnvironment {
            env[key] = value
        }
        process.environment = ShellCommandEnvironment.commandEnvironment(
            additionalEnvironment: env
        )

        let inputPipe: Pipe? = plan.passesStandardInput ? Pipe() : nil
        let outputPipe = Pipe()
        let errorPipe = Pipe()
        process.standardInput = inputPipe ?? FileHandle.nullDevice
        process.standardOutput = outputPipe
        process.standardError = errorPipe

        let outputCollector = PipeOutputCollector(handle: outputPipe.fileHandleForReading)
        let errorCollector = PipeOutputCollector(handle: errorPipe.fileHandleForReading)
        let outputCollectors = [outputCollector, errorCollector]
        let inputWriteGroup = DispatchGroup()

        let semaphore = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in semaphore.signal() }

        do {
            try process.run()
        } catch {
            try? inputPipe?.fileHandleForWriting.close()
            outputCollectors.forEach { $0.stop() }
            continuation.resume(throwing: CustomCommandDeliveryError.launchFailed(error.localizedDescription))
            return
        }

        let timeoutDeadline = DispatchTime.now() + timeout
        if let inputPipe {
            startWritingStandardInput(context.standardInput, to: inputPipe.fileHandleForWriting, group: inputWriteGroup)
        }

        let waitResult = semaphore.wait(timeout: timeoutDeadline)
        if waitResult == .timedOut {
            terminate(process, semaphore: semaphore)
            try? inputPipe?.fileHandleForWriting.close()
            _ = waitForCollectors(outputCollectors, timeout: 1)
            outputCollectors.forEach { $0.stop() }
            _ = waitForGroup(inputWriteGroup, timeout: 1)
            continuation.resume(throwing: CustomCommandDeliveryError.timeout(seconds: timeout))
            return
        }

        _ = waitForCollectors(outputCollectors, timeout: 2)
        outputCollectors.forEach { $0.stop() }
        _ = waitForGroup(inputWriteGroup, timeout: 1)

        let stdout = outputCollector.stringValue()
        let stderr = errorCollector.stringValue()

        guard process.terminationStatus == 0 else {
            continuation.resume(
                throwing: CustomCommandDeliveryError.nonZeroExit(
                    status: process.terminationStatus,
                    stderr: stderr
                )
            )
            return
        }

        continuation.resume(
            returning: CustomCommandDeliveryResult(
                status: process.terminationStatus,
                stdout: stdout,
                stderr: stderr
            )
        )
    }

    private static func startWritingStandardInput(_ input: String, to handle: FileHandle, group: DispatchGroup) {
        group.enter()
        DispatchQueue.global(qos: .utility).async {
            defer {
                try? handle.close()
                group.leave()
            }

            guard let inputData = input.data(using: .utf8),
                !inputData.isEmpty
            else {
                return
            }

            do {
                try handle.write(contentsOf: inputData)
            } catch {
                // The command may exit before reading stdin; its exit status is handled separately.
            }
        }
    }

    private static func terminate(_ process: Process, semaphore: DispatchSemaphore) {
        guard process.isRunning else { return }

        let targets = processTreeTargets(rootPID: process.processIdentifier)
        signalTargets(targets, signal: SIGTERM)
        let didExitAfterTerminate = semaphore.wait(timeout: .now() + 2) == .success

        let remainingTargets = targets.filter(isProcessRunning)
        if !remainingTargets.isEmpty {
            signalTargets(remainingTargets, signal: SIGKILL)
        }

        if !didExitAfterTerminate,
            semaphore.wait(timeout: .now() + 1) == .timedOut
        {
            logger.error(
                "Custom command process \(process.processIdentifier, privacy: .public) did not exit after SIGKILL")
        }
    }

    private static func processTreeTargets(rootPID: pid_t) -> [pid_t] {
        Array(descendants(of: rootPID).reversed()) + [rootPID]
    }

    private static func signalTargets(_ pids: [pid_t], signal: Int32) {
        for pid in pids {
            if kill(pid, signal) != 0 && errno != ESRCH {
                logger.error(
                    "Failed to signal custom command process \(pid, privacy: .public): errno \(errno, privacy: .public)"
                )
            }
        }
    }

    private static func isProcessRunning(_ pid: pid_t) -> Bool {
        errno = 0
        if kill(pid, 0) == 0 {
            return true
        }
        return errno == EPERM
    }

    private static func descendants(of rootPID: pid_t) -> [pid_t] {
        var result: [pid_t] = []
        var queue = [rootPID]
        var visited = Set<pid_t>()

        while let parentPID = queue.first {
            queue.removeFirst()
            guard visited.insert(parentPID).inserted else { continue }

            let childPIDs = children(of: parentPID)
            result.append(contentsOf: childPIDs)
            queue.append(contentsOf: childPIDs)
        }

        return result
    }

    private static func children(of parentPID: pid_t) -> [pid_t] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
        process.arguments = ["-P", "\(parentPID)"]

        let outputPipe = Pipe()
        process.standardOutput = outputPipe
        process.standardError = Pipe()
        let outputCollector = PipeOutputCollector(handle: outputPipe.fileHandleForReading)

        do {
            try process.run()
        } catch {
            outputCollector.stop()
            return []
        }

        process.waitUntilExit()
        _ = waitForCollectors([outputCollector], timeout: 0.5)
        outputCollector.stop()

        guard process.terminationStatus == 0 else {
            return []
        }

        let output = outputCollector.stringValue()
        return
            output
            .split(whereSeparator: \.isNewline)
            .compactMap { Int32(String($0).trimmingCharacters(in: .whitespacesAndNewlines)) }
    }

    private static func waitForGroup(_ group: DispatchGroup, timeout: TimeInterval) -> Bool {
        group.wait(timeout: .now() + timeout) == .success
    }

    private static func waitForCollectors(_ collectors: [PipeOutputCollector], timeout: TimeInterval) -> Bool {
        let deadline = DispatchTime.now() + timeout
        return collectors.allSatisfy { $0.wait(until: deadline) }
    }
}

private final class PipeOutputCollector {
    private let handle: FileHandle
    private let buffer = LockedDataBuffer()
    private let drainTracker = PipeDrainTracker()
    private let stopLock = NSLock()
    private var stopped = false

    init(handle: FileHandle) {
        self.handle = handle
        handle.readabilityHandler = { [weak self] handle in
            self?.readAvailableData(from: handle)
        }
    }

    func stop() {
        stopLock.lock()
        guard !stopped else {
            stopLock.unlock()
            return
        }
        stopped = true
        stopLock.unlock()

        handle.readabilityHandler = nil
        drainTracker.finish()
    }

    func wait(until deadline: DispatchTime) -> Bool {
        drainTracker.wait(until: deadline)
    }

    func stringValue() -> String {
        buffer.stringValue()
    }

    private func readAvailableData(from handle: FileHandle) {
        let data = handle.availableData
        if data.isEmpty {
            drainTracker.finish()
        } else {
            buffer.append(data)
        }
    }
}

private final class PipeDrainTracker {
    private let lock = NSLock()
    private let group = DispatchGroup()
    private var didFinish = false

    init() {
        group.enter()
    }

    func finish() {
        lock.lock()
        defer { lock.unlock() }

        guard !didFinish else { return }
        didFinish = true
        group.leave()
    }

    func wait(until deadline: DispatchTime) -> Bool {
        group.wait(timeout: deadline) == .success
    }
}

private final class LockedDataBuffer {
    private let lock = NSLock()
    private var data = Data()

    func append(_ newData: Data) {
        guard !newData.isEmpty else { return }
        lock.lock()
        data.append(newData)
        lock.unlock()
    }

    func stringValue() -> String {
        lock.lock()
        let value = data
        lock.unlock()
        return String(data: value, encoding: .utf8) ?? ""
    }
}
