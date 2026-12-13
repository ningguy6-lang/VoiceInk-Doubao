// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import VoiceInk

@MainActor
struct ModeIdentityTests {
    private var translation: ModeConfig {
        let blueprint = QuickModeBlueprint.translateToEnglish
        return ModeConfig(name: blueprint.defaultName, icon: blueprint.icon,
                          isAIEnhancementEnabled: true, selectedPrompt: blueprint.promptId?.uuidString,
                          selectedTranscriptionModelName: "test", targetTranslationLanguage: blueprint.targetTranslationLanguage)
    }

    @Test func legacyTranslationPreviewsUnconfiguredShortcutWithoutChangingTheStoredPipeline() throws {
        let original = try JSONDecoder().decode(ModeConfig.self, from: JSONEncoder().encode(translation))
        #expect(original.followsWorkflowName == nil)
        let mode = ConfigurationMode.edit(original)
        var draft = ModeConfigDraft(mode: mode, modeManager: .shared)
        #expect(draft.name == "AI 翻译（英文）")
        draft.outputMode = .customCommand
        draft.applyOutputInvariants()
        let candidate = draft.makeConfig(mode: mode)
        let errors = ModeValidator(modeManager: .shared).validateForSave(config: candidate, mode: mode)
        #expect(errors.contains { $0.id == ModeValidationError.emptyCustomCommand.id })
        let preview = ModeEditorPreview(draft: draft, isUnsaved: true)
        #expect(preview.name == draft.name)
        #expect(preview.name.hasPrefix("快捷指令"))
        #expect(preview.icon == QuickModeBlueprint.appleShortcut.icon)
        #expect(preview.isUnsaved)
        #expect(candidate.customCommand == nil)
        #expect(original.workflowKind == .aiTranslate)
        #expect(original.icon == QuickModeBlueprint.translateToEnglish.icon)

        draft.customCommandSourceKind = .scriptFile
        draft.customScriptFilePath = "/private/example.sh"
        #expect(draft.workflowIdentity.title == "脚本文件")
        #expect(draft.icon == QuickModeBlueprint.customScript.icon)
        draft.customCommandSourceKind = .inlineScript
        draft.customCommand = "private-test-content"
        #expect(draft.workflowIdentity.title == "内联代码")
        #expect(!draft.name.contains(draft.customCommand))
        #expect(!draft.workflowIdentity.detail.contains(draft.customScriptFilePath))
    }

    @Test func languageAndOutputChangesDriveNamesAndIcons() {
        var draft = ModeConfigDraft(mode: .addFromBlueprint(.translateToEnglish), modeManager: .shared)
        #expect(draft.workflowIdentity.title == "AI 翻译（英文）")
        draft.targetTranslationLanguage = TranslationTargetLanguage.japanese.rawValue
        #expect(draft.name.hasPrefix("AI 翻译（日文）"))
        draft.outputMode = .respond
        #expect(draft.name.hasPrefix("AI 问答"))
        #expect(draft.icon == QuickModeBlueprint.aiAssistant.icon)
        draft.outputMode = .voiceCommand
        #expect(draft.name.hasPrefix("语音指令"))
        draft.outputMode = .paste
        draft.targetTranslationLanguage = nil
        draft.selectedPromptId = AIRewritePreset.email.promptId
        #expect(draft.name.hasPrefix("邮件写作"))
        draft.isAIEnhancementEnabled = false
        #expect(draft.name.hasPrefix("直接粘贴"))
        #expect(draft.icon == .symbol("mic.fill"))
    }

    @Test func staleLegacyTemplatesAreReconciledConservativelyAndOnlyOnce() {
        var stale = translation
        stale.outputMode = .customCommand
        stale.targetTranslationLanguage = nil
        stale.customCommand = ModeCustomCommand(sourceKind: .appleShortcut, appleShortcutName: "Private shortcut")
        let occupied = ModeConfig(name: "快捷指令", isAIEnhancementEnabled: false)
        var personal = stale
        personal.id = UUID()
        personal.name = "发给客户"
        var pinned = stale
        pinned.id = UUID()
        pinned.followsWorkflowName = false
        var changedLanguage = translation
        changedLanguage.targetTranslationLanguage = TranslationTargetLanguage.korean.rawValue
        let resolved = ModeConfig.resolvingLegacyTemplates([stale, occupied, personal, pinned, changedLanguage])
        #expect(resolved[0].name == "快捷指令 2")
        #expect(resolved[0].icon == QuickModeBlueprint.appleShortcut.icon)
        #expect(resolved[0].id == stale.id)
        #expect(resolved[0].customCommand == stale.customCommand)
        #expect(resolved[2].name == personal.name)
        #expect(resolved[3].name == pinned.name)
        #expect(resolved[4].name == "AI 翻译（韩文）")
        #expect(ModeConfig.resolvingLegacyTemplates(resolved).map(\.name) == resolved.map(\.name))
    }

