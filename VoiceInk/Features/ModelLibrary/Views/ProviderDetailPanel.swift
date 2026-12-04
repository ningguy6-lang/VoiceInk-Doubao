import AppKit
import SwiftUI

struct ProviderDetailPanel: View {
    let descriptor: ProviderDescriptor
    let onClose: () -> Void

    @EnvironmentObject private var aiService: AIService
    @EnvironmentObject private var transcriptionModelManager: TranscriptionModelManager

    @State private var isRefreshingOpenRouterModels = false
    @State private var isRefreshingDeepSeekModels = false
    @AppStorage(DoubaoProvider.enableITNKey) private var doubaoEnableITN = true
    @AppStorage(DoubaoProvider.enablePuncKey) private var doubaoEnablePunc = true
    @AppStorage(DoubaoProvider.enableDDCKey) private var doubaoEnableDDC = true
    @AppStorage(DoubaoProvider.enableNonstreamKey) private var doubaoEnableNonstream = true
    @AppStorage(DoubaoProvider.streamingResourceIDKey) private var doubaoStreamingResourceID =
        DoubaoProvider.seedASRStreamingDurationResourceID

    private var isConfigured: Bool {
        APIKeyManager.shared.hasAPIKey(forProvider: descriptor.providerKey)
    }

    private var iconName: String {
        if descriptor.hasTranscription && descriptor.hasEnhancement { return "rectangle.2.swap" }
        if descriptor.hasTranscription { return "captions.bubble.fill" }
        return "sparkles"
    }

