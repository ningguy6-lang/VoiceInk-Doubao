import Foundation

enum ModeOutputMode: String, Codable, CaseIterable {
    case paste
    case respond
    case voiceCommand
    case customCommand

    var displayName: String {
        switch self {
        case .paste: return String(localized: "Paste")
        case .respond: return String(localized: "Respond")
        case .voiceCommand: return "语音指令"
        case .customCommand: return String(localized: "Custom Command")
        }
    }

    var iconName: String {
        switch self {
        case .paste: return "doc.on.clipboard"
        case .respond: return "text.bubble"
        case .voiceCommand: return "terminal.fill"
        case .customCommand: return "terminal"
        }
    }

    static func choices(canRespond: Bool) -> [ModeOutputMode] {
        canRespond ? [.paste, .respond, .voiceCommand, .customCommand] : [.paste, .customCommand]
    }
}

struct ModeConfig: Codable, Identifiable, Equatable {
    var id: UUID
    var name: String
    var icon: ModeIcon
    // Older exports don't say whether a template title or icon was edited.
    var followsWorkflowName: Bool?
    var followsWorkflowIcon: Bool?
    var appConfigs: [AppConfig]?
    var urlConfigs: [URLConfig]?
    var triggerGroups: [ModeTriggerGroup]?
    var triggerWords: [String] = []
    var isAIEnhancementEnabled: Bool
    var selectedPrompt: String?
    var selectedTranscriptionModelName: String?
    var isRealtimeTranscriptionEnabled: Bool = true
    var selectedLanguage: String?
    var zoomTextPolishingEnabled: Bool = false
    var isTextFormattingEnabled: Bool = false
    var useSelectedTextContext: Bool
    var selectedAIProvider: String?
    var selectedAIModel: String?
    var targetTranslationLanguage: String? = nil
    var outputMode: ModeOutputMode = .paste
    var autoSendKey: FinishAndSendKey = .none
    var customCommand: ModeCustomCommand?
    var actionLibrary: VoiceActionLibrary?
    var activeActionLibrary: VoiceActionLibrary? {
        outputMode == .customCommand && actionLibrary?.isSelected == true ? actionLibrary : nil
    }
    var isEnabled: Bool = true
    var isDefault: Bool = false

    enum CodingKeys: String, CodingKey {
        case id, name, icon, appConfigs, urlConfigs, triggerGroups, triggerWords, isAIEnhancementEnabled,
            selectedPrompt, isRealtimeTranscriptionEnabled, selectedLanguage, zoomTextPolishingEnabled,
            isTextFormattingEnabled,
            useSelectedTextContext, selectedAIProvider, selectedAIModel,
            targetTranslationLanguage,
            outputMode, autoSendKey, isAutoSendEnabled, customCommand, isEnabled, isDefault
        case followsWorkflowName, followsWorkflowIcon
        case actionLibrary
        case legacyEmoji = "emoji"
        case selectedWhisperModel
        case selectedTranscriptionModelName
    }

    init(
        id: UUID = UUID(), name: String, icon: ModeIcon = .defaultIcon, appConfigs: [AppConfig]? = nil,
        urlConfigs: [URLConfig]? = nil, triggerGroups: [ModeTriggerGroup]? = nil, triggerWords: [String] = [],
        isAIEnhancementEnabled: Bool, selectedPrompt: String? = nil,
        selectedTranscriptionModelName: String? = nil, isRealtimeTranscriptionEnabled: Bool = true,
        selectedLanguage: String? = nil, zoomTextPolishingEnabled: Bool = false,
        useSelectedTextContext: Bool = false,
        isTextFormattingEnabled: Bool = false, selectedAIProvider: String? = nil, selectedAIModel: String? = nil,
        targetTranslationLanguage: String? = nil,
        outputMode: ModeOutputMode = .paste, autoSendKey: FinishAndSendKey = .none,
        customCommand: ModeCustomCommand? = nil,
        isEnabled: Bool = true, isDefault: Bool = false
    ) {
        self.id = id
        self.name = name
        self.icon = icon
        self.appConfigs = appConfigs
        self.urlConfigs = urlConfigs
        self.triggerGroups = triggerGroups
        self.triggerWords = Self.normalizedTriggerWords(triggerWords)
        self.isAIEnhancementEnabled = isAIEnhancementEnabled
        self.selectedPrompt = selectedPrompt
        self.useSelectedTextContext = useSelectedTextContext
        self.outputMode = outputMode
        self.autoSendKey = autoSendKey
        self.customCommand = customCommand
        self.selectedAIProvider = selectedAIProvider
        self.selectedAIModel = selectedAIModel
        self.targetTranslationLanguage = targetTranslationLanguage
        self.selectedTranscriptionModelName = selectedTranscriptionModelName
        self.isRealtimeTranscriptionEnabled = isRealtimeTranscriptionEnabled
        self.selectedLanguage = selectedLanguage ?? "en"
        self.zoomTextPolishingEnabled = zoomTextPolishingEnabled
        self.isTextFormattingEnabled = isTextFormattingEnabled
        self.isEnabled = isEnabled
        self.isDefault = isDefault
    }

