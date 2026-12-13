// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

struct VoiceCommandExecutionResult: Equatable, Sendable {
    let status: Int32
    let stdout: String
    let stderr: String
    let duration: TimeInterval
    let timedOut: Bool

    var succeeded: Bool {
        !timedOut && status == 0
    }
}

/// User-confirmed commands use the same resource and cancellation policy as scripts.
enum VoiceCommandExecutor {
    static func run(command: String, shell: VoiceCommandShell, transcript: String,
                    timeout: TimeInterval = 30) async -> VoiceCommandExecutionResult {
        let start = ProcessInfo.processInfo.systemUptime
        func result(_ status: Int32, _ stdout: String, _ stderr: String, timeout: Bool = false) -> VoiceCommandExecutionResult {
            .init(status: status, stdout: stdout, stderr: stderr,
                  duration: ProcessInfo.processInfo.systemUptime - start, timedOut: timeout)
        }
        let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.utf8.contains(0) else { return result(1, "", "命令无效，未执行。") }
        let process = CommandProcess(
            executable: URL(fileURLWithPath: shell == .zsh ? "/bin/zsh" : "/usr/bin/osascript"),
            arguments: shell == .zsh ? ["-lc", trimmed] : ["-"],
            input: shell == .zsh ? nil : trimmed + "\n", returnFailureOutput: true,
            environment: {
                var env = ShellCommandEnvironment.commandEnvironment(additionalEnvironment: ["VOICEINK_TRANSCRIPT": transcript])
                let path = env["PATH"] ?? ""
                let existing = Set(path.split(separator: ":").map(String.init))
                let missing = ["/opt/homebrew/bin", "/usr/local/bin"].filter { !existing.contains($0) }
                env["PATH"] = (missing + [path]).joined(separator: ":")
                return env
            }
        )
        do {
            let output = try await process.run(timeout: timeout)
            return result(output.status, output.stdout, output.stderr)
        } catch is CancellationError {
            return result(130, "", "已停止等待，已完成的操作不会撤销。")
        } catch CustomCommandDeliveryError.timeout {
            return result(124, "", "命令已超时。", timeout: true)
        } catch {
            return result(127, "", error.localizedDescription)
        }
    }
}