    var body: some View {
        QuickPanelScaffold {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if descriptor.cloudProvider?.modelProvider == .doubao {
                        DoubaoRecordingModePicker(
                            hasFileKey: DoubaoRecognitionRoute.file.hasSavedKey,
                            hasStreamingKey: DoubaoRecognitionRoute.streaming.hasSavedKey
                        )
                        keySection(for: .file)
                        keySection(for: .streaming)
                        doubaoOptionsSection
                    } else {
                        keySection(for: nil)
                            .id(descriptor.id)
                    }

                    if descriptor.hasTranscription {
                        transcriptionModelsSection
                    }

                    if descriptor.hasEnhancement {
                        enhancementModelsSection
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 76)
                .padding(.bottom, 20)
            }
        } header: {
            header
        }
        .onAppear(perform: loadProvider)
        .onChange(of: descriptor.id) { _, _ in
            loadProvider()
        }
    }

    private var header: some View {
        HStack(spacing: 14) {
            ProviderBrandIcon(
                descriptor: descriptor,
                fallbackSystemImage: iconName,
                isSelected: false,
                size: 38,
                iconSize: 18
            )

            Text(descriptor.displayName)
                .font(.headline)
                .fontWeight(.semibold)

            Spacer()

            AppIconButton(
                systemName: "xmark",
                help: "Close",
                size: 28,
                iconSize: 14,
                cornerRadius: AppTheme.Radius.control,
                action: onClose
            )
        }
        .padding(.horizontal, 20)
        .frame(height: QuickPanelMetrics.headerHeight)
    }

    private var doubaoOptionsSection: some View {
        ProviderConfigurationGroup(title: "识别选项") {
            VStack(spacing: 0) {
                doubaoOptionRow(
                    title: "文本规范化（enable_itn）",
                    subtitle: "将口语数字、时间、日期等转为标准格式",
                    isOn: $doubaoEnableITN
                )

                Divider()

                doubaoOptionRow(
                    title: "自动标点（enable_punc）",
                    subtitle: "自动添加中英文标点符号",
                    isOn: $doubaoEnablePunc
                )

                Divider()

                doubaoOptionRow(
                    title: "语义顺滑（enable_ddc）",
                    subtitle: "自动过滤“呃、嗯”等口头禅与口吃重复",
                    isOn: $doubaoEnableDDC
                )

                Divider()

                doubaoOptionRow(
                    title: "流式二遍复核（enable_nonstream）",
                    subtitle: "实时流式出字并结合非流式复核提升最终准确率",
                    isOn: $doubaoEnableNonstream
                )

                Divider()

                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("流式资源 ID")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(.primary)

                        Text("对应火山引擎控制台已开通的流式识别服务版本")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Spacer(minLength: 12)

                    Picker("", selection: $doubaoStreamingResourceID) {
                        Text("Seed 2.0 小时版").tag(DoubaoProvider.seedASRStreamingDurationResourceID)
                        Text("Seed 2.0 并发版").tag(DoubaoProvider.seedASRStreamingConcurrentResourceID)
                        Text("BigASR 1.0 小时版").tag(DoubaoProvider.bigASRStreamingDurationResourceID)
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .controlSize(.small)
                    .frame(maxWidth: 160)
                }
                .padding(.vertical, 9)
            }
            .padding(.horizontal, 12)
            .background(ProviderSurface(cornerRadius: 8))
        }
    }

    private func doubaoOptionRow(
        title: String,
        subtitle: String,
        isOn: Binding<Bool>
    ) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(.primary)

                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 12)

            Toggle("", isOn: isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
        }
        .padding(.vertical, 9)
    }

    private var transcriptionModelsSection: some View {
        let models = descriptor.transcriptionModels

        return ProviderModelListSection(title: "Available Transcription Models") {
            if descriptor.cloudProvider?.modelProvider == .openRouter {
                openRouterCatalogStatus(modelCount: models.count)
            }

            ForEach(Array(models.prefix(8).enumerated()), id: \.element.id) { index, model in
                modelRow(
                    title: model.displayName,
                    subtitle: nil,
                    trailing: nil,
                    systemImage: "captions.bubble.fill"
                )

                if index < min(models.count, 8) - 1 {
                    Divider()
                }
            }

            if models.count > 8 {
                Divider()
                Text("+\(models.count - 8) more transcription models available")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 8)
            }
        }
    }

    @ViewBuilder
    private var enhancementModelsSection: some View {
        if let provider = descriptor.aiProvider {
            let models = aiService.availableModels(for: provider)
            let previewCount = provider == .openRouter ? 5 : 8

            ProviderModelListSection(title: "Available Enhancement Models") {
                if provider == .openRouter {
                    openRouterCatalogStatus(modelCount: models.count)
                } else if provider == .deepSeek {
                    deepSeekCatalogStatus(modelCount: models.count)
                }

                if provider != .openRouter && provider != .deepSeek && models.isEmpty {
                    Text("No models listed.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 8)
                } else {
                    ForEach(Array(models.prefix(previewCount).enumerated()), id: \.offset) { index, model in
                        modelRow(
                            title: model,
                            subtitle: nil,
                            trailing: nil,
                            systemImage: "sparkles"
                        )

                        if index < min(models.count, previewCount) - 1 {
                            Divider()
                        }
                    }

                    if models.count > previewCount {
                        Divider()
                        Text("+\(models.count - previewCount) more enhancement models available")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .padding(.vertical, 8)
                    }
                }

            }
        }
    }

    private func openRouterModelAvailabilityText(for count: Int) -> String {
        if count == 0 {
            return String(localized: "No models loaded.")
        }

        return String(localized: "\(count) models available")
    }

    private func openRouterCatalogStatus(modelCount: Int) -> some View {
        HStack(spacing: 12) {
            Text(openRouterModelAvailabilityText(for: modelCount))
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(modelCount == 0 ? .secondary : .primary)

            Spacer()

            Button {
                refreshOpenRouterModels()
            } label: {
                HStack(spacing: 5) {
                    if isRefreshingOpenRouterModels {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Image(systemName: "arrow.clockwise")
                    }
                    Text(isRefreshingOpenRouterModels ? LocalizedStringKey("Refreshing") : LocalizedStringKey("Refresh"))
                }
                .font(.system(size: 12, weight: .medium))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(isRefreshingOpenRouterModels)
        }
        .padding(.vertical, 8)
    }

    private func deepSeekCatalogStatus(modelCount: Int) -> some View {
        HStack(spacing: 12) {
            Text(
                isConfigured
                    ? openRouterModelAvailabilityText(for: modelCount)
                    : String(localized: "Connect API key to load models from DeepSeek.")
            )
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(modelCount == 0 ? .secondary : .primary)

            Spacer()

            if isConfigured {
                Button {
                    refreshDeepSeekModels()
                } label: {
                    HStack(spacing: 5) {
                        if isRefreshingDeepSeekModels {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Image(systemName: "arrow.clockwise")
                        }
                        Text(isRefreshingDeepSeekModels ? LocalizedStringKey("Refreshing") : LocalizedStringKey("Refresh"))
                    }
                    .font(.system(size: 12, weight: .medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(isRefreshingDeepSeekModels)
            }
        }
        .padding(.vertical, 8)
    }

    private func modelRow(title: String, subtitle: String?, trailing: String?, systemImage: String) -> some View {
        HStack(spacing: 10) {
            modelTypeIcon(systemImage)

            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)

                if let subtitle {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer()

            if let trailing {
                Text(trailing)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 8)
    }

    private func modelTypeIcon(_ systemName: String) -> some View {
        Image(systemName: systemName)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.primary)
            .frame(width: 24, height: 24)
            .background(
                RoundedRectangle(cornerRadius: 6)
                    .fill(AppTheme.Surface.control)
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(AppTheme.Border.control.opacity(0.45), lineWidth: 1)
                    )
            )
    }

    private func keySection(for route: DoubaoRecognitionRoute?) -> some View {
        ProviderAPIKeySection(
            descriptor: descriptor,
            route: route,
            verificationContext: route == .streaming ? doubaoStreamingResourceID : nil,
            verify: { key in await runConnectionCheck(with: key, route: route) },
            onKeyChange: { key in
                if let key, let provider = descriptor.aiProvider, aiService.selectedProvider == provider {
                    aiService.apiKey = key
                    aiService.isAPIKeyValid = true
                }
                if descriptor.aiProvider == .deepSeek {
                    if key == nil {
                        aiService.clearCachedDeepSeekModels()
                    } else {
                        refreshDeepSeekModels()
                    }
                }
                transcriptionModelManager.refreshAllAvailableModels()
                NotificationCenter.default.post(name: .aiProviderKeyChanged, object: nil)
            }
        )
    }

    private func loadProvider() {
        isRefreshingOpenRouterModels = false
        isRefreshingDeepSeekModels = false
        if descriptor.aiProvider == .deepSeek, isConfigured, aiService.availableModels(for: .deepSeek).isEmpty {
            refreshDeepSeekModels()
        }
    }

    private func verificationModel(for provider: AIProvider) -> String {
        let selectedModel = aiService.selectedModel(for: provider)
        let models = aiService.availableModels(for: provider)

        if provider.supportsCustomModelID || models.contains(selectedModel) {
            return selectedModel
        }

        return models.first ?? selectedModel
    }

    private func runConnectionCheck(with key: String, route: DoubaoRecognitionRoute?) async -> (
        isValid: Bool, errorMessage: String?
    ) {
        if let route, let doubao = descriptor.cloudProvider as? DoubaoProvider {
            let result = await doubao.checkAPIKey(key, for: route)
            return (result.route == route, result.errorMessage)
        }
        if let cloudProvider = descriptor.cloudProvider {
            return await cloudProvider.verifyAPIKey(key)
        } else if let provider = descriptor.aiProvider {
            return await aiService.verifyAPIKey(
                key,
                for: provider,
                model: verificationModel(for: provider)
            )
        } else {
            return (false, String(localized: "Provider is not supported"))
        }
    }

    private func refreshOpenRouterModels() {
        guard !isRefreshingOpenRouterModels else { return }
        isRefreshingOpenRouterModels = true

        Task {
            await aiService.fetchOpenRouterModels()
            await transcriptionModelManager.refreshOpenRouterCatalog()
            await MainActor.run {
                isRefreshingOpenRouterModels = false
            }
        }
    }

    private func refreshDeepSeekModels() {
        guard !isRefreshingDeepSeekModels else { return }
        isRefreshingDeepSeekModels = true

        Task {
            await aiService.fetchDeepSeekModels()
            await MainActor.run {
                isRefreshingDeepSeekModels = false
            }
        }
    }

}
