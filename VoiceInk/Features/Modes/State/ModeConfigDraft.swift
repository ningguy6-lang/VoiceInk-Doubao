import Foundation

struct ModeConfigDraft: Equatable {
    static func == (lhs: ModeConfigDraft, rhs: ModeConfigDraft) -> Bool {
        lhs.id == rhs.id
            && lhs.name == rhs.name
            && lhs.icon == rhs.icon
            && lhs.customName == rhs.customName
            && lhs.customIcon == rhs.customIcon
            && lhs.appConfigs == rhs.appConfigs
            && lhs.websiteConfigs == rhs.websiteConfigs
            && lhs.triggerGroups == rhs.triggerGroups
            && lhs.triggerWords == rhs.triggerWords
            && lhs.isAIEnhancementEnabled == rhs.isAIEnhancementEnabled
            && lhs.selectedPromptId == rhs.selectedPromptId
            && lhs.selectedTranscriptionModelName == rhs.selectedTranscriptionModelName
            && lhs.isRealtimeTranscriptionEnabled == rhs.isRealtimeTranscriptionEnabled
            && lhs.selectedLanguage == rhs.selectedLanguage
            && lhs.zoomTextPolishingEnabled == rhs.zoomTextPolishingEnabled
            && lhs.isTextFormattingEnabled == rhs.isTextFormattingEnabled
            && lhs.useSelectedTextContext == rhs.useSelectedTextContext
            && lhs.selectedAIProvider == rhs.selectedAIProvider
            && lhs.selectedAIModel == rhs.selectedAIModel
            && lhs.targetTranslationLanguage == rhs.targetTranslationLanguage
            && lhs.outputMode == rhs.outputMode
            && lhs.autoSendKey == rhs.autoSendKey
            && lhs.customCommandSourceKind == rhs.customCommandSourceKind
            && lhs.customCommand == rhs.customCommand
            && lhs.customScriptFilePath == rhs.customScriptFilePath
            && lhs.customScriptArguments == rhs.customScriptArguments
            && lhs.appleShortcutName == rhs.appleShortcutName
            && lhs.appleShortcutOutputHandling == rhs.appleShortcutOutputHandling
            && lhs.commandTimeLimits == rhs.commandTimeLimits
            && lhs.scriptParameterSchema == rhs.scriptParameterSchema
            && lhs.actionLibrary == rhs.actionLibrary
            && lhs.isDefault == rhs.isDefault
    }
    var id: UUID
    var customName: String?
    var customIcon: ModeIcon?
    private var otherNames: Set<String> = []
    private var originalIdentity: ModeWorkflowIdentity?
    var appConfigs: [AppConfig]
    var websiteConfigs: [URLConfig]
    var triggerGroups: [ModeTriggerGroup]
    var triggerWords: [String]
    var isAIEnhancementEnabled: Bool
    var selectedPromptId: UUID?
    var selectedTranscriptionModelName: String?
    var isRealtimeTranscriptionEnabled: Bool
    var selectedLanguage: String?
    var zoomTextPolishingEnabled: Bool
    var isTextFormattingEnabled: Bool
    var useSelectedTextContext: Bool
    var selectedAIProvider: String?
    var selectedAIModel: String?
    var targetTranslationLanguage: String?
    var outputMode: ModeOutputMode
    var autoSendKey: FinishAndSendKey
    var customCommandSourceKind: CustomCommandSourceKind
    var customCommand: String
    var customScriptFilePath: String
    var customScriptArguments: String
    var appleShortcutName: String
    var appleShortcutOutputHandling: AppleShortcutOutputHandling
    var commandTimeLimits = CommandTimeLimits()
    var scriptParameterSchema: ScriptParameterSchema?
    var actionLibrary: VoiceActionLibrary?
    var isDefault: Bool
    var isTranscriptionFormattingExpanded: Bool

    private var sourceConfig: ModeConfig?

    var usesActionLibrary: Bool { outputMode == .customCommand && actionLibrary?.isSelected == true }
    var usesScriptParameters: Bool { outputMode == .customCommand && !usesActionLibrary && scriptParameterSchema != nil }
    var isReminder: Bool { customCommandSourceKind == .inlineScript && customCommand == ScriptReminder.source }

    var workflowIdentity: ModeWorkflowIdentity {
        ModeWorkflowIdentity(kind: workflowKind, target: targetTranslationLanguage,
                             source: customCommandSourceKind, prompt: selectedPromptId, reminder: isReminder,
                             smartActions: usesActionLibrary)
    }

