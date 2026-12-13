// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

struct ModeShortcutSetup: View {
    let id: UUID
    let shortcut: Shortcut?
    let gesture: RecordingShortcutManager.Mode
    let isDraft: Bool
    let isEnabled: Bool

    var body: some View {
        let useTwoLines = (shortcut?.displayTokens.count ?? 0) > 4 || (shortcut?.displayString.count ?? 0) > 16
        let keyLayout = useTwoLines
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(spacing: 8))
        VStack(alignment: .leading, spacing: 10) {
            keyLayout {
                WorkspaceSectionTitle(title: "专属录音键", symbol: "keyboard").fixedSize()
                if !useTwoLines { Spacer(minLength: 0) }
                ShortcutRecorder(action: .mode(id), emptyTitle: "设置按键", showsClearButton: true)
            }
            if !isEnabled || isDraft {
                Text(isDraft ? "创建后生效" : "模式已停用，启用后生效")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if shortcut != nil {
                RecordingGestureEditor(action: .mode(id), baseMode: .constant(gesture))
            } else {
                Text("用一个按键直接启动这个模式，跳过应用和网站匹配。")
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }
}
