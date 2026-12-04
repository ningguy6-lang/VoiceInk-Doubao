import AppKit
import SwiftUI
import UniformTypeIdentifiers

enum ModelFilter: String, CaseIterable, Identifiable {
    case speechRecognition = "ASR"
    case aiEnhancement = "LLM"
    case custom = "Custom"

    var id: String { self.rawValue }

    var title: String {
        switch self {
        case .speechRecognition:
            return "语音识别（听）"
        case .aiEnhancement:
            return "AI 后处理（想）"
        case .custom:
            return "自定义接口"
        }
    }

    var iconName: String {
        switch self {
        case .speechRecognition:
            return "waveform"
        case .aiEnhancement:
            return "sparkles"
        case .custom:
            return "wrench.and.screwdriver"
        }
    }
}

struct ModelManagementView: View {
    @EnvironmentObject private var aiService: AIService
    @EnvironmentObject private var whisperModelManager: WhisperModelManager
    @EnvironmentObject private var transcriptionModelManager: TranscriptionModelManager
    @ObservedObject private var modeManager = ModeManager.shared
    @StateObject private var customModelManager = CustomCloudModelManager.shared
    @StateObject private var customAIProviderManager = CustomAIProviderManager.shared
    @ObservedObject private var warmupCoordinator = WhisperModelWarmupCoordinator.shared
    private let voiceInkRefineService = VoiceInkRefineService.shared

    @State private var selectedFilter: ModelFilter = .speechRecognition
    @State private var activePanel: ModelManagementPanel?

    @State private var isShowingDeleteAlert = false
    @State private var alertTitle = ""
    @State private var alertMessage = ""
    @State private var deleteActionClosure: () -> Void = {}

    private enum ModelManagementPanel {
        case settings
        case cloudProvider(ProviderDescriptor)
        case customTranscriptionModel(CustomCloudModel?)
        case customEnhancementModel(CustomAIProviderConfig?)
    }

    private var isSettingsPanelOpen: Bool {
        if case .settings? = activePanel { return true }
        return false
    }

    private var isPanelOpen: Bool {
        activePanel != nil
    }

    private var selectedCloudProviderID: String? {
        if case .cloudProvider(let descriptor)? = activePanel {
            return descriptor.id
        }
        return nil
    }

    private func closePanel() {
        activePanel = nil
    }

    private func toggleSettingsPanel() {
        activePanel = isSettingsPanelOpen ? nil : .settings
    }

    private func openCloudProviderPanel(_ descriptor: ProviderDescriptor) {
        activePanel = .cloudProvider(descriptor)
    }

    private func openCustomTranscriptionModelPanel(_ model: CustomCloudModel? = nil) {
        activePanel = .customTranscriptionModel(model)
    }

    private func openCustomEnhancementModelPanel(_ provider: CustomAIProviderConfig? = nil) {
        activePanel = .customEnhancementModel(provider)
    }

    private var activeModesUsingTranscriptionSummary: String {
        let count = transcriptionModelManager.usableModels.count
        guard count > 0 else { return "尚未配置可用识别模型" }
        let activeModelName = modeManager.currentEffectiveConfiguration
            .flatMap { mode in
                switch ModeRuntimeResolver.transcriptionModelResolution(
                    mode: mode,
                    transcriptionModelManager: transcriptionModelManager
                ) {
                case .available(_, let model):
                    return model.displayName
                default:
                    return nil
                }
            }
        if let activeModelName {
            return "共 \(count) 个可用 · 当前模式正用「\(activeModelName)」"
        }
        return "共 \(count) 个识别模型已就绪"
    }

    private var connectedAISummary: String {
        let providers = aiService.connectedProviders
        guard !providers.isEmpty else { return "未连接任何 AI 后处理服务" }
        let names = providers.prefix(3).map(\.rawValue).joined(separator: "、")
        let suffix = providers.count > 3 ? " 等 \(providers.count) 家" : ""
        return "已连接：\(names)\(suffix)"
    }

