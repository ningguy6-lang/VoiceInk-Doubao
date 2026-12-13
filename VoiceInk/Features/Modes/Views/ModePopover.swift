import SwiftUI

struct ModePopover: View {
    @ObservedObject var modeManager = ModeManager.shared
    let selectedModeId: UUID?
    let forRecording: Bool
    let onSelect: (ModeConfig) -> Void

    init(selectedModeId: UUID? = nil, forRecording: Bool = false, onSelect: @escaping (ModeConfig) -> Void) {
        self.forRecording = forRecording
        self.selectedModeId = selectedModeId
        self.onSelect = onSelect
    }

    private var effectiveSelectedModeId: UUID? {
        modeManager.resolvedEnabledConfigurationId(preferredId: selectedModeId)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(forRecording ? "仅切换本次录音" : "选择模式")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundColor(AppTheme.Text.primary)
                Spacer()
                Text("\(modeManager.enabledConfigurations.count) 个可用")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12)
            .padding(.top, 8)

            if forRecording {
                Text("更改后处理和输出，保留当前识别模型。")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 12)
            }

            Divider()
                .background(AppTheme.Border.subtle)

            ScrollView {
                let enabledConfigs = modeManager.enabledConfigurations
                VStack(alignment: .leading, spacing: 4) {
                    if enabledConfigs.isEmpty {
                        VStack(alignment: .center, spacing: 8) {
                            Image(systemName: "sparkles")
                                .foregroundColor(AppTheme.Text.secondary)
                                .font(.system(size: 16))
                            Text("暂无可用模式")
                                .foregroundColor(AppTheme.Text.primary)
                                .font(.system(size: 13))
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 16)
                    } else {
                        ForEach(Array(enabledConfigs.enumerated()), id: \.element.id) { index, config in
                            ModeRow(
                                config: config,
                                shortcutText: forRecording
                                    ? ShortcutAction.recordingModeShortcut(at: index)?.displayString
                                    : ShortcutStore.shortcut(for: .mode(config.id))?.displayString,
                                isSelected: effectiveSelectedModeId == config.id,
                                action: { onSelect(config) }
                            )
                        }
                    }
                }
                .padding(.horizontal, 8)
            }
        }
        .frame(width: 248)
        .frame(maxHeight: 360)
        .padding(.vertical, 6)
        .background(AppTheme.Surface.window)
        .popoverAppAppearance()
    }
}

struct ModeRow: View {
    let config: ModeConfig
    var shortcutText: String? = nil
    let isSelected: Bool
    let action: () -> Void

    private var tint: Color {
        config.workflowKind == .dictation ? .secondary : config.workflowKind.tintColor
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Circle()
                    .fill(tint)
                    .frame(width: 6, height: 6)

                ModeIconView(
                    icon: config.icon,
                    size: config.icon.kind == .emoji ? 14 : 12,
                    color: AppTheme.Text.primary
                )
                .frame(width: 16)

                Text(config.name)
                    .foregroundColor(AppTheme.Text.primary)
                    .font(.system(size: 12.5, weight: isSelected ? .semibold : .regular))
                    .lineLimit(1)

                Spacer(minLength: 6)

                if let shortcutText, !shortcutText.isEmpty {
                    Text(shortcutText)
                        .font(.system(size: 10, weight: .semibold, design: .rounded))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .fill(AppTheme.Surface.subtle)
                        )
                }

                if isSelected {
                    Image(systemName: "checkmark")
                        .foregroundColor(AppTheme.Status.positive)
                        .font(.system(size: 10, weight: .bold))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 5)
            .padding(.horizontal, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(isSelected ? AppTheme.Selection.fill : Color.clear)
        .cornerRadius(6)
    }
}
