import AppKit
import SwiftUI

enum CloudProviderCapabilityFilter {
    case all
    case transcriptionOnly
    case enhancementOnly
}

struct CloudProviderManagementView: View {
    let selectedProviderID: String?
    var capabilityFilter: CloudProviderCapabilityFilter = .all
    let onSelectProvider: (ProviderDescriptor) -> Void

    private var providerDescriptors: [ProviderDescriptor] {
        let enhancementProviders: [AIProvider] = [
            .deepSeek,
            .openAI,
            .openRouter,
            .anthropic,
            .gemini,
            .groq,
            .mistral,
            .cerebras,
        ]

        var descriptors = enhancementProviders.map { aiProvider in
            ProviderDescriptor(
                displayName: aiProvider.rawValue,
                providerKey: aiProvider.rawValue,
                aiProvider: aiProvider,
                cloudProvider: matchingCloudProvider(for: aiProvider)
            )
        }

        for cloudProvider in CloudProviderRegistry.allProviders {
            let alreadyIncluded = descriptors.contains {
                $0.providerKey.caseInsensitiveCompare(cloudProvider.providerKey) == .orderedSame
            }
            guard !alreadyIncluded else { continue }

            descriptors.append(
                ProviderDescriptor(
                    displayName: cloudProvider.providerKey,
                    providerKey: cloudProvider.providerKey,
                    aiProvider: nil,
                    cloudProvider: cloudProvider
                )
            )
        }

        let filteredDescriptors: [ProviderDescriptor]
        switch capabilityFilter {
        case .all:
            filteredDescriptors = descriptors
        case .transcriptionOnly:
            filteredDescriptors = descriptors.filter(\.hasTranscription)
        case .enhancementOnly:
            filteredDescriptors = descriptors.filter(\.hasEnhancement)
        }

        let preferredOrder = [
            "Doubao", "DeepSeek", "Groq", "Cerebras", "Gemini", "OpenAI", "OpenRouter", "Anthropic", "Mistral",
            "Deepgram", "ElevenLabs", "Soniox", "Speechmatics", "AssemblyAI", "xAI", "Cartesia", "Zoom Scribe",
        ]

        return filteredDescriptors.sorted { first, second in
            let firstIndex = preferredOrder.firstIndex(of: first.displayName) ?? Int.max
            let secondIndex = preferredOrder.firstIndex(of: second.displayName) ?? Int.max
            if firstIndex != secondIndex { return firstIndex < secondIndex }
            return first.displayName < second.displayName
        }
    }

    private var sectionTitle: String {
        switch capabilityFilter {
        case .all:
            return "云端服务商"
        case .transcriptionOnly:
            return "云端语音识别服务商"
        case .enhancementOnly:
            return "云端 AI 大模型服务商"
        }
    }

    private var sectionSubtitle: String {
        switch capabilityFilter {
        case .all:
            return "点击任一服务商即可配置 API 密钥与可用模型。"
        case .transcriptionOnly:
            return "将语音实时或离线转为文字（如豆包语音、Groq Whisper、OpenAI、Deepgram 等）。"
        case .enhancementOnly:
            return "用于 AI 润色、自动翻译、语音问答、语音指令及录音中指令切分（如 DeepSeek、Gemini、OpenAI、Claude 等）。"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(sectionTitle)
                    .font(.system(size: 14.5, weight: .semibold))
                Text(sectionSubtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            ForEach(providerDescriptors) { descriptor in
                ProviderListRow(
                    descriptor: descriptor,
                    isSelected: selectedProviderID == descriptor.id,
                    onSelect: {
                        onSelectProvider(descriptor)
                    }
                )
            }
        }
    }

    private func matchingCloudProvider(for aiProvider: AIProvider) -> (any CloudProvider)? {
        CloudProviderRegistry.allProviders.first {
            $0.providerKey.caseInsensitiveCompare(aiProvider.rawValue) == .orderedSame
        }
    }
}

struct ProviderDescriptor: Identifiable {
    let displayName: String
    let providerKey: String
    let aiProvider: AIProvider?
    let cloudProvider: (any CloudProvider)?

    var id: String { providerKey }

    var transcriptionModels: [CloudModel] {
        cloudProvider?.models ?? []
    }

    var hasTranscription: Bool {
        !transcriptionModels.isEmpty || cloudProvider?.modelProvider == .openRouter
    }

    var hasEnhancement: Bool {
        aiProvider != nil
    }