    var body: some View {
        VStack(spacing: 0) {
            headerSection

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    statusOverviewStrip

                    if SystemArchitecture.isIntelMac {
                        intelMacWarningBanner
                    }

                    availableModelsSection
                }
                .padding(.horizontal, 24)
                .padding(.top, 16)
                .padding(.bottom, 28)
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 600, minHeight: 500)
        .sidePanel(
            isPresented: .init(
                get: { isPanelOpen },
                set: { if !$0 { closePanel() } }
            )
        ) {
            modelPanelContent
        }
        .alert(isPresented: $isShowingDeleteAlert) {
            Alert(
                title: Text(alertTitle),
                message: Text(alertMessage),
                primaryButton: .destructive(Text("删除"), action: deleteActionClosure),
                secondaryButton: .cancel(Text("取消"))
            )
        }
    }

    private var headerSection: some View {
        AppScreenHeader(
            title: "模型中心",
            infoMessage: "分别管理负责听清语音的「语音识别模型」与负责润色/翻译/问答/指令的「AI 后处理模型」，配置后可在工作台任意模式中选用。"
        ) {
            settingsButton
        }
    }

    private var statusOverviewStrip: some View {
        HStack(spacing: 10) {
            overviewBadgeCard(
                icon: "waveform",
                tint: Color(nsColor: .systemTeal),
                title: "语音识别（ASR）",
                detail: activeModesUsingTranscriptionSummary,
                isActive: selectedFilter == .speechRecognition
            ) {
                withAnimation(.easeInOut(duration: 0.16)) {
                    selectedFilter = .speechRecognition
                    activePanel = nil
                }
            }

            overviewBadgeCard(
                icon: "sparkles",
                tint: Color(nsColor: .systemPurple),
                title: "AI 后处理（LLM）",
                detail: connectedAISummary,
                isActive: selectedFilter == .aiEnhancement
            ) {
                withAnimation(.easeInOut(duration: 0.16)) {
                    selectedFilter = .aiEnhancement
                    activePanel = nil
                }
            }
        }
    }

    private func overviewBadgeCard(
        icon: String,
        tint: Color,
        title: String,
        detail: String,
        isActive: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(tint)
                    .frame(width: 30, height: 30)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(tint.opacity(0.14))
                    )

                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(.primary)
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 4)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(isActive ? tint.opacity(0.08) : AppMaterialCardBackground.fill)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(isActive ? tint.opacity(0.45) : AppTheme.Border.card, lineWidth: isActive ? 1.25 : 0.9)
            )
            .contentShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var modelPanelContent: some View {
        switch activePanel {
        case .settings:
            settingsPanelContent
        case .cloudProvider(let descriptor):
            ProviderDetailPanel(descriptor: descriptor, onClose: closePanel)
                .environmentObject(aiService)
                .environmentObject(transcriptionModelManager)
                .id(descriptor.id)
        case .customTranscriptionModel(let model):
            CustomTranscriptionModelEditorPanel(
                editingModel: model,
                customModelManager: customModelManager,
                onClose: closePanel,
                onSave: {
                    transcriptionModelManager.refreshAllAvailableModels()
                    closePanel()
                }
            )
        case .customEnhancementModel(let provider):
            CustomEnhancementModelEditorPanel(
                editingProvider: provider,
                manager: customAIProviderManager,
                onClose: closePanel,
                onSave: closePanel
            )
        case nil:
            EmptyView()
        }
    }

    private var settingsPanelContent: some View {
        VStack(spacing: 0) {
            AppPanelHeader(title: "模型高级设置", onClose: closePanel)

            ModelSettingsPanel()
        }
    }

    private var availableModelsSection: some View {
        VStack(alignment: .leading, spacing: 18) {
            modelFilterPicker

            switch selectedFilter {
            case .speechRecognition:
                speechRecognitionSection
            case .aiEnhancement:
                aiEnhancementSection
            case .custom:
                CustomProviderManagementView(
                    customModelManager: customModelManager,
                    customAIProviderManager: customAIProviderManager,
                    onAddTranscriptionModel: {
                        openCustomTranscriptionModelPanel()
                    },
                    onEditTranscriptionModel: { model in
                        openCustomTranscriptionModelPanel(model)
                    },
                    onDeleteTranscriptionModel: { model in
                        confirmDeleteCustomModel(model)
                    },
                    onAddEnhancementModel: {
                        openCustomEnhancementModelPanel()
                    },
                    onEditEnhancementModel: { provider in
                        openCustomEnhancementModelPanel(provider)
                    },
                    onDeleteEnhancementModel: { provider in
                        confirmDeleteCustomEnhancementModel(provider)
                    }
                )
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var modelFilterPicker: some View {
        HStack(spacing: 10) {
            ForEach(ModelFilter.allCases, id: \.self) { filter in
                Button(action: {
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) {
                        selectedFilter = filter
                    }
                    activePanel = nil
                }) {
                    HStack(spacing: 6) {
                        Image(systemName: filter.iconName)
                            .font(.system(size: 12, weight: .semibold))
                        Text(filter.title)
                            .font(.system(size: 13.5, weight: selectedFilter == filter ? .semibold : .medium))
                    }
                    .foregroundColor(selectedFilter == filter ? .primary : .primary.opacity(0.68))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(
                        AppMaterialCardBackground(isSelected: selectedFilter == filter, cornerRadius: 20)
                    )
                }
                .buttonStyle(PlainButtonStyle())
            }
        }
    }

    private var settingsButton: some View {
        AppIconButton(
            systemName: "gearshape.fill",
            help: "模型高级设置"
        ) {
            toggleSettingsPanel()
        }
    }

    // MARK: - Speech Recognition (ASR)

    private var speechRecognitionSection: some View {
        VStack(alignment: .leading, spacing: 22) {
            CloudProviderManagementView(
                selectedProviderID: selectedCloudProviderID,
                capabilityFilter: .transcriptionOnly,
                onSelectProvider: openCloudProviderPanel
            )
            .environmentObject(aiService)
            .environmentObject(transcriptionModelManager)

            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("本机离线识别模型")
                        .font(.system(size: 14.5, weight: .semibold))
                    Text("完全在本地运行，无需联网；包含 Apple 系统语音、Whisper 与 FluidAudio 模型。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                ForEach(appleSpeechModels, id: \.id) { model in
                    localModelCard(model)
                }

                ForEach(downloadableLocalModels, id: \.id) { model in
                    localModelCard(model)
                }

                importLocalModelButton
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - AI Enhancement (LLM)

    private var aiEnhancementSection: some View {
        VStack(alignment: .leading, spacing: 22) {
            CloudProviderManagementView(
                selectedProviderID: selectedCloudProviderID,
                capabilityFilter: .enhancementOnly,
                onSelectProvider: openCloudProviderPanel
            )
            .environmentObject(aiService)
            .environmentObject(transcriptionModelManager)

            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("本机 AI 后处理引擎")
                        .font(.system(size: 14.5, weight: .semibold))
                    Text("可在本地运行润色模型、Ollama 服务或自定义 CLI 命令行工具。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                VoiceInkRefineModelCardView(
                    service: voiceInkRefineService,
                    deleteAction: deleteVoiceInkRefineModel
                )

                LocalEnhancementServiceManagementView()
                    .environmentObject(aiService)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func localModelCard(_ model: any TranscriptionModel) -> some View {
        let isWarming =
            (model as? WhisperModel).map { whisperModel in
                warmupCoordinator.isWarming(modelNamed: whisperModel.name)
            } ?? false

        return ModelCardView(
            model: model,
            isDownloaded: whisperModelManager.availableModels.contains { $0.name == model.name },
            downloadProgress: whisperModelManager.downloadProgress,
            modelURL: whisperModelManager.availableModels.first { $0.name == model.name }?.url,
            isWarming: isWarming,
            deleteAction: {
                deleteLocalModel(model)
            },
            downloadAction: {
                if let whisperModel = model as? WhisperModel {
                    whisperModelManager.startDownload(whisperModel)
                }
            },
            cancelDownloadAction: {
                if let whisperModel = model as? WhisperModel {
                    whisperModelManager.cancelDownload(whisperModel)
                }
            }
        )
    }

    private var importLocalModelButton: some View {
        HStack(spacing: 8) {
            Button(action: { presentImportPanel() }) {
                HStack(spacing: 8) {
                    Image(systemName: "square.and.arrow.down")
                    Text("导入本地 Whisper 模型（.bin）…")
                        .font(.system(size: 12, weight: .semibold))
                }
                .frame(maxWidth: .infinity)
                .padding(14)
                .background(AppMaterialCardBackground(cornerRadius: 10))
            }
            .buttonStyle(.plain)

            InfoTip(
                "可导入自定义的 ggml 格式 Whisper .bin 模型文件。",
                learnMoreURL: "https://tryvoiceink.com/docs/custom-local-whisper-models"
            )
            .help("了解如何导入本地模型")
        }
    }

    private var intelMacWarningBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 14, weight: .semibold))
                .foregroundColor(AppTheme.Status.warningStrong)

            Text("Intel 芯片 Mac 上运行本地大模型性能较慢，建议优先使用云端服务商。")
                .font(.system(size: 12.5, weight: .medium))
                .foregroundColor(.primary.opacity(0.85))

            Spacer()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(AppTheme.Status.warningStrong.opacity(0.08))
        .cornerRadius(8)
    }

    private var localModels: [any TranscriptionModel] {
        transcriptionModelManager.allAvailableModels.filter {
            ($0.provider == .whisper || $0.provider == .nativeApple || $0.provider == .fluidAudio
                || $0.provider == .transcribeCpp)
                && transcriptionModelManager.isAvailableOnCurrentOS($0)
        }
    }

    private var appleSpeechModels: [any TranscriptionModel] {
        localModels.filter { $0.provider == .nativeApple }
    }

    private var downloadableLocalModels: [any TranscriptionModel] {
        localModels.filter { $0.provider != .nativeApple }
    }

    private func deleteLocalModel(_ model: any TranscriptionModel) {
        guard let downloadedModel = whisperModelManager.availableModels.first(where: { $0.name == model.name }) else {
            return
        }

        Task {
            await whisperModelManager.deleteModel(downloadedModel)
        }
    }

    private func confirmDeleteCustomModel(_ model: CustomCloudModel) {
        alertTitle = "删除自定义识别模型"
        alertMessage = "确定要删除自定义识别模型「\(model.displayName)」吗？"
        deleteActionClosure = {
            customModelManager.removeCustomModel(withId: model.id)
            transcriptionModelManager.refreshAllAvailableModels()
        }
        isShowingDeleteAlert = true
    }

    private func deleteVoiceInkRefineModel() {
        Task {
            await voiceInkRefineService.deleteModel()
        }
    }

    private func confirmDeleteCustomEnhancementModel(_ provider: CustomAIProviderConfig) {
        alertTitle = "删除自定义 AI 模型"
        alertMessage = "确定要删除自定义 AI 后处理模型「\(provider.name)」吗？"
        deleteActionClosure = {
            customAIProviderManager.deleteProvider(provider)
        }
        isShowingDeleteAlert = true
    }

    private func presentImportPanel() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.init(filenameExtension: "bin")!]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.resolvesAliases = true
        panel.title = "选择 Whisper ggml .bin 模型文件"
        if panel.runModal() == .OK, let url = panel.url {
            Task { @MainActor in
                await whisperModelManager.importWhisperModel(from: url)
            }
        }
    }
}
