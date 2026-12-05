import Foundation

enum CleanupSettingsKeys {
    static let isTranscriptionCleanupEnabled = "IsTranscriptionCleanupEnabled"
    static let transcriptionRetentionMinutes = "TranscriptionRetentionMinutes"
    static let isAudioCleanupEnabled = "IsAudioCleanupEnabled"
    static let audioRetentionPeriod = "AudioRetentionPeriod"
    static let lastAutomaticAudioCleanupDate = "AudioCleanupLastAutomaticCleanupDate"
}

enum RecorderDisplaySettingsKeys {
    static let showLiveTranscript = "ShowLiveTranscript"
}

enum CloudTranscriptionSettings {
    static let timeoutKey = "CloudTranscriptionTimeout"
    static let defaultTimeout = 30

    static var timeout: TimeInterval {
        let stored = UserDefaults.standard.integer(forKey: timeoutKey)
        return TimeInterval(stored > 0 ? stored : defaultTimeout)
    }
}

enum OnboardingSettings {
    static let completedV2Key = "hasCompletedOnboardingV2"
    static let preparedV2Key = "hasPreparedOnboardingV2"
}

enum BackgroundWindowSettings {
    static let launchSilentlyInMenuBarKey = "LaunchSilentlyInMenuBar"
}

enum BluetoothMicrophonePrewarmMode: String, CaseIterable, Identifiable {
    case off = "off"
    case keepWarmBriefly = "keepWarmBriefly"
    case alwaysWarm = "alwaysWarm"

    static let settingsKey = "BluetoothMicrophonePrewarmMode"
    static let briefHoldDurationSeconds: TimeInterval = 60

    var id: String { rawValue }

    static var current: BluetoothMicrophonePrewarmMode {
        guard let raw = UserDefaults.standard.string(forKey: settingsKey),
              let mode = BluetoothMicrophonePrewarmMode(rawValue: raw) else {
            return .off
        }
        return mode
    }

    var displayTitle: String {
        switch self {
        case .off:
            return "关闭（保留高清音质）"
        case .keepWarmBriefly:
            return "录音后保持 60 秒（推荐蓝牙）"
        case .alwaysWarm:
            return "始终保持预热（极速开麦）"
        }
    }

    var summaryDescription: String {
        switch self {
        case .off:
            return "录音结束后立即释放蓝牙麦克风，始终保持高清立体声播放；冷启动时悬浮条会提示连接中，并在真正开麦瞬间发出提示音。"
        case .keepWarmBriefly:
            return "首次使用蓝牙录音后保持通道预热 60 秒，连续口述约 20ms 极速开麦且无音质切换杂音；空闲 60 秒后自动释放并恢复高清音乐音质。"
        case .alwaysWarm:
            return "持续保持蓝牙通话通道预热，随时约 20ms 极速开麦；系统菜单栏会持续显示麦克风使用指示，且蓝牙耳机将保持通话音质。"
        }
    }
}

enum AppDefaults {
    static func registerDefaults() {
        AutoLearnSettings.registerDefaults()
        UserDefaults.standard.register(defaults: [
            // Onboarding & General
            OnboardingSettings.completedV2Key: false,
            OnboardingSettings.preparedV2Key: false,

            // Clipboard
            "restoreClipboardAfterPaste": true,
            "clipboardRestoreDelay": 2.0,
            SmartPunctuation.settingsKey: false,
            "useAppleScriptPaste": false,

            // Audio & Media
            "isSystemMuteEnabled": true,
            "audioResumptionDelay": 0.0,
            "isPauseMediaEnabled": false,
            BluetoothMicrophonePrewarmMode.settingsKey: BluetoothMicrophonePrewarmMode.off.rawValue,
            CustomSoundManager.SoundType.start.builtInSoundKey: CustomSoundManager.SoundType.start.defaultBuiltInSound
                .rawValue,
            CustomSoundManager.SoundType.stop.builtInSoundKey: CustomSoundManager.SoundType.stop.defaultBuiltInSound
                .rawValue,

            // Recording & Transcription
            "IsTextFormattingEnabled": true,
            "IsVADEnabled": true,
            "SelectedLanguage": "en",
            "AppendTrailingSpace": true,
            "RecorderType": "mini",
            RecorderDisplaySettingsKeys.showLiveTranscript: true,
            CloudTranscriptionSettings.timeoutKey: CloudTranscriptionSettings.defaultTimeout,
            DoubaoProvider.enableITNKey: true,
            DoubaoProvider.enablePuncKey: true,
            DoubaoProvider.enableDDCKey: true,
            DoubaoProvider.enableNonstreamKey: true,
            DoubaoProvider.streamingResourceIDKey: DoubaoProvider.seedASRStreamingDurationResourceID,

            // Cleanup
            CleanupSettingsKeys.isTranscriptionCleanupEnabled: false,
            CleanupSettingsKeys.transcriptionRetentionMinutes: 1440,
            CleanupSettingsKeys.isAudioCleanupEnabled: false,
            CleanupSettingsKeys.audioRetentionPeriod: 7,

            // UI & Behavior
            "IsMenuBarOnly": false,
            BackgroundWindowSettings.launchSilentlyInMenuBarKey: true,
            AppAppearancePreference.userDefaultsKey: AppAppearancePreference.system.rawValue,
            AppLanguagePreference.userDefaultsKey: AppLanguagePreference.systemValue,
            // Enhancement
            "SkipShortEnhancement": false,
            "ShortEnhancementWordThreshold": 3,
            EnhancementRequestSettings.timeoutKey: EnhancementRequestSettings.defaultTimeoutSeconds,
            EnhancementRequestSettings.retryOnTimeoutKey: EnhancementRequestSettings.defaultRetryOnTimeout,

            // Model
            "PrewarmModelOnWake": true,

        ])

        PasteMethod.migrateLegacyUserDefaultIfNeeded()
    }
}
