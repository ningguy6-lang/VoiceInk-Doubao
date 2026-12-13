// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Only visual data travels to the mode selector. An incomplete draft must
/// never replace the runnable configuration or become the active mode.
struct ModeEditorPreview: Equatable {
    let id: UUID
    let name: String
    let icon: ModeIcon
    let output: String?
    let isUnsaved: Bool

    init(draft: ModeConfigDraft, isUnsaved: Bool) {
        id = draft.id
        name = draft.name
        icon = draft.icon
        output = draft.customName != nil && draft.name != draft.workflowIdentity.title
            ? draft.workflowIdentity.title : nil
        self.isUnsaved = isUnsaved
    }
}

struct ModePreviewKey: PreferenceKey {
    static let defaultValue: ModeEditorPreview? = nil

    static func reduce(value: inout ModeEditorPreview?, nextValue: () -> ModeEditorPreview?) {
        value = nextValue() ?? value
    }
}

struct ModeNameEditor: View {
    let automaticName: String
    let isAutomatic: Bool
    let otherNames: Set<String>
    let onChange: (String?) -> Void
    @State private var text: String
    @FocusState private var isFocused: Bool
    @Environment(\.dismiss) private var dismiss

    init(draft: ModeConfigDraft, modes: [ModeConfig], onChange: @escaping (String?) -> Void) {
        automaticName = draft.automaticName
        isAutomatic = draft.customName == nil
        otherNames = Set(modes.filter { $0.id != draft.id }.map(\.name))
        self.onChange = onChange
        _text = State(initialValue: draft.name)
    }

    private var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var error: String? {
        if trimmed.isEmpty { return "请输入模式名称。" }
        if otherNames.contains(trimmed) { return "已有同名模式，请换一个名称。" }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("模式名称").font(.headline)
                Spacer()
                Text(isAutomatic ? "当前自动命名" : "当前自定义")
                    .font(.caption).foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 6) {
                TextField("输入名称", text: $text)
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.large)
                    .focused($isFocused)
                    .accessibilityLabel("自定义模式名称")
                    .onSubmit { confirm() }
                if let error {
                    Text(error).foregroundStyle(.red).font(.callout)
                } else {
                    Text("自定义后，切换处理方式或目标语言会保留这个名称。")
                        .font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if !isAutomatic {
                HStack {
                    Button("恢复自动命名") { onChange(nil) }
                        .buttonStyle(.link)
                    Text(automaticName).font(.callout).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle)
                }
            }
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("使用此名称") { confirm() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(error != nil)
            }
        }
        .padding(16)
        .frame(width: 340)
        .onAppear { isFocused = true }
    }

    private func confirm() {
        guard error == nil else { return }
        onChange(trimmed)
    }
}
