// SPDX-License-Identifier: GPL-3.0-or-later
// Added for this modified fork of Beingpax/VoiceInk on 2026-12-04.
// Licensed under the GNU General Public License v3.0 (see LICENSE).

import SwiftUI

enum TranslationTargetLanguage: String, CaseIterable, Identifiable {
    case english
    case chineseSimplified
    case chineseTraditional
    case japanese
    case korean
    case french
    case german
    case spanish
    case russian

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .english: return "English（英文）"
        case .chineseSimplified: return "简体中文"
        case .chineseTraditional: return "繁體中文"
        case .japanese: return "日本語（日文）"
        case .korean: return "한국어（韩文）"
        case .french: return "Français（法文）"
        case .german: return "Deutsch（德文）"
        case .spanish: return "Español（西班牙文）"
        case .russian: return "Русский（俄文）"
        }
    }

    var shortBadgeName: String {
        switch self {
        case .english: return "English"
        case .chineseSimplified: return "简体中文"
        case .chineseTraditional: return "繁體中文"
        case .japanese: return "日本語"
        case .korean: return "한국어"
        case .french: return "Français"
        case .german: return "Deutsch"
        case .spanish: return "Español"
        case .russian: return "Русский"
        }
    }

    var modeName: String {
        switch self {
        case .english: return "英文"
        case .chineseSimplified: return "简体中文"
        case .chineseTraditional: return "繁体中文"
        case .japanese: return "日文"
        case .korean: return "韩文"
        case .french: return "法文"
        case .german: return "德文"
        case .spanish: return "西班牙文"
        case .russian: return "俄文"
        }
    }

    var promptLanguageName: String {
        switch self {
        case .english: return "English"
        case .chineseSimplified: return "Simplified Chinese (简体中文)"
        case .chineseTraditional: return "Traditional Chinese (繁體中文)"
        case .japanese: return "Japanese (日本語)"
        case .korean: return "Korean (한국어)"
        case .french: return "French (Français)"
        case .german: return "German (Deutsch)"
        case .spanish: return "Spanish (Español)"
        case .russian: return "Russian (Русский)"
        }
    }

    static func badgeName(for rawValue: String) -> String {
        if let preset = TranslationTargetLanguage(rawValue: rawValue) {
            return preset.shortBadgeName
        }
        return rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func resolvedPromptName(for rawValue: String) -> String {
        if let preset = TranslationTargetLanguage(rawValue: rawValue) {
            return preset.promptLanguageName
        }
        return rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

enum ModeWorkflowKind: String, CaseIterable, Identifiable {
    case dictation
    case aiRewrite
    case aiTranslate
    case aiRespond
    case voiceCommand
    case customScript

    var id: String { rawValue }

    var title: String {
        switch self {
        case .dictation: return "直接粘贴"
        case .aiRewrite: return "AI 润色"
        case .aiTranslate: return "AI 翻译"
        case .aiRespond: return "AI 问答"
        case .voiceCommand: return "语音指令"
        case .customScript: return "脚本与指令"
        }
    }

    var subtitle: String {
        switch self {
        case .dictation: return "原样粘贴，不经大模型"
        case .aiRewrite: return "去除口头禅、改写与整理"
        case .aiTranslate: return "转为指定语言后粘贴"
        case .aiRespond: return "悬浮窗回答并支持追问"
        case .voiceCommand: return "生成命令，确认后执行"
        case .customScript: return "调用快捷指令或本地脚本"
        }
    }

    var iconName: String {
        switch self {
        case .dictation: return "mic.fill"
        case .aiRewrite: return "sparkles"
        case .aiTranslate: return "character.bubble.fill"
        case .aiRespond: return "bubble.left.and.bubble.right.fill"
        case .voiceCommand: return "terminal.fill"
        case .customScript: return "chevron.left.forwardslash.chevron.right"
        }
    }

    var tintColor: Color {
        switch self {
        case .dictation: return .secondary
        case .aiRewrite: return Color(nsColor: .systemIndigo)
        case .aiTranslate: return Color(nsColor: .systemBlue)
        case .aiRespond: return Color(nsColor: .systemPurple)
        case .voiceCommand: return Color(nsColor: .systemOrange)
        case .customScript: return Color(nsColor: .systemTeal)
        }
    }

    var requiresAI: Bool {
        switch self {
        case .aiRewrite, .aiTranslate, .aiRespond, .voiceCommand:
            return true
        case .dictation, .customScript:
            return false
        }
    }

    /// Workflows that require a general-purpose LLM (cannot run on the fixed local VoiceInk Refine model).
    var requiresGeneralLLM: Bool {
        switch self {
        case .aiTranslate, .aiRespond, .voiceCommand:
            return true
        case .dictation, .aiRewrite, .customScript:
            return false
        }
    }
}

enum AIRewritePreset: String, CaseIterable, Identifiable {
    case polish
    case chat
    case email
    case rewrite

    var id: String { rawValue }

    var title: String {
        switch self {
        case .polish: return "润色整理"
        case .chat: return "聊天口语"
        case .email: return "邮件写作"
        case .rewrite: return "选区改写"
        }
    }

    var iconName: String {
        switch self {
        case .polish: return "sparkles"
        case .chat: return "message.fill"
        case .email: return "envelope.fill"
        case .rewrite: return "text.quote"
        }
    }

    var promptId: UUID {
        switch self {
        case .polish: return PromptTemplates.defaultPromptId
        case .chat: return PromptTemplates.chatPromptId
        case .email: return PromptTemplates.emailPromptId
        case .rewrite: return PromptTemplates.rewritePromptId
        }
    }
}

enum QuickModeBlueprint: String, CaseIterable, Identifiable, Hashable {
    case translateToEnglish
    case smartActions
    case reminder
    case appleShortcut
    case voiceCommand
    case aiAssistant
    case aiPolish
    case customScript

    var id: String { rawValue }

    var defaultName: String {
        switch self {
        case .translateToEnglish: return "AI 翻译（英文）"
        case .smartActions: return "智能动作"
        case .reminder: return "语音提醒"
        case .appleShortcut: return "快捷指令"
        case .voiceCommand: return "语音指令"
        case .aiAssistant: return "AI 问答"
        case .aiPolish: return "AI 润色"
        case .customScript: return "运行脚本"
        }
    }

    var menuTitle: String {
        switch self {
        case .translateToEnglish: return "AI 翻译（默认译为英文）"
        case .smartActions: return "智能动作（AI 自动选择脚本或快捷指令）"
        case .reminder: return "语音提醒（提取事项和时间）"
        case .appleShortcut: return "快捷指令（直接调用 macOS 快捷指令）"
        case .voiceCommand: return "语音指令（确认后执行 Shell / AppleScript）"
        case .aiAssistant: return "AI 问答（悬浮窗回答与追问）"
        case .aiPolish: return "AI 润色（整理语气 / 改写 / 邮件）"
        case .customScript: return "运行脚本（导入本地脚本文件或命令）"
        }
    }

    var cardTitle: String {
        switch self {
        case .smartActions: return "智能动作"
        case .reminder: return "语音提醒"
        case .translateToEnglish: return "AI 翻译"
        case .appleShortcut: return "快捷指令"
        case .voiceCommand: return "语音指令"
        case .aiAssistant: return "AI 问答"
        case .aiPolish: return "AI 润色"
        case .customScript: return "运行脚本"
        }
    }

    var cardSubtitle: String {
        switch self {
        case .smartActions: return "说一句话，AI 自动选择动作并填写参数"
        case .reminder: return "说出事项和时间，确认后添加到系统提醒事项"
        case .translateToEnglish: return "说中文直接输出英文，支持多国语言切换"
        case .appleShortcut: return "直接选用本机写好的 Apple 快捷指令并传入识别文本"
        case .voiceCommand: return "口语生成 macOS 命令，带风险检查与确认弹窗"
        case .aiAssistant: return "语音提问并在浮窗中连续追问"
        case .aiPolish: return "自动去除口头禅、整理段落与语气"
        case .customScript: return "直接选中本地脚本文件（.sh/.py/.scpt 等）执行"
        }
    }

    var icon: ModeIcon {
        switch self {
        case .smartActions: return .symbol("wand.and.stars")
        case .reminder: return .symbol("bell.badge.fill")
        case .translateToEnglish: return .symbol("character.bubble.fill")
        case .appleShortcut: return .symbol("square.stack.3d.up.fill")
        case .voiceCommand: return .symbol("terminal.fill")
        case .aiAssistant: return .symbol("bubble.left.and.bubble.right.fill")
        case .aiPolish: return .symbol("sparkles")
        case .customScript: return .symbol("chevron.left.forwardslash.chevron.right")
        }
    }

    var workflow: ModeWorkflowKind {
        switch self {
        case .smartActions: return .customScript
        case .reminder: return .customScript
        case .translateToEnglish: return .aiTranslate
        case .appleShortcut: return .customScript
        case .voiceCommand: return .voiceCommand
        case .aiAssistant: return .aiRespond
        case .aiPolish: return .aiRewrite
        case .customScript: return .customScript
        }
    }

    var targetTranslationLanguage: String? {
        switch self {
        case .translateToEnglish: return TranslationTargetLanguage.english.rawValue
        default: return nil
        }
    }

    var promptId: UUID? {
        switch self {
        case .translateToEnglish: return PromptTemplates.translatePromptId
        case .voiceCommand: return PromptTemplates.voiceCommandPromptId
        case .aiAssistant: return PromptTemplates.assistantPromptId
        case .aiPolish: return PromptTemplates.defaultPromptId
        case .appleShortcut, .customScript, .reminder, .smartActions: return nil
        }
    }

    var outputMode: ModeOutputMode {
        switch self {
        case .translateToEnglish, .aiPolish: return .paste
        case .voiceCommand: return .voiceCommand
        case .aiAssistant: return .respond
        case .appleShortcut, .customScript, .reminder, .smartActions: return .customCommand
        }
    }

    var usesAI: Bool {
        self == .smartActions || self == .reminder || workflow.requiresAI
    }

    var defaultCustomCommandSourceKind: CustomCommandSourceKind {
        if self == .reminder { return .inlineScript }
        return self == .customScript ? .scriptFile : .appleShortcut
    }

    var defaultCustomCommand: String {
        self == .reminder ? ScriptReminder.source : ""
    }

    func matchesExisting(_ config: ModeConfig) -> Bool {
        switch self {
        case .smartActions:
            return config.activeActionLibrary != nil
        case .reminder:
            return config.outputMode == .customCommand && config.activeActionLibrary == nil && config.customCommand?.isReminder == true
        case .appleShortcut:
            return config.outputMode == .customCommand && config.activeActionLibrary == nil && config.customCommand?.sourceKind == .appleShortcut
        case .customScript:
            return config.outputMode == .customCommand && config.activeActionLibrary == nil && config.customCommand?.sourceKind != .appleShortcut
        default:
            return config.workflowKind == workflow
        }
    }

    static var featuredCards: [QuickModeBlueprint] {
        [.smartActions, .reminder, .appleShortcut, .aiPolish, .translateToEnglish, .customScript, .voiceCommand, .aiAssistant]
    }
}

/// This is also used for incomplete drafts. Never put script paths, commands,
/// shortcut contents or prompt text into a name shown outside the editor.
struct ModeWorkflowIdentity: Equatable {
    let title: String
    let icon: ModeIcon
    let detail: String

    init(kind: ModeWorkflowKind, target: String?, source: CustomCommandSourceKind, prompt: UUID?, reminder: Bool = false, smartActions: Bool = false) {
        switch kind {
        case .aiTranslate:
            let raw = target?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let language = TranslationTargetLanguage(rawValue: raw)?.modeName
                ?? (raw.isEmpty ? TranslationTargetLanguage.english.modeName : raw)
            title = "\(kind.title)（\(language)）"
            icon = .symbol(kind.iconName)
            detail = title
        case .customScript:
            if smartActions {
                title = QuickModeBlueprint.smartActions.defaultName
                icon = QuickModeBlueprint.smartActions.icon
                detail = "AI 自动选择动作"
                return
            }
            title = reminder ? QuickModeBlueprint.reminder.defaultName : source.title
            icon = reminder ? QuickModeBlueprint.reminder.icon :
                (source == .appleShortcut ? QuickModeBlueprint.appleShortcut.icon : .symbol(kind.iconName))
            detail = reminder ? "系统提醒事项" : "\(kind.title) · \(source.title)"
        case .aiRewrite:
            let style = AIRewritePreset.allCases.first { $0.promptId == prompt }
            title = style.flatMap { $0 == .polish ? nil : $0.title } ?? kind.title
            icon = .symbol(style?.iconName ?? kind.iconName)
            detail = style.map { "\(kind.title) · \($0.title)" } ?? kind.title
        default:
            title = kind.title
            icon = .symbol(kind.iconName)
            detail = kind.title
        }
    }
}

extension ModeConfig {
    // Only infer defaults on legacy data. A user's explicit choice always wins,
    // including when they pin a name that happens to match a template.
    var usesAutomaticName: Bool {
        if let followsWorkflowName { return followsWorkflowName }
        if StarterModeCatalog.templates.contains(where: { $0.id == id && $0.name == name }) { return true }
        return legacyBlueprint != nil
    }

    private var legacyBlueprint: QuickModeBlueprint? {
        QuickModeBlueprint.allCases.first { blueprint in
            guard blueprint != .reminder, blueprint != .smartActions else { return false }
            let base = blueprint.defaultName
            if name == base { return true }
            guard name.hasPrefix(base + " "), let number = Int(name.dropFirst(base.count + 1)) else { return false }
            return number > 0 && name == "\(base) \(number)"
        }
    }

    var usesAutomaticIcon: Bool {
        if let followsWorkflowIcon { return followsWorkflowIcon }
        if icon == .defaultIcon || icon == legacyBlueprint?.icon { return true }
        if StarterModeCatalog.templates.contains(where: { $0.id == id && $0.icon == icon }) { return true }
        return QuickModeBlueprint.allCases.contains { $0.icon == icon && $0.matchesExisting(self) }
    }

    /// Before the editor tracked customization, changing the output could leave
    /// both pieces of a blueprint behind. Only reconcile an intact default pair.
    static func resolvingLegacyTemplates(_ configs: [ModeConfig]) -> [ModeConfig] {
        var names = Set(configs.map(\.name))
        return configs.map { config in
            guard config.followsWorkflowName == nil, config.followsWorkflowIcon == nil,
                  let blueprint = config.legacyBlueprint, config.icon == blueprint.icon else { return config }
            let identity = ModeWorkflowIdentity(
                kind: config.workflowKind, target: config.targetTranslationLanguage,
                source: config.customCommand?.sourceKind ?? .appleShortcut,
                prompt: config.selectedPrompt.flatMap(UUID.init(uuidString:))
            )
            guard !blueprint.matchesExisting(config)
                || (blueprint == .translateToEnglish && identity.title != blueprint.defaultName)
            else { return config }
            var resolved = config
            resolved.name = ModeConfigDraft.uniqueModeName(base: identity.title, existing: names)
            names.insert(resolved.name)
            resolved.icon = identity.icon
            resolved.followsWorkflowName = true
            resolved.followsWorkflowIcon = true
            return resolved
        }
    }
}

extension ModeConfig {
    func postProcessingBadgeLabel(prompts: [CustomPrompt]) -> String {
        switch workflowKind {
        case .dictation:
            return "直接粘贴"
        case .aiTranslate:
            let target = targetTranslationLanguage
                .map(TranslationTargetLanguage.badgeName(for:))
                ?? TranslationTargetLanguage.english.shortBadgeName
            return "翻译 → \(target)"
        case .voiceCommand:
            return "语音指令"
        case .aiRespond:
            return "AI 问答"
        case .customScript:
            if activeActionLibrary != nil { return "AI 自动选择动作" }
            if customCommand?.isReminder == true { return "语音提醒" }
            if customCommand?.parameterSchema != nil { return "AI 提取参数 · " + (customCommand?.sourceKind.title ?? "脚本") }
            if customCommand?.sourceKind == .appleShortcut {
                let prefix = isAIEnhancementEnabled ? "AI + 快捷指令" : "快捷指令"
                if let name = customCommand?.trimmedAppleShortcutName {
                    return "\(prefix) · \(name)"
                }
                return prefix
            }
            let prefix = isAIEnhancementEnabled ? "AI + 脚本" : "脚本"
            if customCommand?.sourceKind == .scriptFile,
                let fileName = customCommand?.scriptFileName
            {
                return "\(prefix) · \(fileName)"
            }
            return prefix
        case .aiRewrite:
            if selectedAIProvider == AIProvider.voiceInkRefine.rawValue {
                return VoiceInkRefineService.providerName
            }
            if let promptId = selectedPrompt.flatMap(UUID.init(uuidString:)),
                let prompt = prompts.first(where: { $0.id == promptId })
            {
                return "润色 · \(prompt.title)"
            }
            return "AI 润色"
        }
    }
}
