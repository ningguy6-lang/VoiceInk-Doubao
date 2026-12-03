import SwiftUI

struct ProviderAPIKeySection: View {
    let descriptor: ProviderDescriptor
    let route: DoubaoRecognitionRoute?
    let verificationContext: String?
    let verify: (String) async -> (isValid: Bool, errorMessage: String?)
    let onKeyChange: (String?) -> Void

    @State private var apiKey = ""
    @State private var savedKey: String?
    @State private var canTestSharedKey = false
    @State private var isReplacingKey = false
    @State private var isVerifying = false
    @State private var verificationTask: Task<Void, Never>?
    @State private var verificationMessage: String?
    @State private var verificationDetailMessage: String?
    @State private var verificationSucceeded = false
    @State private var isShowingRemoveAPIKeyConfirmation = false

    private var keyProvider: String { route?.credentialProvider ?? descriptor.providerKey }

    private var title: LocalizedStringKey {
        switch route {
        case .file: return "文件识别密钥"
        case .streaming: return "流式识别密钥"
        case nil: return "Connection"
        }
    }

    private var credentialName: String {
        switch route {
        case .file: return "Doubao 文件识别"
        case .streaming: return "Doubao 流式识别"
        case nil: return descriptor.displayName
        }
    }

    var body: some View {
        ProviderConfigurationGroup(title: title) {
            VStack(alignment: .leading, spacing: 8) {
                if savedKey != nil && !isReplacingKey {
                    verifiedAPIKeyRow
                } else {
                    apiKeyInputRow
                }

                if route == .streaming && savedKey == nil {
                    HStack {
                        Text("未单独设置时使用文件识别密钥。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        if canTestSharedKey {
                            Button("测试共用密钥") {
                                if let key = DoubaoRecognitionRoute.file.apiKey() {
                                    check(key, save: false)
                                }
                            }
                            .controlSize(.small)
                            .disabled(isVerifying)
                        }
                    }
                }
                verificationStatusMessage
            }
        }
        .onAppear(perform: reloadKeys)
        .onReceive(NotificationCenter.default.publisher(for: .aiProviderKeyChanged)) { _ in reloadKeys() }
        .onChange(of: verificationContext) { _, _ in
            verificationTask?.cancel()
            isVerifying = false
            verificationMessage = nil
            verificationDetailMessage = nil
        }
        .onDisappear {
            verificationTask?.cancel()
            isVerifying = false
        }
    }

