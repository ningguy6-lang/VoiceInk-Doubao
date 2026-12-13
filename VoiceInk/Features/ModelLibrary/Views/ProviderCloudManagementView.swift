import AppKit
import SwiftUI

extension ModelProvider {
    var isLocalRecognition: Bool {
        [.whisper, .nativeApple, .fluidAudio, .transcribeCpp].contains(self)
    }
}

extension ProviderDescriptor {
    var searchTerms: String {
        switch providerKey.lowercased() {
        case "doubao": return "豆包 火山引擎 seed asr 文件 流式 密钥 热词 标点"
        case "deepseek": return "深度求索 润色 DeepSeek 密钥"
        default: return "云端 服务商 API 密钥"
        }
    }

    var hasCredential: Bool {
        if let cloudProvider { return cloudProvider.hasConfiguredKey }
        return APIKeyManager.shared.hasAPIKey(forProvider: providerKey)
    }

    static var catalog: [ProviderDescriptor] {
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

        let preferredOrder = [
            "Doubao", "DeepSeek", "Groq", "Cerebras", "Gemini", "OpenAI", "OpenRouter", "Anthropic", "Mistral",
            "Deepgram", "ElevenLabs", "Soniox", "Speechmatics", "AssemblyAI", "xAI", "Cartesia", "Zoom Scribe",
        ]

        return descriptors.sorted { first, second in
            let firstIndex = preferredOrder.firstIndex(of: first.displayName) ?? Int.max
            let secondIndex = preferredOrder.firstIndex(of: second.displayName) ?? Int.max
            if firstIndex != secondIndex { return firstIndex < secondIndex }
            return first.displayName < second.displayName
        }
    }

    private static func matchingCloudProvider(for aiProvider: AIProvider) -> (any CloudProvider)? {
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

struct ProviderCatalogCard: View {
    let descriptor: ProviderDescriptor
    let models: [String]
    let isTranscription: Bool
    let isConfigured: Bool
    let isSelected: Bool
    let open: () -> Void

    @State private var hovering = false

    private var capability: String {
        if descriptor.cloudProvider?.modelProvider == .doubao {
            return "豆包 · 文件与实时流式"
        }
        if isTranscription {
            let live = descriptor.transcriptionModels.contains { $0.supportsStreaming }
            return live ? "支持实时流式" : "录音识别"
        }
        return "AI 后处理"
    }

    var body: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    ProviderBrandIcon(descriptor: descriptor,
                                      fallbackSystemImage: isTranscription ? "waveform" : "sparkles",
                                      isSelected: isSelected, size: 34, iconSize: 17)
                    Spacer()
                    HStack(spacing: 5) {
                        Circle().fill(isConfigured ? Color.green : Color.secondary.opacity(0.45))
                            .frame(width: 6, height: 6)
                        Text(isConfigured ? "已配置" : "未配置")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                    }
                }

                HStack(spacing: 6) {
                    Text(descriptor.displayName)
                        .font(.system(size: 16, weight: .semibold))
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right").font(.caption.weight(.semibold))
                        .foregroundStyle(hovering ? WorkspaceSurface.iris : .secondary)
                }
                HStack(spacing: 6) {
                    Text(capability)
                    if !models.isEmpty {
                        Spacer(minLength: 0)
                        Text("\(models.count) 个模型").monospacedDigit()
                    }
                }
                .font(.caption)
                .lineLimit(1)
                .foregroundStyle(.secondary)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(WorkspaceSurface(tint: isSelected || hovering ? WorkspaceSurface.iris : nil))
            .contentShape(RoundedRectangle(cornerRadius: 18))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(models.isEmpty ? descriptor.displayName : models.prefix(6).joined(separator: " · "))
    }
}

struct ProviderEntry: Identifiable {
    let descriptor: ProviderDescriptor
    let names: [String]
    let configured: Bool
    var id: String { descriptor.id }
}

struct CloudProviderSection: View {
    let entries: [ProviderEntry]
    let isASR: Bool
    let selectedID: String?
    let open: (ProviderDescriptor) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            WorkspaceSectionTitle(title: "云端服务", symbol: "cloud",
                                  detail: "选用后，\(isASR ? "音频" : "文本及启用的上下文")会发送给对应服务商")
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 215), spacing: 12)], spacing: 12) {
                ForEach(entries) { entry in
                    ProviderCatalogCard(descriptor: entry.descriptor, models: entry.names,
                                        isTranscription: isASR, isConfigured: entry.configured,
                                        isSelected: selectedID == entry.id) {
                        open(entry.descriptor)
                    }
                }
            }
        }
    }
}
