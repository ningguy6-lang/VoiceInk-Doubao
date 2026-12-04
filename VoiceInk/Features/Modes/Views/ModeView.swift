import SwiftData
import SwiftUI

extension View {
    func placeholder<Content: View>(
        when shouldShow: Bool,
        alignment: Alignment = .center,
        @ViewBuilder placeholder: () -> Content
    ) -> some View {
        ZStack(alignment: alignment) {
            placeholder().opacity(shouldShow ? 1 : 0)
            self
        }
    }
}

enum ConfigurationMode: Hashable {
    case add
    case addFromBlueprint(QuickModeBlueprint)
    case edit(ModeConfig)

    var isAdding: Bool {
        switch self {
        case .add, .addFromBlueprint:
            return true
        case .edit:
            return false
        }
    }

    func hash(into hasher: inout Hasher) {
        switch self {
        case .add:
            hasher.combine(0)
        case .addFromBlueprint(let blueprint):
            hasher.combine(2)
            hasher.combine(blueprint)
        case .edit(let config):
            hasher.combine(1)
            hasher.combine(config.id)
        }
    }

    static func == (lhs: ConfigurationMode, rhs: ConfigurationMode) -> Bool {
        switch (lhs, rhs) {
        case (.add, .add):
            return true
        case (.addFromBlueprint(let lhsBlueprint), .addFromBlueprint(let rhsBlueprint)):
            return lhsBlueprint == rhsBlueprint
        case (.edit(let lhsConfig), .edit(let rhsConfig)):
            return lhsConfig.id == rhsConfig.id
        default:
            return false
        }
    }
}

enum ConfigurationType {
    case application
    case website
}

struct ModeView: View {
    @StateObject private var modeManager = ModeManager.shared
    @StateObject private var modeWarmupStore = ModeFormWarmupStore.shared
    @EnvironmentObject private var enhancementService: AIEnhancementService
    @EnvironmentObject private var aiService: AIService
    @EnvironmentObject private var transcriptionModelManager: TranscriptionModelManager
    @EnvironmentObject private var recordingShortcutManager: RecordingShortcutManager
    @EnvironmentObject private var mainWindowNavigation: MainWindowNavigation

    @State private var selectedModeId: UUID?
    @State private var creatingMode: ConfigurationMode?
    @State private var creatingSessionID = UUID()
    @State private var isReorderPanelPresented = false
    @State private var shortcutRefreshToken = 0

    private var recommendedBlueprints: [QuickModeBlueprint] {
        QuickModeBlueprint.featuredCards.filter { blueprint in
            !modeManager.configurations.contains(where: { blueprint.matchesExisting($0) })
        }
    }

    private var selectedConfig: ModeConfig? {
        if let selectedModeId,
            let match = modeManager.configurations.first(where: { $0.id == selectedModeId })
        {
            return match
        }
        return modeManager.currentEffectiveConfiguration ?? modeManager.configurations.first
    }

    private var primaryShortcutLabel: String {
        if recordingShortcutManager.primaryRecordingShortcut == .custom,
            let shortcut = ShortcutStore.shortcut(for: .primaryRecording)
        {
            return shortcut.displayString
        }
        return "未设置"
    }

    private var splitShortcutLabel: String {
        _ = shortcutRefreshToken
        return ShortcutAction.effectiveSplitInstructionShortcut()?.displayString ?? "未设置"
    }

