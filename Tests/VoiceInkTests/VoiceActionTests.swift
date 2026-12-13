// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import VoiceInk

@MainActor
struct VoiceActionTests {
    private let zone = TimeZone(identifier: "Asia/Shanghai")!
    private var reference: Date { ScriptLocalTime.parse("2026-12-13 13:45", zone: zone)! }

    private var examples: VoiceActionLibrary {
        .init(actions: [
            .reminder,
            .init(name: "不会发给模型", detail: "disabled-purpose", enabled: false, command: .init(command: "private-source")),
            .init(name: "设置闹钟", detail: "定时响铃",
                  command: .init(sourceKind: .appleShortcut, appleShortcutName: "private-shortcut",
                                 parameterSchema: .init(fields: [.init(key: "time", label: "响铃时间", kind: .dateTime)]))),
            .init(name: "记灵感", command: .init(sourceKind: .scriptFile, scriptFilePath: "/private/note.py",
                                           scriptArguments: "--private-option")),
            .init(name: "记录开销", command: .init(command: "private-inline",
                                           parameterSchema: .init(fields: [.init(key: "money", label: "金额", kind: .number)])))
        ])
    }

    private func router(_ text: String) throws -> VoiceActionRouter {
        try .init(library: examples, text: text, now: reference, zone: zone)
    }

