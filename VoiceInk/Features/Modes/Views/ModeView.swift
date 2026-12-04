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
    @State private var activePanel: PanelType?
    @State private var panelID = UUID()

    private enum PanelType {
        case configuration(ConfigurationMode)
        case settings
    }

    private var isPanelOpen: Bool {
        activePanel != nil
    }

    private var recommendedBlueprints: [QuickModeBlueprint] {
        let existingWorkflows = Set(modeManager.configurations.map(\.workflowKind))
        return QuickModeBlueprint.featuredCards.filter { !existingWorkflows.contains($0.workflow) }
    }

    private var headerControls: some View {
        HStack(spacing: 8) {
            addModeMenu
            settingsButton
        }
    }

    private var addModeMenu: some View {
        Menu {
            Button {
                openPanel(mode: .add)
            } label: {
                Label("新建空白模式", systemImage: "plus")
            }

            Divider()

            ForEach(QuickModeBlueprint.allCases) { blueprint in
                Button {
                    openPanel(mode: .addFromBlueprint(blueprint))
                } label: {
                    Label(blueprint.menuTitle, systemImage: blueprint.workflow.iconName)
                }
            }
        } label: {
            Image(systemName: "plus.circle.fill")
                .font(.system(size: 18, weight: .medium))
                .foregroundColor(.primary.opacity(0.7))
                .frame(width: 40, height: 40)
                .background(
                    AppCardBackground(isSelected: false, cornerRadius: AppTheme.Radius.pill)
                )
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Add a new mode")
        .accessibilityLabel("Add a new mode")
    }

    private var settingsButton: some View {
        AppIconButton(
            systemName: "gearshape.fill",
            help: "Modes Settings"
        ) {
            openSettingsPanel()
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            AppScreenHeader(
                title: "Modes",
                infoMessage: "Modes help you set up VoiceInk for different writing tasks, workflows, and scenarios.",
                infoURL: "https://tryvoiceink.com/docs/modes"
            ) {
                headerControls
            }

            Group {
                GeometryReader { geometry in
                    ScrollView {
                        VStack(spacing: 0) {
                            if modeManager.configurations.isEmpty {
                                VStack(spacing: 24) {
                                    Spacer()
                                        .frame(height: geometry.size.height * 0.2)

                                    VStack(spacing: 16) {
                                        Image(systemName: "square.grid.2x2.fill")
                                            .font(.system(size: 48, weight: .regular))
                                            .foregroundColor(.secondary.opacity(0.6))

                                        VStack(spacing: 8) {
                                            Text("Create your first mode")
                                                .font(.system(size: 20, weight: .medium))
                                                .foregroundColor(.primary)

                                            Text(
                                                "Set how VoiceInk transcribes and formats your speech, then start dictating in any app."
                                            )
                                            .font(.system(size: 14))
                                            .foregroundColor(.secondary)
                                            .multilineTextAlignment(.center)
                                            .lineSpacing(2)
                                        }
                                    }

                                    Spacer()
                                }
                                .frame(maxWidth: .infinity)
                                .frame(minHeight: geometry.size.height)
                            } else {
                                VStack(alignment: .leading, spacing: 18) {
                                    shortcutWorkflowBanner

                                    ModeConfigurationsGrid(
                                        modeManager: modeManager,
                                        onEditConfig: { config in
                                            openPanel(mode: .edit(config))
                                        }
                                    )

                                    if !recommendedBlueprints.isEmpty {
                                        quickWorkflowSection
                                    }
                                }
                                .padding(.horizontal, 24)
                                .padding(.vertical, 20)

                                Spacer()
                                    .frame(height: 40)
                            }
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .sidePanel(
            isPresented: .init(
                get: { isPanelOpen },
                set: { if !$0 { closePanel() } }
            ),
            width: 440,
            dismissOnExitCommand: false
        ) {
            switch activePanel {
            case .configuration(let mode)?:
                ModeConfigEditorView(mode: mode, modeManager: modeManager, onDismiss: closePanel)
                    .environmentObject(modeWarmupStore)
                    .id(panelID)
            case .settings?:
                ModeSettingsPanelView(modeManager: modeManager, onDismiss: closePanel)
            case nil:
                EmptyView()
            }
        }
        .onAppear {
            modeWarmupStore.configure(
                aiService: aiService,
                enhancementService: enhancementService,
                transcriptionModelManager: transcriptionModelManager
            )
        }
    }

    private var shortcutWorkflowBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "command")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(AppTheme.Accent.primary)

            Text("不同模式可绑定独立快捷键直接录音；按住录音键说话时，加按模式字母可中途切换后处理，加按指令切分键（默认 ⌥I）可将后文作为对前文的 AI 指令。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(AppTheme.Surface.control.opacity(0.65))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(AppTheme.Border.control.opacity(0.45), lineWidth: 0.75)
        )
    }

    private var quickWorkflowSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Text("快速添加后处理模式")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.secondary)

                Spacer()

                Text("创建后可在卡片右侧直接绑定专属快捷键")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }

            LazyVGrid(
                columns: Array(
                    repeating: GridItem(.flexible(), spacing: 10),
                    count: min(recommendedBlueprints.count, 3)
                ),
                spacing: 10
            ) {
                ForEach(recommendedBlueprints) { blueprint in
                    QuickModeBlueprintCard(blueprint: blueprint) {
                        openPanel(mode: .addFromBlueprint(blueprint))
                    }
                }
            }
        }
    }

    private func openPanel(mode: ConfigurationMode) {
        panelID = UUID()
        activePanel = .configuration(mode)
    }

    private func closePanel() {
        activePanel = nil
    }

    private func openSettingsPanel() {
        activePanel = .settings
    }
}

private struct QuickModeBlueprintCard: View {
    let blueprint: QuickModeBlueprint
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: blueprint.workflow.iconName)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(blueprint.workflow.tintColor)
                        .frame(width: 28, height: 28)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(blueprint.workflow.tintColor.opacity(0.14))
                        )

                    Text(blueprint.cardTitle)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    Spacer(minLength: 4)

                    Image(systemName: "plus")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(isHovering ? blueprint.workflow.tintColor : .secondary)
                }

                Text(blueprint.cardSubtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.leading)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(12)
            .frame(maxWidth: .infinity, minHeight: 84, alignment: .topLeading)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(isHovering ? AppTheme.Surface.controlActive : AppMaterialCardBackground.fill)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(
                        isHovering ? blueprint.workflow.tintColor.opacity(0.45) : AppTheme.Border.card,
                        lineWidth: 1
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(.easeInOut(duration: 0.12)) {
                isHovering = hovering
            }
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