    var body: some View {
        VStack(spacing: 0) {
            workspaceHeader

            if modeManager.configurations.isEmpty && creatingMode == nil {
                emptyWorkspaceView
            } else {
                modeSelectorRail

                Divider().opacity(0.45)

                if let creatingMode {
                    ModePipelineEditorView(
                        mode: creatingMode,
                        modeManager: modeManager,
                        onCreated: { created in
                            self.creatingMode = nil
                            selectedModeId = created.id
                        },
                        onCancelCreation: {
                            self.creatingMode = nil
                        },
                        onDuplicate: duplicateMode,
                        onDelete: deleteMode
                    )
                    .environmentObject(modeWarmupStore)
                    .id(creatingSessionID)
                } else if let selectedConfig {
                    ModePipelineEditorView(
                        mode: .edit(selectedConfig),
                        modeManager: modeManager,
                        onCreated: { _ in },
                        onCancelCreation: {},
                        onDuplicate: duplicateMode,
                        onDelete: deleteMode
                    )
                    .environmentObject(modeWarmupStore)
                    .id(selectedConfig.id)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .sidePanel(
            isPresented: $isReorderPanelPresented,
            width: 380,
            dismissOnExitCommand: true
        ) {
            ModeSettingsPanelView(modeManager: modeManager) {
                isReorderPanelPresented = false
            }
        }
        .onAppear {
            modeWarmupStore.configure(
                aiService: aiService,
                enhancementService: enhancementService,
                transcriptionModelManager: transcriptionModelManager
            )
            syncSelectionOnAppear()
        }
        .onChange(of: mainWindowNavigation.focusedModeId) { _, targetId in
            guard let targetId else { return }
            creatingMode = nil
            selectedModeId = targetId
            mainWindowNavigation.focusedModeId = nil
        }
        .onReceive(NotificationCenter.default.publisher(for: ShortcutStore.shortcutDidChange)) { _ in
            shortcutRefreshToken += 1
        }
    }

    // MARK: - Top Header

    private var workspaceHeader: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("工作台")
                    .font(.system(size: 20, weight: .bold))
                    .foregroundStyle(.primary)

                Text("选中模式即可按「触发方式 → 语音识别 → 后处理与输出」直观配置，修改实时生效")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 10)

            Button {
                mainWindowNavigation.navigate(to: .shortcuts)
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "command")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(AppTheme.Accent.primary)
                    Text("主录音 \(primaryShortcutLabel) · 指令切分 \(splitShortcutLabel)")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(
                    Capsule().fill(AppTheme.Surface.control.opacity(0.75))
                )
                .overlay(
                    Capsule().strokeBorder(AppTheme.Border.control.opacity(0.45), lineWidth: 0.75)
                )
            }
            .buttonStyle(.plain)
            .help("前往「快捷键」总控页调整主快捷键、模式键位与指令切分键")
            .id(shortcutRefreshToken)

            addModeMenu

            Button {
                isReorderPanelPresented = true
            } label: {
                Label("排序", systemImage: "arrow.up.arrow.down")
                    .font(.system(size: 12, weight: .medium))
            }
            .buttonStyle(.bordered)
            .controlSize(.regular)
            .help("调整模式匹配优先级顺序")
        }
        .padding(.horizontal, 20)
        .padding(.top, 14)
        .padding(.bottom, 10)
    }

    private var addModeMenu: some View {
        Menu {
            Button {
                startCreating(.add)
            } label: {
                Label("新建空白模式", systemImage: "plus")
            }

            Divider()

            ForEach(QuickModeBlueprint.allCases) { blueprint in
                Button {
                    startCreating(.addFromBlueprint(blueprint))
                } label: {
                    Label(blueprint.menuTitle, systemImage: blueprint.workflow.iconName)
                }
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "plus")
                    .font(.system(size: 11.5, weight: .bold))
                Text("新建模式")
                    .font(.system(size: 12.5, weight: .semibold))
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(AppTheme.Accent.primary)
            )
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("新建空白模式或从常用模板快速创建")
    }

    // MARK: - Mode Selector Rail

    private var modeSelectorRail: some View {
        VStack(alignment: .leading, spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(modeManager.configurations) { config in
                        let isSelected = creatingMode == nil && selectedConfig?.id == config.id
                        let isEffective = modeManager.currentEffectiveConfiguration?.id == config.id
                        let shortcutText = ShortcutStore.shortcut(for: .mode(config.id))?.displayString

                        ModeRailCard(
                            config: config,
                            badgeLabel: config.postProcessingBadgeLabel(prompts: enhancementService.allPrompts),
                            shortcutText: shortcutText,
                            isSelected: isSelected,
                            isEffective: isEffective
                        ) {
                            creatingMode = nil
                            selectedModeId = config.id
                        }
                        .contextMenu {
                            if config.isEnabled {
                                Button("设为当前激活") {
                                    modeManager.setActiveConfiguration(config)
                                }
                            }
                            if !config.isDefault && config.outputMode != .respond && config.outputMode != .voiceCommand {
                                Button("设为默认模式") {
                                    modeManager.setAsDefault(configId: config.id)
                                }
                            }
                            Button("复制模式") {
                                duplicateMode(config.id)
                            }
                            if !config.isDefault {
                                Divider()
                                Button(config.isEnabled ? "停用模式" : "启用模式") {
                                    if config.isEnabled {
                                        modeManager.disableConfiguration(with: config.id)
                                    } else {
                                        modeManager.enableConfiguration(with: config.id)
                                    }
                                }
                                Button("删除模式", role: .destructive) {
                                    _ = deleteMode(config.id)
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 2)
            }
            .id(shortcutRefreshToken)

            if !recommendedBlueprints.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        Text("快速新增：")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.tertiary)

                        ForEach(recommendedBlueprints) { blueprint in
                            Button {
                                startCreating(.addFromBlueprint(blueprint))
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: blueprint.workflow.iconName)
                                        .font(.system(size: 10, weight: .semibold))
                                        .foregroundStyle(blueprint.workflow.tintColor)
                                    Text(blueprint.cardTitle)
                                        .font(.system(size: 11.5, weight: .medium))
                                        .foregroundStyle(.primary)
                                    Image(systemName: "plus")
                                        .font(.system(size: 9.5, weight: .bold))
                                        .foregroundStyle(.tertiary)
                                }
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4)
                                .background(
                                    Capsule().fill(AppTheme.Surface.control.opacity(0.7))
                                )
                                .overlay(
                                    Capsule().strokeBorder(AppTheme.Border.control.opacity(0.45), lineWidth: 0.75)
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 20)
                }
            }
        }
        .padding(.bottom, 10)
    }

    // MARK: - Empty State

    private var emptyWorkspaceView: some View {
        VStack(spacing: 18) {
            Spacer()

            Image(systemName: "sparkles.square.fill.on.square")
                .font(.system(size: 46, weight: .regular))
                .foregroundStyle(.secondary.opacity(0.65))

            VStack(spacing: 6) {
                Text("创建你的第一个语音工作流模式")
                    .font(.system(size: 19, weight: .semibold))
                Text("按「触发方式 → 语音识别 → 后处理与输出」自由组合听写、润色、翻译、问答、快捷指令与脚本。")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }

            HStack(spacing: 10) {
                ForEach(QuickModeBlueprint.featuredCards) { blueprint in
                    Button {
                        startCreating(.addFromBlueprint(blueprint))
                    } label: {
                        Label(blueprint.cardTitle, systemImage: blueprint.workflow.iconName)
                    }
                    .buttonStyle(.bordered)
                }
            }

            Spacer()
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Helpers

    private func syncSelectionOnAppear() {
        if let focused = mainWindowNavigation.focusedModeId,
            modeManager.configurations.contains(where: { $0.id == focused })
        {
            selectedModeId = focused
            mainWindowNavigation.focusedModeId = nil
            return
        }

        if selectedModeId == nil || !modeManager.configurations.contains(where: { $0.id == selectedModeId }) {
            selectedModeId = modeManager.currentEffectiveConfiguration?.id ?? modeManager.configurations.first?.id
        }
    }

    private func startCreating(_ mode: ConfigurationMode) {
        creatingSessionID = UUID()
        creatingMode = mode
    }

    private func duplicateMode(_ id: UUID) {
        if let copy = modeManager.duplicateConfiguration(with: id) {
            creatingMode = nil
            selectedModeId = copy.id
        }
    }

    private func deleteMode(_ id: UUID) -> ModeRemovalResult {
        let result = modeManager.removeConfiguration(with: id)
        if case .removed = result {
            if selectedModeId == id {
                selectedModeId = modeManager.currentEffectiveConfiguration?.id ?? modeManager.configurations.first?.id
            }
        }
        return result
    }
}

private struct ModeRailCard: View {
    let config: ModeConfig
    let badgeLabel: String
    let shortcutText: String?
    let isSelected: Bool
    let isEffective: Bool
    let action: () -> Void

    @State private var isHovering = false

    private var workflowTint: Color {
        config.workflowKind == .dictation ? AppTheme.Accent.primary : config.workflowKind.tintColor
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                ModeIconView(icon: config.icon, size: config.icon.kind == .emoji ? 16 : 13.5)
                    .frame(width: 28, height: 28)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(isSelected ? workflowTint.opacity(0.16) : AppTheme.Surface.subtle)
                    )

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        Text(config.name)
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)

                        if config.isDefault {
                            Text("默认")
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 4.5)
                                .padding(.vertical, 1)
                                .background(Capsule().fill(AppTheme.Surface.subtle))
                        } else if !config.isEnabled {
                            Text("已停用")
                                .font(.system(size: 9.5, weight: .medium))
                                .foregroundStyle(.tertiary)
                        }

                        if isEffective {
                            Circle()
                                .fill(AppTheme.Status.positive)
                                .frame(width: 6, height: 6)
                                .help("当前生效模式")
                        }
                    }

                    HStack(spacing: 5) {
                        Circle()
                            .fill(workflowTint)
                            .frame(width: 5.5, height: 5.5)

                        Text(badgeLabel)
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }

                if let shortcutText, !shortcutText.isEmpty {
                    Text(shortcutText)
                        .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                        .foregroundStyle(isSelected ? workflowTint : .secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2.5)
                        .background(
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .fill(isSelected ? workflowTint.opacity(0.14) : AppTheme.Surface.subtle)
                        )
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(minWidth: 168, maxWidth: 260, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(
                        isSelected
                            ? workflowTint.opacity(0.10)
                            : (isHovering ? AppTheme.Surface.controlActive : AppMaterialCardBackground.fill)
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(
                        isSelected ? workflowTint.opacity(0.60) : AppTheme.Border.card,
                        lineWidth: isSelected ? 1.4 : 0.9
                    )
            )
            .opacity(config.isEnabled ? 1 : 0.62)
            .contentShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            isHovering = hovering
        }
    }
}

struct SectionHeader: View {
    let title: LocalizedStringKey

    var body: some View {
        Text(title)
            .font(.system(size: 16, weight: .bold))
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.bottom, 8)
    }
}