    var workflowKind: ModeWorkflowKind {
        switch outputMode {
        case .voiceCommand:
            return .voiceCommand
        case .respond:
            return .aiRespond
        case .customCommand:
            return .customScript
        case .paste:
            guard isAIEnhancementEnabled else { return .dictation }
            if let lang = targetTranslationLanguage?.trimmingCharacters(in: .whitespacesAndNewlines), !lang.isEmpty {
                return .aiTranslate
            }
            if selectedPrompt == PromptTemplates.translatePromptId.uuidString {
                return .aiTranslate
            }
            return .aiRewrite
        }
    }

    static func normalizedTriggerWords(_ words: [String]) -> [String] {
        var seen = Set<String>()
        return words.compactMap { word in
            let trimmed = word.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            let key = trimmed.lowercased()
            guard seen.insert(key).inserted else { return nil }
            return trimmed
        }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        followsWorkflowName = try container.decodeIfPresent(Bool.self, forKey: .followsWorkflowName)
        followsWorkflowIcon = try container.decodeIfPresent(Bool.self, forKey: .followsWorkflowIcon)
        if let decodedIcon = try container.decodeIfPresent(ModeIcon.self, forKey: .icon) {
            icon = decodedIcon
        } else if let legacyEmoji = try container.decodeIfPresent(String.self, forKey: .legacyEmoji),
            !legacyEmoji.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
            icon = .emoji(legacyEmoji)
        } else {
            icon = .defaultIcon
        }
        appConfigs = try container.decodeIfPresent([AppConfig].self, forKey: .appConfigs)
        urlConfigs = try container.decodeIfPresent([URLConfig].self, forKey: .urlConfigs)
        triggerGroups = try container.decodeIfPresent([ModeTriggerGroup].self, forKey: .triggerGroups)
        triggerWords = Self.normalizedTriggerWords(
            try container.decodeIfPresent([String].self, forKey: .triggerWords) ?? [])
        isAIEnhancementEnabled = try container.decode(Bool.self, forKey: .isAIEnhancementEnabled)
        selectedPrompt = try container.decodeIfPresent(String.self, forKey: .selectedPrompt)
        isRealtimeTranscriptionEnabled =
            try container.decodeIfPresent(Bool.self, forKey: .isRealtimeTranscriptionEnabled) ?? true
        selectedLanguage = try container.decodeIfPresent(String.self, forKey: .selectedLanguage)
        zoomTextPolishingEnabled = try container.decodeIfPresent(Bool.self, forKey: .zoomTextPolishingEnabled) ?? false
        isTextFormattingEnabled = try container.decodeIfPresent(Bool.self, forKey: .isTextFormattingEnabled) ?? false
        useSelectedTextContext = try container.decodeIfPresent(Bool.self, forKey: .useSelectedTextContext) ?? false
        selectedAIProvider = try container.decodeIfPresent(String.self, forKey: .selectedAIProvider)
        selectedAIModel = try container.decodeIfPresent(String.self, forKey: .selectedAIModel)
        targetTranslationLanguage = try container.decodeIfPresent(String.self, forKey: .targetTranslationLanguage)
        outputMode = try container.decodeIfPresent(ModeOutputMode.self, forKey: .outputMode) ?? .paste
        customCommand = try container.decodeIfPresent(ModeCustomCommand.self, forKey: .customCommand)
        actionLibrary = try container.decodeIfPresent(VoiceActionLibrary.self, forKey: .actionLibrary)
        // Keep compatibility with saved modes from before Auto Send became global.
        if let rawValue = try container.decodeIfPresent(String.self, forKey: .autoSendKey),
            let key = FinishAndSendKey(rawValue: rawValue)
        {
            autoSendKey = key
        } else if try container.decodeIfPresent(Bool.self, forKey: .isAutoSendEnabled) == true {
            autoSendKey = .enter
        } else {
            autoSendKey = .none
        }
        isEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        isDefault = try container.decodeIfPresent(Bool.self, forKey: .isDefault) ?? false

