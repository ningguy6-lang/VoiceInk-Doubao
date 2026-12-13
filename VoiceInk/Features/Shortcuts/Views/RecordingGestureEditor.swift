// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

extension RecordingShortcutManager.Mode {
    var gestureTitle: String {
        switch self {
        case .toggle: "点按开关"
        case .pushToTalk: "按住说话"
        case .hybrid: "点按或按住"
        case .doubleTap: "双击启动"
        }
    }

    func instructions(holdEnabled: Bool) -> String {
        switch self {
        case .toggle: "按一次开始，再按一次结束。"
        case .pushToTalk: "按住录音，松开结束。"
        case .hybrid: "轻点切换录音。按住满 0.5 秒后松开结束。"
        case .doubleTap: holdEnabled
            ? "双击免提，再按一次结束。第二下或启动时再按住满 0.5 秒，松开结束。"
            : "双击免提，再按一次结束。第二下长按不会启动。"
        }
    }
}

/// All recording keys use the same controls. Editing a mode snapshots the current
/// values for that mode, without ever writing through to the shared settings.
struct RecordingGestureEditor: View {
    typealias Mode = RecordingShortcutManager.Mode
    let action: ShortcutAction
    @Binding var baseMode: Mode
    @AppStorage(RecordingDoubleTapSettings.holdKey) private var sharedHold = true
    @AppStorage(RecordingDoubleTapSettings.intervalKey) private var sharedInterval = RecordingDoubleTapSettings.defaultInterval
    @State private var revision = 0

    private var isMode: Bool {
        if case .mode = action { return true }
        return false
    }

    private var custom: RecordingGestureOverride? {
        _ = revision
        return ShortcutStore.gesture(for: action)
    }

    private var timing: RecordingDoubleTapSettings {
        custom?.doubleTap ?? .init(holdEnabled: sharedHold, intervalTenths: sharedInterval)
    }

    private var selected: Mode { isMode ? custom?.mode ?? baseMode : baseMode }

    private var selection: Binding<Mode?> {
        Binding(get: { isMode ? custom?.mode : baseMode }, set: { value in
            if isMode {
                ShortcutStore.setGesture(value.map { .init(mode: $0, doubleTap: timing) }, for: action)
            } else if let value {
                baseMode = value
            }
        })
    }

    private func setTiming(_ value: RecordingDoubleTapSettings) {
        if action == .primaryRecording {
            sharedHold = value.holdEnabled
            sharedInterval = value.intervalTenths
        } else {
            ShortcutStore.setGesture(.init(mode: isMode ? selected : nil, doubleTap: value), for: action)
        }
    }

    var body: some View {
        let configuration = timing
        let title = action == .primaryRecording ? "默认手势" : "录音手势"
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 6) {
                Text(title)
                Spacer(minLength: 0)
                Picker(title, selection: selection) {
                    if isMode {
                        Text("跟随默认 · \(baseMode.gestureTitle)").tag(nil as Mode?)
                        Divider()
                    }
                    ForEach(Mode.allCases, id: \.self) { mode in
                        Text(mode.gestureTitle).tag(Optional(mode))
                    }
                }
                .labelsHidden()
                .fixedSize()
                .accessibilityLabel(title)
            }
            if selected == .doubleTap {
                VStack(spacing: 8) {
                    HStack {
                        Text("双击间隔")
                        Spacer(minLength: 4)
                        TapIntervalControl(tenths: configuration.intervalTenths) { value in
                            setTiming(.init(holdEnabled: configuration.holdEnabled, intervalTenths: value))
                        }
                    }
                    .help("从第一次松开到第二次按下，允许间隔 0.3 至 1.5 秒。")
                    HStack {
                        Text("按住说话，松开结束")
                        Spacer(minLength: 4)
                        Toggle("按住说话，松开结束", isOn: Binding(
                            get: { configuration.holdEnabled },
                            set: { setTiming(.init(holdEnabled: $0, intervalTenths: configuration.intervalTenths)) }
                        ))
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                    }
                }
                .padding(.vertical, 9)
                .padding(.horizontal, 10)
                .background(WorkspaceSurface.iris.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
            }
            Text(selected.instructions(holdEnabled: configuration.holdEnabled))
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if isMode {
                HStack {
                    Text(custom == nil ? "调整只影响这个模式" : "已为这个模式单独设置")
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 2)
                    if custom != nil {
                        Button("恢复跟随") { ShortcutStore.setGesture(nil, for: action) }
                            .buttonStyle(.link)
                    }
                }
                .font(.caption)
            } else if action == .secondaryRecording && selected == .doubleTap && custom != nil {
                Button("恢复默认双击设置") { ShortcutStore.setGesture(nil, for: action) }
                    .buttonStyle(.link).font(.caption)
            }
        }
        .font(.callout)
        .onReceive(NotificationCenter.default.publisher(for: ShortcutStore.shortcutDidChange)) { note in
            if note.object as? ShortcutAction == action { revision += 1 }
        }
        .onReceive(NotificationCenter.default.publisher(for: ShortcutStore.timingDidChange)) { note in
            if note.object as? ShortcutAction == action { revision += 1 }
        }
    }
}

private struct TapIntervalControl: View {
    let tenths: Int
    let onChange: (Int) -> Void
    private let limits = RecordingDoubleTapSettings.intervalRange
    private var label: String { String(format: "%.1f 秒", Double(tenths) / 10) }

    var body: some View {
        HStack(spacing: 3) {
            if tenths != RecordingDoubleTapSettings.defaultInterval {
                Button { onChange(RecordingDoubleTapSettings.defaultInterval) } label: {
                    Image(systemName: "arrow.counterclockwise")
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("恢复 0.7 秒")
                .accessibilityLabel("恢复双击间隔 0.7 秒")
            }
            adjust(-1, "缩短双击间隔")
            Text(label).font(.callout.monospacedDigit().weight(.medium))
                .frame(minWidth: 54, minHeight: 24)
                .accessibilityLabel("双击间隔 \(label)")
            adjust(1, "延长双击间隔")
        }
    }

    private func adjust(_ delta: Int, _ title: String) -> some View {
        Button { onChange(tenths + delta) } label: {
            Image(systemName: delta < 0 ? "minus" : "plus")
                .font(.system(size: 11, weight: .semibold))
                .frame(width: 26, height: 24)
                .contentShape(Rectangle())
                .background(WorkspaceSurface.fill, in: RoundedRectangle(cornerRadius: 7))
                .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(AppTheme.Border.control, lineWidth: 0.7))
        }
        .buttonStyle(.plain)
        .disabled(!limits.contains(tenths + delta))
        .accessibilityLabel(title)
        .help(title + " 0.1 秒")
    }
}
