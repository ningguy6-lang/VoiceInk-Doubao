// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

struct ModeRecognitionCard: View {
    @Binding var draft: ModeConfigDraft
    let warmupSnapshot: ModeFormWarmupSnapshot
    @State private var requestedLanguageAsset = false

    private var selectedTranscriptionModel: (any TranscriptionModel)? {
        warmupSnapshot.transcriptionModel(named: draft.selectedTranscriptionModelName)
    }

    var body: some View {
        PipelineStageCard(
            title: "语音识别",
            symbol: "waveform",
            showsModelLibrary: true,
            tint: Color(nsColor: .systemTeal),
            badge: selectedTranscriptionModel.flatMap {
                TranscriptionRealtimeSupport.isAvailable(for: $0) ? (draft.isRealtimeTranscriptionEnabled ? "流式" : "文件") : nil
            }
        ) {
            VStack(alignment: .leading, spacing: 12) {
                if warmupSnapshot.usableTranscriptionModels.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("暂无可用语音识别模型，请先在「模型中心」配置云端密钥或下载本地模型。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)

                        Button {
                            ModeSetupNavigator.openModelsSettings()
                        } label: {
                            Label("前往模型中心配置", systemImage: "arrow.up.right.square")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                } else {
                    let availableModels = warmupSnapshot.usableTranscriptionModels
                    let openRouterModels = availableModels.filter { $0.provider == .openRouter }

                    HStack(spacing: 10) {
                        Text("识别模型").font(.body.weight(.medium))
                        Spacer(minLength: 0)
                        Menu {
                            ForEach(availableModels.filter { $0.provider != .openRouter }, id: \.selectionKey) { model in
                                transcriptionModelMenuItem(model)
                            }

                            if !openRouterModels.isEmpty {
                                Menu("OpenRouter") {
                                    ForEach(openRouterModels, id: \.selectionKey) { model in
                                        transcriptionModelMenuItem(model)
                                    }
                                }
                            }
                        } label: {
                            Text(selectedTranscriptionModel?.displayName ?? "选择模型")
                                .lineLimit(1)
                        }
                        .frame(maxWidth: 211, alignment: .trailing)
                        .accessibilityLabel("识别模型")
                        .onChange(of: draft.selectedTranscriptionModelName) { _, newModelName in
                            if let modelName = newModelName,
                                let model = warmupSnapshot.transcriptionModel(named: modelName)
                            {
                                requestedLanguageAsset = model.provider == .nativeApple
                                draft.isRealtimeTranscriptionEnabled = TranscriptionRealtimeSupport.isAvailable(for: model)
                                draft.useCompatibleLanguage(for: model)
                            }
                        }
                    }

                    if let model = selectedTranscriptionModel,
                        TranscriptionRealtimeSupport.isAvailable(for: model)
                    {
                        Toggle(isOn: $draft.isRealtimeTranscriptionEnabled) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text("实时流式识别")
                                    .font(.system(size: 12.5, weight: .medium))
                                Text(
                                    TranscriptionRealtimeSupport.isRequired(for: model)
                                        ? "当前所选模型为专用流式模型"
                                        : "边说边出字，降低停止后的等待时间"
                                )
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .disabled(TranscriptionRealtimeSupport.isRequired(for: model))
                        .onAppear {
                            if TranscriptionRealtimeSupport.isRequired(for: model) {
                                draft.isRealtimeTranscriptionEnabled = true
                            }
                        }
                        .onChange(of: draft.isRealtimeTranscriptionEnabled) { _, _ in
                            draft.useCompatibleLanguage(for: model)
                        }
                    }
                }

                languagePickerRow

                zoomTextPolishingRow

                Divider().opacity(0.45)

                Toggle(isOn: $draft.isTextFormattingEnabled) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("自动分段")
                            .font(.system(size: 12.5, weight: .medium))
                        Text("将长文本拆分为自然段落")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .toggleStyle(.switch)
                .controlSize(.small)
            }
        }
    }

    @ViewBuilder
    private func transcriptionModelMenuItem(_ model: any TranscriptionModel) -> some View {
        Button {
            draft.selectedTranscriptionModelName = model.selectionKey
        } label: {
            if selectedTranscriptionModel?.selectionKey == model.selectionKey {
                Label(model.displayName, systemImage: "checkmark")
            } else {
                Text(model.displayName)
            }
        }
    }

    @ViewBuilder
    private var languagePickerRow: some View {
        if let selectedModel = draft.selectedTranscriptionModelName,
            let modelInfo = warmupSnapshot.transcriptionModel(named: selectedModel),
            modelInfo.supportedLanguages.count > 1
        {
            let languageBinding = Binding<String?>(
                get: { effectiveLanguage(for: modelInfo) },
                set: {
                    requestedLanguageAsset = modelInfo.provider == .nativeApple
                    draft.selectedLanguage = $0
                }
            )

            HStack(spacing: 10) {
                Text("识别语言").font(.body.weight(.medium))
                Spacer(minLength: 0)
                if modelInfo.provider == .nativeApple {
                    NativeAppleLanguageAssetControl(
                        localeIdentifier: effectiveLanguage(for: modelInfo),
                        isVisible: true,
                        startsDownloadAutomatically: requestedLanguageAsset
                    )
                    .frame(width: 26, height: 22)
                }
                Picker("识别语言", selection: languageBinding) {
                    ForEach(
                        availableLanguages(for: modelInfo).sorted(by: {
                            if $0.key == "auto" { return true }
                            if $1.key == "auto" { return false }
                            return $0.value < $1.value
                        }), id: \.key
                    ) { key, value in
                        Text(value).tag(key as String?)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .frame(maxWidth: 211)
            }
        }
    }

    @ViewBuilder
    private var zoomTextPolishingRow: some View {
        if let model = selectedTranscriptionModel,
            ["zoom-scribe-en", "zoom-scribe-en-pro"].contains(model.name)
        {
            let isEnglish = effectiveLanguage(for: model) == "en"
            let polishingBinding = Binding<Bool>(
                get: { draft.zoomTextPolishingEnabled && isEnglish },
                set: { draft.zoomTextPolishingEnabled = $0 }
            )

            Toggle("Zoom 内置润色（仅英文）", isOn: polishingBinding)
                .toggleStyle(.switch)
                .controlSize(.small)
                .disabled(!isEnglish)
        }
    }

    private func availableLanguages(for model: any TranscriptionModel) -> [String: String] {
        TranscriptionLanguageSupport.languages(for: model, realtimeEnabled: draft.isRealtimeTranscriptionEnabled)
    }

    private func effectiveLanguage(for model: any TranscriptionModel) -> String {
        TranscriptionLanguageSupport.validLanguageOrFallback(
            draft.selectedLanguage ?? UserDefaults.standard.string(forKey: "SelectedLanguage"),
            for: model,
            realtimeEnabled: draft.isRealtimeTranscriptionEnabled
        )
    }
}
