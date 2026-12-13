// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

struct VoiceActionEditor: View {
    @State var action: VoiceAction
    let library: VoiceActionLibrary
    let save: (VoiceAction) -> Void
    @Environment(\.dismiss) private var dismiss

    private var isNew: Bool { !library.actions.contains { $0.id == action.id } }

    private var problem: String? {
        if library.nameTaken(action.name, except: action.id) { return "这个名称已使用，请换一个名称。" }
        return action.problem
    }

    private func text(_ key: WritableKeyPath<ModeCustomCommand, String?>) -> Binding<String> {
        Binding(get: { action.command[keyPath: key] ?? "" },
                set: { action.command[keyPath: key] = $0.isEmpty ? nil : $0 })
    }

    var body: some View {
        VStack(spacing: 14) {
            HStack {
                Text(isNew ? "添加动作" : "编辑动作").font(.title3.weight(.semibold))
                Spacer()
                Toggle("启用", isOn: $action.enabled).toggleStyle(.switch).controlSize(.small)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 13) {
                    Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
                        GridRow {
                            Text("动作名称")
                            TextField("例如「设置闹钟」", text: $action.name)
                        }
                        GridRow {
                            Text("用途")
                            TextField("可选，用一句话说明什么时候用它", text: $action.detail)
                        }
                    }
                    .textFieldStyle(.roundedBorder).controlSize(.large)
                    Text("AI 会根据名称和用途选择动作。别把密钥或私人信息写在这里。")
                        .font(.callout).foregroundStyle(.secondary)
                    Divider()
                    Text("执行方式").font(.body.weight(.semibold))
                    ModeScriptEditorSection(
                        sourceKind: $action.command.sourceKind, inlineCommand: $action.command.command,
                        scriptFilePath: text(\.scriptFilePath), scriptArguments: text(\.scriptArguments),
                        appleShortcutName: text(\.appleShortcutName),
                        appleShortcutOutputHandling: $action.command.appleShortcutOutputHandling,
                        timeLimits: $action.command.timeLimits,
                        usesParameters: action.schema != nil, useReminder: {
                            var reminder = VoiceAction.reminder.command
                            reminder.timeLimits = action.command.timeLimits
                            action.command = reminder
                            if action.name.isEmpty { action.name = VoiceAction.reminder.name }
                        }, isLibraryAction: true
                    )
                    .onChange(of: action.command) { old, new in
                        guard !old.hasSameConfigurationIgnoringTimeLimits(as: new) else { return }
                        // Never inherit direct execution when repointing a trusted action.
                        action.confirm = true
                        if new.isReminder { action.command.parameterSchema = .reminder }
                        if !new.isReminder && (old.sourceKind != new.sourceKind || old.command != new.command ||
                            old.scriptFilePath != new.scriptFilePath || old.appleShortcutName != new.appleShortcutName) {
                            action.command.parameterSchema = nil
                        }
                        if action.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            switch new.sourceKind {
                            case .scriptFile:
                                if let path = new.trimmedScriptFilePath {
                                    action.name = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
                                }
                            case .appleShortcut: action.name = new.trimmedAppleShortcutName ?? ""
                            case .inlineScript: break
                            }
                        }
                    }
                    if !action.command.isReminder {
                        if let schema = action.schema {
                            Text("沿用已有字段 " + schema.fields.map(\.label).joined(separator: "、"))
                                .font(.callout).foregroundStyle(.secondary)
                        }
                        Text(action.command.sourceKind == .appleShortcut
                             ? "AI 提取的数据会作为 JSON 传给「快捷指令输入」。"
                             : "AI 提取的数据会以 JSON 传入脚本的标准输入。无需配置参数。")
                            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    Divider()
                    HStack {
                        Text("运行前确认").font(.body.weight(.semibold))
                        Spacer()
                        Toggle("运行前确认", isOn: $action.confirm).labelsHidden().toggleStyle(.switch)
                    }
                    Text(action.confirm ? "先查看 AI 选中的动作和输入，确认后再执行。" :
                            "匹配且参数完整就直接运行。AI 可能选错，请仅对可信、低风险的动作关闭确认。")
                        .font(.callout).foregroundStyle(action.confirm ? Color.secondary : AppTheme.Status.warningStrong)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(3)
            }
            Divider()
            HStack(spacing: 10) {
                if let problem {
                    Text(problem).font(.callout).foregroundStyle(.secondary).lineLimit(2)
                }
                Spacer(minLength: 4)
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(isNew ? "添加" : "保存") {
                    action.name = action.name.trimmingCharacters(in: .whitespacesAndNewlines)
                    action.detail = action.detail.trimmingCharacters(in: .whitespacesAndNewlines)
                    save(action)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction).disabled(problem != nil)
            }
            .controlSize(.large)
        }
        .padding(20).frame(width: 554, height: 630)
    }
}
