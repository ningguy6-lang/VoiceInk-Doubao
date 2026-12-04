import SwiftUI

struct ModeConfigFormView: View {
    let mode: ConfigurationMode
    let modeManager: ModeManager
    @Binding var draft: ModeConfigDraft
    @Binding var validationErrors: [ModeValidationError]
    @Binding var showValidationAlert: Bool
    let onDismiss: () -> Void
    let onSave: () -> Void
    let onDelete: () -> ModeRemovalResult
    let openPromptEditor: (PromptEditorView.Mode) -> Void

    @EnvironmentObject private var enhancementService: AIEnhancementService
    @EnvironmentObject private var aiService: AIService
    @EnvironmentObject private var modeWarmupStore: ModeFormWarmupStore
    @FocusState private var isNameFieldFocused: Bool

    @State private var isShowingIconPicker = false
    @State private var isShowingDeleteConfirmation = false
    @State private var isShowingDefaultModeDeleteAlert = false
    @State private var isAdvancedAIExpanded = false

    private var isDeletingDefaultMode: Bool {
        modeManager.getConfiguration(with: draft.id)?.isDefault == true
    }

    private var effectiveModelName: String? {
        draft.selectedTranscriptionModelName
    }

    private var warmupSnapshot: ModeFormWarmupSnapshot {
        modeWarmupStore.snapshot
    }

    private var selectedTranscriptionModel: (any TranscriptionModel)? {
        warmupSnapshot.transcriptionModel(named: effectiveModelName)
    }

    private var selectedPrompt: CustomPrompt? {
        guard let selectedPromptId = draft.selectedPromptId else { return nil }
        return warmupSnapshot.prompts.first { $0.id == selectedPromptId }
    }

    private var currentWorkflow: ModeWorkflowKind {
        draft.workflowKind
    }

    private var allAIProviderOptions: [AIProvider] {
        warmupSnapshot.connectedAIProviders
    }

    private var generalLLMProviderOptions: [AIProvider] {
        warmupSnapshot.connectedAIProviders.filter { $0 != .voiceInkRefine }
    }

    private var availableAIProvidersForCurrentWorkflow: [AIProvider] {
        currentWorkflow.requiresGeneralLLM ? generalLLMProviderOptions : allAIProviderOptions
    }

    private var configuredSelectedAIProvider: AIProvider? {
        let options = availableAIProvidersForCurrentWorkflow
        let selectedProvider: AIProvider?
        if let providerName = draft.selectedAIProvider {
            selectedProvider = AIProvider(rawValue: providerName)
        } else {
            selectedProvider = options.first
        }

        guard let selectedProvider,
            selectedProvider.supportsEnhancement,
            options.contains(selectedProvider)
        else { return nil }

        return selectedProvider
    }