    @Test func oneDecisionForTheEntireEnabledCatalogueWithoutCommandData() async throws {
        let route = try router("今天定一个下午三点的闹钟")
        var calls = 0
        let result = try await route.select { system, user in
            calls += 1
            for action in route.actions { #expect(system.contains(action.name)) }
            #expect(system.contains("定时响铃"))
            for secret in ["不会发给模型", "disabled-purpose", "private-", "private/", "osascript", "VOICEINK_ARG"] {
                #expect(!system.contains(secret))
            }
            let payload = try JSONDecoder().decode([String: String].self, from: Data(user.utf8))
            #expect(payload == ["transcript": route.text])
            return #"{"action":"a1","values":{"time":"15:00"}}"#
        }
        #expect(calls == 1)
        #expect(result.action.name == "设置闹钟")
        #expect(result.action.command.appleShortcutName == "private-shortcut")
        #expect(result.action.confirm)
        let context = try result.prepare(now: reference, zone: zone)
        #expect(context.standardInput == #"{"time":"2026-12-13 15:00"}"#)
    }

    @Test func reminderAndUnrelatedCustomActionsUseTheSameSelectionPath() async throws {
        var calls = 0
        let result = try await router("提醒我下午5点去拿快递").select { _, _ in
            calls += 1
            return #"{"action":"a0","values":{"time":"17:00","title":"去拿快递"}}"#
        }
        #expect(calls == 1 && result.action.command.isReminder && !result.action.confirm)
        let reminder = try result.prepare(now: reference, zone: zone)
        #expect(reminder.environment["VOICEINK_ARG_TITLE"] == "去拿快递")
        #expect(reminder.environment["VOICEINK_ARG_TIME"] == "2026-12-13 17:00")
        let expense = try await router("咖啡花了 28.5 元").select { _, _ in
            #"{"action":"a3","values":{"money":"28.5"}}"#
        }
        #expect(expense.action.name == "记录开销")
        let payment = try expense.prepare(now: reference, zone: zone)
        #expect(payment.environment["VOICEINK_ARG_MONEY"] == "28.5")
        let note = try await router("记录一个新想法").select { _, _ in #"{"action":"a2","values":{}}"# }
        let plain = try note.prepare(now: reference, zone: zone)
        #expect(note.action.name == "记灵感")
        #expect(plain.transcript == "记录一个新想法" && plain.parameters == nil)
    }

    @Test func importingMultipleTargetsKeepsTheirBindingsWhileAllowingRenames() throws {
        var choices = try #require(VoiceActionImport.shortcuts(["本机一", "本机二"]).rows)
        #expect(choices.allSatisfy { !$0.selected })
        choices[1].selected = true
        choices[1].name = "   开始专注   "
        let actions = choices.filter(\.selected).map(\.action)
        #expect(actions.count == 1 && actions[0].name == "开始专注")
        #expect(actions[0].command.appleShortcutName == "本机二")
        let files = try #require(VoiceActionImport.files([
            URL(fileURLWithPath: "/tmp/甲/开灯.py"), URL(fileURLWithPath: "/tmp/乙/开灯.sh")
        ]).rows)
        #expect(files.allSatisfy { $0.selected })
        var library = VoiceActionLibrary(actions: actions + files.map(\.action))
        #expect(library.problem != nil)
        library.actions[2].name = "开卧室灯"
        #expect(library.problem == nil)
        #expect(library.actions[2].command.scriptFilePath == "/tmp/乙/开灯.sh")
        #expect(library.actions.allSatisfy { $0.confirm })
    }

    @Test func selectedInlineScriptReceivesOnlyValidatedInput() async throws {
        let command = ModeCustomCommand(command: #"printf '%s' "$VOICEINK_ARG_COUNT""#,
                                        parameterSchema: .init(fields: [.init(key: "count", label: "次数", kind: .number)]))
        let library = VoiceActionLibrary(actions: [.reminder, .init(name: "记录次数", confirm: false, command: command)])
        let result = try await VoiceActionRouter(library: library, text: "记录七次").select { _, _ in
            #"{"action":"a1","values":{"count":"7"}}"#
        }
        #expect(result.action.command == command)
        let context = try result.prepare()
        let run = try await CustomCommandDeliveryRunner.run(customCommand: result.action.command, timeout: 3, context: context)
        #expect(run.status == 0 && run.stdout == "7")
    }

    @Test func noFallbackOnAmbiguityInvalidCommandsOrProviderFailure() async throws {
        let route = try router("帮我做一下")
        for invalid in [
            #"{"action":null,"values":{}}"#, #"{"action":"设置闹钟","values":{}}"#,
            #"{"action":"a99","values":{}}"#, #"{"action":"a1","values":{"time":"15:00","extra":"x"}}"#,
            #"{"action":"a2","values":{"source":"other"}}"#, #"{"action":"a2","values":{},"command":"other"}"#,
            #"{"action":["a1","a0"],"values":{}}"#, #"{"action":"a2"}"#, "plain text"
        ] {
            do {
                _ = try await route.select { _, _ in invalid }
                Issue.record("Unexpected executable result for \(invalid)")
            } catch { #expect(error is ScriptParameterError) }
        }
        do {
            _ = try await route.select(ai: nil, provider: nil, model: nil)
            Issue.record("No connected model")
        } catch { #expect(error is ScriptParameterError) }
        do {
            _ = try await route.select { _, _ in throw CancellationError() }
            Issue.record("Canceled request should not produce a choice")
        } catch { #expect(error is CancellationError) }
    }

    @Test func missingFieldsOrExpiredDatesRequireReviewEvenForDirectActions() async throws {
        let missing = try await router("提醒我去拿快递").select { _, _ in
            #"{"action":"a0","values":{"title":"去拿快递","time":null}}"#
        }
        let expired = try await router("今天上午八点提醒我交材料").select { _, _ in
            #"{"action":"a0","values":{"title":"交材料","time":"08:00"}}"#
        }
        #expect(expired.proposal.values["time"] == "2026-12-13 08:00")
        for selection in [missing, expired] {
            #expect(throws: ScriptParameterError.self) {
                _ = try selection.prepare(now: reference, zone: zone)
            }
        }
        var corrected = missing.proposal.values
        corrected["time"] = "2026-12-13 17:00"
        let fixed = try missing.action.command.validatedContext(missing.proposal, values: corrected, now: reference, zone: zone)
        #expect(fixed.environment["VOICEINK_ARG_TIME"] == "2026-12-13 17:00")
    }

    @Test func changedRemovedOrDisabledTargetsFailClosed() async throws {
        var mode = ModeConfig(name: "动作", isAIEnhancementEnabled: true, outputMode: .customCommand)
        var library = examples
        let selection = try await VoiceActionRouter(library: library, text: "记灵感").select { _, _ in
            #"{"action":"a2","values":{}}"#
        }
        mode.actionLibrary = library
        #expect(selection.isCurrent(in: mode))
        mode.isEnabled = false
        #expect(!selection.isCurrent(in: mode))
        mode.isEnabled = true
        mode.actionLibrary?.actions[3].enabled = false
        #expect(!selection.isCurrent(in: mode))
        mode.actionLibrary = library
        mode.actionLibrary?.actions[3].command.scriptFilePath = "different"
        #expect(!selection.isCurrent(in: mode))
        library.actions.remove(at: 3)
        mode.actionLibrary = library
        #expect(!selection.isCurrent(in: mode))
        library.actions.append(.init(name: "设置闹钟 ", command: .init(command: "echo")))
        #expect(library.problem != nil)
        #expect(throws: ScriptParameterError.self) {
            _ = try VoiceActionRouter(library: .init(actions: []), text: "测试")
        }
    }

    @Test func smartModeSurvivesRoundTripAndNeverExecutesAnInactiveFixedScript() throws {
        let creation = ConfigurationMode.addFromBlueprint(.smartActions)
        var draft = ModeConfigDraft(mode: creation, modeManager: .shared)
        #expect(draft.usesActionLibrary && draft.isAIEnhancementEnabled)
        #expect(draft.workflowIdentity.title == "智能动作")
        draft.actionLibrary = examples
        draft.selectedAIProvider = AIProvider.deepSeek.rawValue
        draft.selectedAIModel = "test"
        draft.selectedTranscriptionModelName = "test"
        draft.appleShortcutName = "old-fixed-shortcut"
        let candidate = draft.makeConfig(mode: creation)
        let mode = try JSONDecoder().decode(ModeConfig.self, from: JSONEncoder().encode(candidate))
        #expect(mode.activeActionLibrary == draft.actionLibrary)
        #expect(QuickModeBlueprint.smartActions.matchesExisting(mode))
        #expect(!QuickModeBlueprint.appleShortcut.matchesExisting(mode))
        #expect(ModeRuntimeResolver.outputConfiguration(mode: mode).customCommand == nil)
        #expect(ModeValidator(modeManager: .shared).validateForSave(config: mode, mode: creation,
                                                                   connectedAIProviders: [.deepSeek]).isEmpty)
        var edited = ModeConfigDraft(mode: .edit(mode), modeManager: .shared)
        #expect(edited.actionLibrary == draft.actionLibrary)
        edited.actionLibrary?.isSelected = false
        let fixed = edited.makeConfig(mode: .edit(mode))
        #expect(fixed.activeActionLibrary == nil)
        #expect(ModeRuntimeResolver.outputConfiguration(mode: fixed).customCommand?.appleShortcutName == "old-fixed-shortcut")
        #expect(fixed.actionLibrary?.actions == draft.actionLibrary?.actions)
    }
}
