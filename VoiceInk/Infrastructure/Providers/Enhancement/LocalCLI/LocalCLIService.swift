import Foundation

enum LocalCLITemplate: String, CaseIterable, Identifiable {
    case pi
    case claude
    case codex
    case copilot

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .pi: return "Pi"
        case .claude: return "Claude"
        case .codex: return "Codex"
        case .copilot: return "Copilot"
        }
    }

    var commandTemplate: String {
        switch self {
        case .pi:
            return "pi -ne -ns -p --no-tools --system-prompt \"$VOICEINK_SYSTEM_PROMPT\" \"$VOICEINK_USER_PROMPT\""
        case .claude:
            return "claude -p --model claude-sonnet-5 --effort low \"$VOICEINK_FULL_PROMPT\""
        case .codex:
            return
                "codex exec -m gpt-5.6-luna -c model_reasoning_effort=low --skip-git-repo-check --ephemeral \"$VOICEINK_FULL_PROMPT\""
        case .copilot:
            return "copilot -p \"$VOICEINK_FULL_PROMPT\" -s --no-ask-user --available-tools=__none__ 2>/dev/null"
        }
    }
}

final class LocalCLIService {
    static let commandTemplateKey = "localCLICommandTemplate"
    static let selectedTemplateKey = "localCLISelectedTemplate"
    static let timeoutSecondsKey = "localCLITimeoutSeconds"
    static let defaultTimeoutSeconds: Double = 45

    var commandTemplate: String {
        didSet {
            UserDefaults.standard.set(commandTemplate, forKey: Self.commandTemplateKey)
        }
    }

    var selectedTemplate: LocalCLITemplate {
        didSet {
            UserDefaults.standard.set(selectedTemplate.rawValue, forKey: Self.selectedTemplateKey)
        }
    }

    var timeoutSeconds: Double {
        didSet {
            let clamped = max(5, timeoutSeconds)
            if clamped != timeoutSeconds {
                timeoutSeconds = clamped
                return
            }
            UserDefaults.standard.set(timeoutSeconds, forKey: Self.timeoutSecondsKey)
        }
    }

    var isConfigured: Bool {
        !commandTemplate.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    init() {
        let savedTemplateRaw = UserDefaults.standard.string(forKey: Self.selectedTemplateKey) ?? ""
        selectedTemplate = LocalCLITemplate(rawValue: savedTemplateRaw) ?? .pi

        commandTemplate = UserDefaults.standard.string(forKey: Self.commandTemplateKey) ?? ""

        let savedTimeout = UserDefaults.standard.double(forKey: Self.timeoutSecondsKey)
        timeoutSeconds = savedTimeout > 0 ? savedTimeout : Self.defaultTimeoutSeconds
    }

    func loadTemplate(_ template: LocalCLITemplate) {
        selectedTemplate = template
        commandTemplate = template.commandTemplate
    }

    func enhance(systemPrompt: String, userPrompt: String) async throws -> String {
        guard isConfigured else {
            throw LocalCLIError.commandNotConfigured
        }

        let fullPrompt = Self.makeFullPrompt(systemPrompt: systemPrompt, userPrompt: userPrompt)
        return try await executeCommand(
            commandTemplate: commandTemplate,
            systemPrompt: systemPrompt,
            userPrompt: userPrompt,
            fullPrompt: fullPrompt,
            timeout: timeoutSeconds
        )
    }

    static func makeFullPrompt(systemPrompt: String, userPrompt: String) -> String {
        """
        # System Message
        <SYSTEM_MESSAGE>
        \(systemPrompt)
        </SYSTEM_MESSAGE>

        # User Message Payload
        <USER_MESSAGE_PAYLOAD>
        \(userPrompt)
        </USER_MESSAGE_PAYLOAD>
        """
    }

    private func executeCommand(
        commandTemplate: String,
        systemPrompt: String,
        userPrompt: String,
        fullPrompt: String,
        timeout: Double
    ) async throws -> String {
        let usesArgumentPrompt = commandTemplate == LocalCLITemplate.codex.commandTemplate
            || commandTemplate == LocalCLITemplate.claude.commandTemplate
        // Local CLI providers can require their existing credential environment.
        // Never inherit it for scripts or shortcuts.
        let process = CommandProcess(
            executable: URL(fileURLWithPath: "/bin/zsh"), arguments: ["-c", commandTemplate],
            input: usesArgumentPrompt ? nil : fullPrompt,
            environment: {
                var environment = ProcessInfo.processInfo.environment
                environment["PATH"] = ShellCommandEnvironment.preferredPATH(fallback: environment["PATH"])
                environment["VOICEINK_SYSTEM_PROMPT"] = systemPrompt
                environment["VOICEINK_USER_PROMPT"] = userPrompt
                environment["VOICEINK_FULL_PROMPT"] = fullPrompt
                return environment
            }
        )
        let result: CustomCommandDeliveryResult
        do {
            result = try await process.run(timeout: timeout)
        } catch is CancellationError {
            throw CancellationError()
        } catch CustomCommandDeliveryError.timeout {
            throw LocalCLIError.timeout(seconds: timeout)
        } catch CustomCommandDeliveryError.nonZeroExit(let status, let stderr) {
            if status == 127 || stderr.lowercased().contains("command not found") {
                throw LocalCLIError.commandNotFound("请检查命令路径。")
            }
            throw LocalCLIError.nonZeroExit(status: Int(status), stderr: "")
        } catch {
            throw LocalCLIError.executionFailed(error.localizedDescription)
        }
        let text = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw LocalCLIError.emptyOutput }
        return text
    }
}

enum LocalCLIError: Error, LocalizedError {
    case commandNotConfigured
    case commandNotFound(String)
    case timeout(seconds: Double)
    case nonZeroExit(status: Int, stderr: String)
    case emptyOutput
    case executionFailed(String)

    var errorDescription: String? {
        switch self {
        case .commandNotConfigured:
            return String(localized: "Local CLI command is not configured. Load a template or enter a command first.")
        case .commandNotFound(let details):
            return String(
                format: String(
                    localized:
                        "Local CLI command was not found. Use an absolute path or fix your shell PATH. Details: %@"),
                details)
        case .timeout(let seconds):
            return String(format: String(localized: "Local CLI command timed out after %lld seconds."), Int64(seconds))
        case .nonZeroExit(let status, let stderr):
            if stderr.isEmpty {
                return String(format: String(localized: "Local CLI command failed with exit code %lld."), Int64(status))
            }
            return String(
                format: String(localized: "Local CLI command failed with exit code %lld: %@"), Int64(status), stderr)
        case .emptyOutput:
            return String(localized: "Local CLI command returned empty output.")
        case .executionFailed(let message):
            return String(format: String(localized: "Failed to execute Local CLI command: %@"), message)
        }
    }
}
