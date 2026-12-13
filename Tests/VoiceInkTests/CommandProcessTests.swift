// SPDX-License-Identifier: GPL-3.0-or-later
import Darwin
import Foundation
import Testing
@testable import VoiceInk

struct CommandProcessTests {
    private func process(_ script: String, capture: Bool = true, input: String? = nil) -> CommandProcess {
        CommandProcess(executable: URL(fileURLWithPath: "/bin/zsh"), arguments: ["-f", "-c", script],
                       input: input, captureOutput: capture, environment: { ["PATH": "/usr/bin:/bin"] })
    }

    @Test func simultaneousLargeOutputAndDiagnosticsDoNotBlockOrReturnPartialText() async throws {
        let flood = "head -c 4194304 /dev/zero >&2 & head -c 4194304 /dev/zero; wait"
        do {
            _ = try await process(flood).run(timeout: 5)
            Issue.record("Exceeded the output budget")
        } catch CustomCommandDeliveryError.outputTooLarge {}
        let discarded = try await process(flood, capture: false).run(timeout: 5)
        #expect(discarded.stdout.isEmpty)
        #expect(discarded.stderr.utf8.count < CommandOutputCollector.diagnosticLimit + 128)
        #expect(discarded.stderr.contains("截短"))
    }

    @Test func exactLimitAndInvalidUTF8AreDistinguished() async throws {
        let result = try await process("head -c 1048576 /dev/zero | tr '\\000' a").run(timeout: 5)
        #expect(result.stdout.utf8.count == CommandOutputCollector.outputLimit)
        for invalid in ["printf '\\377'", "printf 'abc\\000def'"] {
            do {
                _ = try await process(invalid).run(timeout: 3)
                Issue.record("Invalid result returned")
            } catch CustomCommandDeliveryError.invalidOutput {}
        }
    }

    @Test func filesRejectOversizeInvalidEncodingAndLinks() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: dir) }
        let output = dir.appendingPathComponent("out.txt")
        let link = dir.appendingPathComponent("link.txt")
        try Data("正常返回".utf8).write(to: output)
        #expect(try CommandOutputCollector.readResult(at: output) == "正常返回")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: output)
        #expect(throws: CustomCommandDeliveryError.self) { _ = try CommandOutputCollector.readResult(at: link) }
        for bytes in [Data([0xFF]), Data(repeating: 65, count: CommandOutputCollector.outputLimit + 1)] {
            try bytes.write(to: output)
            #expect(throws: CustomCommandDeliveryError.self) { _ = try CommandOutputCollector.readResult(at: output) }
        }
    }

    @Test func timeoutAndCancellationInterruptBlockedStdinAndChildren() async throws {
        let ignored = String(repeating: "x", count: 512 * 1024)
        let blocked = process("sleep 20 & wait", input: ignored)
        let start = ContinuousClock.now
        do {
            _ = try await blocked.run(timeout: 0.12)
            Issue.record("Timeout ignored")
        } catch CustomCommandDeliveryError.timeout {}
        let task = Task { try await blocked.run(timeout: 15) }
        try await Task.sleep(for: .milliseconds(100))
        task.cancel()
        do {
            _ = try await task.value
            Issue.record("Cancellation ignored")
        } catch is CancellationError {}
        #expect(start.duration(to: .now) < .seconds(5))
    }

    @Test func shortcutEnvironmentDoesNotInheritSecretsOrTranscripts() {
        let env = ShellCommandEnvironment.systemEnvironment(inheritedEnvironment: [
            "VOICEINK_TRANSCRIPT": "private", "API_KEY": "private", "LANG": "zh_CN.UTF-8"
        ])
        #expect(!env.values.contains("private"))
        #expect(env["LANG"] == "zh_CN.UTF-8")
    }

    @Test func embeddedNullNeverTruncatesArgumentsOrInputAtLaunch() async throws {
        var malformed = process("true")
        malformed.environment = { ["BAD": "before\0after"] }
        for job in [process("true\0more"), process("true", input: "a\0b"), malformed] {
            do {
                _ = try await job.run(timeout: 2)
                Issue.record("Accepted a malformed invocation")
            } catch CustomCommandDeliveryError.launchFailed {}
        }
    }
}
