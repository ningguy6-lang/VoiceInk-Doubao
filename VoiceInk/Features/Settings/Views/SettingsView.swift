import Cocoa
import SwiftData
import SwiftUI

private enum SettingsTab: String, CaseIterable, Identifiable {
    case pasting
    case interface
    case general
    case diagnostics

    var id: String { rawValue }

    var title: String {
        switch self {
        case .pasting: return "粘贴与输出"
        case .interface: return "外观与录音条"
        case .general: return "通用与备份"
        case .diagnostics: return "诊断与信息"
        }
    }

    var iconName: String {
        switch self {
        case .pasting: return "doc.on.clipboard"
        case .interface: return "macwindow"
        case .general: return "gearshape"
        case .diagnostics: return "stethoscope"
        }
    }
}

@MainActor
struct SettingsView: View {
    @Environment(\.modelContext) private var modelContext
    @EnvironmentObject private var engine: VoiceInkEngine
    @EnvironmentObject private var menuBarManager: MenuBarManager
    @EnvironmentObject private var recordingShortcutManager: RecordingShortcutManager
    @EnvironmentObject private var recorderUIManager: RecorderUIManager
    @EnvironmentObject private var transcriptionModelManager: TranscriptionModelManager
    @EnvironmentObject private var enhancementService: AIEnhancementService
    @EnvironmentObject private var mainWindowNavigation: MainWindowNavigation
    @ObservedObject private var launchAtLoginManager = LaunchAtLoginManager.shared
    @ObservedObject private var mediaController = MediaController.shared
    @ObservedObject private var playbackController = PlaybackController.shared

    @AppStorage(OnboardingSettings.completedV2Key) private var hasCompletedOnboardingV2 = true
    @AppStorage("restoreClipboardAfterPaste") private var restoreClipboardAfterPaste = true
    @AppStorage("clipboardRestoreDelay") private var clipboardRestoreDelay = 2.0
    @AppStorage(SmartPunctuation.settingsKey) private var smartPunctuationEnabled = false
    @AppStorage(PasteMethod.userDefaultsKey) private var pasteMethodRawValue = PasteMethod.standard.rawValue
    @AppStorage(AppAppearancePreference.userDefaultsKey) private var appAppearancePreference = AppAppearancePreference
        .system
    @AppStorage(AppLanguagePreference.userDefaultsKey) private var appLanguagePreference = AppLanguagePreference
        .systemValue
    @AppStorage(RecorderDisplaySettingsKeys.showLiveTranscript) private var showLiveTranscript = true
    @AppStorage(FinishAndSendSettings.key) private var finishAndSendKey = FinishAndSendKey.none.rawValue
    @AppStorage(BackgroundWindowSettings.launchSilentlyInMenuBarKey) private var launchSilentlyInMenuBar = true

    @State private var selectedTab: SettingsTab = .pasting
    @State private var showResetOnboardingAlert = false
    @State private var showLanguageRestartAlert = false
    @State private var isImportingSettings = false
    @State private var showFullBackup = false
    @State private var isRestoreClipboardExpanded = false
    @State private var isSystemInfoCopied = false

