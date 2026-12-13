// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import VoiceInk

@MainActor
struct CommandTimeLimitTests {
    @Test func existingCommandsUseRemindersWithoutDeadlines() throws {
        for (json, delay) in [
            (#"{"command":"true"}"#, 15),
            (#"{"scriptFilePath":"/bin/sleep"}"#, 15),
            (#"{"appleShortcutName":"Example"}"#, 30)
        ] {
            let command = try JSONDecoder().decode(ModeCustomCommand.self, from: Data(json.utf8))
            #expect(command.timeLimit.mode == .automatic)
            #expect(command.timeLimit.timeout == nil)
            #expect(command.timeLimit.reminderDelay(for: command.sourceKind) == delay)
            let encoded = try JSONEncoder().encode(command)
            #expect(!String(decoding: encoded, as: UTF8.self).contains("timeLimits"))
        }
    }

    @Test func sourceTabsAndModeEditorPreserveIndependentLimits() throws {
        let fixed = ModeCustomCommand(sourceKind: .appleShortcut, command: "true", scriptFilePath: "/bin/sleep",
                                      appleShortcutName: "Example")
        let original = ModeConfig(name: "执行", isAIEnhancementEnabled: false,
                                  outputMode: .customCommand, customCommand: fixed)
        let edit = ConfigurationMode.edit(original)
        var draft = ModeConfigDraft(mode: edit, modeManager: .shared)
        let unchanged = draft
        draft.commandTimeLimits[.appleShortcut] = .init(mode: .custom, seconds: 720)
        #expect(draft != unchanged)
        draft.commandTimeLimits[.scriptFile].mode = .unlimited
        let saved = draft.makeConfig(mode: edit)
        let restored = try JSONDecoder().decode(ModeConfig.self, from: JSONEncoder().encode(saved))
        var reopened = ModeConfigDraft(mode: .edit(restored), modeManager: .shared)
        #expect(reopened.makeCustomCommand()?.timeLimit.timeout == 720)
        #expect(reopened.makeCustomCommand()?.timeLimit.reminderDelay(for: .appleShortcut) == nil)
        reopened.customCommandSourceKind = .scriptFile
        let file = try #require(reopened.makeCustomCommand())
        #expect(file.timeLimit.mode == .unlimited)
        #expect(file.timeLimit.timeout == nil && file.timeLimit.reminderDelay(for: .scriptFile) == nil)
        reopened.customCommandSourceKind = .inlineScript
        #expect(reopened.makeCustomCommand()?.timeLimit.mode == .automatic)
        #expect(!ScriptDeliverySession.matches(original, latest: restored))
    }

    @Test func perActionTimingIsKeptSeparateFromTrustAndOtherActions() throws {
        let command = ModeCustomCommand(sourceKind: .appleShortcut, appleShortcutName: "Example")
        var library = VoiceActionLibrary(actions: [
            .init(name: "第一项", confirm: false, command: command), .init(name: "第二项", command: command)
        ])
        library.actions[0].command.timeLimits[.appleShortcut] = .init(mode: .custom, seconds: 120)
        let restored = try JSONDecoder().decode(VoiceActionLibrary.self, from: JSONEncoder().encode(library))
        #expect(restored.actions[0].command.timeLimit.timeout == 120)
        #expect(restored.actions[1].command.timeLimit.mode == .automatic)
        var changed = restored.actions[0].command
        #expect(changed.hasSameConfigurationIgnoringTimeLimits(as: command))
        changed.appleShortcutName = "Changed"
        #expect(!changed.hasSameConfigurationIgnoringTimeLimits(as: command))
        #expect(!restored.actions[0].confirm)
    }

    @Test func customSecondsRemainBoundedAfterImport() throws {
        for (raw, expected) in [(-4, 1), (0, 1), (125, 125), (100_000, 86_400)] {
            let data = Data("{\"mode\":\"custom\",\"seconds\":\(raw)}".utf8)
            let limit = try JSONDecoder().decode(CommandTimeLimit.self, from: data)
            #expect(limit.timeout == TimeInterval(expected))
            #expect(limit.reminderDelay(for: .inlineScript) == nil)
        }
    }

    private func sleeper(mode: CommandTimeLimit.Mode, duration: String) -> ModeCustomCommand {
        var command = ModeCustomCommand(sourceKind: .scriptFile, scriptFilePath: "/bin/sleep", scriptArguments: duration)
        command.timeLimits[.scriptFile] = .init(mode: mode, seconds: 1)
        return command
    }

    @Test func onlyCustomTimeoutInterruptsTheChild() async throws {
        let context = CustomCommandDeliveryContext(transcript: "fixture")
        for mode in [CommandTimeLimit.Mode.automatic, .unlimited] {
            let result = try await CustomCommandDeliveryRunner.run(
                customCommand: sleeper(mode: mode, duration: "1.2"), context: context
            )
            #expect(result.status == 0)
        }
        do {
            _ = try await CustomCommandDeliveryRunner.run(customCommand: sleeper(mode: .custom, duration: "5"), context: context)
            Issue.record("Custom limit was ignored")
        } catch CustomCommandDeliveryError.timeout(let seconds) {
            #expect(seconds == 1)
        }
    }

    @Test func stoppingAnUnboundedRunDoesNotStopAnotherTask() async throws {
        let pool = ScriptExecutionPool()
        var cancelled: [UUID] = []
        let job = sleeper(mode: .unlimited, duration: "12")
        func submit(_ testing: Bool) -> UUID? {
            pool.start { id in
                do {
                    _ = try await pool.runCommand(job, id: id, context: .init(transcript: "fixture"),
                                                  title: "Fixture", testing: testing)
                    Issue.record("Run should have been cancelled")
                } catch is CancellationError { cancelled.append(id) }
                catch { Issue.record("Unexpected failure: \(error)") }
            }
        }
        let a = try #require(submit(false))
        let b = try #require(submit(true))
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while pool.runningCommands.count < 2 && .now < deadline { try await Task.sleep(for: .milliseconds(30)) }
        #expect(Set(pool.runningCommands.map(\.id)) == [a, b])
        pool.cancel(a)
        while pool.count > 1 && .now < deadline { try await Task.sleep(for: .milliseconds(30)) }
        #expect(pool.runningCommands.map(\.id) == [b])
        #expect(cancelled == [a])
        await pool.shutDown()
        #expect(cancelled == [a, b])
        #expect(pool.runningCommands.isEmpty && pool.count == 0)
    }
}
