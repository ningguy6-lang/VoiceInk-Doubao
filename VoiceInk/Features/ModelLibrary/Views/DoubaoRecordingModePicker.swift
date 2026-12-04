import SwiftUI

extension ModeConfig {
    var doubaoRecordingRoute: DoubaoRecognitionRoute? {
        switch selectedTranscriptionModelName {
        case DoubaoProvider.seedASRStreamingModelName:
            return .streaming
        case DoubaoProvider.seedASRResourceID, DoubaoProvider.flashASRResourceID:
            return .file
        default:
            return nil
        }
    }

    mutating func selectDoubaoRecordingRoute(_ route: DoubaoRecognitionRoute) {
        let name: String
        switch route {
        case .streaming:
            name = DoubaoProvider.seedASRStreamingModelName
        case .file:
            name =
                selectedTranscriptionModelName == DoubaoProvider.flashASRResourceID
                ? DoubaoProvider.flashASRResourceID
                : DoubaoProvider.seedASRResourceID
        }
        guard let model = DoubaoProvider().models.first(where: { $0.name == name }) else { return }
        selectedTranscriptionModelName = model.selectionKey
        isRealtimeTranscriptionEnabled = route == .streaming
        selectedLanguage = TranscriptionLanguageSupport.validLanguageOrFallback(
            selectedLanguage, for: model, realtimeEnabled: isRealtimeTranscriptionEnabled
        )
    }
}

struct DoubaoRecordingModePicker: View {
    let hasFileKey: Bool
    let hasStreamingKey: Bool
    @ObservedObject private var modeManager = ModeManager.shared

    var body: some View {
        ProviderConfigurationGroup(title: "录音识别方式") {
            if let mode = modeManager.currentEffectiveConfiguration {
                VStack(alignment: .leading, spacing: 8) {
                    Text("当前模式 · \(mode.name)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Picker("录音识别方式", selection: Binding(
                        get: { mode.doubaoRecordingRoute },
                        set: { route in
                            guard let route else { return }
                            modeManager.updateCurrentEffectiveConfiguration { $0.selectDoubaoRecordingRoute(route) }
                        }
                    )) {
                        if mode.doubaoRecordingRoute == nil {
                            Text("未选用豆包").tag(nil as DoubaoRecognitionRoute?)
                        }
                        Text("文件识别").tag(DoubaoRecognitionRoute?.some(.file))
                        Text("实时流式").tag(DoubaoRecognitionRoute?.some(.streaming))
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    if mode.doubaoRecordingRoute == .file && !hasFileKey {
                        Text("尚未配置文件识别密钥，请在下方添加并验证后再使用。")
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    } else if mode.doubaoRecordingRoute == .streaming && !hasStreamingKey {
                        Text("尚未配置流式识别密钥，请在下方添加并验证后再使用。")
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            } else {
                Button("前往「模式」启用录音模式", action: ModeSetupNavigator.openModesSettings)
            }
        }
    }
}