    var body: some View {
        VStack(spacing: 0) {
            headerSection

            tabSwitcherBar

            Form {
                switch selectedTab {
                case .pasting:
                    pastingSection
                case .interface:
                    interfaceSection
                case .general:
                    generalSection
                    backupSection
                case .diagnostics:
                    diagnosticsSection
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
        }
        .sheet(isPresented: $showFullBackup) {
            FullBackupView {
                guard engine.recordingState == .idle, !AudioTranscriptionManager.shared.isProcessingQueue else {
                    throw FullBackupError.recordingInProgress
                }
                guard modelContext.container.configurations.allSatisfy({ !$0.isStoredInMemoryOnly }) else {
                    throw FullBackupError.storageUnavailable
                }
                try modelContext.save()
            }
        }
        .alert("重置新手引导？", isPresented: $showResetOnboardingAlert) {
            Button("取消", role: .cancel) {}
            Button("重置", role: .destructive) {
                DispatchQueue.main.async {
                    hasCompletedOnboardingV2 = false
                }
            }
        } message: {
            Text("下次打开应用时将重新展示引导流程，你的模式与数据不会被清除。")
        }
        .alert("重启 VoiceInk 以应用语言设置", isPresented: $showLanguageRestartAlert) {
            Button("好的", role: .cancel) {}
        } message: {
            Text("退出并重新打开 VoiceInk 后，语言更改将完全生效。")
        }
    }

    // MARK: - Header & Tab Bar

    private var headerSection: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("偏好设置")
                    .font(.system(size: 20, weight: .bold))
                Text("按场景分类管理粘贴策略、界面录音条、备份与系统诊断。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Button {
                mainWindowNavigation.navigate(to: .shortcuts)
            } label: {
                Label("快捷键已整合至「快捷键」", systemImage: "command")
                    .font(.system(size: 11.5, weight: .medium))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .padding(.horizontal, 24)
        .padding(.top, 14)
        .padding(.bottom, 10)
    }

    private var tabSwitcherBar: some View {
        HStack(spacing: 8) {
            ForEach(SettingsTab.allCases) { tab in
                let isSelected = selectedTab == tab
                Button {
                    withAnimation(.easeInOut(duration: 0.14)) {
                        selectedTab = tab
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: tab.iconName)
                            .font(.system(size: 11.5, weight: .semibold))
                        Text(tab.title)
                            .font(.system(size: 12.5, weight: isSelected ? .semibold : .medium))
                    }
                    .foregroundStyle(isSelected ? Color.primary : Color.secondary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(
                        AppMaterialCardBackground(isSelected: isSelected, cornerRadius: 18)
                    )
                }
                .buttonStyle(.plain)
            }

            Spacer()
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 6)
    }

    // MARK: - Pasting Tab

    private var pastingSection: some View {
        Section {
            Picker(selection: $finishAndSendKey) {
                ForEach(FinishAndSendKey.allCases, id: \.self) { key in
                    Text(key.displayName).tag(key.rawValue)
                }
            } label: {
                HStack(spacing: 4) {
                    Text("录音按回车自动发送")
                    InfoTip("录音过程中直接按下 Return，停止录音并粘贴结果后会自动再按下此处选择的发送按键。选「None」关闭。")
                }
            }

            ExpandableSettingsRow(
                isExpanded: $isRestoreClipboardExpanded,
                isEnabled: $restoreClipboardAfterPaste,
                label: "粘贴后恢复原剪贴板内容",
                infoMessage: "默认与 AppleScript 粘贴会临时占用剪贴板；开启后将在指定延迟后恢复你原有的剪贴板内容。"
            ) {
                Picker("恢复延迟", selection: $clipboardRestoreDelay) {
                    Text("250ms").tag(0.25)
                    Text("500ms").tag(0.5)
                    Text("1s").tag(1.0)
                    Text("2s").tag(2.0)
                    Text("3s").tag(3.0)
                    Text("4s").tag(4.0)
                    Text("5s").tag(5.0)
                }
            }
            .disabled(!(PasteMethod(rawValue: pasteMethodRawValue)?.usesClipboard ?? true))

            Toggle(isOn: $smartPunctuationEnabled) {
                HStack(spacing: 4) {
                    Text("智能标点与空格衔接")
                    InfoTip("粘贴时根据光标前后文自动微调大小写、标点与空格；无法读取上下文时保持原文不变。")
                }
            }

            Picker(selection: $pasteMethodRawValue) {
                ForEach(PasteMethod.allCases) { method in
                    Text(method.displayName).tag(method.rawValue)
                }
            } label: {
                HStack(spacing: 4) {
                    Text("文本输入方式")
                    InfoTip("默认使用 ⌘V 粘贴；AppleScript 为备用粘贴方案；直接键入不修改剪贴板但部分应用可能不支持；远程桌面键入适合虚拟机/远程桌面。")
                }
            }
            .pickerStyle(.menu)
            .onChange(of: pasteMethodRawValue) { _, newValue in
                guard let method = PasteMethod(rawValue: newValue) else {
                    pasteMethodRawValue = PasteMethod.standard.rawValue
                    return
                }
                PasteMethod.setCurrent(method)
            }
        } header: {
            Text("粘贴与输出策略")
        }
    }

    // MARK: - Interface Tab

    private var interfaceSection: some View {
        Section {
            Picker("外观主题", selection: $appAppearancePreference) {
                ForEach(AppAppearancePreference.allCases) { preference in
                    Text(preference.displayName).tag(preference)
                }
            }
            .pickerStyle(.menu)
            .onChange(of: appAppearancePreference) { _, newValue in
                newValue.apply()
            }

            Picker("界面语言", selection: $appLanguagePreference) {
                ForEach(AppLanguagePreference.availableOptions) { option in
                    Text(option.displayName).tag(option.id)
                }
            }
            .pickerStyle(.menu)
            .onChange(of: appLanguagePreference) { oldValue, newValue in
                guard oldValue != newValue else { return }
                let normalizedValue = AppLanguagePreference.normalizedRawValue(newValue)
                if normalizedValue != newValue {
                    appLanguagePreference = normalizedValue
                    return
                }
                AppLanguagePreference.apply(rawValue: normalizedValue)
                showLanguageRestartAlert = true
            }

            Picker("录音悬浮条样式", selection: $recorderUIManager.recorderPanelStyle) {
                ForEach(RecorderPanelStyle.allCases) { style in
                    Text(style.displayName).tag(style)
                }
            }
            .pickerStyle(.menu)

            Toggle(isOn: $showLiveTranscript) {
                HStack(spacing: 4) {
                    Text("录音时显示实时字幕")
                    InfoTip("使用流式语音识别模型时，在录音条上方实时预览转写文本。")
                }
            }
        } header: {
            Text("外观与录音悬浮条")
        }
    }

    // MARK: - General & Backup Tab

    private var generalSection: some View {
        Section {
            Toggle(isOn: $launchSilentlyInMenuBar) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("启动时静默驻留菜单栏（不弹主窗口）")
                    Text("打开 VoiceInk 时直接进入轻后台待命；关闭主窗口时自动释放界面内存与缓存，快捷键与菜单栏照常工作。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Toggle("隐藏程序坞图标（仅保留菜单栏）", isOn: $menuBarManager.isMenuBarOnly)

            Toggle(
                "登录 macOS 时自动启动",
                isOn: Binding(
                    get: { launchAtLoginManager.isEnabled },
                    set: { launchAtLoginManager.setEnabled($0) }
                )
            )
            .disabled(launchAtLoginManager.isUpdating)

            LabeledContent("新手引导") {
                Button("重新查看引导") {
                    showResetOnboardingAlert = true
                }
            }
        } header: {
            Text("常规与轻后台运行")
        }
    }

    private var backupSection: some View {
        Section {
            LabeledContent("完整备份与迁移") {
                Button("备份或恢复…") { showFullBackup = true }
            }

            LabeledContent("导出配置 JSON") {
                Button("导出") {
                    Task {
                        await ImportExportService.shared.exportSettings(
                            enhancementService: enhancementService,
                            recordingShortcutManager: recordingShortcutManager,
                            menuBarManager: menuBarManager,
                            mediaController: mediaController,
                            playbackController: playbackController,
                            recorderUIManager: recorderUIManager,
                            modelContext: modelContext
                        )
                    }
                }
            }

            LabeledContent("导入配置 JSON") {
                Button("导入") {
                    guard !isImportingSettings else { return }
                    isImportingSettings = true
                    Task { @MainActor in
                        defer { isImportingSettings = false }
                        await ImportExportService.shared.importSettings(
                            enhancementService: enhancementService,
                            recordingShortcutManager: recordingShortcutManager,
                            menuBarManager: menuBarManager,
                            mediaController: mediaController,
                            playbackController: playbackController,
                            recorderUIManager: recorderUIManager,
                            modelContext: modelContext,
                            transcriptionModelManager: transcriptionModelManager
                        )
                    }
                }
                .disabled(isImportingSettings)
            }
        } header: {
            Text("备份与同步")
        } footer: {
            Text("完整备份支持一键迁移历史、模式、词典与设置；JSON 适合按类别导出或分享配置。")
        }
    }

    // MARK: - Diagnostics Tab

    private var diagnosticsSection: some View {
        Group {
            Section("运行诊断") {
                DiagnosticsSettingsView()
            }

            Section("系统环境信息") {
                LabeledContent("复制系统诊断摘要") {
                    Button {
                        SystemInfoService.shared.copySystemInfoToClipboard()
                        isSystemInfoCopied = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                            isSystemInfoCopied = false
                        }
                    } label: {
                        Label(
                            isSystemInfoCopied ? "已复制" : "复制系统信息",
                            systemImage: isSystemInfoCopied ? "checkmark" : "doc.on.doc"
                        )
                    }
                }
            }
        }
    }
}

extension Text {
    func settingsDescription() -> some View {
        self
            .font(.system(size: 12))
            .foregroundColor(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}
