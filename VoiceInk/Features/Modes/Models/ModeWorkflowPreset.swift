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
        case .customScript: return "脚本 / 快捷指令"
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
    case appleShortcut
    case voiceCommand
    case aiAssistant
    case aiPolish
    case customScript

    var id: String { rawValue }

    var defaultName: String {
        switch self {
        case .translateToEnglish: return "AI 翻译（英文）"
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
        case .appleShortcut: return "快捷指令（直接调用 macOS 快捷指令）"
        case .voiceCommand: return "语音指令（确认后执行 Shell / AppleScript）"
        case .aiAssistant: return "AI 问答（悬浮窗回答与追问）"
        case .aiPolish: return "AI 润色（整理语气 / 改写 / 邮件）"
        case .customScript: return "运行脚本（导入本地脚本文件或命令）"
        }
    }

    var cardTitle: String {
        switch self {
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
        case .appleShortcut, .customScript: return nil
        }
    }

    var outputMode: ModeOutputMode {
        switch self {
        case .translateToEnglish, .aiPolish: return .paste
        case .voiceCommand: return .voiceCommand
        case .aiAssistant: return .respond
        case .appleShortcut, .customScript: return .customCommand
        }
    }

    var usesAI: Bool {
        workflow.requiresAI
    }

    var defaultCustomCommandSourceKind: CustomCommandSourceKind {
        switch self {
        case .appleShortcut:
            return .appleShortcut
        case .customScript:
            return .scriptFile
        default:
            return .inlineScript
        }
    }

    var defaultCustomCommand: String {
        ""
    }

    func matchesExisting(_ config: ModeConfig) -> Bool {
        switch self {
        case .appleShortcut:
            return config.outputMode == .customCommand && config.customCommand?.sourceKind == .appleShortcut
        case .customScript:
            return config.outputMode == .customCommand && config.customCommand?.sourceKind != .appleShortcut
        default:
            return config.workflowKind == workflow
        }
    }

    static var featuredCards: [QuickModeBlueprint] {
        [.appleShortcut, .aiPolish, .translateToEnglish, .customScript, .voiceCommand, .aiAssistant]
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
