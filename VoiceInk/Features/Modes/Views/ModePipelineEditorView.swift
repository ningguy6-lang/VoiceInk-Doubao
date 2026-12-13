// SPDX-License-Identifier: GPL-3.0-or-later
// Added for this modified fork of Beingpax/VoiceInk on 2026-12-04.
// Licensed under the GNU General Public License v3.0 (see LICENSE).

import SwiftUI

struct ModePipelineEditorView: View {
    let mode: ConfigurationMode
    @ObservedObject var modeManager: ModeManager
    let onCreated: (ModeConfig) -> Void
    let onCancelCreation: () -> Void
    let onDuplicate: (UUID) -> Void
    let onDelete: (UUID) -> ModeRemovalResult

    @EnvironmentObject private var enhancementService: AIEnhancementService
    @EnvironmentObject private var aiService: AIService
    @EnvironmentObject private var transcriptionModelManager: TranscriptionModelManager
    @EnvironmentObject private var modeWarmupStore: ModeFormWarmupStore
    @AppStorage("primaryRecordingShortcutMode") private var defaultGesture = RecordingShortcutManager.Mode.hybrid
    @EnvironmentObject private var navigation: MainWindowNavigation

    @State private var editing: ModeEditorSession
    @State private var didCreateNewMode = false

    private var draft: ModeConfigDraft {
        get { editing.draft }
        nonmutating set { editing.draft = newValue }
    }