    @ViewBuilder
    private var verificationStatusMessage: some View {
        if let verificationMessage {
            VStack(alignment: .leading, spacing: 3) {
                Text(verificationMessage)
                    .font(.caption)
                    .fontWeight(.medium)
                    .foregroundStyle(verificationSucceeded ? AppTheme.Status.positive : AppTheme.Status.error)
                    .fixedSize(horizontal: false, vertical: true)

                if let verificationDetailMessage, !verificationSucceeded {
                    Text(verificationDetailMessage)
                        .font(.caption)
                        .foregroundStyle(AppTheme.Status.error.opacity(0.82))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var verifiedAPIKeyRow: some View {
        HStack(spacing: 12) {
            providerDetailIcon("checkmark.seal.fill")

            VStack(alignment: .leading, spacing: 3) {
                Text(route == nil ? LocalizedStringKey("Key verified") : LocalizedStringKey("密钥已保存"))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.primary)

                if let obfuscatedKey {
                    Text(obfuscatedKey)
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 12)

            Button {
                if let savedKey { check(savedKey, save: false) }
            } label: {
                HStack(spacing: 5) {
                    if isVerifying {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Image(systemName: "bolt.horizontal.circle")
                    }
                    Text(isVerifying ? "测试中" : "测试连接")
                }
                .font(.system(size: 12, weight: .medium))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(isVerifying)
            .help("测试当前已保存的 API 密钥连通性")

            if route != nil {
                Button("更换") {
                    apiKey = ""
                    verificationMessage = nil
                    isReplacingKey = true
                }
                .controlSize(.small)
                .disabled(isVerifying)
            }

            Button {
                isShowingRemoveAPIKeyConfirmation = true
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(.secondary)
            }
            .controlSize(.small)
            .buttonStyle(.borderless)
            .disabled(isVerifying)
            .help("Remove API key")
        }
        .padding(12)
        .background(ProviderSurface(cornerRadius: 8))
        .alert("Remove API Key?", isPresented: $isShowingRemoveAPIKeyConfirmation) {
            Button("Cancel", role: .cancel) {}
            Button("Remove", role: .destructive) {
                removeAPIKey()
            }
        } message: {
            Text(
                String(
                    format: String(localized: "This will remove your %@ API key. You can add it again later."),
                    credentialName))
        }
    }

    private var apiKeyInputRow: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                providerDetailIcon("key.fill")

                VStack(alignment: .leading, spacing: 3) {
                    Text("API Key")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.primary)
                }
            }

            HStack(spacing: 8) {
                SecureField("Paste API key", text: $apiKey)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12))
                    .disabled(isVerifying)
                    .onChange(of: apiKey) { _, newValue in
                        guard !newValue.isEmpty else { return }
                        verificationMessage = nil
                        verificationDetailMessage = nil
                    }

                Button {
                    check(apiKey, save: true)
                } label: {
                    HStack(spacing: 5) {
                        if isVerifying {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Image(systemName: "checkmark.seal")
                        }
                        Text(isVerifying ? LocalizedStringKey("Verifying") : LocalizedStringKey("Verify"))
                    }
                    .font(.system(size: 12, weight: .medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isVerifying)
                .opacity(apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isVerifying ? 0.55 : 1)
            }

            if isReplacingKey {
                Button("Cancel") {
                    apiKey = ""
                    verificationMessage = nil
                    isReplacingKey = false
                }
                .disabled(isVerifying)
            }

            if route != .streaming, let consoleURL = descriptor.apiConsoleURL {
                Link(destination: consoleURL) {
                    HStack(spacing: 7) {
                        Image(systemName: "link")
                            .font(.system(size: 11, weight: .semibold))

                        Text(String(format: String(localized: "Get %@ API Key"), descriptor.displayName))
                            .font(.system(size: 12, weight: .medium))

                        Image(systemName: "arrow.up.right.square")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                    .foregroundStyle(.primary)
                    .contentShape(Rectangle())
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(neutralLinkButtonBackground)
                }
                .buttonStyle(.plain)
                .help(String(format: String(localized: "Open %@ API key page"), descriptor.displayName))
            }
        }
        .padding(12)
        .background(ProviderSurface(cornerRadius: 8))
    }

    private func providerDetailIcon(_ systemName: String) -> some View {
        Image(systemName: systemName)
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(.primary)
            .frame(width: 30, height: 30)
            .background(
                RoundedRectangle(cornerRadius: 8)
                    .fill(AppTheme.Surface.control)
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(AppTheme.Border.control.opacity(0.45), lineWidth: 1)
                    )
            )
    }

    private var neutralLinkButtonBackground: some View {
        RoundedRectangle(cornerRadius: 7)
            .fill(AppTheme.Surface.control)
            .overlay(
                RoundedRectangle(cornerRadius: 7)
                    .stroke(AppTheme.Border.control.opacity(0.45), lineWidth: 1)
            )
    }

    private var obfuscatedKey: String? {
        guard let savedKey else {
            return nil
        }

        let trimmedKey = savedKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else { return nil }
        if trimmedKey.count <= 8 {
            return String(repeating: "\u{2022}", count: trimmedKey.count)
        }

        return
            "\(trimmedKey.prefix(4))\(String(repeating: "\u{2022}", count: max(4, trimmedKey.count - 8)))\(trimmedKey.suffix(4))"
    }

    private func reloadKeys() {
        savedKey = APIKeyManager.shared.getAPIKey(forProvider: keyProvider)
        canTestSharedKey = route == .streaming && DoubaoRecognitionRoute.file.hasSavedKey
    }

    private func check(_ rawKey: String, save: Bool) {
        let key: String
        switch descriptor.cloudProvider?.modelProvider {
        case .doubao: key = DoubaoProvider.sanitizeAPIKey(rawKey)
        case .deepSeek: key = DeepSeekProvider.sanitizeAPIKey(rawKey)
        default: key = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !key.isEmpty, !isVerifying else { return }
        isVerifying = true
        verificationMessage = nil
        verificationDetailMessage = nil
        let start = Date()

        verificationTask = Task { @MainActor in
            let result = await verify(key)
            guard !Task.isCancelled else { return }
            isVerifying = false
            verificationSucceeded = result.isValid
            guard result.isValid else {
                verificationMessage = "连接测试失败"
                verificationDetailMessage = result.errorMessage
                return
            }

            let elapsed = max(1, Int(Date().timeIntervalSince(start) * 1000))
            if save {
                guard APIKeyManager.shared.saveAPIKey(key, forProvider: keyProvider) else {
                    verificationSucceeded = false
                    verificationMessage = String(localized: "The key worked, but VoiceInk could not save it securely.")
                    return
                }
                savedKey = key
                apiKey = ""
                isReplacingKey = false
                verificationMessage = "验证通过并已保存（\(elapsed) ms）"
                onKeyChange(key)
            } else {
                verificationMessage = "连接测试通过（\(elapsed) ms）"
            }
        }
    }

    private func removeAPIKey() {
        guard APIKeyManager.shared.deleteAPIKey(forProvider: keyProvider) else {
            verificationSucceeded = false
            verificationMessage = "移除密钥失败，请重试。"
            verificationDetailMessage = nil
            return
        }
        savedKey = nil
        apiKey = ""
        verificationMessage = nil
        verificationDetailMessage = nil
        onKeyChange(nil)
    }
}
