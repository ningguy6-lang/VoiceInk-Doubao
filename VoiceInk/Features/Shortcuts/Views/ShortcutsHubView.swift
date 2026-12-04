// SPDX-License-Identifier: GPL-3.0-or-later
// Added for this modified fork of Beingpax/VoiceInk on 2026-12-04.
// Licensed under the GNU General Public License v3.0 (see LICENSE).

import Carbon.HIToolbox
import SwiftUI

@MainActor
struct ShortcutsHubView: View {
    @EnvironmentObject private var recordingShortcutManager: RecordingShortcutManager
    @EnvironmentObject private var enhancementService: AIEnhancementService
    @EnvironmentObject private var mainWindowNavigation: MainWindowNavigation
    @ObservedObject private var modeManager = ModeManager.shared

    @State private var splitInstructionResetID = 0
    @State private var cancelRecordingResetID = 0
    @State private var shortcutRefreshToken = 0

    private static let defaultCancelRecordingShortcut = Shortcut.key(
        keyCode: UInt16(kVK_Escape),
        modifierFlags: []
    )

    private var primaryShortcutLabel: String {
        _ = shortcutRefreshToken
        if recordingShortcutManager.primaryRecordingShortcut == .custom,
            let shortcut = ShortcutStore.shortcut(for: .primaryRecording)
        {
            return shortcut.displayString
        }
        return "未设置"
    }

    private var splitShortcutLabel: String {
        _ = shortcutRefreshToken
        return ShortcutAction.effectiveSplitInstructionShortcut()?.displayString ?? "未设置"
    }

    private var boundModeChords: [(mode: ModeConfig, shortcut: Shortcut)] {
        _ = shortcutRefreshToken
        return modeManager.enabledConfigurations.compactMap { mode in
            guard let shortcut = ShortcutStore.shortcut(for: .mode(mode.id)) else { return nil }
            return (mode, shortcut)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            headerSection

            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 16) {
                    inRecordingGestureCheatSheet

                    primaryRecordingCard

                    modeShortcutsCard

                    utilityShortcutsCard
                }
                .padding(.horizontal, 24)
                .padding(.top, 16)
                .padding(.bottom, 28)
                .frame(maxWidth: 980, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .center)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onReceive(NotificationCenter.default.publisher(for: ShortcutStore.shortcutDidChange)) { _ in
            shortcutRefreshToken += 1
        }
    }

    // MARK: - Header

