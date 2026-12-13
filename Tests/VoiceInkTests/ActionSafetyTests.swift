// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import VoiceInk

struct ActionSafetyTests {
    @Test @MainActor func rejectDuplicateAmbiguousOrIncompleteModelChoices() async throws {
        let route = try VoiceActionRouter(library: .init(actions: [
            .reminder, .init(name: "其他", confirm: false, command: .init(command: "echo"))
        ]), text: "提醒我寄信")
        for response in [
            #"{"action":"a1","action":"a0","values":{}}"#,
            #"{"action":"a0","\u0061ction":"a1","values":{}}"#,
            #"{"action":"a0","values":{"title":null,"title":"寄信"}}"#,
            #"{"action":"a0","values":{"title":"寄信","ti\u0074le":"开门"}}"#,
            #"{"action":"a1","values":{},"values":{}}"#,
            #"{"action":"a1","values":{},}"#, #"{"action":"a1","values":{}}{}"#,
            #"{"action":"a01","values":{}}"#, #"{"action":"a-1","values":{}}"#,
            #"{"action":"a0","values":{"time":"\uD800"}}"#,
            #"{"action":"a0","values":{"title":true}}"#,
            #"{"action":"a0","values":{"time":"\q"}}"#
        ] {
            do {
                _ = try await route.select { _, _ in response }
                Issue.record("Ambiguous selection accepted")
            } catch { #expect(error is ScriptParameterError) }
        }
        let valid = try await route.select { _, _ in
            #" { "values" : {"ti\u0074le":"寄\"信\\件 \uD83D\uDCE8","time":null}, "action" : "a0" } "#
        }
        #expect(valid.proposal.values == ["title": "寄\"信\\件 📨", "time": ""])
    }

    @Test func fixedParametersHaveTheSameStrictGrammar() throws {
        let request = try ScriptParameterRequest(schema: .reminder, transcript: "提醒我寄信")
        for result in [#"{"title":"重复","title":null}"#, #"{"time":null,"t\u0069me":"12:00"}"#,
                       #"{"title":nullX}"#, #"{"title":null,}"#, #"{"title":"\u0000"}"#,
                       String(repeating: " ", count: 48_001) + #"{"title":"x"}"#] {
            #expect(throws: ScriptParameterError.self) { _ = try request.parse(result) }
        }
    }

    @Test @MainActor func cachedDirectoryIsScopedToUnchangedActionsAndContainsNoCommandState() async throws {
        let first = VoiceAction(name: "动作甲", command: .init(command: "private-a"))
        let second = VoiceAction(name: "动作乙", command: .init(command: "private-b"))
        let original = VoiceActionLibrary(actions: [first, second])
        let pending = try VoiceActionRouter(library: original, text: "原口述")
        var modified = original
        #expect(original.catalog === modified.catalog)
        let before = try await pending.select { prompt, _ in
            #expect(!prompt.contains("private-") && !prompt.contains("原口述"))
            return #"{"action":"a0","values":{}}"#
        }
        #expect(before.action == first)
        modified.actions.swapAt(0, 1)
        modified.actions[1].enabled = false
        modified.actions[0].name = "改名后"
        #expect(original.catalog !== modified.catalog)
        let after = try await VoiceActionRouter(library: modified, text: "新口述").select { prompt, user in
            #expect(prompt.contains("改名后") && !prompt.contains("动作甲") && !prompt.contains("动作乙"))
            #expect(!prompt.contains("private-") && !user.contains("原口述"))
            return #"{"action":"a0","values":{}}"#
        }
        #expect(after.action.id == second.id && pending.actions[0] == first)
        let data = try JSONEncoder().encode(modified)
        let restored = try JSONDecoder().decode(VoiceActionLibrary.self, from: data)
        #expect(restored == modified && restored.catalog !== modified.catalog)
        #expect(!String(decoding: data, as: UTF8.self).contains("catalog"))
        modified.actions[0].enabled = false
        #expect(modified.problem != nil && original.problem == nil)
    }

    @Test @MainActor func repeatedFieldsAreSentOnceAndMixedLibrariesKeepSeparateFields() async throws {
        let actions = (0..<5).map { index in
            VoiceAction(name: "动作\(index)", command: .init(command: "private", parameterSchema: .reminder))
        }
        let library = VoiceActionLibrary(actions: actions)
        let router = try await VoiceActionRouter.prepared(library: library, text: "测试")
        let item = try await router.select { prompt, _ in
            #expect(prompt.components(separatedBy: "提醒时间").count == 2)
            #expect(!prompt.contains("private"))
            return #"{"action":"a4","values":{"time":"15:00","title":"取件"}}"#
        }
        #expect(item.action.id == actions.last?.id)
        var mixed = library
        mixed.actions[1].command.parameterSchema = nil
        let dynamic = try await VoiceActionRouter.prepared(library: mixed, text: "记录咖啡")
        let selected = try await dynamic.select { prompt, _ in
            #expect(prompt.contains(#""fields":[]"#))
            #expect(!prompt.contains("共用 fields"))
            return #"{"action":"a1","values":{"item":"咖啡"}}"#
        }
        #expect(selected.action.id == actions[1].id)
        #expect(try selected.prepare().standardInput == #"{"item":"咖啡"}"#)
    }
}
