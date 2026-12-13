// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import VoiceInk

struct ScriptParameterTests {
    private let zone = TimeZone(identifier: "Asia/Shanghai")!
    private var reference: Date { ScriptLocalTime.parse("2026-12-13 13:45", zone: zone)! }
    private var reminder: ModeCustomCommand {
        ModeCustomCommand(sourceKind: .inlineScript, command: ScriptReminder.source, parameterSchema: .reminder)
    }

    @Test func relativeTimeIsLocalAndCanCrossTheYear() throws {
        let request = try ScriptParameterRequest(schema: .reminder, transcript: "明天下午三点提醒我去银行",
                                                 now: reference, zone: zone)
        #expect(request.systemPrompt.contains("明天=2026-12-14"))
        #expect(request.userMessage.contains("明天下午三点提醒我去银行"))
        let response = try request.parse(#"{"time":"明天 15:00","title":"去银行"}"#)
        let checked = try reminder.validatedParameters(response.values, now: reference, zone: zone)
        #expect(checked.values == ["title": "去银行", "time": "2026-12-14 15:00"])
        #expect(checked.environment["VOICEINK_ARG_TITLE"] == "去银行")
        #expect(checked.environment["VOICEINK_ARG_TIME"] == "2026-12-14 15:00")
        let december = try #require(ScriptLocalTime.parse("2026-12-31 23:59", zone: zone))
        let newYear = try ScriptParameterRequest(schema: .reminder, transcript: "明天八点交材料", now: december, zone: zone)
        let proposal = try newYear.parse(#"{"title":"交材料","time":"明天 08:00"}"#)
        #expect(proposal.values["time"] == "2027-01-01 08:00")
    }

    @Test func missingAndInvalidValuesStayEditableButCannotRun() throws {
        let request = try ScriptParameterRequest(schema: .reminder, transcript: "去银行", now: reference, zone: zone)
        var proposal = try request.parse(#"{"title":"去银行","time":null}"#).values
        #expect(proposal["time"] == "")
        #expect(throws: ScriptParameterError.self) {
            _ = try reminder.validatedParameters(proposal, now: reference, zone: zone)
        }
        for invalid in ["2026-12-13 11:00", "2027-02-29 08:00", "2026-12-14 26:00", "2026-12-14", "三点"] {
            proposal["time"] = invalid
            #expect(throws: ScriptParameterError.self) {
                _ = try reminder.validatedParameters(proposal, now: reference, zone: zone)
            }
        }
        proposal["time"] = "2026-12-15 12:30"
        let fixed = try reminder.validatedParameters(proposal, now: reference, zone: zone)
        #expect(fixed.values["title"] == "去银行")
    }

    @Test @MainActor func singleModelRequestAndNoRawFallbackOnProviderFailure() async throws {
        let request = try ScriptParameterRequest(schema: .reminder, transcript: "明天下午三点提醒我去银行",
                                                 now: reference, zone: zone)
        var count = 0
        let result = try await request.extract { system, user in
            count += 1
            #expect(!system.contains(ScriptReminder.source))
            let sent = try JSONDecoder().decode([String: String].self, from: Data(user.utf8))
            #expect(sent == ["transcript": request.transcript])
            return #"{"title":"去银行","time":"明天 15:00"}"#
        }
        #expect(count == 1)
        #expect(result.values == ["title": "去银行", "time": "2026-12-14 15:00"])
        do {
            _ = try await request.extract { _, _ in
                count += 1
                throw URLError(.timedOut)
            }
            Issue.record("Failure should stop before the execution step")
        } catch {
            #expect(error is ScriptParameterError)
        }
        #expect(count == 2)
    }

    @Test func invalidResponsesNeverTurnIntoPlainScriptInput() throws {
        #expect(throws: ScriptParameterError.self) {
            _ = try ScriptParameterRequest(schema: .reminder, transcript: "   \n ")
        }
        let request = try ScriptParameterRequest(schema: .reminder, transcript: "明天去银行")
        for result in ["", "原始输入", "[]", "{}", #"{"title":"内容","command":"unexpected"}"#,
                       #"{"title":"错误\n换行"}"#, #"{"title":false}"#, #"{"title":{"key":"nested"}}"#,
                       #"{"title":"带解释"} Extra"#] {
            #expect(throws: ScriptParameterError.self) { _ = try request.parse(result) }
        }
        let fence = String(repeating: "\u{60}", count: 3)
        let valid = try request.parse(fence + "json\n" + #"{"title":"测试"}"# + "\n" + fence)
        #expect(valid.values["title"] == "测试")
        #expect(valid.values["time"] == "")
    }

    @Test func dataBindingsDoNotBecomeShellCodeOrAdditionalArguments() async throws {
        let schema = ScriptParameterSchema(fields: [.init(key: "note", label: "说明", kind: .text)])
        let note = #"A B "C" $(printf wrong) ; $HOME {{note}}"#
        let values = try schema.checked(["note": note])
        let args = try schema.fileArguments("--label={{note}} --value {{note}} 'two words'", values: values)
        #expect(args == ["--label=" + note, "--value", note, "two words"])
        let context = CustomCommandDeliveryContext(parameters: values)
        let inline = ModeCustomCommand(command: #"printf '%s' "$VOICEINK_ARG_NOTE""#, parameterSchema: schema)
        let result = try await CustomCommandDeliveryRunner.run(customCommand: inline, timeout: 5, context: context)
        #expect(result.stdout == note)
        let decoded = try JSONDecoder().decode([String: String].self, from: Data(context.standardInput.utf8))
        #expect(decoded == ["note": note])
        #expect(context.environment["VOICEINK_PARAMS_JSON"] == context.standardInput)
    }

    @Test func fileReceivesOnlyValidatedBindingsPreservingStaticArguments() async throws {
        let fm = FileManager.default
        let directory = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: directory) }
        let file = directory.appendingPathComponent("inspect.sh")
        try #"printf '%s|%s|%s|%s' "$#" "$1" "$2" "$3""#.write(to: file, atomically: true, encoding: .utf8)
        let command = ModeCustomCommand(sourceKind: .scriptFile, scriptFilePath: file.path,
                                        scriptArguments: "--title {{title}} --at={{time}}", parameterSchema: .reminder)
        let values = try command.validatedParameters(["title": "去 银行", "time": "2027-01-15 15:00"])
        let output = try await CustomCommandDeliveryRunner.run(customCommand: command, timeout: 5,
                                                               context: .init(parameters: values))
        #expect(output.stdout == "3|--title|去 银行|--at=2027-01-15 15:00")
        #expect(throws: ScriptParameterError.self) {
            _ = try command.validatedParameters(["title": "--unexpected", "time": "2027-01-15 15:00"])
        }
        #expect(throws: ScriptParameterError.self) {
            _ = try ScriptParameterSchema.reminder.fileArguments("{{unknown}}", values: values)
        }
    }

    @Test func runnerRejectsMissingOrMismatchedValidatedInput() async throws {
        let dynamic = ModeCustomCommand(command: "printf test", parameterSchema: .reminder)
        await #expect(throws: ScriptParameterError.self) {
            _ = try await CustomCommandDeliveryRunner.run(customCommand: dynamic, timeout: 2, context: .init(transcript: "raw"))
        }
        let other = ScriptParameterSchema(fields: [.init(key: "count", label: "数量", kind: .number)])
        let values = try other.checked(["count": "3.2"])
        await #expect(throws: ScriptParameterError.self) {
            _ = try await CustomCommandDeliveryRunner.run(customCommand: dynamic, timeout: 2, context: .init(parameters: values))
        }
        #expect(throws: ScriptParameterError.self) { _ = try other.checked(["count": "随便"]) }
        #expect(throws: ScriptParameterError.self) { _ = try other.checked(["count": "1", "unexpected": "extra"]) }
    }

    @Test func reminderReadsUnicodeAndClockWithoutCallingReminders() async throws {
        let title = "去银行 🏦 取材料"
        let values = try reminder.validatedParameters(["title": title, "time": "2099-01-02 15:00"])
        // Exercise the production UTF-8 and date conversion but omit the application action.
        let script = """
        /usr/bin/osascript <<'VOICEINK_TEST'
        \(ScriptReminder.inputScript)
        return taskTitle & "|" & ((time of targetTime) as text)
        VOICEINK_TEST
        """
        let result = try await CustomCommandDeliveryRunner.run(
            customCommand: ModeCustomCommand(command: script, parameterSchema: .reminder),
            timeout: 5, context: .init(parameters: values)
        )
        #expect(result.stdout.trimmingCharacters(in: .whitespacesAndNewlines) == title + "|54000")
    }

    @Test func namesAndPayloadAreBoundedAndUnique() {
        for key in ["", "PATH", "9abc", "time ", "a-b", "name\n", String(repeating: "a", count: 33)] {
            let schema = ScriptParameterSchema(fields: [.init(key: key, label: "内容", kind: .text)])
            #expect(schema.problem != nil)
        }
        let field = ScriptParameterField(key: "title", label: "事项", kind: .text)
        #expect(ScriptParameterSchema(fields: [field, field]).problem != nil)
        #expect(ScriptParameterSchema(fields: []).problem != nil)
        #expect(throws: ScriptParameterError.self) {
            _ = try ScriptParameterSchema(fields: [field]).checked(["title": String(repeating: "a", count: 2049)])
        }
    }

    @Test @MainActor func presetAndLegacySettingsRoundTripAndIsolateContext() throws {
        let mode = ConfigurationMode.addFromBlueprint(.reminder)
        var draft = ModeConfigDraft(mode: mode, modeManager: .shared)
        #expect(draft.isReminder && draft.usesScriptParameters)
        #expect(draft.name.hasPrefix("语音提醒"))
        draft.selectedAIProvider = AIProvider.deepSeek.rawValue
        draft.selectedAIModel = "deepseek-flash"
        draft.selectedTranscriptionModelName = "test"
        draft.useSelectedTextContext = true
        let stored = try JSONDecoder().decode(ModeConfig.self, from: JSONEncoder().encode(draft.makeConfig(mode: mode)))
        #expect(stored.customCommand?.parameterSchema == .reminder)
        let edited = ModeConfigDraft(mode: .edit(stored), modeManager: .shared)
        #expect(edited.isReminder && edited.usesScriptParameters)
        let errors = ModeValidator(modeManager: .shared).validateForSave(config: stored, mode: mode,
                                                                       connectedAIProviders: [.deepSeek])
        #expect(errors.isEmpty)
        var plain = edited
        plain.scriptParameterSchema = nil
        #expect(edited != plain)
        #expect(plain.makeCustomCommand()?.parameterProblem != nil)
        let legacy = try JSONDecoder().decode(ModeCustomCommand.self, from: Data(#"{"command":"echo demo"}"#.utf8))
        #expect(legacy.parameterSchema == nil)
        let request = try ScriptParameterRequest(schema: .reminder, transcript: "明天去银行")
        #expect(!request.systemPrompt.contains("osascript"))
        #expect(!request.userMessage.contains("VOICEINK_ARG"))
    }
}
