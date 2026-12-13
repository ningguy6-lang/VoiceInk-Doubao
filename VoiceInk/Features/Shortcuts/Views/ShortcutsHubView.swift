// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// The workspace stays mounted while the user adjusts shared shortcuts.
struct ShortcutsHubView: View {
    @EnvironmentObject private var shortcuts: RecordingShortcutManager
    @EnvironmentObject private var navigation: MainWindowNavigation
    @ObservedObject private var modes = ModeManager.shared
    @State private var revision = 0
    let reorder: () -> Void

    var body: some View {
        GlobalShortcutSettings(
            primaryGesture: $shortcuts.primaryRecordingShortcutMode,
            secondaryGesture: $shortcuts.secondaryRecordingShortcutMode,
            configurations: modes.enabledConfigurations,
            revision: revision,
            section: Binding(get: { navigation.shortcutPanel ?? .recording },
                             set: { navigation.shortcutPanel = $0 }),
            onChange: { action in
                switch action {
                case .primaryRecording:
                    shortcuts.primaryRecordingShortcut = .custom
                case .secondaryRecording:
                    shortcuts.secondaryRecordingShortcut = ShortcutStore.shortcut(for: action) == nil ? .none : .custom
                default: break
                }
            },
            reorder: reorder,
            close: { navigation.shortcutPanel = nil }
        )
        .onReceive(NotificationCenter.default.publisher(for: ShortcutStore.shortcutDidChange)) { _ in
            revision += 1
        }
    }
}

