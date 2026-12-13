// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import VoiceInk

@MainActor
struct VoiceActionJSONTests {
    @Test func importedFileReceivesOnlyJSONWithoutConfigurationOrSourceSharing() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("记录开销.sh")
        let source = "# LOCAL_ONLY_TEST\n/bin/cat\n"
        try Data(source.utf8).write(to: file)
        let row = try #require(VoiceActionImport.files([file]).rows?.first)
        #expect(row.action.schema == nil && row.action.confirm && row.action.name == "记录开销")
        let actions = VoiceActionLibrary(actions: [.reminder, row.action])
        let router = try VoiceActionRouter(library: actions, text: "今天喝咖啡花了35元")
        var calls = 0
        let selection = try await router.select { prompt, user in
            calls += 1
            #expect(prompt.contains("记录开销"))
            for secret in [directory.path, ".sh", "LOCAL_ONLY_TEST", "/bin/cat"] {
                #expect(!prompt.contains(secret) && !user.contains(secret))
            }
            return #"{"action":"a1","values":{"amount":"35","item":"咖啡"}}"#
        }
        #expect(calls == 1)
        let context = try selection.prepare()
        #expect(context.environment["VOICEINK_PARAMS_JSON"] == context.standardInput)
        #expect(context.environment["VOICEINK_ARG_AMOUNT"] == nil)
        let result = try await CustomCommandDeliveryRunner.run(
            customCommand: selection.action.command, timeout: 3, context: context)
        #expect(result.status == 0)
        let json = try JSONDecoder().decode([String: String].self, from: Data(result.stdout.utf8))
        #expect(json == ["item": "咖啡", "amount": "35"])
    }

    @Test func inlineAndShortcutReceiveEquivalentInputsWithNoFieldSetup() async throws {
        let zone = TimeZone(identifier: "Asia/Shanghai")!
        let now = try #require(ScriptLocalTime.parse("2026-12-13 12:00", zone: zone))
        let command = ModeCustomCommand(command: "/bin/cat")
        let choice = try #require(VoiceActionImport.shortcuts(["设置闹钟"]).rows?.first)
        for action in [choice.action, VoiceAction(name: "设置闹钟", command: command)] {
            let router = try VoiceActionRouter(library: .init(actions: [action]), text: "明天下午三点定闹钟",
                                               now: now, zone: zone)
            let result = try await router.select { _, _ in #"{"action":"a0","values":{"time":"15:00"}}"# }
            let context = try result.prepare(now: now, zone: zone)
            #expect(context.standardInput == #"{"time":"2026-12-14 15:00"}"#)
            if action.command.sourceKind == .inlineScript {
                let actual = try await CustomCommandDeliveryRunner.run(customCommand: command, timeout: 3, context: context)
                #expect(actual.stdout == context.standardInput)
            }
        }
    }

    @Test func customFieldsAreDataAndReviewEditsReachTheSameJSON() async throws {
        let action = VoiceAction(name: "新增笔记", confirm: false, command: .init(command: "/bin/cat"))
        let router = try VoiceActionRouter(library: .init(actions: [action]), text: "记笔记")
        let selected = try await router.select { _, _ in
            #"{"action":"a0","values":{"topic":"work","text":null}}"#
        }
        #expect(throws: ScriptParameterError.self) { _ = try selected.prepare() }
        let amended = ["topic": "工作", "text": #"保留 "原文" $HOME"#]
        let context = try action.command.validatedContext(selected.proposal, values: amended)
        let result = try await CustomCommandDeliveryRunner.run(customCommand: action.command, timeout: 3, context: context)
        let actual = try JSONDecoder().decode([String: String].self, from: Data(result.stdout.utf8))
        #expect(actual == amended)
        #expect(throws: ScriptParameterError.self) {
            _ = try action.command.validatedContext(selected.proposal, values: ["source": "other"])
        }
        #expect(CustomCommandDeliveryContext(transcript: "固定脚本").standardInput == "固定脚本")
    }

    @Test func unknownExecutableKeysDuplicateKeysAndMalformedDataCannotRun() async throws {
        let action = VoiceAction(name: "记录", confirm: false, command: .init(command: "exit 1"))
        let route = try VoiceActionRouter(library: .init(actions: [action]), text: "记录这件事")
        let empty = try await route.select { _, _ in #"{"action":"a0","values":{}}"# }
        #expect(try empty.prepare().standardInput == "{}")
        for values in [#"{"PATH":"a"}"#, #"{"command":"test"}"#, #"{"source":"x"}"#, #"{"time":"99:99"}"#,
                       #"{"text":"one","text":"two"}"#, #"{"item":"a\nb"}"#, #"{"amount":"abc"}"#,
                       #"{"item":{"a":1}}"#, #"{"item":"\u0000"}"#] {
            do {
                let result = try await route.select { _, _ in "{\"action\":\"a0\",\"values\":\(values)}" }
                _ = try result.prepare()
                Issue.record("Invalid action data must not run")
            } catch is ScriptParameterError {}
        }
    }
}