    private var headerSection: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("快捷键")
                    .font(.system(size: 20, weight: .bold))
                Text("集中管理录音主控键、各模式专属键位、录音中途组合切换与指令切分。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Button {
                mainWindowNavigation.navigate(to: .modes)
            } label: {
                Label("前往工作台管理模式", systemImage: "sparkles.square.fill.on.square")
                    .font(.system(size: 12, weight: .medium))
            }
            .buttonStyle(.bordered)
        }
        .padding(.horizontal, 24)
        .padding(.top, 14)
        .padding(.bottom, 10)
    }

    // MARK: - Gesture Cheat Sheet

    private var inRecordingGestureCheatSheet: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 6) {
                Image(systemName: "keyboard.badge.ellipsis")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(AppTheme.Accent.primary)
                Text("录音手势与中途组合速查")
                    .font(.system(size: 13.5, weight: .semibold))
                Spacer()
                Text("当前主手势：\(recordingShortcutManager.primaryRecordingShortcutMode.displayName)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            HStack(alignment: .top, spacing: 10) {
                gestureTile(
                    keycap: primaryShortcutLabel,
                    title: "常规录音",
                    detail: "按住或点按主录音键说话，自动按当前默认或匹配模式处理。",
                    tint: AppTheme.Accent.primary
                )

                gestureTile(
                    keycap: "按住 + 模式字母",
                    title: "中途切后处理",
                    detail: "按住录音说话时加按任一已绑定模式的字母，立即切换本次后处理。",
                    tint: Color(nsColor: .systemTeal)
                )

                gestureTile(
                    keycap: "按住 + \(splitShortcutLabel)",
                    title: "语音指令切分",
                    detail: "前半段作待处理正文，按下切分键后说的话自动作 AI 修改指令。",
                    tint: Color(nsColor: .systemOrange)
                )
            }

            if !boundModeChords.isEmpty {
                Divider().opacity(0.45)

                VStack(alignment: .leading, spacing: 6) {
                    Text("已绑定模式键位一览（点击可跳转编辑）")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)

                    FlowLayout(spacing: 7) {
                        ForEach(boundModeChords, id: \.mode.id) { item in
                            Button {
                                mainWindowNavigation.openMode(item.mode.id)
                            } label: {
                                HStack(spacing: 6) {
                                    ModeIconView(
                                        icon: item.mode.icon,
                                        size: item.mode.icon.kind == .emoji ? 12 : 11
                                    )
                                    .frame(width: 15, height: 15)

                                    Text(item.mode.name)
                                        .font(.system(size: 11.5, weight: .medium))
                                        .foregroundStyle(.primary)

                                    Text(item.shortcut.displayString)
                                        .font(.system(size: 10.5, weight: .bold, design: .rounded))
                                        .foregroundStyle(
                                            item.mode.workflowKind == .dictation
                                                ? AppTheme.Accent.primary
                                                : item.mode.workflowKind.tintColor
                                        )
                                        .padding(.horizontal, 5.5)
                                        .padding(.vertical, 1.5)
                                        .background(
                                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                                .fill(AppTheme.Surface.subtle)
                                        )
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5)
                                .background(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .fill(AppTheme.Surface.control)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .strokeBorder(AppTheme.Border.control.opacity(0.5), lineWidth: 0.75)
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .fill(AppMaterialCardBackground.fill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .strokeBorder(AppTheme.Border.card, lineWidth: 1)
        )
    }

    private func gestureTile(keycap: String, title: String, detail: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(keycap)
                .font(.system(size: 11, weight: .bold, design: .rounded))
                .foregroundStyle(tint)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(tint.opacity(0.13))
                )

            Text(title)
                .font(.system(size: 12.5, weight: .semibold))

            Text(detail)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(AppTheme.Surface.control.opacity(0.7))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(AppTheme.Border.control.opacity(0.45), lineWidth: 0.75)
        )
    }

    // MARK: - Primary Recording Shortcuts

    private var primaryRecordingCard: some View {
        ShortcutsSectionCard(
            title: "录音主控与指令切分",
            subtitle: "支持键盘组合键与鼠标侧键"
        ) {
            VStack(spacing: 12) {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("主录音快捷键")
                            .font(.system(size: 13, weight: .medium))
                        Text("最常用的全局录音启动键")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    shortcutModePicker(binding: $recordingShortcutManager.primaryRecordingShortcutMode)

                    ShortcutRecorder(action: .primaryRecording) {
                        recordingShortcutManager.primaryRecordingShortcut = .custom
                        recordingShortcutManager.updateShortcutStatus()
                    }
                    .controlSize(.small)
                }

                Divider().opacity(0.45)

                if recordingShortcutManager.secondaryRecordingShortcut != .none {
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("副录音快捷键")
                                .font(.system(size: 13, weight: .medium))
                            Text("可选备用录音键，适合外接键盘或鼠标侧键")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        Spacer()

                        shortcutModePicker(binding: $recordingShortcutManager.secondaryRecordingShortcutMode)

                        ShortcutRecorder(action: .secondaryRecording) {
                            recordingShortcutManager.secondaryRecordingShortcut = .custom
                            recordingShortcutManager.updateShortcutStatus()
                        }
                        .controlSize(.small)

                        Button {
                            withAnimation { recordingShortcutManager.secondaryRecordingShortcut = .none }
                        } label: {
                            Image(systemName: "minus.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .help("移除副快捷键")
                    }
                } else {
                    HStack {
                        Text("副录音快捷键")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("添加副快捷键") {
                            withAnimation { recordingShortcutManager.secondaryRecordingShortcut = .custom }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }

                Divider().opacity(0.45)

                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 4) {
                            Text("录音中指令切分键")
                                .font(.system(size: 13, weight: .medium))
                            InfoTip("按住录音快捷键说话时加按此键（默认 ⌥I），前面说的话会作为待处理正文，后面说的话自动作为对前文的口语 AI 指令；再按一次可取消切分。")
                        }
                        Text("一句话内先说内容、按键后再说改写指令，自动交由 AI 执行")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    ShortcutRecorder(
                        action: .splitInstruction,
                        defaultShortcut: ShortcutAction.defaultSplitInstructionShortcut,
                        emptyTitle: "点击绑定",
                        showsClearButton: true
                    )
                    .id(splitInstructionResetID)
                    .controlSize(.small)

                    Button {
                        ShortcutStore.removeShortcutStorage(for: .splitInstruction)
                        splitInstructionResetID += 1
                    } label: {
                        Image(systemName: "arrow.counterclockwise")
                    }
                    .buttonStyle(.plain)
                    .help("恢复默认（⌥I）")
                }
            }
        }
    }

    // MARK: - Per-Mode Shortcuts

    private var modeShortcutsCard: some View {
        ShortcutsSectionCard(
            title: "不同快捷键对应不同后处理",
            subtitle: "按下对应键直接录音并走该模式后处理；按住主录音键加按模式字母也可中途切换"
        ) {
            if modeManager.enabledConfigurations.isEmpty {
                Text("尚未启用任何模式，请先前往「工作台」创建或启用模式。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(modeManager.enabledConfigurations.enumerated()), id: \.element.id) { index, mode in
                        if index > 0 {
                            Divider().opacity(0.45)
                                .padding(.vertical, 8)
                        }

                        HStack(spacing: 10) {
                            ModeIconView(icon: mode.icon, size: mode.icon.kind == .emoji ? 16 : 13)
                                .frame(width: 26, height: 26)
                                .background(
                                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                                        .fill(AppTheme.Surface.control)
                                )

                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(mode.name)
                                        .font(.system(size: 13, weight: .semibold))
                                        .lineLimit(1)

                                    if mode.isDefault {
                                        Text("默认")
                                            .font(.system(size: 10, weight: .semibold))
                                            .foregroundStyle(.secondary)
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 1)
                                            .background(Capsule().fill(AppTheme.Surface.subtle))
                                    }
                                }

                                Text(mode.postProcessingBadgeLabel(prompts: enhancementService.allPrompts))
                                    .font(.caption)
                                    .foregroundStyle(
                                        mode.workflowKind == .dictation
                                            ? Color.secondary
                                            : mode.workflowKind.tintColor
                                    )
                                    .lineLimit(1)
                            }

                            Spacer(minLength: 8)

                            ShortcutRecorder(
                                action: .mode(mode.id),
                                emptyTitle: "绑定快捷键",
                                showsClearButton: true
                            )
                            .controlSize(.small)

                            Button {
                                mainWindowNavigation.openMode(mode.id)
                            } label: {
                                Image(systemName: "slider.horizontal.3")
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(.secondary)
                                    .frame(width: 26, height: 26)
                                    .background(
                                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                                            .fill(AppTheme.Surface.subtle)
                                    )
                            }
                            .buttonStyle(.plain)
                            .help("在工作台编辑此模式")
                        }
                    }
                }
            }
        }
    }

    // MARK: - Utility Shortcuts

    private var utilityShortcutsCard: some View {
        ShortcutsSectionCard(
            title: "辅助与回顾快捷键",
            subtitle: "快速复粘贴、重新识别或取消当前录音"
        ) {
            VStack(spacing: 12) {
                utilityRow(
                    title: "粘贴上次识别原文",
                    subtitle: "重新粘贴最近一次未经 AI 改写的原始转写结果"
                ) {
                    ShortcutRecorder(action: .pasteLastTranscription) {
                        recordingShortcutManager.updateShortcutStatus()
                    }
                    .controlSize(.small)
                }

                Divider().opacity(0.45)

                utilityRow(
                    title: "粘贴上次 AI 处理结果",
                    subtitle: "重新粘贴最近一次润色/翻译后的最终文本"
                ) {
                    ShortcutRecorder(action: .pasteLastEnhancement) {
                        recordingShortcutManager.updateShortcutStatus()
                    }
                    .controlSize(.small)
                }

                Divider().opacity(0.45)

                utilityRow(
                    title: "重新识别上次录音",
                    subtitle: "使用当前模式与模型重新转写最近一段音频"
                ) {
                    ShortcutRecorder(action: .retryLastTranscription) {
                        recordingShortcutManager.updateShortcutStatus()
                    }
                    .controlSize(.small)
                }

                Divider().opacity(0.45)

                utilityRow(
                    title: "取消当前录音",
                    subtitle: "默认双击 Esc 取消录音，也可指定专属单键"
                ) {
                    HStack(spacing: 8) {
                        ShortcutRecorder(
                            action: .cancelRecorder,
                            defaultShortcut: Self.defaultCancelRecordingShortcut
                        )
                        .id(cancelRecordingResetID)
                        .controlSize(.small)

                        Button {
                            RecorderPanelShortcutManager.resetEscapeConfirmationHint()
                            ShortcutStore.setShortcut(nil, for: .cancelRecorder)
                            cancelRecordingResetID += 1
                        } label: {
                            Image(systemName: "arrow.counterclockwise")
                        }
                        .buttonStyle(.plain)
                        .help("恢复默认（双击 Esc）")
                    }
                }
            }
        }
    }

    private func utilityRow<Control: View>(
        title: String,
        subtitle: String,
        @ViewBuilder control: () -> Control
    ) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13, weight: .medium))
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            control()
        }
    }

    @ViewBuilder
    private func shortcutModePicker(binding: Binding<RecordingShortcutManager.Mode>) -> some View {
        Picker("", selection: binding) {
            ForEach(RecordingShortcutManager.Mode.allCases, id: \.self) { mode in
                Text(mode.displayName).tag(mode)
            }
        }
        .labelsHidden()
        .fixedSize()
    }
}

private struct ShortcutsSectionCard<Content: View>: View {
    let title: String
    let subtitle: String
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 14, weight: .semibold))
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Divider().opacity(0.5)

            content()
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .fill(AppMaterialCardBackground.fill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .strokeBorder(AppTheme.Border.card, lineWidth: 1)
        )
    }
}