struct GlobalShortcutSettings: View {
    @Binding var primaryGesture: RecordingShortcutManager.Mode
    @Binding var secondaryGesture: RecordingShortcutManager.Mode
    let configurations: [ModeConfig]
    let revision: Int
    @Binding var section: ShortcutAnchor
    let onChange: (ShortcutAction) -> Void
    let reorder: () -> Void
    let close: () -> Void
    @AppStorage(FinishAndSendSettings.key) private var sendKey = FinishAndSendKey.none.rawValue

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("通用快捷键").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                Spacer()
                Button("完成", action: close).buttonStyle(.bordered)
            }
            .padding(.bottom, 14)
            Picker("快捷键分类", selection: Binding(
                get: { section == .reference ? .inSession : section },
                set: { section = $0 }
            )) {
                Text("开始录音").tag(ShortcutAnchor.recording)
                Text("录音中").tag(ShortcutAnchor.inSession)
                Text("常用操作").tag(ShortcutAnchor.recent)
            }
            .labelsHidden().pickerStyle(.segmented)
            .padding(.bottom, 12)
            Divider()
            ScrollViewReader { scroll in
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        switch section {
                        case .recording: recording
                        case .inSession, .reference: inSession
                        case .recent: utilities
                        }
                    }
                    .padding(.horizontal, 4)
                    .padding(.top, 14).padding(.bottom, 24)
                }
                .scrollBounceBehavior(.basedOnSize)
                .onChange(of: section, initial: true) { _, target in
                    scroll.scrollTo(target, anchor: .top)
                }
            }
        }
        .padding(.horizontal, 18)
        .padding(.top, 22)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    @ViewBuilder private var recording: some View {
        ShortcutGroup(title: "自动选择模式", symbol: "wand.and.stars") {
            Text("根据应用或网站选模式，没有匹配时用默认模式。")
                .font(.callout).foregroundStyle(.secondary)
            row("主录音键") { recorder(.primaryRecording) }
            Divider()
            RecordingGestureEditor(action: .primaryRecording, baseMode: $primaryGesture)
            Text("默认手势也用于选择了「跟随默认」的模式。")
                .font(.caption).foregroundStyle(.secondary)
        }
        .id(ShortcutAnchor.recording)

        ShortcutGroup(title: "备用录音键", symbol: "keyboard") {
            row("同样自动选模式", detail: "可用外接键盘或鼠标侧键。") {
                recorder(.secondaryRecording)
            }
            if ShortcutStore.shortcut(for: .secondaryRecording) != nil {
                Divider()
                RecordingGestureEditor(action: .secondaryRecording, baseMode: $secondaryGesture)
            }
        }
        Text("要直接启动某个模式，在工作台选中它，设置「专属录音键」。")
            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 4)
    }

    @ViewBuilder private var inSession: some View {
        ShortcutGroup(title: "控制当前录音", symbol: "waveform") {
            row("指令切分", detail: splitHint) {
                ShortcutRecorder(action: .splitInstruction, defaultShortcut: ShortcutAction.effectiveSplitInstructionShortcut(),
                                 emptyTitle: "设置按键", showsClearButton: true)
                resetButton("恢复默认键 ⌥I") { ShortcutStore.removeShortcutStorage(for: .splitInstruction) }
            }
            Divider()
            row("取消录音", detail: ShortcutStore.shortcut(for: .cancelRecorder) == nil
                ? "连按两次 Esc 取消。" : "按一次取消。") {
                ShortcutRecorder(action: .cancelRecorder, emptyTitle: "双击 Esc")
                resetButton("恢复双击 Esc") {
                    RecorderPanelShortcutManager.resetEscapeConfirmationHint()
                    ShortcutStore.setShortcut(nil, for: .cancelRecorder)
                }
            }
            Divider()
            row("回车结束并发送", detail: "按回车结束录音，粘贴后模拟右侧的发送键。") {
                Picker("发送键", selection: $sendKey) {
                    ForEach(FinishAndSendKey.allCases, id: \.self) { key in
                        Text(key == .none ? "关闭" : key.displayName).tag(key.rawValue)
                    }
                }.labelsHidden().fixedSize()
            }
        }
        .id(ShortcutAnchor.inSession)

        ShortcutGroup(title: "临时切换模式", symbol: "arrow.left.arrow.right") {
            Text("只改变本次录音的文字处理和输出。前十个已启用模式可用 ⌥ 加数字切换。")
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            ForEach(Array(configurations.enumerated()), id: \.element.id) { index, mode in
                Divider()
                HStack(spacing: 9) {
                    ModeIconView(icon: mode.icon, size: 14).frame(width: 18)
                    Text(mode.name).lineLimit(1)
                    Spacer(minLength: 6)
                    if let key = ShortcutAction.recordingModeShortcut(at: index) {
                        ShortcutVisualization(shortcut: key, isRecording: false, isCompact: true)
                    } else {
                        Text("在录音条选择").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            if configurations.count > 1 {
                Button("调整模式顺序", action: reorder).buttonStyle(.link)
            } else if configurations.isEmpty {
                Text("启用模式后可在这里查看按键。").foregroundStyle(.secondary)
            }
        }
        .id(ShortcutAnchor.reference)
    }

    private var splitHint: String {
        if ShortcutAction.effectiveSplitInstructionShortcut() == nil {
            return ShortcutStore.isShortcutCleared(for: .splitInstruction)
                ? "已关闭。重新设置即可启用。" : "⌥I 已占用，请另选按键。"
        }
        return "先说正文，按下后说修改要求。再按一次取消切分。"
    }

    @ViewBuilder private var utilities: some View {
        ShortcutGroup(title: "上一次录音", symbol: "clock.arrow.circlepath") {
            row("粘贴识别原文") { recorder(.pasteLastTranscription) }
            Divider()
            row("粘贴 AI 处理结果") { recorder(.pasteLastEnhancement) }
            Divider()
            row("重新识别", detail: "用当前模式再次转写。") { recorder(.retryLastTranscription) }
        }
        .id(ShortcutAnchor.recent)
        ShortcutGroup(title: "快速打开", symbol: "square.grid.2x2") {
            row("快速查看历史") { recorder(.openQuickHistory) }
            Divider()
            row("添加到词典") { recorder(.quickAddToDictionary) }
        }
    }

    private func row<Controls: View>(_ title: String, detail: String? = nil,
                                     @ViewBuilder controls: () -> Controls) -> some View {
        HStack(spacing: 9) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.body.weight(.medium))
                if let detail {
                    Text(detail).font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
            controls()
        }
    }

    private func resetButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: "arrow.counterclockwise").frame(width: 24, height: 24).contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(title).accessibilityLabel(title)
    }

    private func recorder(_ action: ShortcutAction) -> some View {
        ShortcutRecorder(action: action, emptyTitle: "设置按键", showsClearButton: true) { onChange(action) }
    }
}

private struct ShortcutGroup<Content: View>: View {
    let title: String
    let symbol: String
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            WorkspaceSectionTitle(title: title, symbol: symbol)
            content()
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(WorkspaceSurface(radius: 14))
    }
}
