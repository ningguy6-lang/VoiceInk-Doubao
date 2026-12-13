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

struct ModeView: View {
    @StateObject private var modeManager = ModeManager.shared
    @StateObject private var modeWarmupStore = ModeFormWarmupStore.shared
    @EnvironmentObject private var enhancementService: AIEnhancementService
    @EnvironmentObject private var aiService: AIService
    @EnvironmentObject private var transcriptionModelManager: TranscriptionModelManager
    @EnvironmentObject private var mainWindowNavigation: MainWindowNavigation

    @State private var selectedModeId: UUID?
    @State private var editorPreview: ModeEditorPreview?
    @State private var creatingMode: ConfigurationMode?
    @State private var creatingSessionID = UUID()
    @State private var isReorderPanelPresented = false
    @State private var deletionCandidate: ModeConfig?
    @State private var pendingSelection: UUID?
    @State private var shortcutRefreshToken = 0

    private var showingPanel: Binding<Bool> {
        Binding(
            get: { isReorderPanelPresented || mainWindowNavigation.shortcutPanel != nil },
            set: { showing in
                guard !showing else { return }
                isReorderPanelPresented = false
                mainWindowNavigation.shortcutPanel = nil
            }
        )
    }

    private var selectedConfig: ModeConfig? {
        if let selectedModeId,
            let match = modeManager.configurations.first(where: { $0.id == selectedModeId })
        {
            return match
        }
        return modeManager.currentEffectiveConfiguration ?? modeManager.configurations.first
    }

    var body: some View {
        VStack(spacing: 0) {
            workspaceHeader

            if modeManager.configurations.isEmpty && creatingMode == nil {
                emptyWorkspaceView
            } else {
                if creatingMode == nil { modeSelectorRail }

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
                    .onPreferenceChange(ModePreviewKey.self) { editorPreview = $0 }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .disabled(showingPanel.wrappedValue)
        .accessibilityHidden(showingPanel.wrappedValue)
        .sidePanel(isPresented: showingPanel, width: 464, dismissOnExitCommand: true) {
            if isReorderPanelPresented {
                ModeSettingsPanelView(modeManager: modeManager) {
                    isReorderPanelPresented = false
                }
            } else {
                ShortcutsHubView { isReorderPanelPresented = true }
            }
        }
        .onChange(of: mainWindowNavigation.shortcutPanel) { _, target in
            if target != nil { isReorderPanelPresented = false }
        }
        .alert("删除模式", isPresented: Binding(
            get: { deletionCandidate != nil },
            set: { if !$0 { deletionCandidate = nil } }
        ), presenting: deletionCandidate) { candidate in
            Button("取消", role: .cancel) {}
            Button("删除", role: .destructive) { _ = deleteMode(candidate.id) }
        } message: { candidate in
            Text("确定删除「\(candidate.name)」和它的专属按键设置吗？此操作无法撤销。")
        }
        .alert("放弃正在创建的模式？", isPresented: Binding(
            get: { pendingSelection != nil },
            set: { if !$0 { pendingSelection = nil } }
        ), presenting: pendingSelection) { target in
            Button("继续编辑", role: .cancel) {}
            Button("放弃并切换", role: .destructive) {
                creatingMode = nil
                selectedModeId = target
            }
        } message: { _ in
            Text("尚未创建的模式和它的专属按键设置会被丢弃。")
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
            isReorderPanelPresented = false
            mainWindowNavigation.focusedModeId = nil
            if creatingMode != nil {
                pendingSelection = targetId
            } else {
                selectedModeId = targetId
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: ShortcutStore.shortcutDidChange)) { _ in
            shortcutRefreshToken += 1
        }
    }

    // MARK: - Top Header

    private var workspaceHeader: some View {
        HStack(spacing: 10) {
            Text("工作台")
                .font(.system(size: 25, weight: .bold))
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            RunningCommandsMenu()
            Button {
                mainWindowNavigation.openShortcuts()
            } label: {
                Label("通用快捷键", systemImage: "command")
            }
            .help("设置自动选模式的录音键、录音控制和常用操作")
            if modeManager.configurations.count > 1 {
                Button { isReorderPanelPresented = true } label: {
                    Label("调整顺序", systemImage: "arrow.up.arrow.down")
                }
                .help("调整自动匹配优先级和录音中临时切换的顺序")
            }
            addModeMenu.disabled(creatingMode != nil)
        }
        .buttonStyle(.bordered)
        .padding(.horizontal, 20)
        .padding(.top, 14)
        .padding(.bottom, 12)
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
                    Label(blueprint.menuTitle, systemImage: blueprint.icon.value)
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

    private func preview(for config: ModeConfig) -> ModeEditorPreview? {
        guard selectedConfig?.id == config.id, editorPreview?.id == config.id else { return nil }
        return editorPreview
    }

    private var modeSelectorRail: some View {
        let _ = shortcutRefreshToken
        let modes = modeManager.configurations
        return HStack(spacing: 8) {
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 7) {
                        ForEach(modes) { config in
                            ModeRailCard(
                                config: config,
                                preview: preview(for: config),
                                shortcutText: ShortcutStore.shortcut(for: .mode(config.id))?.displayString,
                                isSelected: creatingMode == nil && selectedConfig?.id == config.id,
                                isEffective: modeManager.currentEffectiveConfiguration?.id == config.id
                            ) { selectedModeId = config.id }
                            .id(config.id)
                            .contextMenu { modeActions(for: config) }
                        }
                    }
                    .padding(.vertical, 2)
                }
                .onChange(of: selectedModeId, initial: true) { _, id in
                    if let id { proxy.scrollTo(id, anchor: .center) }
                }
                .onChange(of: editorPreview) { _, preview in
                    if let preview { proxy.scrollTo(preview.id, anchor: .center) }
                }
            }
            if modes.count > 3 {
                Menu {
                    ForEach(modes) { config in
                        Button { selectedModeId = config.id } label: {
                            if config.id == selectedConfig?.id && creatingMode == nil {
                                Label(preview(for: config)?.name ?? config.name, systemImage: "checkmark")
                            } else {
                                Text(config.name)
                            }
                        }
                    }
                } label: {
                    Image(systemName: "list.bullet").frame(width: 26, height: 26)
                }
                .fixedSize()
                .menuStyle(.borderlessButton)
                .help("选择要编辑的模式")
                .accessibilityLabel("全部模式")
            }
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 10)
    }

