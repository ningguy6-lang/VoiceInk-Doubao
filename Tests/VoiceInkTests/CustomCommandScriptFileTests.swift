import Foundation
import Testing
@testable import VoiceInk

struct CustomCommandScriptFileTests {
    @Test func legacyInlineCommandDecodesCleanly() throws {
        let json = Data(#"{"command":"echo hello"}"#.utf8)
        let decoded = try JSONDecoder().decode(ModeCustomCommand.self, from: json)
        #expect(decoded.sourceKind == .inlineScript)
        #expect(decoded.command == "echo hello")
        #expect(decoded.scriptFilePath == nil)
        #expect(decoded.isConfigured)
    }

    @Test func scriptFileCommandRoundTripsThroughCodable() throws {
        let original = ModeCustomCommand(
            sourceKind: .scriptFile,
            command: "",
            scriptFilePath: "/tmp/voiceink-demo.py",
            scriptArguments: "--mode \"fast run\""
        )
        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(ModeCustomCommand.self, from: data)
        #expect(decoded == original)
        #expect(decoded.isConfigured)
        #expect(decoded.scriptFileName == "voiceink-demo.py")
    }

    @Test func resolverSelectsInterpretersAndSplitsQuotedArguments() throws {
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory.appendingPathComponent("voiceink-script-tests-\(UUID().uuidString)")
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempDir) }

        let pyURL = tempDir.appendingPathComponent("format.py")
        try "print('ok')\n".write(to: pyURL, atomically: true, encoding: .utf8)

        let pyPlan = try CustomCommandScriptFileResolver.resolve(
            filePath: pyURL.path,
            arguments: "--title \"hello world\" 'single arg'"
        )
        #expect(pyPlan.executableURL.path == "/usr/bin/env")
        #expect(pyPlan.arguments == ["python3", pyURL.standardizedFileURL.path, "--title", "hello world", "single arg"])
        #expect(pyPlan.interpreterLabel == "python3")

        let scptURL = tempDir.appendingPathComponent("notify.applescript")
        try "return 1\n".write(to: scptURL, atomically: true, encoding: .utf8)
        let scptPlan = try CustomCommandScriptFileResolver.resolve(filePath: scptURL.path)
        #expect(scptPlan.executableURL.path == "/usr/bin/osascript")
        #expect(scptPlan.arguments == [scptURL.standardizedFileURL.path])
        #expect(scptPlan.interpreterLabel == "osascript")

        let execURL = tempDir.appendingPathComponent("custom_tool")
        try "#!/bin/zsh\necho ok\n".write(to: execURL, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: execURL.path)
        let execPlan = try CustomCommandScriptFileResolver.resolve(filePath: execURL.path)
        #expect(execPlan.executableURL.path == execURL.standardizedFileURL.path)
        #expect(execPlan.arguments.isEmpty)

        let missingPath = tempDir.appendingPathComponent("does-not-exist.sh").path
        #expect(throws: CustomCommandDeliveryError.self) {
            _ = try CustomCommandScriptFileResolver.resolve(filePath: missingPath)
        }
    }

    @Test func runnerExecutesScriptFileWithStdinEnvArgsAndWorkingDirectory() async throws {
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory.appendingPathComponent("voiceink-runner-tests-\(UUID().uuidString)")
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempDir) }

        let scriptURL = tempDir.appendingPathComponent("echo script.sh")
        let scriptBody = """
        stdin_val=$(cat)
        printf "STDIN=%s|ENV=%s|ARG1=%s|ARG2=%s|CWD=%s|PATH=%s" \
          "$stdin_val" "$VOICEINK_TRANSCRIPT" "$1" "$2" "$(pwd -P)" "$VOICEINK_SCRIPT_PATH"
        """
        try scriptBody.write(to: scriptURL, atomically: true, encoding: .utf8)

        let customCommand = ModeCustomCommand(
            sourceKind: .scriptFile,
            scriptFilePath: scriptURL.path,
            scriptArguments: "--tag \"my value\""
        )

        let result = try await CustomCommandDeliveryRunner.run(
            customCommand: customCommand,
            timeout: 5,
            context: CustomCommandDeliveryContext(transcript: "你好 VoiceInk")
        )
        #expect(result.status == 0)
        #expect(result.stdout.contains("STDIN=你好 VoiceInk"))
        #expect(result.stdout.contains("ENV=你好 VoiceInk"))
        #expect(result.stdout.contains("ARG1=--tag"))
        #expect(result.stdout.contains("ARG2=my value"))
        #expect(result.stdout.contains("PATH=\(scriptURL.standardizedFileURL.path)"))
    }
}
