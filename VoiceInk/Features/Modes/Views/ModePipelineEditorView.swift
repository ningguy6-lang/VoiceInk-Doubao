// SPDX-License-Identifier: GPL-3.0-or-later
// Added for this modified fork of Beingpax/VoiceInk on 2026-12-04.
// Licensed under the GNU General Public License v3.0 (see LICENSE).

import SwiftUI

struct ModePipelineEditorView: View {
    let mode: ConfigurationMode
    let modeManager: ModeManager
    let onCreated: (ModeConfig) -> Void
    let onCancelCreation: () -> Void
    let onDuplicate: (UUID) -> Void
    let onDelete: (UUID) -> ModeRemovalResult

    @EnvironmentObject private var enhancementService: AIEnhancementService
    @EnvironmentObject private var aiService: AIService
    @EnvironmentObject private var transcriptionModelManager: TranscriptionModelManager
    @EnvironmentObject private var modeWarmupStore: ModeFormWarmupStore
    @EnvironmentObject private var recordingShortcutManager: RecordingShortcutManager

    @State private var draft: ModeConfigDraft
    @State private var hasPrepared = false
    @State private var autoSaveTask: Task<Void, Never>?
    @State private var didCreateNewMode = false
    @State private var savedPulse = false

    @State private var isShowingIconPicker = false
    @State private var isShowingTriggerPicker = false
    @State private var triggerSearchText = ""
    @State private var isAdvancedAIExpanded = false
    @State private var isShowingDeleteConfirmation = false
    @State private var isShowingDefaultModeDeleteAlert = false
    @State private var validationErrors: [ModeValidationError] = []
    @State private var cachedValidationErrors: [ModeValidationError] = []
    @State private var showValidationAlert = false
    @State private var promptEditorMode: PromptEditorView.Mode?
    @State private var promptEditorID = UUID()
    @State private var shortcutRefreshToken = 0
    @FocusState private var isNameFieldFocused: Bool

    init(
        mode: ConfigurationMode,
        modeManager: ModeManager,
        onCreated: @escaping (ModeConfig) -> Void,
        onCancelCreation: @escaping () -> Void,
        onDuplicate: @escaping (UUID) -> Void,
        onDelete: @escaping (UUID) -> ModeRemovalResult
    ) {
        self.mode = mode
        self.modeManager = modeManager
        self.onCreated = onCreated
        self.onCancelCreation = onCancelCreation
        self.onDuplicate = onDuplicate
        self.onDelete = onDelete
        _draft = State(initialValue: ModeConfigDraft(mode: mode, modeManager: modeManager))
    }

    // MARK: - Derived State

    private var storedConfig: ModeConfig? {
        modeManager.getConfiguration(with: draft.id)
    }

    private var isDefaultStoredMode: Bool {
        storedConfig?.isDefault == true
    }

    private var isActiveMode: Bool {
        !mode.isAdding && modeManager.currentEffectiveConfiguration?.id == draft.id
    }

    private var isStoredModeEnabled: Bool {
        storedConfig?.isEnabled ?? true
    }

    private var warmupSnapshot: ModeFormWarmupSnapshot {
        modeWarmupStore.snapshot
    }

    private var currentWorkflow: ModeWorkflowKind {
        draft.workflowKind
    }

    private var selectedTranscriptionModel: (any TranscriptionModel)? {
        warmupSnapshot.transcriptionModel(named: draft.selectedTranscriptionModelName)
    }

