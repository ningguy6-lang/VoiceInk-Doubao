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
            return "语音识别"
        case .aiEnhancement:
            return "AI 后处理"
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

enum ModelLocation: String, CaseIterable {
    case all = "全部"
    case local = "本机"
    case cloud = "云端"
}

struct ModelManagementView: View {
    @EnvironmentObject private var navigation: MainWindowNavigation
    @State private var location = ModelLocation.all
    @State private var configuredOnly = false
    @State private var query = ""

    @EnvironmentObject private var aiService: AIService
    @EnvironmentObject private var whisperModelManager: WhisperModelManager
    @EnvironmentObject private var transcriptionModelManager: TranscriptionModelManager
    @StateObject private var customModelManager = CustomCloudModelManager.shared
    @StateObject private var customAIProviderManager = CustomAIProviderManager.shared
    @ObservedObject private var warmupCoordinator = WhisperModelWarmupCoordinator.shared
    private let voiceInkRefineService = VoiceInkRefineService.shared

    @State private var selectedFilter: ModelFilter = .speechRecognition
    @State private var activePanel: ModelManagementPanel?
    @State private var showBilling = false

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

    private var isASR: Bool { selectedFilter == .speechRecognition }

    private func handleSearch(_ target: AppSearchDestination?) {
        guard let target else { return }
        var modelQuery = ""
        switch target {
        case .billing:
            closePanel()
            showBilling = true
            navigation.searchDestination = nil
            return
        case .provider(let key):
            guard let provider = ProviderDescriptor.catalog.first(where: { $0.id == key }) else { return }
            selectedFilter = provider.hasTranscription ? .speechRecognition : .aiEnhancement
            location = .cloud
            openCloudProviderPanel(provider)
        case .localModel(let title):
            selectedFilter = .speechRecognition
            location = .local
            modelQuery = title
            closePanel()
        case .modelFilter(let filter):
            selectedFilter = filter
            location = .all
            closePanel()
        case .modelSettings:
            activePanel = .settings
        default: return
        }
        query = modelQuery
        configuredOnly = false
        navigation.searchDestination = nil
    }