    @ViewBuilder private func modeActions(for config: ModeConfig) -> some View {
        if config.isEnabled {
            Button("设为当前模式") { modeManager.setActiveConfiguration(config) }
        }
        if !config.isDefault && config.outputMode != .respond && config.outputMode != .voiceCommand {
            Button("设为默认模式") { modeManager.setAsDefault(configId: config.id) }
        }
        Button("复制模式") { duplicateMode(config.id) }
        if !config.isDefault {
            Divider()
            Button(config.isEnabled ? "停用模式" : "启用模式") {
                if config.isEnabled {
                    modeManager.disableConfiguration(with: config.id)
                } else {
                    modeManager.enableConfiguration(with: config.id)
                }
            }
            Button("删除模式", role: .destructive) { deletionCandidate = config }
        }
    }

    // MARK: - Empty State

    private var emptyWorkspaceView: some View {
        VStack(spacing: 18) {
            Spacer()

            Image(systemName: "sparkles.square.fill.on.square")
                .font(.system(size: 46, weight: .regular))
                .foregroundStyle(.secondary.opacity(0.65))

            VStack(spacing: 6) {
                Text("创建第一个模式")
                    .font(.system(size: 19, weight: .semibold))
                Text("从常用模板开始，选好识别模型和输出方式，再设置启动按键。")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }

            FlowLayout(spacing: 10) {
                ForEach(QuickModeBlueprint.featuredCards) { blueprint in
                    Button {
                        startCreating(.addFromBlueprint(blueprint))
                    } label: {
                        Label(blueprint.cardTitle, systemImage: blueprint.icon.value)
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

struct ModeRailCard: View {
    let config: ModeConfig
    let preview: ModeEditorPreview?
    let shortcutText: String?
    let isSelected: Bool
    let isEffective: Bool
    let action: () -> Void
    @State private var hovering = false

    private var name: String { preview?.name ?? config.name }
    private var icon: ModeIcon { preview?.icon ?? config.icon }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                ModeIconView(icon: icon, size: 14).frame(width: 18)
                Text(name)
                    .font(.body.weight(isSelected ? .semibold : .medium))
                    .lineLimit(1).truncationMode(.middle)
                    .frame(maxWidth: 158, alignment: .leading)
                    .fixedSize(horizontal: true, vertical: false)
                if let output = preview?.output {
                    Text(output)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Color.primary.opacity(0.72))
                        .lineLimit(1)
                }
                if preview?.isUnsaved == true {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.caption).foregroundStyle(AppTheme.Status.warningStrong)
                        .accessibilityLabel("尚未保存")
                }
                if config.isDefault {
                    Image(systemName: "star.fill").font(.caption2).foregroundStyle(.secondary)
                        .help("自动匹配的默认模式")
                        .accessibilityLabel("默认模式")
                }
                if !config.isEnabled {
                    Text("停用").font(.caption)
                } else if let shortcutText {
                    Text(shortcutText).font(.caption.weight(.medium))
                        .lineLimit(1)
                        .padding(.horizontal, 5).padding(.vertical, 2)
                        .background(WorkspaceSurface.fill, in: RoundedRectangle(cornerRadius: 5))
                }
                if isEffective {
                    Circle().fill(AppTheme.Status.positive).frame(width: 6, height: 6)
                        .help("当前使用的模式")
                }
            }
            .padding(.horizontal, 11)
            .frame(height: 35)
            .foregroundStyle(isSelected ? WorkspaceSurface.iris : .primary)
            .background {
                let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
                shape.fill(isSelected ? WorkspaceSurface.iris.opacity(0.11)
                           : hovering ? AppTheme.Surface.controlActive : WorkspaceSurface.fill)
                shape.strokeBorder(isSelected ? WorkspaceSurface.iris.opacity(0.62) : AppTheme.Border.card,
                                   lineWidth: isSelected ? 1.2 : 0.7)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .help("编辑「\(name)」" + (preview?.isUnsaved == true ? " · 尚未保存" : "")
              + (isEffective ? " · 当前使用" : ""))
    }
}