    @Test func explicitNameSurvivesReloadEvenWhenItEqualsAnAutomaticTitle() throws {
        let mode = ConfigurationMode.edit(translation)
        var draft = ModeConfigDraft(mode: mode, modeManager: .shared)
        let automatic = draft
        draft.customName = draft.name
        #expect(automatic != draft)
        let saved = try JSONDecoder().decode(ModeConfig.self, from: JSONEncoder().encode(draft.makeConfig(mode: mode)))
        #expect(saved.followsWorkflowName == false)
        #expect(saved.followsWorkflowIcon == true)
        var reopened = ModeConfigDraft(mode: .edit(saved), modeManager: .shared)
        reopened.outputMode = .voiceCommand
        #expect(reopened.name == "AI 翻译（英文）")
        #expect(reopened.icon == QuickModeBlueprint.voiceCommand.icon)
        #expect(ModeEditorPreview(draft: reopened, isUnsaved: false).output == "语音指令")
        reopened.customName = nil
        #expect(reopened.name.hasPrefix("语音指令"))
        #expect(reopened.makeConfig(mode: .edit(saved)).followsWorkflowName == true)
    }

    @Test func legacyPersonalizationIsIndependentAndReversible() throws {
        var config = translation
        config.name = "客户回信"
        config.icon = .emoji("✉️")
        var draft = ModeConfigDraft(mode: .edit(config), modeManager: .shared)
        draft.targetTranslationLanguage = TranslationTargetLanguage.french.rawValue
        #expect(draft.name == "客户回信")
        #expect(draft.icon == .emoji("✉️"))
        draft.customName = nil
        let saved = try JSONDecoder().decode(ModeConfig.self, from: JSONEncoder().encode(draft.makeConfig(mode: .edit(config))))
        #expect(saved.followsWorkflowName == true)
        #expect(saved.followsWorkflowIcon == false)
        var reopened = ModeConfigDraft(mode: .edit(saved), modeManager: .shared)
        reopened.outputMode = .voiceCommand
        #expect(reopened.icon == .emoji("✉️"))
        #expect(reopened.name.hasPrefix("语音指令"))
        reopened.customIcon = nil
        #expect(reopened.icon == QuickModeBlueprint.voiceCommand.icon)
    }

    @Test func renamingDuringAnIncompleteEditOnlyAppliesMetadataToSavedWorkflow() {
        var stored = translation
        var saved = ModeConfigDraft(mode: .edit(stored), modeManager: .shared)
        var draft = saved
        draft.outputMode = .customCommand
        draft.applyOutputInvariants()
        draft.customName = "会议助手"
        saved.customName = draft.customName
        saved.applyIdentity(to: &stored)
        #expect(stored.name == "会议助手")
        #expect(stored.id == draft.id)
        #expect(stored.workflowKind == .aiTranslate)
        #expect(stored.targetTranslationLanguage == TranslationTargetLanguage.english.rawValue)
        #expect(stored.icon == QuickModeBlueprint.translateToEnglish.icon)
        #expect(stored.followsWorkflowName == false)
        #expect(draft.workflowKind == .customScript)
        #expect(draft.icon == QuickModeBlueprint.appleShortcut.icon)
        #expect(draft != saved)
    }

    @Test func unrelatedEditsKeepStarterAndNumberedNames() throws {
        let starter = try #require(StarterModeCatalog.templates.first { $0.kind == .clean })
        let config = ModeConfig(id: starter.id, name: starter.name, icon: starter.icon, isAIEnhancementEnabled: false)
        var draft = ModeConfigDraft(mode: .edit(config), modeManager: .shared)
        draft.selectedLanguage = "zh"
        #expect(draft.name == starter.name)
        #expect(draft.customName == nil)
        draft.outputMode = .respond
        #expect(draft.name.hasPrefix("AI 问答"))
        draft.outputMode = .paste
        #expect(draft.name == starter.name)
        var copy = translation
        copy.name += " 3"
        var numbered = ModeConfigDraft(mode: .edit(copy), modeManager: .shared)
        numbered.selectedTranscriptionModelName = "another-model"
        #expect(numbered.name == copy.name)
        numbered.outputMode = .voiceCommand
        #expect(numbered.name.hasPrefix("语音指令"))
        #expect(ModeConfigDraft.uniqueModeName(base: "快捷指令", existing: ["快捷指令", "快捷指令 2"]) == "快捷指令 3")
    }
}
