// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

struct CommandTimeLimitPicker: View {
    let source: CustomCommandSourceKind
    @Binding var limit: CommandTimeLimit
    @State private var draft: String?
    @FocusState private var editingSeconds: Bool

    private var seconds: Binding<Int> {
        Binding(get: { limit.seconds }, set: {
            limit = CommandTimeLimit(mode: .custom, seconds: $0)
            draft = nil
        })
    }

    private var input: Binding<String> {
        Binding(get: { draft ?? String(limit.seconds) }, set: { value in
            draft = value
            if let parsed = Int(value), CommandTimeLimit.range.contains(parsed) {
                limit = CommandTimeLimit(mode: .custom, seconds: parsed)
            }
        })
    }

    private var modePicker: some View {
        Picker("运行时限", selection: $limit.mode) {
            ForEach(CommandTimeLimit.Mode.allCases, id: \.self) { mode in
                Text(mode.title).tag(mode)
            }
        }
        .labelsHidden().pickerStyle(.segmented)
        .controlSize(.small)
        .accessibilityIdentifier("commandTimeLimit")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            let title = Label("运行时限", systemImage: "timer")
                .font(.callout.weight(.medium)).fixedSize()
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    title
                    Spacer(minLength: 0)
                    modePicker.frame(width: 254)
                }
                VStack(alignment: .leading, spacing: 5) {
                    title
                    modePicker
                }
            }
            .onChange(of: limit.mode) { _, _ in draft = nil }

            if let delay = limit.reminderDelay(for: source) {
                Text("运行满 \(delay) 秒时提醒一次。未操作会继续运行。")
                    .font(.caption).foregroundStyle(.secondary)
            } else if limit.mode == .custom {
                HStack(spacing: 6) {
                    Text("超过")
                    TextField("秒数", text: input)
                        .textFieldStyle(.roundedBorder)
                        .monospacedDigit().multilineTextAlignment(.trailing)
                        .frame(width: 65)
                        .focused($editingSeconds)
                        .onSubmit { editingSeconds = false }
                        .onChange(of: editingSeconds) { _, focused in if !focused { draft = nil } }
                        .accessibilityLabel("超时秒数")
                        .accessibilityIdentifier("commandTimeoutSeconds")
                    Stepper("调整秒数", value: seconds, in: CommandTimeLimit.range)
                        .labelsHidden()
                    Text("秒后停止")
                    Spacer(minLength: 2)
                    Menu("常用时长") {
                        ForEach([15, 30, 60, 300, 600, 1800, 3600], id: \.self) { value in
                            Button(value < 60 ? "\(value) 秒" : "\(value / 60) 分钟") {
                                seconds.wrappedValue = value
                            }
                        }
                    }.fixedSize()
                }
                .font(.callout).controlSize(.small)
                if let draft, !CommandTimeLimit.range.contains(Int(draft) ?? 0) {
                    Text("请输入 1 至 86400 的整数，当前仍采用 \(limit.seconds) 秒。")
                        .font(.caption).foregroundStyle(.orange)
                }
            } else {
                Text("不提醒、不自动停止。可在工作台手动停止。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.vertical, 4)
    }
}
