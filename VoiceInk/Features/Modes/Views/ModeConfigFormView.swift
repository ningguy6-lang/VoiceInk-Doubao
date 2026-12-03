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
    @State private var isContextAwarenessExpanded = false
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

            TextField("Mode name", text: $draft.name)
                .textFieldStyle(.plain)
                .font(.system(size: 16, weight: .semibold))
                .focused($isNameFieldFocused)

            Spacer()

            AppIconButton(
                systemName: "xmark",
                help: "Close",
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
                modeId: draft.id,
                cleanURL: modeManager.cleanURL
            )
            transcriptionSection
            workflowSection
            outputOptionsSection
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
        Section("Transcription") {
            if warmupSnapshot.usableTranscriptionModels.isEmpty {
                Text(
                    "No transcription models available. Please connect to a cloud service or download a local model in the AI Models tab."
                )
                .foregroundColor(.secondary)
            } else {
                let availableModels = warmupSnapshot.usableTranscriptionModels
                let openRouterModels = availableModels.filter { $0.provider == .openRouter }

                LabeledContent("Model") {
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
                                ?? String(localized: "Unavailable")
                        )
                        .lineLimit(1)
                    }
                    .menuStyle(.borderlessButton)
                }
                .onChange(of: draft.selectedTranscriptionModelName) { _, newModelName in
                    if let modelName = newModelName,
                        let model = warmupSnapshot.transcriptionModel(named: modelName)
                    {
                        if model.name == DoubaoProvider.seedASRResourceID {
                            draft.isRealtimeTranscriptionEnabled = DoubaoRecognitionRoute.streaming.hasSavedKey
                        } else {
                            draft.isRealtimeTranscriptionEnabled = TranscriptionRealtimeSupport.isAvailable(for: model)
                        }
                        draft.useCompatibleLanguage(for: model)
                    }
                }

                realtimeToggle
            }

            languagePicker

            zoomTextPolishingRow

            ExpandableSettingsRow(
                title: "Transcription Formatting",
                isExpanded: $draft.isTranscriptionFormattingExpanded
            ) {
                Toggle(isOn: $draft.isTextFormattingEnabled) {
                    HStack(spacing: 4) {
                        Text("Paragraph breaks")
                        InfoTip("Apply intelligent text formatting to break large block of text into paragraphs.")
                    }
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
            Toggle("Real-time", isOn: $draft.isRealtimeTranscriptionEnabled)
                .disabled(TranscriptionRealtimeSupport.isRequired(for: model))
                .onAppear {
                    if TranscriptionRealtimeSupport.isRequired(for: model) {
                        draft.isRealtimeTranscriptionEnabled = true
                    }
                }
                .onChange(of: draft.isRealtimeTranscriptionEnabled) { _, _ in
                    draft.useCompatibleLanguage(for: model)
                }

            if model.name == DoubaoProvider.seedASRResourceID
                && draft.isRealtimeTranscriptionEnabled
                && !DoubaoRecognitionRoute.streaming.hasSavedKey
            {
                Text(
                    DoubaoStreamingProvider.isKnownUnauthorizedForCurrentConfig()
                        ? "当前豆包共用密钥暂无流式权限，录音时会自动直连高速文件识别；如需实时流式，请在「AI 模型 → Doubao」单独配置流式密钥。"
                        : "未单独设置流式密钥时会尝试共用文件密钥；若无流式权限将自动切回文件识别。"
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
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
                Text("Language")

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

    // MARK: - Unified Workflow & AI Processing Section

    private var workflowSection: some View {
        Section("工作流与 AI 处理") {
            workflowSelectorGrid

            switch currentWorkflow {
            case .dictation:
                workflowInfoBanner(
                    icon: "bolt.fill",
                    tint: .secondary,
                    text: "录音结束后直接将识别文字粘贴到当前光标位置，不经过大模型，响应最快。"
                )

            case .aiRewrite:
                aiRewritePresetRow
                aiModelConfigurationRows(allowVoiceInkRefine: true, collapsePromptAndContext: false)

            case .aiTranslate:
                translationLanguageRow
                aiModelConfigurationRows(allowVoiceInkRefine: false, collapsePromptAndContext: true)

            case .aiRespond:
                workflowInfoBanner(
                    icon: "bubble.left.and.bubble.right.fill",
                    tint: ModeWorkflowKind.aiRespond.tintColor,
                    text: "识别完成后不自动粘贴，直接在悬浮窗展示 AI 回答，并支持连续语音追问。"
                )
                aiModelConfigurationRows(allowVoiceInkRefine: false, collapsePromptAndContext: false)

            case .voiceCommand:
                workflowInfoBanner(
                    icon: "checkmark.shield.fill",
                    tint: ModeWorkflowKind.voiceCommand.tintColor,
                    text: "AI 会把你的口语转成 macOS Shell / AppleScript，并先弹出带风险评估的确认窗口，你确认后才会本机执行。"
                )
                aiModelConfigurationRows(allowVoiceInkRefine: false, collapsePromptAndContext: true)

            case .customScript:
                Toggle("先经 AI 处理后再交给脚本", isOn: $draft.isAIEnhancementEnabled)
                    .onChange(of: draft.isAIEnhancementEnabled) { _, enabled in
                        if enabled {
                            ensureAIProviderAndPrompt(requiresGeneralLLM: false, preferredPromptId: nil)
                        }
                    }

                if draft.isAIEnhancementEnabled {
                    aiModelConfigurationRows(allowVoiceInkRefine: true, collapsePromptAndContext: true)
                }

                customCommandControls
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
            Text("常用处理模板")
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
        collapsePromptAndContext: Bool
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

            Picker("AI Provider", selection: providerBinding) {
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
                    if collapsePromptAndContext {
                        ExpandableSettingsRow(
                            title: currentWorkflow == .voiceCommand ? "指令提示词与上下文" : "提示词与上下文",
                            isExpanded: $isAdvancedAIExpanded
                        ) {
                            VStack(alignment: .leading, spacing: 10) {
                                promptPicker
                                templatePromptResetButtonIfNeeded
                                Divider().opacity(0.5)
                                contextToggles
                            }
                        }
                    } else {
                        promptPicker
                        templatePromptResetButtonIfNeeded
                        contextAwarenessRow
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
            LabeledContent("AI Model") {
                Text("Default")
                    .foregroundColor(.secondary)
            }
            .onAppear {
                draft.selectedAIModel = nil
            }
        } else if provider == .voiceInkRefine {
            LabeledContent("AI Model") {
                Text(VoiceInkRefineService.modelName)
                    .foregroundColor(.secondary)
            }
            .onAppear {
                applyVoiceInkRefineRules()
            }
        } else {
            let models = aiModelOptions(for: provider)
            if models.isEmpty {
                LabeledContent("AI Model") {
                    HStack(spacing: 8) {
                        Text(
                            provider == .openRouter || provider == .deepSeek
                                ? LocalizedStringKey("No models loaded") : LocalizedStringKey("No models available")
                        )
                        .foregroundColor(.secondary)
                        .italic()

                        if provider == .openRouter || provider == .deepSeek {
                            Button("Refresh Models") {
                                Task {
                                    if provider == .openRouter {
                                        await aiService.fetchOpenRouterModels()
                                    } else {
                                        await aiService.fetchDeepSeekModels()
                                    }
                                }
                            }
                            .help("Refresh models")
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
                        title: "AI Model",
                        provider: provider,
                        models: models,
                        savedCustomModelID: aiService.customModelID(for: provider),
                        draftModel: modelBinding
                    )
                } else {
                    Picker("AI Model", selection: modelBinding) {
                        ForEach(models, id: \.self) { model in
                            Text(model).tag(model)
                        }
                    }
                }

                if provider == .openRouter || provider == .deepSeek {
                    Button("Refresh Models") {
                        Task {
                            if provider == .openRouter {
                                await aiService.fetchOpenRouterModels()
                            } else {
                                await aiService.fetchDeepSeekModels()
                            }
                        }
                    }
                    .help("Refresh models")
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
            Text("Prompt")

            Spacer(minLength: 12)

            if warmupSnapshot.prompts.isEmpty {
                Text("No prompts available")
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
                .help("Edit prompt")
            }

            AddIconButton(helpText: "Add prompt") {
                openPromptEditor(.add)
            }
        }
    }

    private var contextAwarenessRow: some View {
        ExpandableSettingsRow(
            title: "Context Awareness",
            isExpanded: $isContextAwarenessExpanded
        ) {
            VStack(alignment: .leading, spacing: 10) {
                contextToggles
            }
        }
    }

    private var contextToggles: some View {
        Group {
            Toggle(isOn: $draft.useSelectedTextContext) {
                HStack(spacing: 4) {
                    Text("Selected Text")
                    InfoTip("Use selected text from the active app as context for this mode.")
                }
            }

            Toggle(isOn: $draft.useClipboardContext) {
                HStack(spacing: 4) {
                    Text("Clipboard")
                    InfoTip("Use clipboard text as context for this mode.")
                }
            }

            Toggle(isOn: $draft.useScreenCapture) {
                HStack(spacing: 4) {
                    Text("Screen")
                    InfoTip("Use text recognized from the active window as context for this mode.")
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

    // MARK: - Output & Default Settings Section

    private var outputOptionsSection: some View {
        Section("输出与默认设置") {
            if draft.outputMode != .respond && draft.outputMode != .voiceCommand {
                Toggle(isOn: $draft.isDefault) {
                    HStack(spacing: 6) {
                        Text("Set as default")
                        InfoTip("Default mode is used when no specific app or website matches are found.")
                    }
                }
            } else {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "command")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .padding(.top, 2)
                    Text("可在顶部「触发条件」为此模式绑定专属快捷键或语音触发词，随时一键呼出而不影响默认听写模式。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if draft.outputMode == .paste {
                Picker(selection: $draft.autoSendKey) {
                    ForEach(FinishAndSendKey.allCases, id: \.self) { key in
                        Text(key.displayName).tag(key)
                    }
                } label: {
                    HStack(spacing: 6) {
                        Text("Auto Send")
                        InfoTip(
                            "Automatically presses a key combination after pasting text. Useful for chat applications or forms that use different send shortcuts."
                        )
                    }
                }
            }
        }
    }

    private var customCommandControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text("Shell 脚本")
                InfoTip(
                    LocalizedStringKey(
                        "Runs locally with your user permissions. The final transcript is sent on stdin and exposed as VOICEINK_TRANSCRIPT."
                    ))
                Spacer()
                Menu {
                    ForEach(CustomCommandTemplate.allCases) { template in
                        Button(template.displayName) {
                            draft.customCommand = template.command
                        }
                    }
                } label: {
                    Label("Template", systemImage: "doc.on.doc")
                }
                .menuStyle(.button)
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            PlainCodeTextEditor(text: $draft.customCommand, fontSize: 12)
                .frame(minHeight: 100, maxHeight: 150)
                .background(AppTheme.Surface.control)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(AppTheme.Border.control.opacity(0.45), lineWidth: 1)
                )

            Text("脚本通过 stdin 和环境变量 $VOICEINK_TRANSCRIPT 接收最终文本，在本地直接执行。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var footer: some View {
        HStack {
            if case .edit = mode {
                AppActionButton("Delete", kind: .destructive) {
                    if isDeletingDefaultMode {
                        isShowingDefaultModeDeleteAlert = true
                    } else {
                        isShowingDeleteConfirmation = true
                    }
                }
            } else {
                AppActionButton("Cancel") { onDismiss() }
                    .keyboardShortcut(.escape, modifiers: [])
            }

            Spacer()

            AppActionButton("Save Changes", kind: .primary, minWidth: 100) {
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