    @State private var retainedSchema = ScriptParameterSchema.reminder
    @State private var isShowingIconPicker = false
    @State private var isShowingTriggerPicker = false
    @State private var triggerSearchText = ""
    @State private var isAdvancedAIExpanded = false
    @State private var isShowingDeleteConfirmation = false
    @State private var isShowingDefaultModeDeleteAlert = false
    @State private var validationErrors: [ModeValidationError] = []
    @State private var showValidationAlert = false
    @State private var promptEditorMode: PromptEditorView.Mode?
    @State private var promptEditorID = UUID()
    @State private var shortcutRefreshToken = 0
    @State private var isShowingNameEditor = false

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
        _editing = State(initialValue: ModeEditorSession(mode: mode, manager: modeManager))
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
        (currentWorkflow.requiresGeneralLLM || draft.usesScriptParameters || draft.usesActionLibrary) ? generalLLMProviderOptions : allAIProviderOptions
    }

    private var configuredSelectedAIProvider: AIProvider? {
        let options = availableAIProvidersForCurrentWorkflow
        let selectedProvider: AIProvider?
        if let providerName = draft.selectedAIProvider {
            selectedProvider = AIProvider(rawValue: providerName)
        } else {
            selectedProvider = (draft.usesScriptParameters || draft.usesActionLibrary) ? nil : options.first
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

    private func refreshValidation() {
        guard editing.prepared else { return }
        editing.validate(providers: warmupSnapshot.connectedAIProviders)
        editing.schedule { [modeWarmupStore] in modeWarmupStore.snapshot.connectedAIProviders }
    }

    private var boundModeShortcut: Shortcut? {
        _ = shortcutRefreshToken
        return ShortcutStore.shortcut(for: .mode(draft.id))
    }

    // MARK: - Body

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width - 40
            let leftColumn = min(414, max(316, width * 0.40))
            let rightColumn = width - leftColumn - 16
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 14) {
                    identityHeaderBar
                    if width >= 675 {
                        HStack(alignment: .top, spacing: 16) {
                            triggerStageCard.frame(width: leftColumn)
                            VStack(spacing: 14) {
                                ModeRecognitionCard(draft: $editing.draft, warmupSnapshot: warmupSnapshot)
                                postProcessingStageCard(cardWidth: rightColumn)
                            }
                            .frame(maxWidth: .infinity)
                        }
                    } else {
                        triggerStageCard
                        ModeRecognitionCard(draft: $editing.draft, warmupSnapshot: warmupSnapshot)
                        postProcessingStageCard(cardWidth: width)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 12)
                .padding(.bottom, 24)
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
        }
        .preference(key: ModePreviewKey.self, value: mode.isAdding ? nil :
            ModeEditorPreview(draft: draft, isUnsaved: hasUnsavedErrors))
        .onAppear(perform: prepareEditor)
        .onDisappear(perform: handleDisappear)
        .onChange(of: draft) { _, _ in
            guard editing.prepared else { return }
            draft.applyOutputInvariants()
            refreshValidation()
        }
        .onChange(of: storedConfig?.isDefault) { _, value in
            guard let value, !mode.isAdding else { return }
            editing.syncDefault(value)
        }
        .onChange(of: modeManager.configurationRevision) { _, _ in refreshValidation() }
        .onChange(of: draft.selectedAIProvider) { _, _ in
            applyVoiceInkRefineRulesIfNeeded()
        }
        .onChange(of: modeWarmupStore.snapshot.connectedAIProviders) { _, _ in
            refreshValidation()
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

    private var hasUnsavedErrors: Bool {
        editing.prepared && !mode.isAdding && editing.saved != draft && !editing.errors.isEmpty
    }

    private var identityHeaderBar: some View {
        VStack(alignment: .leading, spacing: 9) {
            identityControls
            if let firstError = editing.errors.first {
                validationNotice(firstError.localizedDescription)
            }
        }
    }

    private var identityControls: some View {
        HStack(spacing: 12) {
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
                    selectedIcon: Binding(get: { draft.icon }, set: { icon in
                        editing.updateIdentity { $0.customIcon = icon }
                    }),
                    isPresented: $isShowingIconPicker,
                    restoreAutomaticIcon: draft.customIcon == nil ? nil : {
                        editing.updateIdentity { $0.customIcon = nil }
                    }
                )
            }

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Button {
                        isShowingNameEditor = true
                    } label: {
                        HStack(spacing: 8) {
                            Text(draft.name)
                                .font(.system(size: 17, weight: .semibold))
                                .lineLimit(1).truncationMode(.middle)
                            Label("改名", systemImage: "pencil")
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(WorkspaceSurface.iris)
                                .fixedSize()
                        }
                        .frame(minHeight: 23)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("修改模式名称，\(draft.name)")
                    .help("修改「\(draft.name)」的名称或恢复自动命名")
                    .popover(isPresented: $isShowingNameEditor, arrowEdge: .bottom) {
                        ModeNameEditor(draft: draft, modes: modeManager.configurations) { name in
                            editing.updateIdentity { $0.customName = name }
                            isShowingNameEditor = false
                        }
                    }

                    if mode.isAdding {
                        Text("新建草稿")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(AppTheme.Accent.primary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(AppTheme.Accent.fill))
                    }
                }

                Text(pipelineSummaryLine)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.head)
                    .help(pipelineSummaryLine)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if mode.isAdding {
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
                if editing.errors.isEmpty {
                    HStack(spacing: 4) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(AppTheme.Status.positive)
                        Text(editing.saved == draft ? "已保存" : "保存中…")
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
                        Text(hasUnsavedErrors ? "当前沿用已保存设置" : "当前模式")
                            .font(.system(size: 11.5, weight: .semibold))
                    }
                    .foregroundStyle(AppTheme.Status.positive)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(AppTheme.Status.positive.opacity(0.12)))
                } else if isStoredModeEnabled, let config = storedConfig {
                    Button("设为当前") {
                        modeManager.setActiveConfiguration(config)
                    }
                    .disabled(hasUnsavedErrors)
                    .help("切换当前模式。主录音键仍按应用、网站和默认模式匹配。")
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                if !isDefaultStoredMode {
                    Toggle(
                        isStoredModeEnabled ? "启用" : "已停用",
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
                    .help(isStoredModeEnabled ? "停用此模式" : "启用此模式")
                }

                Menu {
                    Button {
                        editing.flush(providers: warmupSnapshot.connectedAIProviders)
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
        .padding(.horizontal, 3)
        .padding(.vertical, 3)
    }

    private func validationNotice(_ text: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(AppTheme.Status.warningStrong)
            Text(hasUnsavedErrors ? "更改未保存" : "待配置")
                .fontWeight(.semibold)
                .fixedSize()
            Text(text)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            if hasUnsavedErrors {
                Button("撤销更改") { editing.revert(providers: warmupSnapshot.connectedAIProviders) }
                    .controlSize(.small)
                    .help("恢复上次保存的处理方式和设置")
            }
        }
        .font(.callout)
        .padding(.horizontal, 11)
        .padding(.vertical, 7)
        .background(AppTheme.Status.warningStrong.opacity(0.10), in: RoundedRectangle(cornerRadius: 9))
    }

    private var pipelineSummaryLine: String {
        let model = selectedTranscriptionModel?.displayName ?? "未选择识别模型"
        let preparation = draft.usesScriptParameters ? "AI 提取参数  →  " :
            (currentWorkflow == .customScript && draft.isAIEnhancementEnabled && !draft.usesActionLibrary ? "AI 预处理  →  " : "")
        return "\(model)  →  \(preparation)\(draft.workflowIdentity.detail)"
    }

    // MARK: - Starting a recording

    private var triggerStageCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            ModeShortcutSetup(
                id: draft.id, shortcut: boundModeShortcut, gesture: defaultGesture,
                isDraft: mode.isAdding, isEnabled: isStoredModeEnabled
            )
            .padding(16)
            .background(WorkspaceSurface(radius: 14))

            automaticMatching
        }
    }

    private var automaticMatching: some View {
        let _ = shortcutRefreshToken
        let primary = ShortcutStore.shortcut(for: .primaryRecording)
        let secondary = ShortcutStore.shortcut(for: .secondaryRecording)
        let commonKey = primary ?? secondary
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                WorkspaceSectionTitle(title: "自动匹配", symbol: "wand.and.stars")
                Spacer(minLength: 4)
                Button {
                    triggerSearchText = ""
                    isShowingTriggerPicker = true
                    modeWarmupStore.refreshInstalledApps()
                } label: {
                    Label("添加规则", systemImage: "plus")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .popover(isPresented: $isShowingTriggerPicker, arrowEdge: .bottom) {
                    TriggerPickerPopover(
                        installedApps: modeWarmupStore.installedApps,
                        isLoadingApps: modeWarmupStore.isLoadingInstalledApps,
                        currentModeId: draft.id,
                        appConfigs: $editing.draft.appConfigs, websiteConfigs: $editing.draft.websiteConfigs,
                        triggerGroups: $editing.draft.triggerGroups, triggerWords: $editing.draft.triggerWords,
                        searchText: $triggerSearchText, cleanURL: modeManager.cleanURL
                    )
                }
            }
            if hasSelectedTriggers {
                ModeTriggerSelectionView(
                    appConfigs: $editing.draft.appConfigs, websiteConfigs: $editing.draft.websiteConfigs,
                    triggerGroups: $editing.draft.triggerGroups, triggerWords: $editing.draft.triggerWords,
                    installedApps: modeWarmupStore.installedApps, cleanURL: modeManager.cleanURL,
                    loadInstalledAppsIfNeeded: modeWarmupStore.refreshInstalledApps
                )
            } else {
                Text("按应用、网站或开头的触发词选择这个模式。")
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if draft.outputMode != .respond && draft.outputMode != .voiceCommand {
                Divider()
                Toggle(isOn: $editing.draft.isDefault) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("设为默认模式").font(.body.weight(.medium))
                        Text("没有匹配到应用或网站时使用。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .toggleStyle(.switch)
                .controlSize(.small)
            }
            Divider()
            Button { navigation.openShortcuts() } label: {
                HStack {
                    Text(commonKey == nil ? "设置通用录音键" : "通用录音键")
                    Spacer(minLength: 4)
                    if let commonKey {
                        ShortcutVisualization(shortcut: commonKey, isRecording: false, isCompact: true)
                    }
                    Image(systemName: "chevron.right").font(.caption.weight(.semibold))
                }
                .foregroundStyle(WorkspaceSurface.iris)
                .frame(minHeight: 25)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("在通用快捷键中设置自动选择模式的录音键")
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(WorkspaceSurface(radius: 14))
    }

    // MARK: - Processing and output

    private func postProcessingStageCard(cardWidth: CGFloat) -> some View {
        let gridColumnCount = cardWidth >= 432 ? 3 : 2
        let columns = Array(repeating: GridItem(.flexible(), spacing: 8), count: gridColumnCount)

        return PipelineStageCard(
            title: "处理与输出",
            symbol: "text.alignleft",
            tint: currentWorkflow == .dictation ? AppTheme.Accent.primary : currentWorkflow.tintColor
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
                        text: "将识别原文粘贴到光标处，跳过 AI 处理。"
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
                    scriptDestinationPicker
                    if draft.usesActionLibrary, let library = Binding($editing.draft.actionLibrary) {
                        VoiceActionLibraryEditor(library: library, modes: modeManager.configurations,
                                                 provider: configuredSelectedAIProvider, model: draft.selectedAIModel)
                        Divider().opacity(0.4)
                        aiModelConfigurationBlock(allowVoiceInkRefine: false, advancedTitle: "")
                    } else {
                        ModeScriptEditorSection(
                            sourceKind: $editing.draft.customCommandSourceKind,
                            inlineCommand: $editing.draft.customCommand,
                            scriptFilePath: $editing.draft.customScriptFilePath,
                            scriptArguments: $editing.draft.customScriptArguments,
                            appleShortcutName: $editing.draft.appleShortcutName,
                            appleShortcutOutputHandling: $editing.draft.appleShortcutOutputHandling,
                            timeLimits: $editing.draft.commandTimeLimits,
                            usesParameters: draft.usesScriptParameters,
                            useReminder: useReminderTemplate
                        )
                        .onChange(of: draft.isReminder) { _, isReminder in
                            if isReminder { useReminderTemplate() }
                        }

                        Divider().opacity(0.4)

                        scriptInputControls
                    }
                }
            }
        }
    }

    private var scriptDestinationPicker: some View {
        Picker("如何选择动作", selection: Binding(
            get: { draft.usesActionLibrary },
            set: { automatic in
                guard draft.usesActionLibrary != automatic else { return }
                if automatic {
                    var library = draft.actionLibrary ?? VoiceActionLibrary()
                    library.isSelected = true
                    library.preprocessFixedInput = draft.isAIEnhancementEnabled
                    draft.actionLibrary = library
                    draft.isAIEnhancementEnabled = true
                    draft.applyAddModeDefaults(snapshot: warmupSnapshot)
                } else {
                    draft.actionLibrary?.isSelected = false
                    draft.isAIEnhancementEnabled = draft.usesScriptParameters || draft.actionLibrary?.preprocessFixedInput == true
                }
            }
        )) {
            Text("指定脚本或快捷指令").tag(false)
            Text("AI 自动选择").tag(true)
        }
        .labelsHidden().pickerStyle(.segmented)
    }

    private func useReminderTemplate() {
        draft.customCommandSourceKind = .inlineScript
        draft.customCommand = ScriptReminder.source
        draft.scriptParameterSchema = .reminder
        draft.isAIEnhancementEnabled = true
        draft.applyAddModeDefaults(snapshot: warmupSnapshot)
    }

    private enum ScriptInput: String { case original, processed, parameters }

    @ViewBuilder private var scriptInputControls: some View {
        let selection = Binding<ScriptInput>(
            get: { draft.usesScriptParameters ? .parameters : (draft.isAIEnhancementEnabled ? .processed : .original) },
            set: { input in
                if let schema = draft.scriptParameterSchema { retainedSchema = schema }
                draft.scriptParameterSchema = input == .parameters ? retainedSchema : nil
                draft.isAIEnhancementEnabled = input != .original
                if input == .parameters {
                    draft.applyAddModeDefaults(snapshot: warmupSnapshot)
                } else if input == .processed {
                    ensureAIProviderAndPrompt(requiresGeneralLLM: false, preferredPromptId: nil)
                }
            }
        )
        if !draft.isReminder {
            Picker("脚本输入", selection: selection) {
                Text("识别原文").tag(ScriptInput.original)
                Text("AI 处理文字").tag(ScriptInput.processed)
                Text("AI 提取参数").tag(ScriptInput.parameters)
            }
            .labelsHidden()
            .pickerStyle(.segmented)
        }
        if draft.usesScriptParameters {
            ScriptParameterEditor(draft: $editing.draft, useReminder: useReminderTemplate)
        }
        if draft.isAIEnhancementEnabled {
            aiModelConfigurationBlock(allowVoiceInkRefine: !draft.usesScriptParameters, advancedTitle: "预处理提示词与上下文")
        }
        if draft.usesScriptParameters, let command = draft.makeCustomCommand() {
            ScriptParameterTrial(command: command, provider: configuredSelectedAIProvider, model: draft.selectedAIModel)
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
                .font(.callout)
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
        let raw = draft.targetTranslationLanguage?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let selectionBinding = Binding<String>(
            get: { raw.isEmpty ? TranslationTargetLanguage.english.rawValue : raw },
            set: { draft.targetTranslationLanguage = $0 }
        )

        return HStack(spacing: 10) {
            Text("目标语言")
                .font(.system(size: 12.5, weight: .semibold))
            Spacer()
            Picker("目标语言", selection: selectionBinding) {
                if !raw.isEmpty, TranslationTargetLanguage(rawValue: raw) == nil {
                    Text(raw).tag(raw)
                }
                ForEach(TranslationTargetLanguage.allCases) { language in
                    Text(language.displayName).tag(language.rawValue)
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
            let providerBinding = Binding<AIProvider?>(
                get: { configuredSelectedAIProvider },
                set: { newValue in
                    guard let newValue else { return }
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
                        if configuredSelectedAIProvider == nil {
                            Text("请选择服务商").tag(nil as AIProvider?)
                        }
                        ForEach(providerOptions, id: \.self) { provider in
                            Text(provider.rawValue).tag(Optional(provider))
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

                    if provider != .voiceInkRefine && !draft.usesScriptParameters && !draft.usesActionLibrary {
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
                Picker("提示词", selection: $editing.draft.selectedPromptId) {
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
            Toggle(isOn: $editing.draft.useSelectedTextContext) {
                HStack(spacing: 4) {
                    Text("读取选中文字")
                        .font(.system(size: 12))
                    InfoTip("仅通过辅助功能获取当前选中文字并发送给所选 AI。无法读取时跳过。")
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
            Picker("粘贴后自动发送", selection: $editing.draft.autoSendKey) {
                ForEach(FinishAndSendKey.allCases, id: \.self) { key in
                    Text(key == .none ? "关闭" : key.displayName).tag(key)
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

        editing.begin(providers: warmupSnapshot.connectedAIProviders)
    }

    private func commitNewMode() {
        let candidate = editing.validate(providers: warmupSnapshot.connectedAIProviders)
        let errors = editing.errors
        guard errors.isEmpty else {
            validationErrors = errors
            showValidationAlert = true
            return
        }

        modeManager.addConfiguration(candidate)
        didCreateNewMode = true
        onCreated(candidate)
    }

    private func handleDisappear() {
        editing.cancelSave()
        if mode.isAdding {
            cleanupDraftShortcutIfNeeded()
        } else {
            editing.flush(providers: warmupSnapshot.connectedAIProviders)
        }
    }

    private func cleanupDraftShortcutIfNeeded() {
        guard mode.isAdding, !didCreateNewMode else { return }
        ShortcutStore.removeShortcutStorage(for: .mode(draft.id))
    }
}