    var body: some View {
        QuickPanelScaffold {
            formContent
        } header: {
            header
        } footer: {
            footer
        }
        .onAppear {
            applyVoiceInkRefineRulesIfNeeded()
            draft.applyOutputInvariants()
            if case .add = mode {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                    isNameFieldFocused = true
                }
            }
        }
        .onChange(of: draft.isAIEnhancementEnabled) { _, _ in
            draft.applyOutputInvariants()
        }
        .onChange(of: draft.outputMode) { _, _ in
            draft.applyOutputInvariants()
        }
        .onChange(of: draft.selectedAIProvider) { _, _ in
            applyVoiceInkRefineRulesIfNeeded()
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Button {
                isShowingIconPicker.toggle()
            } label: {
                ModeIconView(icon: draft.icon, size: draft.icon.kind == .emoji ? 22 : 18)
                    .frame(width: 36, height: 36)
                    .background(
                        AppCardBackground(isSelected: false, cornerRadius: 18)
                    )
            }
            .buttonStyle(.plain)
            .popover(isPresented: $isShowingIconPicker, arrowEdge: .bottom) {
                ModeIconPickerView(
                    selectedIcon: $draft.icon,
                    isPresented: $isShowingIconPicker
                )
            }

            TextField("模式名称", text: $draft.name)
                .textFieldStyle(.plain)
                .font(.system(size: 16, weight: .semibold))
                .focused($isNameFieldFocused)

            Spacer()

            AppIconButton(
                systemName: "xmark",
                help: "关闭",
                size: 28,
                iconSize: 14,
                cornerRadius: AppTheme.Radius.control,
                action: onDismiss
            )
        }
        .padding(.horizontal, 20)
        .frame(height: QuickPanelMetrics.headerHeight)
    }

    private var formContent: some View {
        Form {
            ModeTriggerSection(
                appConfigs: $draft.appConfigs,
                websiteConfigs: $draft.websiteConfigs,
                triggerGroups: $draft.triggerGroups,
                triggerWords: $draft.triggerWords,
                isDefault: $draft.isDefault,
                allowsDefaultMode: draft.outputMode != .respond && draft.outputMode != .voiceCommand,
                modeId: draft.id,
                cleanURL: modeManager.cleanURL
            )
            transcriptionSection
            workflowSection
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .contentMargins(.top, 68, for: .scrollContent)
        .contentMargins(.bottom, 58, for: .scrollContent)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .confirmationDialog(
            "Delete Mode?",
            isPresented: $isShowingDeleteConfirmation,
            titleVisibility: .visible
        ) {
            if case .edit = mode {
                Button("Delete", role: .destructive) {
                    if case .blockedDefault = onDelete() {
                        isShowingDefaultModeDeleteAlert = true
                    }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(
                String(
                    format: String(localized: "Are you sure you want to delete '%@'? This action cannot be undone."),
                    modeManager.getConfiguration(with: draft.id)?.name ?? draft.name))
        }
        .alert(
            "Default Mode Can’t Be Deleted",
            isPresented: $isShowingDefaultModeDeleteAlert,
            actions: {
                Button("OK", role: .cancel) {}
            },
            message: {
                Text(
                    String(
                        format: String(
                            localized: "'%@' is the default mode. Set another mode as default before deleting it."
                        ),
                        draft.name
                    )
                )
            }
        )
        .modeValidationAlert(errors: validationErrors, isPresented: $showValidationAlert)
    }

    // MARK: - Transcription Section

    private var transcriptionSection: some View {
        Section("语音识别") {
            if warmupSnapshot.usableTranscriptionModels.isEmpty {
                Text("暂无可用语音识别模型，请先在「AI 模型」中配置云端密钥或下载本地模型。")
                    .foregroundColor(.secondary)
            } else {
                let availableModels = warmupSnapshot.usableTranscriptionModels
                let openRouterModels = availableModels.filter { $0.provider == .openRouter }

                LabeledContent("识别模型") {
                    Menu {
                        ForEach(availableModels.filter { $0.provider != .openRouter }, id: \.selectionKey) { model in
                            transcriptionModelMenuItem(model)
                        }

                        if !openRouterModels.isEmpty {
                            Menu("OpenRouter") {
                                ForEach(openRouterModels, id: \.selectionKey) { model in
                                    transcriptionModelMenuItem(model)
                                }
                            }
                        }
                    } label: {
                        Text(
                            selectedTranscriptionModel
                                .flatMap { model in availableModels.first { $0.selectionKey == model.selectionKey } }
                                .map(\.displayName)
                                ?? "未配置"
                        )
                        .lineLimit(1)
                    }
                    .menuStyle(.borderlessButton)
                }
                .onChange(of: draft.selectedTranscriptionModelName) { _, newModelName in
                    if let modelName = newModelName,
                        let model = warmupSnapshot.transcriptionModel(named: modelName)
                    {
                        draft.isRealtimeTranscriptionEnabled = TranscriptionRealtimeSupport.isAvailable(for: model)
                        draft.useCompatibleLanguage(for: model)
                    }
                }

                realtimeToggle
            }

            languagePicker

            zoomTextPolishingRow

            Toggle(isOn: $draft.isTextFormattingEnabled) {
                HStack(spacing: 4) {
                    Text("自动分段")
                    InfoTip("自动将较长的识别文本拆分为自然段落。")
                }
            }
        }
    }

    @ViewBuilder
    private func transcriptionModelMenuItem(_ model: any TranscriptionModel) -> some View {
        Button {
            draft.selectedTranscriptionModelName = model.selectionKey
        } label: {
            if selectedTranscriptionModel?.selectionKey == model.selectionKey {
                Label(model.displayName, systemImage: "checkmark")
            } else {
                Text(model.displayName)
            }
        }
    }

    @ViewBuilder
    private var zoomTextPolishingRow: some View {
        if let model = selectedTranscriptionModel,
            ["zoom-scribe-en", "zoom-scribe-en-pro"].contains(model.name)
        {
            let isEnglish = effectiveLanguage(for: model) == "en"
            let polishingBinding = Binding<Bool>(
                get: { draft.zoomTextPolishingEnabled && isEnglish },
                set: { draft.zoomTextPolishingEnabled = $0 }
            )

            Toggle("Zoom Polishing", isOn: polishingBinding)
                .toggleStyle(.switch)
                .disabled(!isEnglish)

            Text("Zoom's built-in polishing for Zoom Scribe transcripts, provided by Zoom AI Services. Add-on feature: Zoom may charge extra. See zoom.ai for details. English only.")
                .font(.caption)
                .foregroundStyle(.secondary)

            if !isEnglish {
                Text("Requires English. Set Language to English to use Zoom Polishing.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private var realtimeToggle: some View {
        if let model = selectedTranscriptionModel,
            TranscriptionRealtimeSupport.isAvailable(for: model)
        {
            Toggle("实时流式", isOn: $draft.isRealtimeTranscriptionEnabled)
                .disabled(TranscriptionRealtimeSupport.isRequired(for: model))
                .onAppear {
                    if TranscriptionRealtimeSupport.isRequired(for: model) {
                        draft.isRealtimeTranscriptionEnabled = true
                    }
                }
                .onChange(of: draft.isRealtimeTranscriptionEnabled) { _, _ in
                    draft.useCompatibleLanguage(for: model)
                }
        }
    }

    @ViewBuilder
    private var languagePicker: some View {
        if let selectedModel = effectiveModelName,
            let modelInfo = warmupSnapshot.transcriptionModel(named: selectedModel),
            modelInfo.supportedLanguages.count > 1
        {
            let languageBinding = Binding<String?>(
                get: { effectiveLanguage(for: modelInfo) },
                set: { draft.selectedLanguage = $0 }
            )

            HStack(spacing: 8) {
                Text("识别语言")

                Spacer(minLength: 12)

                if modelInfo.provider == .nativeApple {
                    NativeAppleLanguageAssetControl(
                        localeIdentifier: effectiveLanguage(for: modelInfo),
                        isVisible: true,
                        startsDownloadAutomatically: true
                    )
                    .layoutPriority(1)
                    .frame(width: 28, height: 24)
                }

                Picker("", selection: languageBinding) {
                    ForEach(
                        availableLanguages(for: modelInfo).sorted(by: {
                            if $0.key == "auto" { return true }
                            if $1.key == "auto" { return false }
                            return $0.value < $1.value
                        }), id: \.key
                    ) { key, value in
                        Text(value).tag(key as String?)
                    }
                }
                .labelsHidden()
            }
            .onAppear {
                draft.selectedLanguage = effectiveLanguage(for: modelInfo)
            }
        } else if let selectedModel = effectiveModelName,
            let modelInfo = warmupSnapshot.transcriptionModel(named: selectedModel)
        {
            EmptyView()
                .onAppear {
                    draft.selectedLanguage = effectiveLanguage(for: modelInfo)
                }
        }
    }

    // MARK: - Unified Post-Processing & Output Section

    private var workflowSection: some View {
        Section("后处理与输出") {
            workflowSelectorGrid

            switch currentWorkflow {
            case .dictation:
                workflowInfoBanner(
                    icon: "bolt.fill",
                    tint: .secondary,
                    text: "识别结束后直接原样粘贴到光标位置，不经大模型，速度最快。"
                )
                autoSendPicker

            case .aiRewrite:
                aiRewritePresetRow
                aiModelConfigurationRows(allowVoiceInkRefine: true, advancedTitle: "自定义提示词与上下文")
                autoSendPicker

            case .aiTranslate:
                translationLanguageRow
                aiModelConfigurationRows(allowVoiceInkRefine: false, advancedTitle: "翻译提示词与上下文")
                autoSendPicker

            case .aiRespond:
                workflowInfoBanner(
                    icon: "bubble.left.and.bubble.right.fill",
                    tint: ModeWorkflowKind.aiRespond.tintColor,
                    text: "不自动粘贴，在悬浮窗展示 AI 回答，并支持继续按快捷键语音追问。"
                )
                aiModelConfigurationRows(allowVoiceInkRefine: false, advancedTitle: "问答提示词与上下文")

            case .voiceCommand:
                workflowInfoBanner(
                    icon: "checkmark.shield.fill",
                    tint: ModeWorkflowKind.voiceCommand.tintColor,
                    text: "AI 将口语转为 macOS Shell / AppleScript，弹出带风险评估的确认窗口后再执行。"
                )
                aiModelConfigurationRows(allowVoiceInkRefine: false, advancedTitle: "指令提示词与上下文")

            case .customScript:
                ModeScriptEditorSection(
                    sourceKind: $draft.customCommandSourceKind,
                    inlineCommand: $draft.customCommand,
                    scriptFilePath: $draft.customScriptFilePath,
                    scriptArguments: $draft.customScriptArguments,
                    appleShortcutName: $draft.appleShortcutName,
                    appleShortcutOutputHandling: $draft.appleShortcutOutputHandling
                )

                Toggle("执行前先经 AI 处理", isOn: $draft.isAIEnhancementEnabled)
                    .onChange(of: draft.isAIEnhancementEnabled) { _, enabled in
                        if enabled {
                            ensureAIProviderAndPrompt(requiresGeneralLLM: false, preferredPromptId: nil)
                        }
                    }

                if draft.isAIEnhancementEnabled {
                    aiModelConfigurationRows(allowVoiceInkRefine: true, advancedTitle: "预处理提示词与上下文")
                }
            }
        }
    }

    private var workflowSelectorGrid: some View {
        let columns = [
            GridItem(.flexible(), spacing: 8),
            GridItem(.flexible(), spacing: 8),
        ]

        return LazyVGrid(columns: columns, spacing: 8) {
            ForEach(ModeWorkflowKind.allCases) { kind in
                ModeWorkflowOptionCard(
                    kind: kind,
                    isSelected: currentWorkflow == kind
                ) {
                    withAnimation(.easeInOut(duration: 0.14)) {
                        selectWorkflow(kind)
                    }
                }
            }
        }
        .padding(.vertical, 2)
    }

    private func selectWorkflow(_ kind: ModeWorkflowKind) {
        switch kind {
        case .dictation:
            draft.outputMode = .paste
            draft.isAIEnhancementEnabled = false
            draft.targetTranslationLanguage = nil

        case .aiRewrite:
            draft.outputMode = .paste
            draft.isAIEnhancementEnabled = true
            draft.targetTranslationLanguage = nil
            let shouldResetPrompt =
                draft.selectedPromptId == nil
                || draft.selectedPromptId == PromptTemplates.translatePromptId
                || draft.selectedPromptId == PromptTemplates.voiceCommandPromptId
                || draft.selectedPromptId == PromptTemplates.assistantPromptId
            ensureAIProviderAndPrompt(
                requiresGeneralLLM: false,
                preferredPromptId: shouldResetPrompt ? PromptTemplates.defaultPromptId : nil
            )

        case .aiTranslate:
            draft.outputMode = .paste
            draft.isAIEnhancementEnabled = true
            if draft.targetTranslationLanguage?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false {
                draft.targetTranslationLanguage = TranslationTargetLanguage.english.rawValue
            }
            ensureAIProviderAndPrompt(
                requiresGeneralLLM: true,
                preferredPromptId: PromptTemplates.translatePromptId
            )

        case .aiRespond:
            draft.outputMode = .respond
            draft.isAIEnhancementEnabled = true
            draft.targetTranslationLanguage = nil
            let shouldResetPrompt =
                draft.selectedPromptId == nil
                || draft.selectedPromptId == PromptTemplates.defaultPromptId
                || draft.selectedPromptId == PromptTemplates.translatePromptId
                || draft.selectedPromptId == PromptTemplates.voiceCommandPromptId
            ensureAIProviderAndPrompt(
                requiresGeneralLLM: true,
                preferredPromptId: shouldResetPrompt ? PromptTemplates.assistantPromptId : nil
            )

        case .voiceCommand:
            draft.outputMode = .voiceCommand
            draft.isAIEnhancementEnabled = true
            draft.targetTranslationLanguage = nil
            ensureAIProviderAndPrompt(
                requiresGeneralLLM: true,
                preferredPromptId: PromptTemplates.voiceCommandPromptId
            )

        case .customScript:
            draft.outputMode = .customCommand
            draft.targetTranslationLanguage = nil
        }

        draft.applyOutputInvariants()
    }

    private func ensureAIProviderAndPrompt(requiresGeneralLLM: Bool, preferredPromptId: UUID?) {
        let validOptions = requiresGeneralLLM ? generalLLMProviderOptions : allAIProviderOptions
        let currentProvider = draft.selectedAIProvider.flatMap(AIProvider.init(rawValue:))

        if currentProvider == nil || !validOptions.contains(currentProvider!) {
            let nextProvider = validOptions.first
            draft.selectedAIProvider = nextProvider?.rawValue
            if let nextProvider {
                switch nextProvider {
                case .localCLI:
                    draft.selectedAIModel = nil
                case .voiceInkRefine:
                    draft.selectedAIModel = VoiceInkRefineService.modelName
                case .ollama:
                    draft.selectedAIModel = warmupSnapshot.selectedModel(for: nextProvider)
                    aiService.refreshOllamaAvailabilityInBackground()
                default:
                    draft.selectedAIModel = warmupSnapshot.selectedModel(for: nextProvider)
                }
            } else {
                draft.selectedAIModel = nil
            }
        } else if draft.selectedAIModel == nil, let currentProvider, currentProvider != .localCLI {
            draft.selectedAIModel = warmupSnapshot.selectedModel(for: currentProvider)
        }

        if configuredSelectedAIProvider != .voiceInkRefine {
            if let preferredPromptId {
                ensureAndSelectTemplatePrompt(id: preferredPromptId)
            } else if draft.selectedPromptId == nil {
                if let firstId = warmupSnapshot.firstPromptId {
                    draft.selectedPromptId = firstId
                } else {
                    ensureAndSelectTemplatePrompt(id: PromptTemplates.defaultPromptId)
                }
            }
        }
    }

    private func ensureAndSelectTemplatePrompt(id: UUID) {
        if let prompt = enhancementService.ensureTemplatePrompt(id: id) {
            modeWarmupStore.refreshSnapshot()
            draft.selectedPromptId = prompt.id
        }
    }

    private func workflowInfoBanner(icon: String, tint: Color, text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(tint)
                .padding(.top, 1)

            Text(text)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(tint.opacity(0.08))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(tint.opacity(0.22), lineWidth: 0.75)
        )
    }

    private var translationLanguageRow: some View {
        let selectionBinding = Binding<TranslationTargetLanguage>(
            get: {
                if let raw = draft.targetTranslationLanguage,
                    let parsed = TranslationTargetLanguage(rawValue: raw)
                {
                    return parsed
                }
                return .english
            },
            set: { newLanguage in
                draft.targetTranslationLanguage = newLanguage.rawValue
            }
        )

        return Picker("目标语言", selection: selectionBinding) {
            ForEach(TranslationTargetLanguage.allCases) { language in
                Text(language.displayName).tag(language)
            }
        }
    }

    private var aiRewritePresetRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("处理风格")
                .font(.caption)
                .foregroundStyle(.secondary)

            FlowLayout(spacing: 6) {
                ForEach(AIRewritePreset.allCases) { preset in
                    let isSelected = draft.selectedPromptId == preset.promptId
                    Button {
                        ensureAndSelectTemplatePrompt(id: preset.promptId)
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: preset.iconName)
                                .font(.system(size: 10, weight: .semibold))
                            Text(preset.title)
                                .font(.system(size: 11.5, weight: isSelected ? .semibold : .medium))
                        }
                        .foregroundStyle(isSelected ? AppTheme.Accent.primary : Color.primary)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(
                            Capsule()
                                .fill(isSelected ? AppTheme.Accent.fill : AppTheme.Surface.control)
                        )
                        .overlay(
                            Capsule()
                                .strokeBorder(
                                    isSelected ? AppTheme.Accent.border : AppTheme.Border.control.opacity(0.6),
                                    lineWidth: 0.75
                                )
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private func aiModelConfigurationRows(
        allowVoiceInkRefine: Bool,
        advancedTitle: LocalizedStringKey
    ) -> some View {
        let providerOptions = allowVoiceInkRefine ? allAIProviderOptions : generalLLMProviderOptions

        if providerOptions.isEmpty {
            missingAIProviderBanner(requiresGeneralLLM: !allowVoiceInkRefine)
        } else {
            let providerBinding = Binding<AIProvider>(
                get: {
                    configuredSelectedAIProvider ?? providerOptions.first ?? .gemini
                },
                set: { newValue in
                    draft.selectedAIProvider = newValue.rawValue
                    draft.selectedAIModel = nil
                }
            )

            Picker("AI 服务商", selection: providerBinding) {
                ForEach(providerOptions, id: \.self) { provider in
                    Text(provider.rawValue).tag(provider)
                }
            }
            .onChange(of: draft.selectedAIProvider) { _, newValue in
                if let provider = newValue.flatMap({ AIProvider(rawValue: $0) }) {
                    switch provider {
                    case .localCLI:
                        draft.selectedAIModel = nil
                    case .voiceInkRefine:
                        applyVoiceInkRefineRules()
                    case .ollama:
                        if draft.selectedAIModel == nil || draft.selectedAIModel?.isEmpty == true {
                            draft.selectedAIModel = warmupSnapshot.selectedModel(for: provider)
                        }
                        aiService.refreshOllamaAvailabilityInBackground()
                    default:
                        draft.selectedAIModel = warmupSnapshot.selectedModel(for: provider)
                    }

                    if provider != .voiceInkRefine, draft.selectedPromptId == nil {
                        draft.selectedPromptId = warmupSnapshot.firstPromptId
                    }
                }
            }

            if let provider = configuredSelectedAIProvider {
                aiModelPicker(for: provider)

                if provider != .voiceInkRefine {
                    ExpandableSettingsRow(
                        title: advancedTitle,
                        isExpanded: $isAdvancedAIExpanded
                    ) {
                        VStack(alignment: .leading, spacing: 10) {
                            promptPicker
                            templatePromptResetButtonIfNeeded
                            Divider().opacity(0.5)
                            contextToggles
                        }
                    }
                }
            }
        }
    }

    private func missingAIProviderBanner(requiresGeneralLLM: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(AppTheme.Status.warningStrong)
                    .padding(.top, 1)

                Text(
                    requiresGeneralLLM
                        ? "此工作流需要连接通用大语言模型（如 DeepSeek、OpenAI、Gemini、Ollama 或 Local CLI）。请先在「AI 模型」中配置至少一个模型密钥。"
                        : "尚未连接任何 AI 处理服务商。请先在「AI 模型」中配置 API 密钥或本地 Ollama。"
                )
                .font(.caption)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
            }

            Button {
                onDismiss()
                ModeSetupNavigator.openModelsSettings()
            } label: {
                Label("前往配置 AI 模型", systemImage: "arrow.up.right.square")
                    .font(.caption.weight(.medium))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(AppTheme.Status.warningStrong.opacity(0.10))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(AppTheme.Status.warningStrong.opacity(0.32), lineWidth: 0.75)
        )
    }

    @ViewBuilder
    private var templatePromptResetButtonIfNeeded: some View {
        switch currentWorkflow {
        case .voiceCommand where draft.selectedPromptId != PromptTemplates.voiceCommandPromptId:
            Button("恢复内置「Voice Command」指令提示词") {
                ensureAndSelectTemplatePrompt(id: PromptTemplates.voiceCommandPromptId)
            }
            .controlSize(.small)

        case .aiTranslate where draft.selectedPromptId != PromptTemplates.translatePromptId:
            Button("恢复内置「Translate」翻译提示词") {
                ensureAndSelectTemplatePrompt(id: PromptTemplates.translatePromptId)
            }
            .controlSize(.small)

        case .aiRespond where draft.selectedPromptId != PromptTemplates.assistantPromptId:
            Button("切换为内置「Assistant」问答提示词") {
                ensureAndSelectTemplatePrompt(id: PromptTemplates.assistantPromptId)
            }
            .controlSize(.small)

        default:
            EmptyView()
        }
    }

    @ViewBuilder
    private func aiModelPicker(for provider: AIProvider) -> some View {
        if provider == .localCLI {
            LabeledContent("AI 模型") {
                Text("默认")
                    .foregroundColor(.secondary)
            }
            .onAppear {
                draft.selectedAIModel = nil
            }
        } else if provider == .voiceInkRefine {
            LabeledContent("AI 模型") {
                Text(VoiceInkRefineService.modelName)
                    .foregroundColor(.secondary)
            }
            .onAppear {
                applyVoiceInkRefineRules()
            }
        } else {
            let models = aiModelOptions(for: provider)
            if models.isEmpty {
                LabeledContent("AI 模型") {
                    HStack(spacing: 8) {
                        Text(provider == .openRouter || provider == .deepSeek ? "未加载模型列表" : "无可用模型")
                            .foregroundColor(.secondary)
                            .italic()

                        if provider == .openRouter || provider == .deepSeek {
                            Button("刷新模型") {
                                Task {
                                    if provider == .openRouter {
                                        await aiService.fetchOpenRouterModels()
                                    } else {
                                        await aiService.fetchDeepSeekModels()
                                    }
                                }
                            }
                            .help("刷新模型列表")
                        }
                    }
                }
            } else {
                let modelBinding = Binding<String>(
                    get: {
                        if let model = draft.selectedAIModel, !model.isEmpty { return model }
                        return warmupSnapshot.selectedModel(for: provider)
                    },
                    set: { newModelValue in
                        draft.selectedAIModel = newModelValue
                    }
                )

                if provider.supportsCustomModelID {
                    EnhancementModelPicker(
                        title: "AI 模型",
                        provider: provider,
                        models: models,
                        savedCustomModelID: aiService.customModelID(for: provider),
                        draftModel: modelBinding
                    )
                } else {
                    Picker("AI 模型", selection: modelBinding) {
                        ForEach(models, id: \.self) { model in
                            Text(model).tag(model)
                        }
                    }
                }

                if provider == .openRouter || provider == .deepSeek {
                    Button("刷新模型") {
                        Task {
                            if provider == .openRouter {
                                await aiService.fetchOpenRouterModels()
                            } else {
                                await aiService.fetchDeepSeekModels()
                            }
                        }
                    }
                    .help("刷新模型列表")
                }
            }
        }
    }

    private func aiModelOptions(for provider: AIProvider) -> [String] {
        var models = warmupSnapshot.availableModels(for: provider)

        if let selectedModel = draft.selectedAIModel,
            !selectedModel.isEmpty,
            !models.contains(selectedModel),
            !provider.supportsCustomModelID
        {
            models.insert(selectedModel, at: 0)
        }

        return models
    }

    private var promptPicker: some View {
        HStack(spacing: 8) {
            Text("提示词")

            Spacer(minLength: 12)

            if warmupSnapshot.prompts.isEmpty {
                Text("暂无提示词")
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            } else {
                Picker("", selection: $draft.selectedPromptId) {
                    ForEach(warmupSnapshot.prompts) { prompt in
                        Text(prompt.title)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .tag(prompt.id as UUID?)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
            }

            if let selectedPrompt {
                Button {
                    openPromptEditor(.edit(selectedPrompt))
                } label: {
                    Image(systemName: "pencil.circle.fill")
                        .font(.system(size: 18))
                        .symbolRenderingMode(.hierarchical)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("编辑提示词")
            }

            AddIconButton(helpText: "新建提示词") {
                openPromptEditor(.add)
            }
        }
    }

    private var contextToggles: some View {
        Group {
            Toggle(isOn: $draft.useSelectedTextContext) {
                HStack(spacing: 4) {
                    Text("读取选中文字")
                    InfoTip("将当前应用中选中的文本作为 AI 上下文。")
                }
            }

            Toggle(isOn: $draft.useClipboardContext) {
                HStack(spacing: 4) {
                    Text("读取剪贴板")
                    InfoTip("将剪贴板内容作为 AI 上下文。")
                }
            }

            Toggle(isOn: $draft.useScreenCapture) {
                HStack(spacing: 4) {
                    Text("读取屏幕文字")
                    InfoTip("通过 OCR 识别当前窗口文字作为 AI 上下文。")
                }
            }
        }
    }

    private func applyVoiceInkRefineRulesIfNeeded() {
        guard configuredSelectedAIProvider == .voiceInkRefine else { return }
        applyVoiceInkRefineRules()
    }

    private func applyVoiceInkRefineRules() {
        draft.selectedAIModel = VoiceInkRefineService.modelName
        draft.applyOutputInvariants()
    }

    private var autoSendPicker: some View {
        Picker(selection: $draft.autoSendKey) {
            ForEach(FinishAndSendKey.allCases, id: \.self) { key in
                Text(key.displayName).tag(key)
            }
        } label: {
            HStack(spacing: 6) {
                Text("粘贴后自动发送")
                InfoTip("粘贴文本后自动按下指定按键（如回车），适合聊天框或命令行场景。")
            }
        }
    }

    private var footer: some View {
        HStack {
            if case .edit = mode {
                AppActionButton("删除", kind: .destructive) {
                    if isDeletingDefaultMode {
                        isShowingDefaultModeDeleteAlert = true
                    } else {
                        isShowingDeleteConfirmation = true
                    }
                }
            } else {
                AppActionButton("取消") { onDismiss() }
                    .keyboardShortcut(.escape, modifiers: [])
            }

            Spacer()

            AppActionButton("保存", kind: .primary, minWidth: 100) {
                onSave()
            }
            .disabled(!draft.canSave)
            .keyboardShortcut(.return, modifiers: .command)
        }
        .padding(.horizontal, 20)
        .frame(height: QuickPanelMetrics.footerHeight)
    }

    private func availableLanguages(for model: any TranscriptionModel) -> [String: String] {
        TranscriptionLanguageSupport.languages(for: model, realtimeEnabled: draft.isRealtimeTranscriptionEnabled)
    }

    private func effectiveLanguage(for model: any TranscriptionModel) -> String {
        TranscriptionLanguageSupport.validLanguageOrFallback(
            draft.selectedLanguage ?? UserDefaults.standard.string(forKey: "SelectedLanguage"),
            for: model,
            realtimeEnabled: draft.isRealtimeTranscriptionEnabled
        )
    }
}

private struct ModeWorkflowOptionCard: View {
    let kind: ModeWorkflowKind
    let isSelected: Bool
    let action: () -> Void

    @State private var isHovering = false

    private var activeTint: Color {
        kind == .dictation ? AppTheme.Accent.primary : kind.tintColor
    }

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 7) {
                    Image(systemName: kind.iconName)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(isSelected ? activeTint : Color.primary.opacity(0.8))
                        .frame(width: 24, height: 24)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(isSelected ? activeTint.opacity(0.16) : AppTheme.Surface.subtle)
                        )

                    Text(kind.title)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    Spacer(minLength: 2)

                    if isSelected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 13))
                            .foregroundStyle(activeTint)
                    }
                }

                Text(kind.subtitle)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(10)
            .frame(maxWidth: .infinity, minHeight: 68, alignment: .topLeading)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(
                        isSelected
                            ? activeTint.opacity(0.09)
                            : (isHovering ? AppTheme.Surface.controlActive : AppTheme.Surface.control)
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(
                        isSelected ? activeTint.opacity(0.55) : AppTheme.Border.control.opacity(0.45),
                        lineWidth: isSelected ? 1.25 : 0.75
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            isHovering = hovering
        }
    }
}