    var body: some View {
        VStack(spacing: 0) {
            headerSection

            ModelCatalogToolbar(filter: $selectedFilter, location: $location,
                                configuredOnly: $configuredOnly, query: $query)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 18) {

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
            .id(selectedFilter)
        }
        .onChange(of: navigation.searchDestination, initial: true) { _, destination in
            handleSearch(destination)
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
        .sheet(isPresented: $showBilling) { BillingSheet() }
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
            HStack(spacing: 12) {
                Button { showBilling = true } label: {
                    Label("余额与费用", systemImage: "wallet.pass")
                }
                .buttonStyle(.bordered)
                settingsButton
            }
        }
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
            switch selectedFilter {
            case .speechRecognition, .aiEnhancement:
                catalog
            case .custom:
                CustomProviderManagementView(
                    customModelManager: customModelManager,
                    customAIProviderManager: customAIProviderManager,
                    query: query,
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

    private var settingsButton: some View {
        AppIconButton(
            systemName: "gearshape.fill",
            help: "模型高级设置"
        ) {
            toggleSettingsPanel()
        }
    }

    private func matches(_ text: String) -> Bool {
        AppSearchIndex.matches(text, query: query)
    }

    private var cloudEntries: [ProviderEntry] {
        guard location != .local else { return [] }
        return ProviderDescriptor.catalog.compactMap { descriptor in
            guard isASR ? descriptor.hasTranscription : descriptor.hasEnhancement else { return nil }
            let names = isASR ? descriptor.transcriptionModels.map(\.displayName)
                : descriptor.aiProvider.map { aiService.availableModels(for: $0) } ?? []
            guard matches(([descriptor.displayName, descriptor.searchTerms] + names).joined(separator: " ")) else { return nil }
            let configured = descriptor.hasCredential
            guard !configuredOnly || configured else { return nil }
            return ProviderEntry(descriptor: descriptor, names: names, configured: configured)
        }
        .sorted { $0.configured && !$1.configured }
    }

    private var catalog: some View {
        let providers = cloudEntries
        let offline = isASR && location != .cloud ? localModels : []
        let showAI = !isASR && location != .cloud
        let showRefine = showAI && matches("VoiceInk Refine 本地 润色 离线") && (!configuredOnly || voiceInkRefineService.isAvailableInModes)
        let ollama = showAI && matches("Ollama 本地 服务 " + aiService.availableModels(for: .ollama).joined(separator: " "))
            && (!configuredOnly || aiService.connectedProviders.contains(.ollama))
        let cli = showAI && matches("CLI 本地 命令行 脚本") && (!configuredOnly || aiService.connectedProviders.contains(.localCLI))
        let showImport = isASR && location != .cloud && !configuredOnly && query.isEmpty

        return VStack(alignment: .leading, spacing: 16) {
            if !providers.isEmpty {
                CloudProviderSection(entries: providers, isASR: isASR, selectedID: selectedCloudProviderID,
                                     open: openCloudProviderPanel)
            }
            if !offline.isEmpty || showImport || showRefine || ollama || cli {
                WorkspaceSectionTitle(title: "本机模型与工具", symbol: "desktopcomputer",
                                      detail: isASR ? "下载到本机后可离线识别" : "自定义命令和服务地址可能使用网络")
                    .padding(.top, providers.isEmpty ? 0 : 6)
                ForEach(offline, id: \.id) { model in localModelCard(model) }
                if showImport { importLocalModelButton }
                if showRefine {
                    VoiceInkRefineModelCardView(service: voiceInkRefineService, deleteAction: deleteVoiceInkRefineModel)
                }
                if ollama || cli {
                    LocalEnhancementServiceManagementView(showOllama: ollama, showCLI: cli)
                        .environmentObject(aiService)
                }
            } else if providers.isEmpty {
                ContentUnavailableView {
                    Label("没有匹配的模型", systemImage: "line.3.horizontal.decrease.circle")
                } actions: {
                    Button("清除筛选") { query = ""; location = .all; configuredOnly = false }
                }
                .padding(.top, 48)
            }
        }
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
        transcriptionModelManager.allAvailableModels.filter { model in
            model.provider.isLocalRecognition && transcriptionModelManager.isAvailableOnCurrentOS(model)
                && matches(model.displayName + " " + model.provider.rawValue + " " + model.name + " 本地 离线")
                && (!configuredOnly || transcriptionModelManager.isModelUsable(model))
        }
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

struct ModelCatalogToolbar: View {
    @Binding var filter: ModelFilter
    @Binding var location: ModelLocation
    @Binding var configuredOnly: Bool
    @Binding var query: String

    var body: some View {
        VStack(spacing: 14) {
            HStack(spacing: 12) {
                HStack(spacing: 3) {
                    ForEach(ModelFilter.allCases) { item in
                        Button {
                            filter = item
                            query = ""
                        } label: {
                            Label(item.title, systemImage: item.iconName)
                                .font(.callout.weight(.semibold))
                                .foregroundStyle(filter == item ? WorkspaceSurface.iris : Color.secondary)
                                .padding(.horizontal, 12)
                                .frame(height: 32)
                                .background {
                                    if filter == item { WorkspaceSurface(tint: WorkspaceSurface.iris, radius: 9) }
                                }
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(filter == item ? .isSelected : [])
                    }
                }
                .padding(3)
                .background(AppTheme.Surface.subtle, in: RoundedRectangle(cornerRadius: 12))
                Spacer()
                HStack(spacing: 7) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("搜索模型或服务商", text: $query)
                        .textFieldStyle(.plain)
                        .autocorrectionDisabled()
                    if !query.isEmpty {
                        Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.plain).foregroundStyle(.secondary)
                            .accessibilityLabel("清空搜索")
                    }
                }
                .padding(.horizontal, 10)
                .frame(minWidth: 155, maxWidth: 245, minHeight: 33)
                .background(WorkspaceSurface(radius: 10))
            }
            if filter != .custom {
                HStack(spacing: 6) {
                    ForEach(ModelLocation.allCases, id: \.self) { item in
                        Button { location = item } label: {
                            Text(item.rawValue)
                                .font(.callout.weight(.medium))
                                .foregroundStyle(location == item ? WorkspaceSurface.iris : Color.secondary)
                                .padding(.horizontal, 14).padding(.vertical, 6)
                                .background(location == item ? WorkspaceSurface.iris.opacity(0.12) : .clear, in: Capsule())
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(location == item ? .isSelected : [])
                    }
                    Spacer()
                    Toggle("仅已配置", isOn: $configuredOnly).toggleStyle(.switch).controlSize(.small)
                }
            }
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 12)
        .overlay(alignment: .bottom) { Divider().opacity(0.55) }
    }
}
