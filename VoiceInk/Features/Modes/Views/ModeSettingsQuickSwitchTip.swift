import SwiftUI

struct ModeSettingsQuickSwitchTip: View {
    let onDismiss: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 6) {
                Text("录音中临时切换")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(AppTheme.Text.primary)
                    .lineLimit(1)

                Text("⌥1 至 ⌥9 和 ⌥0 按顺序分给前十个已启用模式。调整顺序后按键会一起更新。")
                    .font(.system(size: 12))
                    .foregroundColor(AppTheme.Text.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .lineLimit(2)
            }

            Spacer(minLength: 8)

            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(AppTheme.Text.secondary)
                    .frame(width: 22, height: 22)
                    .background(AppTheme.Surface.control)
                    .clipShape(Circle())
            }
            .buttonStyle(.plain)
            .help("隐藏提示")
            .accessibilityLabel("隐藏切换提示")
        }
        .padding(12)
        .background(AppMaterialCardBackground(cornerRadius: AppTheme.Radius.card))
    }
}
