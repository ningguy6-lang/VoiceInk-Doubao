// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import VoiceInk

struct ModeStorageSafetyTests {
    private func scriptMode() -> ModeConfig {
        var mode = ModeConfig(
            name: "动作库", urlConfigs: [URLConfig(url: "example.org/old")],
            isAIEnhancementEnabled: true, selectedTranscriptionModelName: "test",
            selectedAIProvider: AIProvider.deepSeek.rawValue, selectedAIModel: "test",
            outputMode: .customCommand, customCommand: .init(command: "fixed")
        )
        mode.actionLibrary = .init(actions: [.reminder, .init(name: "动作", command: .init(command: "initial"))])
        return mode
    }

    @Test func cacheNeverUsesModeIDAloneOrRestoresRemovedScripts() throws {
        var store = ModeConfigurationStore()
        var mode = scriptMode()
        var duplicate = mode
        duplicate.id = UUID()
        duplicate.name = "复制"
        let initial = try store.archive([mode, duplicate])
        let original = try store.decode(initial)
        #expect(original[0].actionLibrary == mode.actionLibrary)
        mode.actionLibrary?.actions[1].command.command = "changed"
        mode.actionLibrary?.actions[1].enabled = false
        mode.customCommand?.command = "fixed-v2"
        mode.urlConfigs?[0].url = "example.org/new"
        mode.name = "改名"
        mode.isEnabled = false
        let updated = try store.decode(store.archive([duplicate, mode]))
        #expect(updated.map(\.id) == [duplicate.id, mode.id])
        #expect(updated[0].actionLibrary?.actions[1].command.command == "initial")
        #expect(updated[1].actionLibrary?.actions[1].command.command == "changed")
        #expect(updated[1].actionLibrary?.actions[1].enabled == false)
        #expect(updated[1].customCommand?.command == "fixed-v2")
        #expect(updated[1].urlConfigs?.first?.url == "example.org/new")
        #expect(updated[1].name == mode.name && !updated[1].isEnabled)
        let restored = try store.decode(store.archive(original))
        #expect(restored[0].actionLibrary?.actions[1].command.command == "initial")
        #expect(restored[0].name == "动作库")
        mode.actionLibrary = nil
        mode.customCommand = nil
        let stripped = try store.archive([mode])
        #expect(!String(decoding: stripped, as: UTF8.self).contains("initial"))
        #expect(try store.archive([]) == Data("[]".utf8))
    }

    @Test func largeScriptKeepsExactBytesAndPlainLegacyBackup() throws {
        let script = String(repeating: "# 工作流 💡 e\u{0301} \" ' \\\\ \n", count: 8_000) + "echo done"
        let source = InlineScriptSource(script, compact: true)
        #expect(source.residentBytes < script.utf8.count / 2)
        #expect(try source.text().utf8.elementsEqual(script.utf8))
        let command = ModeCustomCommand(command: script)
        var decoded = try JSONDecoder().decode(ModeCustomCommand.self, from: JSONEncoder().encode(command))
        #expect(decoded.isConfigured && decoded == command)
        let plain = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(decoded)) as? [String: Any])
        #expect((plain["command"] as? String)?.utf8.elementsEqual(script.utf8) == true)
        decoded.command = "echo new"
        #expect(decoded.command == "echo new" && decoded != command)
        #expect(ModeCustomCommand(command: "e\u{0301}") != ModeCustomCommand(command: "é"))
    }

    @Test @MainActor func editorRechecksChangesToProvidersAndFileAvailability() throws {
        let editor = ModeEditorSession(mode: .edit(scriptMode()), manager: .shared)
        editor.draft.selectedTranscriptionModelName = "model"
        editor.begin(providers: [.deepSeek])
        #expect(editor.errors.isEmpty)
        editor.validate(providers: [])
        #expect(!editor.errors.isEmpty)
        editor.draft.actionLibrary = nil
        editor.draft.customCommandSourceKind = .scriptFile
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).sh")
        editor.draft.customScriptFilePath = url.path
        editor.validate(providers: [.deepSeek])
        #expect(editor.errors.contains { $0.id == "missingScriptFile" })
        try "echo ok".write(to: url, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: url) }
        editor.validate(providers: [.deepSeek])
        #expect(!editor.errors.contains { $0.id == "missingScriptFile" })
        editor.draft.selectedTranscriptionModelName = nil
        editor.validate(providers: [.deepSeek])
        #expect(editor.errors.contains { $0.id == "missingTranscriptionModel" })
    }
}