    var automaticName: String {
        let identity = workflowIdentity
        // Keep a starter's original name or generated number on unrelated edits
        // and when returning from a temporarily selected output.
        if originalIdentity == identity, let sourceConfig, sourceConfig.usesAutomaticName {
            return sourceConfig.name
        }
        return Self.uniqueModeName(base: identity.title, existing: otherNames)
    }

    var name: String { customName ?? automaticName }

    var icon: ModeIcon {
        if let customIcon { return customIcon }
        let identity = workflowIdentity
        if originalIdentity == identity, let sourceConfig, sourceConfig.usesAutomaticIcon {
            return sourceConfig.icon
        }
        return identity.icon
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
            if selectedPromptId == PromptTemplates.translatePromptId {
                return .aiTranslate
            }
            return .aiRewrite
        }
    }

    init(mode: ConfigurationMode, modeManager: ModeManager) {
        switch mode {
        case .add:
            let inheritedConfig = modeManager.currentEffectiveConfiguration

            id = UUID()
            appConfigs = []
            websiteConfigs = []
            triggerGroups = []
            triggerWords = []
            isAIEnhancementEnabled = false
            selectedPromptId = inheritedConfig?.selectedPrompt.flatMap { UUID(uuidString: $0) }
            selectedTranscriptionModelName = inheritedConfig?.selectedTranscriptionModelName
            isRealtimeTranscriptionEnabled = inheritedConfig?.isRealtimeTranscriptionEnabled ?? true
            selectedLanguage = inheritedConfig?.selectedLanguage
            zoomTextPolishingEnabled = false
            isTextFormattingEnabled = true
            useSelectedTextContext = false
            selectedAIProvider = inheritedConfig?.selectedAIProvider
            selectedAIModel = inheritedConfig?.selectedAIModel
            targetTranslationLanguage = nil
            outputMode = .paste
            autoSendKey = .none
            customCommandSourceKind = .appleShortcut
            customCommand = ""
            customScriptFilePath = ""
            customScriptArguments = ""
            appleShortcutName = ""
            appleShortcutOutputHandling = .ignore
            isDefault = false
            isTranscriptionFormattingExpanded = false
            sourceConfig = nil

        case .addFromBlueprint(let blueprint):
            let inheritedConfig = modeManager.currentEffectiveConfiguration

            id = UUID()
            appConfigs = []
            websiteConfigs = []
            triggerGroups = []
            triggerWords = []
            isAIEnhancementEnabled = blueprint.usesAI
            selectedPromptId = blueprint.promptId
            selectedTranscriptionModelName = inheritedConfig?.selectedTranscriptionModelName
            isRealtimeTranscriptionEnabled = inheritedConfig?.isRealtimeTranscriptionEnabled ?? true
            selectedLanguage = inheritedConfig?.selectedLanguage ?? "auto"
            zoomTextPolishingEnabled = false
            isTextFormattingEnabled = blueprint == .aiPolish
            useSelectedTextContext = false
            selectedAIProvider = inheritedConfig?.selectedAIProvider
            selectedAIModel = inheritedConfig?.selectedAIModel
            targetTranslationLanguage = blueprint.targetTranslationLanguage
            outputMode = blueprint.outputMode
            autoSendKey = .none
            customCommandSourceKind = blueprint.defaultCustomCommandSourceKind
            customCommand = blueprint.defaultCustomCommand
            scriptParameterSchema = blueprint == .reminder ? .reminder : nil
            actionLibrary = blueprint == .smartActions ? VoiceActionLibrary() : nil
            customScriptFilePath = ""
            customScriptArguments = ""
            appleShortcutName = ""
            appleShortcutOutputHandling = .ignore
            isDefault = false
            isTranscriptionFormattingExpanded = false
            sourceConfig = nil

        case .edit(let config):
            let latestConfig = modeManager.getConfiguration(with: config.id) ?? config
            id = latestConfig.id
            customName = latestConfig.usesAutomaticName ? nil : latestConfig.name
            customIcon = latestConfig.usesAutomaticIcon ? nil : latestConfig.icon
            appConfigs = latestConfig.appConfigs ?? []
            websiteConfigs = latestConfig.urlConfigs ?? []
            triggerGroups = latestConfig.triggerGroups ?? []
            triggerWords = latestConfig.triggerWords
            isAIEnhancementEnabled = latestConfig.isAIEnhancementEnabled
            selectedPromptId = latestConfig.selectedPrompt.flatMap { UUID(uuidString: $0) }
            selectedTranscriptionModelName = latestConfig.selectedTranscriptionModelName
            isRealtimeTranscriptionEnabled = latestConfig.isRealtimeTranscriptionEnabled
            selectedLanguage = latestConfig.selectedLanguage
            zoomTextPolishingEnabled = latestConfig.zoomTextPolishingEnabled
            isTextFormattingEnabled = latestConfig.isTextFormattingEnabled
            useSelectedTextContext = latestConfig.useSelectedTextContext
            selectedAIProvider = latestConfig.selectedAIProvider
            selectedAIModel = latestConfig.selectedAIModel
            targetTranslationLanguage = latestConfig.targetTranslationLanguage
            outputMode = latestConfig.outputMode
            autoSendKey = latestConfig.autoSendKey
            customCommandSourceKind = latestConfig.customCommand?.sourceKind ?? .appleShortcut
            customCommand = latestConfig.customCommand?.command ?? ""
            customScriptFilePath = latestConfig.customCommand?.scriptFilePath ?? ""
            customScriptArguments = latestConfig.customCommand?.scriptArguments ?? ""
            appleShortcutName = latestConfig.customCommand?.appleShortcutName ?? ""
            appleShortcutOutputHandling = latestConfig.customCommand?.appleShortcutOutputHandling ?? .ignore
            commandTimeLimits = latestConfig.customCommand?.timeLimits ?? .init()
            scriptParameterSchema = latestConfig.customCommand?.parameterSchema
            actionLibrary = latestConfig.actionLibrary
            isDefault = latestConfig.isDefault
            isTranscriptionFormattingExpanded = false
            sourceConfig = latestConfig
            originalIdentity = workflowIdentity
        }
        otherNames = Set(modeManager.configurations.filter { $0.id != id }.map(\.name))
    }

    static func uniqueModeName(base: String, existing: Set<String>) -> String {
        guard existing.contains(base) else { return base }
        var index = 2
        while existing.contains("\(base) \(index)") {
            index += 1
        }
        return "\(base) \(index)"
    }

    var canSave: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    mutating func applyAddModeDefaults(snapshot: ModeFormWarmupSnapshot) {
        let connectedProviders = snapshot.connectedAIProviders
        let preferredProviders =
            (workflowKind.requiresGeneralLLM || usesScriptParameters || usesActionLibrary)
            ? connectedProviders.filter { $0 != .voiceInkRefine }
            : connectedProviders
        let candidatePool = preferredProviders.isEmpty ? connectedProviders : preferredProviders

        let inheritedProvider = selectedAIProvider.flatMap(AIProvider.init(rawValue:))
        let provider =
            inheritedProvider.flatMap { provider in
                candidatePool.contains(provider) ? provider : nil
            } ?? candidatePool.first

        selectedAIProvider = provider?.rawValue
        guard let provider, provider != .localCLI else {
            selectedAIModel = nil
            return
        }

        if provider == .voiceInkRefine {
            selectedAIModel = provider.defaultModel
            return
        }

        let availableModels = snapshot.availableModels(for: provider)
        if let selectedAIModel,
            !selectedAIModel.isEmpty,
            (provider.supportsCustomModelID || availableModels.isEmpty || availableModels.contains(selectedAIModel))
        {
            return
        }

        selectedAIModel = snapshot.selectedModel(for: provider)
    }

    mutating func inheritUsableTranscriptionModelSelection(from snapshot: ModeFormWarmupSnapshot) {
        if let selectedTranscriptionModelName,
            snapshot.hasUsableTranscriptionModel(named: selectedTranscriptionModelName)
        {
            return
        }

        let fallback = snapshot.usableTranscriptionModels.first
        selectedTranscriptionModelName = fallback?.selectionKey
        if let fallback {
            isRealtimeTranscriptionEnabled = TranscriptionRealtimeSupport.isAvailable(for: fallback)
        }
    }

    mutating func ensurePromptSelection(firstPromptId: UUID?) {
        guard selectedAIProvider != AIProvider.voiceInkRefine.rawValue else {
            return
        }

        if isAIEnhancementEnabled && selectedPromptId == nil {
            selectedPromptId = firstPromptId
        }
    }

    mutating func useCompatibleLanguage(for model: any TranscriptionModel) {
        selectedLanguage = TranscriptionLanguageSupport.validLanguageOrFallback(
            selectedLanguage ?? "en",
            for: model,
            realtimeEnabled: isRealtimeTranscriptionEnabled
        )
    }

    mutating func applyOutputInvariants() {
        if usesScriptParameters || usesActionLibrary { isAIEnhancementEnabled = true }
        if outputMode != .paste {
            autoSendKey = .none
        }

        if outputMode == .respond || outputMode == .voiceCommand {
            isDefault = false
        }

        if outputMode != .paste || !isAIEnhancementEnabled {
            targetTranslationLanguage = nil
        }
    }

    func applyIdentity(to config: inout ModeConfig) {
        config.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        config.icon = icon
        config.followsWorkflowName = customName == nil
        config.followsWorkflowIcon = customIcon == nil
    }

    func makeConfig(mode: ConfigurationMode) -> ModeConfig {
        let savedAutoSendKey: FinishAndSendKey = outputMode == .paste ? autoSendKey : .none
        let savedIsDefault = (outputMode == .respond || outputMode == .voiceCommand) ? false : isDefault
        let savedCustomCommand = makeCustomCommand()
        let savedTargetLanguage: String? =
            (outputMode == .paste && isAIEnhancementEnabled)
            ? targetTranslationLanguage?.trimmingCharacters(in: .whitespacesAndNewlines)
            : nil

        switch mode {
        case .add, .addFromBlueprint:
            var config = ModeConfig(
                id: id,
                name: name.trimmingCharacters(in: .whitespacesAndNewlines),
                icon: icon,
                appConfigs: appConfigs.isEmpty ? nil : appConfigs,
                urlConfigs: websiteConfigs.isEmpty ? nil : websiteConfigs,
                triggerGroups: triggerGroups.isEmpty ? nil : triggerGroups,
                triggerWords: triggerWords,
                isAIEnhancementEnabled: isAIEnhancementEnabled,
                selectedPrompt: selectedPromptId?.uuidString,
                selectedTranscriptionModelName: selectedTranscriptionModelName,
                isRealtimeTranscriptionEnabled: isRealtimeTranscriptionEnabled,
                selectedLanguage: selectedLanguage,
                zoomTextPolishingEnabled: zoomTextPolishingEnabled,
                useSelectedTextContext: useSelectedTextContext,
                isTextFormattingEnabled: isTextFormattingEnabled,
                selectedAIProvider: selectedAIProvider,
                selectedAIModel: selectedAIModel,
                targetTranslationLanguage: savedTargetLanguage?.isEmpty == true ? nil : savedTargetLanguage,
                outputMode: outputMode,
                autoSendKey: savedAutoSendKey,
                customCommand: savedCustomCommand,
                isDefault: savedIsDefault
            )
            applyIdentity(to: &config)
            config.actionLibrary = actionLibrary
            return config

        case .edit(let config):
            var updatedConfig = sourceConfig ?? config
            applyIdentity(to: &updatedConfig)
            updatedConfig.actionLibrary = actionLibrary
            updatedConfig.appConfigs = appConfigs.isEmpty ? nil : appConfigs
            updatedConfig.urlConfigs = websiteConfigs.isEmpty ? nil : websiteConfigs
            updatedConfig.triggerGroups = triggerGroups.isEmpty ? nil : triggerGroups
            updatedConfig.triggerWords = ModeConfig.normalizedTriggerWords(triggerWords)
            updatedConfig.isAIEnhancementEnabled = isAIEnhancementEnabled
            updatedConfig.selectedPrompt = selectedPromptId?.uuidString
            updatedConfig.selectedTranscriptionModelName = selectedTranscriptionModelName
            updatedConfig.isRealtimeTranscriptionEnabled = isRealtimeTranscriptionEnabled
            updatedConfig.selectedLanguage = selectedLanguage
            updatedConfig.zoomTextPolishingEnabled = zoomTextPolishingEnabled
            updatedConfig.isTextFormattingEnabled = isTextFormattingEnabled
            updatedConfig.useSelectedTextContext = useSelectedTextContext
            updatedConfig.selectedAIProvider = selectedAIProvider
            updatedConfig.selectedAIModel = selectedAIModel
            updatedConfig.targetTranslationLanguage = savedTargetLanguage?.isEmpty == true ? nil : savedTargetLanguage
            updatedConfig.outputMode = outputMode
            updatedConfig.autoSendKey = savedAutoSendKey
            updatedConfig.customCommand = savedCustomCommand
            updatedConfig.isDefault = savedIsDefault
            return updatedConfig
        }
    }

    func makeCustomCommand() -> ModeCustomCommand? {
        let trimmedPath = customScriptFilePath.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedArgs = customScriptArguments.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedShortcut = appleShortcutName.trimmingCharacters(in: .whitespacesAndNewlines)
        let command = ModeCustomCommand(
            sourceKind: customCommandSourceKind,
            command: customCommand,
            scriptFilePath: trimmedPath.isEmpty ? nil : trimmedPath,
            scriptArguments: trimmedArgs.isEmpty ? nil : trimmedArgs,
            appleShortcutName: trimmedShortcut.isEmpty ? nil : trimmedShortcut,
            appleShortcutOutputHandling: appleShortcutOutputHandling,
            parameterSchema: scriptParameterSchema,
            timeLimits: commandTimeLimits
        )
        return command.isConfigured ? command : nil
    }
}