    var brandAssetName: String? {
        switch providerKey.lowercased() {
        case "openai":
            return "provider-openai"
        case "openrouter":
            return "provider-openrouter"
        case "anthropic":
            return "provider-anthropic"
        case "gemini":
            return "provider-gemini"
        case "groq":
            return "provider-groq"
        case "mistral":
            return "provider-mistral"
        case "cerebras":
            return "provider-cerebras"
        case "deepgram":
            return "provider-deepgram"
        case "elevenlabs":
            return "provider-elevenlabs"
        case "soniox":
            return "provider-soniox"
        case "speechmatics":
            return "provider-speechmatics"
        case "assemblyai":
            return "provider-assemblyai"
        case "xai":
            return "provider-xai"
        case "cartesia":
            return "provider-cartesia"
        case "zoom scribe":
            return "provider-zoomscribe"
        default:
            return nil
        }
    }

    var apiConsoleURL: URL? {
        switch providerKey.lowercased() {
        case "groq":
            return URL(string: "https://console.groq.com/keys")
        case "cerebras":
            return URL(string: "https://cloud.cerebras.ai/platform")
        case "gemini":
            return URL(string: "https://aistudio.google.com/app/apikey")
        case "openai":
            return URL(string: "https://platform.openai.com/api-keys")
        case "openrouter":
            return URL(string: "https://openrouter.ai/keys")
        case "anthropic":
            return URL(string: "https://console.anthropic.com/settings/keys")
        case "mistral":
            return URL(string: "https://console.mistral.ai/api-keys/")
        case "deepgram":
            return URL(string: "https://console.deepgram.com/project/keys")
        case "elevenlabs":
            return URL(string: "https://elevenlabs.io/app/settings/api-keys")
        case "soniox":
            return URL(string: "https://console.soniox.com/api-keys")
        case "speechmatics":
            return URL(string: "https://console.speechmatics.com/")
        case "assemblyai":
            return URL(string: "https://www.assemblyai.com/dashboard/signup")
        case "xai":
            return URL(string: "https://console.x.ai/")
        case "cartesia":
            return URL(string: "https://play.cartesia.ai/keys")
        case "zoom scribe":
            return URL(string: "https://zoom.ai/")
        case "doubao":
            return URL(string: "https://console.volcengine.com/speech/app")
        case "deepseek":
            return URL(string: "https://platform.deepseek.com/api_keys")
        default:
            return nil
        }
    }
}

private struct ProviderListRow: View {
    @EnvironmentObject private var aiService: AIService
    @EnvironmentObject private var transcriptionModelManager: TranscriptionModelManager

    let descriptor: ProviderDescriptor
    let isSelected: Bool
    let onSelect: () -> Void

    private var isConfigured: Bool {
        if let provider = descriptor.cloudProvider { return provider.hasConfiguredKey }
        return APIKeyManager.shared.hasAPIKey(forProvider: descriptor.providerKey)
    }

    private var statusText: LocalizedStringKey {
        isConfigured ? "Connected" : "Not connected"
    }

    private var statusColor: Color {
        isConfigured ? AppTheme.Status.positive : .secondary
    }

    private var iconName: String {
        if descriptor.hasTranscription && descriptor.hasEnhancement { return "rectangle.2.swap" }
        if descriptor.hasTranscription { return "captions.bubble.fill" }
        return "sparkles"
    }

    private var capabilitySummary: String {
        var parts: [String] = []

        let transcriptionCount = descriptor.transcriptionModels.count
        if descriptor.hasTranscription {
            parts.append(
                transcriptionCount == 0
                    ? String(localized: "Transcription")
                    : transcriptionModelCountText(transcriptionCount)
            )
        }

        if let provider = descriptor.aiProvider {
            let enhancementCount = aiService.availableModels(for: provider).count
            parts.append(
                enhancementCount == 0
                    ? String(localized: "Enhancement")
                    : enhancementModelCountText(enhancementCount)
            )
        }

        return parts.joined(separator: " · ")
    }

    private func transcriptionModelCountText(_ count: Int) -> String {
        String.localizedStringWithFormat(
            NSLocalizedString(
                "%lld Transcription models", comment: "Number of transcription models available for a provider."),
            Int64(count)
        )
    }

    private func enhancementModelCountText(_ count: Int) -> String {
        String.localizedStringWithFormat(
            NSLocalizedString(
                "%lld Enhancement models", comment: "Number of enhancement models available for a provider."),
            Int64(count)
        )
    }

    var body: some View {
        Button(action: onSelect) {
            HStack(spacing: 12) {
                ProviderBrandIcon(
                    descriptor: descriptor,
                    fallbackSystemImage: iconName,
                    isSelected: isSelected,
                    size: 28,
                    iconSize: 15
                )

                VStack(alignment: .leading, spacing: 4) {
                    Text(descriptor.displayName)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.primary)

                    Text(capabilitySummary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer()

                ProviderStatusBadge(title: statusText, color: statusColor)

                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
            .padding(14)
        }
        .buttonStyle(.plain)
        .background(ProviderSurface(isActive: isSelected, cornerRadius: 10))
    }

}