        if let newModelName = try container.decodeIfPresent(String.self, forKey: .selectedTranscriptionModelName) {
            selectedTranscriptionModelName = newModelName
        } else if let oldModelName = try container.decodeIfPresent(String.self, forKey: .selectedWhisperModel) {
            selectedTranscriptionModelName = oldModelName
        } else {
            selectedTranscriptionModelName = nil
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(icon, forKey: .icon)
        try container.encodeIfPresent(followsWorkflowName, forKey: .followsWorkflowName)
        try container.encodeIfPresent(followsWorkflowIcon, forKey: .followsWorkflowIcon)
        try container.encodeIfPresent(appConfigs, forKey: .appConfigs)
        try container.encodeIfPresent(urlConfigs, forKey: .urlConfigs)
        try container.encodeIfPresent(triggerGroups, forKey: .triggerGroups)
        if !triggerWords.isEmpty { try container.encode(triggerWords, forKey: .triggerWords) }
        try container.encode(isAIEnhancementEnabled, forKey: .isAIEnhancementEnabled)
        try container.encodeIfPresent(selectedPrompt, forKey: .selectedPrompt)
        try container.encode(isRealtimeTranscriptionEnabled, forKey: .isRealtimeTranscriptionEnabled)
        try container.encodeIfPresent(selectedLanguage, forKey: .selectedLanguage)
        try container.encode(zoomTextPolishingEnabled, forKey: .zoomTextPolishingEnabled)
        try container.encode(isTextFormattingEnabled, forKey: .isTextFormattingEnabled)
        try container.encode(useSelectedTextContext, forKey: .useSelectedTextContext)
        try container.encodeIfPresent(selectedAIProvider, forKey: .selectedAIProvider)
        try container.encodeIfPresent(selectedAIModel, forKey: .selectedAIModel)
        try container.encodeIfPresent(targetTranslationLanguage, forKey: .targetTranslationLanguage)
        try container.encode(outputMode, forKey: .outputMode)
        try container.encode(autoSendKey, forKey: .autoSendKey)
        try container.encodeIfPresent(customCommand, forKey: .customCommand)
        try container.encodeIfPresent(actionLibrary, forKey: .actionLibrary)
        try container.encodeIfPresent(selectedTranscriptionModelName, forKey: .selectedTranscriptionModelName)
        try container.encode(isEnabled, forKey: .isEnabled)
        try container.encode(isDefault, forKey: .isDefault)
    }

    static func == (lhs: ModeConfig, rhs: ModeConfig) -> Bool {
        lhs.id == rhs.id
    }
}

struct AppConfig: Codable, Identifiable, Equatable {
    let id: UUID
    var bundleIdentifier: String
    var appName: String

    init(id: UUID = UUID(), bundleIdentifier: String, appName: String) {
        self.id = id
        self.bundleIdentifier = bundleIdentifier
        self.appName = appName
    }
}

struct URLConfig: Codable, Identifiable, Equatable {
    let id: UUID
    var url: String

    init(id: UUID = UUID(), url: String) {
        self.id = id
        self.url = url
    }
}