    private var selectedPrompt: CustomPrompt? {
        guard let selectedPromptId = draft.selectedPromptId else { return nil }
        return warmupSnapshot.prompts.first { $0.id == selectedPromptId }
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

    private var hasSelectedTriggers: Bool {
        !draft.triggerGroups.isEmpty
            || !draft.appConfigs.isEmpty
            || !draft.websiteConfigs.isEmpty
            || !draft.triggerWords.isEmpty
    }

    private func computeValidationErrors() -> [ModeValidationError] {
        let candidate = buildCandidateConfig()
        let validator = ModeValidator(modeManager: modeManager)
        return validator.validateForSave(
            config: candidate,
            mode: mode,
            connectedAIProviders: warmupSnapshot.connectedAIProviders
        )
    }

    private func refreshCachedValidationErrors() {
        cachedValidationErrors = computeValidationErrors()
    }

    private var boundModeShortcut: Shortcut? {
        _ = shortcutRefreshToken
        return ShortcutStore.shortcut(for: .mode(draft.id))
    }

    // MARK: - Body

    var body: some View {
        GeometryReader { proxy in
            let availableWidth = max(680, proxy.size.width - 40)
            let usesThreeColumns = availableWidth >= 860

            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 14) {
                    identityHeaderBar

                    if usesThreeColumns {
                        threeColumnPipeline(availableWidth: availableWidth)
                    } else {
                        twoRowPipeline
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 12)
                .padding(.bottom, 24)
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
        }
        .onAppear(perform: prepareEditor)
        .onDisappear(perform: handleDisappear)
        .onChange(of: draft) { _, _ in
            guard hasPrepared else { return }
            draft.applyOutputInvariants()
            refreshCachedValidationErrors()
            if !mode.isAdding {
                scheduleAutoSave()
            }
        }
        .onChange(of: draft.selectedAIProvider) { _, _ in
            applyVoiceInkRefineRulesIfNeeded()
        }
        .onChange(of: modeWarmupStore.snapshot.connectedAIProviders) { _, _ in
            guard hasPrepared else { return }
            refreshCachedValidationErrors()
        }
        .onReceive(NotificationCenter.default.publisher(for: ShortcutStore.shortcutDidChange)) { _ in
            shortcutRefreshToken += 1
        }
        .sheet(isPresented: Binding(
            get: { promptEditorMode != nil },
            set: { if !$0 { promptEditorMode = nil } }
        )) {
            if let promptEditorMode {
                PromptEditorView(
                    mode: promptEditorMode,
                    onDismiss: { self.promptEditorMode = nil },
                    onSave: { prompt in
                        draft.selectedPromptId = prompt.id
                        modeWarmupStore.refreshSnapshot()
                        self.promptEditorMode = nil
                    },
                    onDelete: { prompt in
                        enhancementService.deletePrompt(prompt)
                        modeWarmupStore.refreshSnapshot()
                        if draft.selectedPromptId == prompt.id {
                            draft.selectedPromptId = enhancementService.allPrompts.first?.id
                        }
                    }
                )
                .environmentObject(enhancementService)
                .frame(minWidth: 460, minHeight: 460)
                .id(promptEditorID)
            }
        }
        .confirmationDialog(
            "删除此模式？",
            isPresented: $isShowingDeleteConfirmation,
            titleVisibility: .visible
        ) {
            Button("删除", role: .destructive) {
                if case .blockedDefault = onDelete(draft.id) {
                    isShowingDefaultModeDeleteAlert = true
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("确定要删除「\(storedConfig?.name ?? draft.name)」吗？删除后无法恢复。")
        }
        .alert(
            "无法删除默认模式",
            isPresented: $isShowingDefaultModeDeleteAlert,
            actions: {
                Button("好的", role: .cancel) {}
            },
            message: {
                Text("「\(draft.name)」当前为默认模式，请先将其他模式设为默认后再删除。")
            }
        )
        .modeValidationAlert(errors: validationErrors, isPresented: $showValidationAlert)
    }

    // MARK: - Mode Identity Header Bar

    private var identityHeaderBar: some View {
        let errors = cachedValidationErrors

        return HStack(spacing: 12) {
            Button {
                isShowingIconPicker.toggle()
            } label: {
                ModeIconView(icon: draft.icon, size: draft.icon.kind == .emoji ? 21 : 17)
                    .frame(width: 38, height: 38)
                    .background(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .fill(AppTheme.Surface.control)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .strokeBorder(AppTheme.Border.control.opacity(0.55), lineWidth: 0.75)
                    )
            }
            .buttonStyle(.plain)
            .help("点击更换模式图标")
            .popover(isPresented: $isShowingIconPicker, arrowEdge: .bottom) {
                ModeIconPickerView(
                    selectedIcon: $draft.icon,
                    isPresented: $isShowingIconPicker
                )
            }

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    TextField("输入模式名称", text: $draft.name)
                        .textFieldStyle(.plain)
                        .font(.system(size: 17, weight: .semibold))
                        .focused($isNameFieldFocused)
                        .frame(minWidth: 120, maxWidth: 260)

                    if mode.isAdding {
                        Text("新建草稿")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(AppTheme.Accent.primary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(AppTheme.Accent.fill))
                    } else if draft.isDefault {
                        Text("默认模式")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(AppTheme.Surface.subtle))
                    }
                }

                Text(pipelineSummaryLine)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 10)

            if mode.isAdding {
                if let firstError = errors.first {
                    validationStatusBadge(firstError.localizedDescription)
                }

                Button("取消") {
                    cleanupDraftShortcutIfNeeded()
                    onCancelCreation()
                }
                .controlSize(.regular)
                .keyboardShortcut(.escape, modifiers: [])

                Button("创建并启用") {
                    commitNewMode()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.regular)
                .keyboardShortcut(.return, modifiers: .command)
            } else {
                if let firstError = errors.first {
                    validationStatusBadge(firstError.localizedDescription)

                    Button("恢复") {
                        revertToStoredConfig()
                    }
                    .controlSize(.small)
                } else {
                    HStack(spacing: 4) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(AppTheme.Status.positive)
                        Text(savedPulse ? "已保存生效" : "实时生效")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(AppTheme.Surface.subtle))
                }

                if isActiveMode {
                    HStack(spacing: 4) {
                        Circle()
                            .fill(AppTheme.Status.positive)
                            .frame(width: 6, height: 6)
                        Text("当前激活")
                            .font(.system(size: 11.5, weight: .semibold))
                    }
                    .foregroundStyle(AppTheme.Status.positive)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(AppTheme.Status.positive.opacity(0.12)))
                } else if isStoredModeEnabled, let config = storedConfig {
                    Button("立即启用") {
                        modeManager.setActiveConfiguration(config)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                if !isDefaultStoredMode {
                    Toggle(
                        "启用",
                        isOn: Binding(
                            get: { isStoredModeEnabled },
                            set: { enabled in
                                if enabled {
                                    modeManager.enableConfiguration(with: draft.id)
                                } else {
                                    modeManager.disableConfiguration(with: draft.id)
                                }
                            }
                        )
                    )
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .labelsHidden()
                    .help(isStoredModeEnabled ? "停用此模式" : "启用此模式")
                }

                Menu {
                    Button {
                        flushPendingAutoSaveIfValid()
                        onDuplicate(draft.id)
                    } label: {
                        Label("复制模式", systemImage: "doc.on.doc")
                    }

                    Divider()

                    Button(role: .destructive) {
                        if isDefaultStoredMode {
                            isShowingDefaultModeDeleteAlert = true
                        } else {
                            isShowingDeleteConfirmation = true
                        }
                    } label: {
                        Label("删除模式", systemImage: "trash")
                    }
                    .disabled(isDefaultStoredMode)
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("更多操作")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .background(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .fill(AppMaterialCardBackground.fill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .strokeBorder(
                    mode.isAdding ? AppTheme.Accent.border : AppTheme.Border.card,
                    lineWidth: mode.isAdding ? 1.2 : 1
                )
        )
    }

    private func validationStatusBadge(_ text: String) -> some View {
        HStack(spacing: 5) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 10.5))
            Text(text)
                .font(.system(size: 11, weight: .medium))
                .lineLimit(1)
        }
        .foregroundStyle(AppTheme.Status.warningStrong)
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .frame(maxWidth: 260, alignment: .leading)
        .background(Capsule().fill(AppTheme.Status.warningStrong.opacity(0.12)))
        .help(text)
    }

    private var pipelineSummaryLine: String {
        let modelLabel = selectedTranscriptionModel?.displayName ?? "未选择识别模型"
        let workflowLabel = currentWorkflow.title
        let shortcutLabel = boundModeShortcut?.displayString ?? "未绑专属键"
        return "\(shortcutLabel)  →  \(modelLabel)  →  \(workflowLabel)"
    }

    // MARK: - Responsive Horizontal Pipeline Layouts

    private func threeColumnPipeline(availableWidth: CGFloat) -> some View {
        let connectorWidth: CGFloat = 18
        let spacing: CGFloat = 8
        let fixedOverhead = connectorWidth * 2 + spacing * 4
        let usable = max(680, availableWidth - fixedOverhead)
        let narrowColWidth = max(215, min(280, usable * 0.275))
        let stage3Width = max(320, usable - narrowColWidth * 2)

        return HStack(alignment: .top, spacing: spacing) {
            triggerStageCard
                .frame(width: narrowColWidth)

            PipelineFlowArrow(direction: .horizontal)
                .frame(width: connectorWidth)
                .padding(.top, 26)

            recognitionStageCard
                .frame(width: narrowColWidth)

            PipelineFlowArrow(direction: .horizontal)
                .frame(width: connectorWidth)
                .padding(.top, 26)

            postProcessingStageCard(cardWidth: stage3Width)
                .frame(maxWidth: .infinity)
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    private var twoRowPipeline: some View {
        VStack(spacing: 10) {
            HStack(alignment: .top, spacing: 8) {
                triggerStageCard
                    .frame(maxWidth: .infinity)

                PipelineFlowArrow(direction: .horizontal)
                    .frame(width: 18)
                    .padding(.top, 26)

                recognitionStageCard
                    .frame(maxWidth: .infinity)
            }

            PipelineFlowArrow(direction: .vertical)

            postProcessingStageCard(cardWidth: 680)
                .frame(maxWidth: .infinity)
        }
    }

    // MARK: - Stage 1: Trigger & Shortcuts

    private var triggerStageCard: some View {
        PipelineStageCard(
            stepNumber: 1,
            title: "触发方式",
            subtitle: "怎么唤起此模式",
            tint: Color(nsColor: .systemOrange),
            badge: boundModeShortcut?.displayString
        ) {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 7) {
                    HStack(spacing: 4) {
                        Text("专属全局快捷键")
                            .font(.system(size: 12.5, weight: .semibold))
                        InfoTip("为本模式绑定独立快捷键后，按下即直接录音并走本模式的后处理；按住主录音键说话时加按该快捷键字母，也可中途即时切换至此模式。")
                    }

                    ShortcutRecorder(
                        action: .mode(draft.id),
                        emptyTitle: "点击绑定快捷键",
                        showsClearButton: true
                    )
                    .frame(maxWidth: .infinity, alignment: .leading)

                    Text(
                        boundModeShortcut != nil
                            ? "直接按下可一键进入此模式；按住主录音键说话时加按该字母，也可中途切换。"
                            : "绑定后无需手动切换模式，可直接按键直达或录音中途组合切入。"
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                }

                if draft.outputMode != .respond && draft.outputMode != .voiceCommand {
                    Divider().opacity(0.45)

                    Toggle(isOn: $draft.isDefault) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("设为默认模式")
                                .font(.system(size: 12.5, weight: .medium))
                            Text("按主录音键且未命中应用/网站规则时使用")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .toggleStyle(.switch)
                    .controlSize(.small)
                }

                Divider().opacity(0.45)

                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 6) {
                        Text("自动匹配规则")
                            .font(.system(size: 12.5, weight: .semibold))
                        InfoTip("按当前前台应用、浏览器网站或语音开头触发词自动切换至此模式。")

                        Spacer(minLength: 4)

                        AddIconButton(helpText: "添加应用、网站或语音触发词") {
                            triggerSearchText = ""
                            isShowingTriggerPicker = true
                            modeWarmupStore.refreshInstalledApps()
                        }
                        .popover(isPresented: $isShowingTriggerPicker, arrowEdge: .bottom) {
                            TriggerPickerPopover(
                                installedApps: modeWarmupStore.installedApps,
                                isLoadingApps: modeWarmupStore.isLoadingInstalledApps,
                                currentModeId: draft.id,
                                appConfigs: $draft.appConfigs,
                                websiteConfigs: $draft.websiteConfigs,
                                triggerGroups: $draft.triggerGroups,
                                triggerWords: $draft.triggerWords,
                                searchText: $triggerSearchText,
                                cleanURL: modeManager.cleanURL
                            )
                        }
                    }

                    if hasSelectedTriggers {
                        ModeTriggerSelectionView(
                            appConfigs: $draft.appConfigs,
                            websiteConfigs: $draft.websiteConfigs,
                            triggerGroups: $draft.triggerGroups,
                            triggerWords: $draft.triggerWords,
                            installedApps: modeWarmupStore.installedApps,
                            cleanURL: modeManager.cleanURL,
                            loadInstalledAppsIfNeeded: modeWarmupStore.refreshInstalledApps
                        )
                    } else {
                        Text("未设置自动规则（可按应用 / 网站 / 语音词自动激活）")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }

    // MARK: - Stage 2: Speech Recognition

    private var recognitionStageCard: some View {
        PipelineStageCard(
            stepNumber: 2,
            title: "语音识别",
            subtitle: "怎么把话听清",
            tint: Color(nsColor: .systemTeal),
            badge: selectedTranscriptionModel != nil ? (draft.isRealtimeTranscriptionEnabled ? "流式" : "文件") : nil
        ) {
            VStack(alignment: .leading, spacing: 12) {
                if warmupSnapshot.usableTranscriptionModels.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("暂无可用语音识别模型，请先在「模型中心」配置云端密钥或下载本地模型。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)

                        Button {
                            ModeSetupNavigator.openModelsSettings()
                        } label: {
                            Label("前往模型中心配置", systemImage: "arrow.up.right.square")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                } else {
                    let availableModels = warmupSnapshot.usableTranscriptionModels
                    let openRouterModels = availableModels.filter { $0.provider == .openRouter }

                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("识别模型")
                                .font(.system(size: 12.5, weight: .semibold))
                            Spacer()
                            Button("模型中心 →") {
                                ModeSetupNavigator.openModelsSettings()
                            }
                            .buttonStyle(.link)
                            .font(.caption)
                        }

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
                            HStack(spacing: 6) {
                                Image(systemName: "waveform")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(selectedTranscriptionModel == nil ? Color.orange : Color.secondary)
                                Text(
                                    selectedTranscriptionModel
                                        .flatMap { model in availableModels.first { $0.selectionKey == model.selectionKey } }
                                        .map(\.displayName)
                                        ?? "请选择识别模型…"
                                )
                                .font(.system(size: 12.5, weight: .medium))
                                .lineLimit(1)
                                .truncationMode(.tail)
                                Spacer(minLength: 4)
                                Image(systemName: "chevron.up.chevron.down")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(.tertiary)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(AppTheme.Surface.control)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(AppTheme.Border.control.opacity(0.6), lineWidth: 0.75)
                            )
                        }
                        .menuStyle(.borderlessButton)
                        .onChange(of: draft.selectedTranscriptionModelName) { _, newModelName in
                            if let modelName = newModelName,
                                let model = warmupSnapshot.transcriptionModel(named: modelName)
                            {
                                draft.isRealtimeTranscriptionEnabled = TranscriptionRealtimeSupport.isAvailable(for: model)
                                draft.useCompatibleLanguage(for: model)
                            }
                        }
                    }

                    if let model = selectedTranscriptionModel,
                        TranscriptionRealtimeSupport.isAvailable(for: model)
                    {
                        Toggle(isOn: $draft.isRealtimeTranscriptionEnabled) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text("实时流式识别")
                                    .font(.system(size: 12.5, weight: .medium))
                                Text(
                                    TranscriptionRealtimeSupport.isRequired(for: model)
                                        ? "当前所选模型为专用流式模型"
                                        : "边说边出字，降低停止后的等待时间"
                                )
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            }
                        }
                        .toggleStyle(.switch)
                        .controlSize(.small)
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

                languagePickerRow

                zoomTextPolishingRow

                Divider().opacity(0.45)

                Toggle(isOn: $draft.isTextFormattingEnabled) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("自动分段")
                            .font(.system(size: 12.5, weight: .medium))
                        Text("将较长的口述文本自动拆分为自然段落")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                .toggleStyle(.switch)
                .controlSize(.small)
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
    private var languagePickerRow: some View {
        if let selectedModel = draft.selectedTranscriptionModelName,
            let modelInfo = warmupSnapshot.transcriptionModel(named: selectedModel),
            modelInfo.supportedLanguages.count > 1
        {
            let languageBinding = Binding<String?>(
                get: { effectiveLanguage(for: modelInfo) },
                set: { draft.selectedLanguage = $0 }
            )

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Text("识别语言")
                        .font(.system(size: 12.5, weight: .semibold))
                    Spacer()
                    if modelInfo.provider == .nativeApple {
                        NativeAppleLanguageAssetControl(
                            localeIdentifier: effectiveLanguage(for: modelInfo),
                            isVisible: true,
                            startsDownloadAutomatically: true
                        )
                        .frame(width: 26, height: 22)
                    }
                }

                Picker("识别语言", selection: languageBinding) {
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
                .pickerStyle(.menu)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .onAppear {
                draft.selectedLanguage = effectiveLanguage(for: modelInfo)
            }
        } else if let selectedModel = draft.selectedTranscriptionModelName,
            let modelInfo = warmupSnapshot.transcriptionModel(named: selectedModel)
        {
            EmptyView()
                .onAppear {
                    draft.selectedLanguage = effectiveLanguage(for: modelInfo)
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

            Toggle("Zoom 内置润色（仅英文）", isOn: polishingBinding)
                .toggleStyle(.switch)
                .controlSize(.small)
                .disabled(!isEnglish)
        }
    }

    // MARK: - Stage 3: Post-Processing & Output

    private func postProcessingStageCard(cardWidth: CGFloat) -> some View {
        let gridColumnCount = cardWidth >= 480 ? 3 : 2
        let columns = Array(repeating: GridItem(.flexible(), spacing: 8), count: gridColumnCount)

        return PipelineStageCard(
            stepNumber: 3,
            title: "后处理与输出",
            subtitle: "听完之后要做什么",
            tint: currentWorkflow == .dictation ? AppTheme.Accent.primary : currentWorkflow.tintColor,
            badge: currentWorkflow.title
        ) {
            VStack(alignment: .leading, spacing: 12) {
                LazyVGrid(columns: columns, spacing: 8) {
                    ForEach(ModeWorkflowKind.allCases) { kind in
                        PipelineWorkflowOptionCard(
                            kind: kind,
                            isSelected: currentWorkflow == kind
                        ) {
                            withAnimation(.easeInOut(duration: 0.14)) {
                                selectWorkflow(kind)
                            }
                        }
                    }
                }

                Divider().opacity(0.45)

                switch currentWorkflow {
                case .dictation:
                    workflowInfoBanner(
                        icon: "bolt.fill",
                        tint: .secondary,
                        text: "识别完成后直接原样粘贴到光标位置，不经大模型，响应最快。"
                    )
                    autoSendRow

                case .aiRewrite:
                    aiRewritePresetRow
                    aiModelConfigurationBlock(allowVoiceInkRefine: true, advancedTitle: "自定义提示词与上下文")
                    Divider().opacity(0.4)
                    autoSendRow

                case .aiTranslate:
                    translationLanguageRow
                    aiModelConfigurationBlock(allowVoiceInkRefine: false, advancedTitle: "翻译提示词与上下文")
                    Divider().opacity(0.4)
                    autoSendRow

                case .aiRespond:
                    workflowInfoBanner(
                        icon: "bubble.left.and.bubble.right.fill",
                        tint: ModeWorkflowKind.aiRespond.tintColor,
                        text: "不自动粘贴，在悬浮窗展示 AI 回答，并支持继续按快捷键语音追问。"
                    )
                    aiModelConfigurationBlock(allowVoiceInkRefine: false, advancedTitle: "问答提示词与上下文")

                case .voiceCommand:
                    workflowInfoBanner(
                        icon: "checkmark.shield.fill",
                        tint: ModeWorkflowKind.voiceCommand.tintColor,
                        text: "AI 将口语转为 macOS Shell / AppleScript，弹出带风险评估的确认窗口后再执行。"
                    )
                    aiModelConfigurationBlock(allowVoiceInkRefine: false, advancedTitle: "指令提示词与上下文")

                case .customScript:
                    ModeScriptEditorSection(
                        sourceKind: $draft.customCommandSourceKind,
                        inlineCommand: $draft.customCommand,
                        scriptFilePath: $draft.customScriptFilePath,
                        scriptArguments: $draft.customScriptArguments,
                        appleShortcutName: $draft.appleShortcutName,
                        appleShortcutOutputHandling: $draft.appleShortcutOutputHandling
                    )

                    Divider().opacity(0.4)

                    Toggle("执行前先经 AI 处理", isOn: $draft.isAIEnhancementEnabled)
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .onChange(of: draft.isAIEnhancementEnabled) { _, enabled in
                            if enabled {
                                ensureAIProviderAndPrompt(requiresGeneralLLM: false, preferredPromptId: nil)
                            }
                        }

                    if draft.isAIEnhancementEnabled {
                        aiModelConfigurationBlock(allowVoiceInkRefine: true, advancedTitle: "预处理提示词与上下文")
                    }
                }
            }
        }
    }

    // MARK: - Workflow Subviews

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

        return HStack(spacing: 10) {
            Text("目标语言")
                .font(.system(size: 12.5, weight: .semibold))
            Spacer()
            Picker("目标语言", selection: selectionBinding) {
                ForEach(TranslationTargetLanguage.allCases) { language in
                    Text(language.displayName).tag(language)
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
        }
    }

    private var aiRewritePresetRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("润色风格")
                .font(.system(size: 12, weight: .semibold))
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
    }

    @ViewBuilder
    private func aiModelConfigurationBlock(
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

            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 10) {
                    Text("AI 服务商")
                        .font(.system(size: 12.5, weight: .semibold))
                    Spacer()
                    Picker("AI 服务商", selection: providerBinding) {
                        ForEach(providerOptions, id: \.self) { provider in
                            Text(provider.rawValue).tag(provider)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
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
                    aiModelRow(for: provider)

                    if provider != .voiceInkRefine {
                        ExpandableSettingsRow(
                            title: advancedTitle,
                            isExpanded: $isAdvancedAIExpanded
                        ) {
                            VStack(alignment: .leading, spacing: 10) {
                                promptPickerRow
                                templatePromptResetButtonIfNeeded
                                Divider().opacity(0.45)
                                contextToggles
                            }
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
                        ? "此工作流需要连接通用大语言模型（如 DeepSeek、OpenAI、Gemini、Ollama 等）。请先在「模型中心」配置至少一个 AI 后处理模型。"
                        : "尚未连接任何 AI 处理服务商。请先在「模型中心」配置 API 密钥或本地 Ollama。"
                )
                .font(.caption)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
            }

            Button {
                ModeSetupNavigator.openModelsSettings()
            } label: {
                Label("前往模型中心配置", systemImage: "arrow.up.right.square")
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
    private func aiModelRow(for provider: AIProvider) -> some View {
        if provider == .localCLI {
            HStack {
                Text("AI 模型")
                    .font(.system(size: 12.5, weight: .semibold))
                Spacer()
                Text("默认 CLI 命令")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .onAppear {
                draft.selectedAIModel = nil
            }
        } else if provider == .voiceInkRefine {
            HStack {
                Text("AI 模型")
                    .font(.system(size: 12.5, weight: .semibold))
                Spacer()
                Text(VoiceInkRefineService.modelName)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .onAppear {
                applyVoiceInkRefineRules()
            }
        } else {
            let models = aiModelOptions(for: provider)
            if models.isEmpty {
                HStack(spacing: 8) {
                    Text("AI 模型")
                        .font(.system(size: 12.5, weight: .semibold))
                    Spacer()
                    Text(provider == .openRouter || provider == .deepSeek ? "未加载模型列表" : "无可用模型")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    if provider == .openRouter || provider == .deepSeek {
                        Button("刷新") {
                            Task {
                                if provider == .openRouter {
                                    await aiService.fetchOpenRouterModels()
                                } else {
                                    await aiService.fetchDeepSeekModels()
                                }
                            }
                        }
                        .controlSize(.small)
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

                VStack(alignment: .leading, spacing: 6) {
                    if provider.supportsCustomModelID {
                        EnhancementModelPicker(
                            title: "AI 模型",
                            provider: provider,
                            models: models,
                            savedCustomModelID: aiService.customModelID(for: provider),
                            draftModel: modelBinding
                        )
                    } else {
                        HStack(spacing: 10) {
                            Text("AI 模型")
                                .font(.system(size: 12.5, weight: .semibold))
                            Spacer()
                            Picker("AI 模型", selection: modelBinding) {
                                ForEach(models, id: \.self) { model in
                                    Text(model).tag(model)
                                }
                            }
                            .labelsHidden()
                            .pickerStyle(.menu)
                        }
                    }

                    if provider == .openRouter || provider == .deepSeek {
                        HStack {
                            Spacer()
                            Button("刷新模型列表") {
                                Task {
                                    if provider == .openRouter {
                                        await aiService.fetchOpenRouterModels()
                                    } else {
                                        await aiService.fetchDeepSeekModels()
                                    }
                                }
                            }
                            .buttonStyle(.link)
                            .font(.caption)
                        }
                    }
                }
            }
        }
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

    private var promptPickerRow: some View {
        HStack(spacing: 8) {
            Text("提示词")
                .font(.system(size: 12, weight: .medium))

            Spacer(minLength: 8)

            if warmupSnapshot.prompts.isEmpty {
                Text("暂无提示词")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Picker("提示词", selection: $draft.selectedPromptId) {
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
                    promptEditorID = UUID()
                    promptEditorMode = .edit(selectedPrompt)
                } label: {
                    Image(systemName: "pencil.circle.fill")
                        .font(.system(size: 17))
                        .symbolRenderingMode(.hierarchical)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("编辑提示词")
            }

            AddIconButton(helpText: "新建提示词") {
                promptEditorID = UUID()
                promptEditorMode = .add
            }
        }
    }

    private var contextToggles: some View {
        VStack(alignment: .leading, spacing: 7) {
            Toggle(isOn: $draft.useSelectedTextContext) {
                HStack(spacing: 4) {
                    Text("读取选中文字")
                        .font(.system(size: 12))
                    InfoTip("将当前应用中选中的文本作为 AI 上下文。")
                }
            }
            .toggleStyle(.switch)
            .controlSize(.small)

            Toggle(isOn: $draft.useClipboardContext) {
                HStack(spacing: 4) {
                    Text("读取剪贴板")
                        .font(.system(size: 12))
                    InfoTip("将剪贴板内容作为 AI 上下文。")
                }
            }
            .toggleStyle(.switch)
            .controlSize(.small)

            Toggle(isOn: $draft.useScreenCapture) {
                HStack(spacing: 4) {
                    Text("读取屏幕文字")
                        .font(.system(size: 12))
                    InfoTip("通过 OCR 识别当前窗口文字作为 AI 上下文。")
                }
            }
            .toggleStyle(.switch)
            .controlSize(.small)
        }
    }

    private var autoSendRow: some View {
        HStack(spacing: 8) {
            HStack(spacing: 4) {
                Text("粘贴后自动发送")
                    .font(.system(size: 12.5, weight: .semibold))
                InfoTip("粘贴文本后自动按下指定按键（如回车），适合聊天框或命令行场景。")
            }
            Spacer()
            Picker("粘贴后自动发送", selection: $draft.autoSendKey) {
                ForEach(FinishAndSendKey.allCases, id: \.self) { key in
                    Text(key.displayName).tag(key)
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
        }
    }

    // MARK: - Workflow Selection & Lifecycle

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

    private func applyVoiceInkRefineRulesIfNeeded() {
        guard configuredSelectedAIProvider == .voiceInkRefine else { return }
        applyVoiceInkRefineRules()
    }

    private func applyVoiceInkRefineRules() {
        draft.selectedAIModel = VoiceInkRefineService.modelName
        draft.applyOutputInvariants()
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

    // MARK: - Persistence

    private func prepareEditor() {
        modeWarmupStore.configure(
            aiService: aiService,
            enhancementService: enhancementService,
            transcriptionModelManager: transcriptionModelManager
        )

        if case .addFromBlueprint(let blueprint) = mode, let promptId = blueprint.promptId {
            _ = enhancementService.ensureTemplatePrompt(id: promptId)
            modeWarmupStore.refreshSnapshot()
        }

        let snapshot = modeWarmupStore.snapshot

        if mode.isAdding {
            draft.applyAddModeDefaults(snapshot: snapshot)
            draft.inheritUsableTranscriptionModelSelection(from: snapshot)
        } else if let selectedModelName = draft.selectedTranscriptionModelName,
            !snapshot.hasUsableTranscriptionModel(named: selectedModelName)
        {
            draft.selectedTranscriptionModelName = nil
        }

        draft.ensurePromptSelection(firstPromptId: snapshot.firstPromptId)

        if let selectedModelName = draft.selectedTranscriptionModelName,
            let model = snapshot.transcriptionModel(named: selectedModelName)
        {
            draft.useCompatibleLanguage(for: model)
        }

        applyVoiceInkRefineRulesIfNeeded()
        draft.applyOutputInvariants()

        if mode.isAdding {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                isNameFieldFocused = true
            }
        }

        hasPrepared = true
        refreshCachedValidationErrors()
    }

    private func buildCandidateConfig() -> ModeConfig {
        var config = draft.makeConfig(mode: mode)
        if !mode.isAdding, let latest = modeManager.getConfiguration(with: config.id) {
            config.isEnabled = config.isDefault ? true : latest.isEnabled
        }
        return config
    }

    private func scheduleAutoSave() {
        autoSaveTask?.cancel()
        autoSaveTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 220_000_000)
            guard !Task.isCancelled else { return }
            flushPendingAutoSaveIfValid()
        }
    }

    private func flushPendingAutoSaveIfValid() {
        guard !mode.isAdding else { return }
        let candidate = buildCandidateConfig()
        let validator = ModeValidator(modeManager: modeManager)
        let errors = validator.validateForSave(
            config: candidate,
            mode: mode,
            connectedAIProviders: warmupSnapshot.connectedAIProviders
        )
        guard errors.isEmpty else { return }

        modeManager.updateConfiguration(candidate)
        if candidate.isDefault {
            modeManager.setAsDefault(configId: candidate.id)
        }
        savedPulse = true
    }

    private func revertToStoredConfig() {
        autoSaveTask?.cancel()
        guard let latest = storedConfig else { return }
        hasPrepared = false
        draft = ModeConfigDraft(mode: .edit(latest), modeManager: modeManager)
        DispatchQueue.main.async {
            hasPrepared = true
            refreshCachedValidationErrors()
        }
    }

    private func commitNewMode() {
        let candidate = buildCandidateConfig()
        let validator = ModeValidator(modeManager: modeManager)
        let errors = validator.validateForSave(
            config: candidate,
            mode: mode,
            connectedAIProviders: warmupSnapshot.connectedAIProviders
        )
        guard errors.isEmpty else {
            validationErrors = errors
            showValidationAlert = true
            return
        }

        modeManager.addConfiguration(candidate)
        if candidate.isDefault {
            modeManager.setAsDefault(configId: candidate.id)
        }
        didCreateNewMode = true
        onCreated(candidate)
    }

    private func handleDisappear() {
        autoSaveTask?.cancel()
        autoSaveTask = nil
        if mode.isAdding {
            cleanupDraftShortcutIfNeeded()
        } else {
            flushPendingAutoSaveIfValid()
        }
    }

    private func cleanupDraftShortcutIfNeeded() {
        guard mode.isAdding, !didCreateNewMode else { return }
        ShortcutStore.removeShortcutStorage(for: .mode(draft.id))
    }
}

// MARK: - Pipeline Visual Primitives

private struct PipelineStageCard<Content: View>: View {
    let stepNumber: Int
    let title: String
    let subtitle: String
    let tint: Color
    var badge: String? = nil
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 8) {
                Text("\(stepNumber)")
                    .font(.system(size: 11.5, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                    .frame(width: 22, height: 22)
                    .background(Circle().fill(tint))

                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(.primary)
                    Text(subtitle)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                if let badge, !badge.isEmpty {
                    Text(badge)
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(tint)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2.5)
                        .background(Capsule().fill(tint.opacity(0.13)))
                        .lineLimit(1)
                }
            }

            Divider().opacity(0.5)

            content()
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .fill(AppMaterialCardBackground.fill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .strokeBorder(AppTheme.Border.card, lineWidth: 1)
        )
    }
}

private struct PipelineFlowArrow: View {
    enum Direction {
        case horizontal
        case vertical
    }

    let direction: Direction

    var body: some View {
        Image(systemName: direction == .horizontal ? "chevron.right" : "chevron.down")
            .font(.system(size: 12, weight: .bold))
            .foregroundStyle(.tertiary)
            .frame(maxWidth: direction == .vertical ? .infinity : nil)
    }
}

private struct PipelineWorkflowOptionCard: View {
    let kind: ModeWorkflowKind
    let isSelected: Bool
    let action: () -> Void

    @State private var isHovering = false

    private var activeTint: Color {
        kind == .dictation ? AppTheme.Accent.primary : kind.tintColor
    }

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Image(systemName: kind.iconName)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(isSelected ? activeTint : Color.primary.opacity(0.8))
                        .frame(width: 22, height: 22)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(isSelected ? activeTint.opacity(0.16) : AppTheme.Surface.subtle)
                        )

                    Text(kind.title)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    Spacer(minLength: 2)

                    if isSelected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 12.5))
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
            .padding(9)
            .frame(maxWidth: .infinity, minHeight: 62, alignment: .topLeading)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(
                        isSelected
                            ? activeTint.opacity(0.10)
                            : (isHovering ? AppTheme.Surface.controlActive : AppTheme.Surface.control)
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(
                        isSelected ? activeTint.opacity(0.55) : AppTheme.Border.control.opacity(0.45),
                        lineWidth: isSelected ? 1.25 : 0.75
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            isHovering = hovering
        }
    }
}
