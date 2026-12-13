// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

struct ScriptParameterEditor: View {
    @Binding var draft: ModeConfigDraft
    let useReminder: () -> Void
    @State private var editing = false

    private var schema: ScriptParameterSchema { draft.scriptParameterSchema ?? .reminder }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Label("AI 提取参数", systemImage: "sparkles").font(.body.weight(.semibold))
                Spacer()
                if !draft.isReminder {
                    Button("编辑参数") { editing = true }.controlSize(.small)
                }
            }
            if draft.isReminder {
                Text("例如“明天下午三点提醒我去银行”")
                    .font(.callout).foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    sampleField("事项", "去银行", symbol: "checklist")
                    sampleField("提醒时间", "明天 15:00", symbol: "clock")
                }
            } else {
                ScriptParameterBindingsView(schema: schema, source: draft.customCommandSourceKind)
                if draft.customCommandSourceKind == .inlineScript,
                   draft.customCommand.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, schema == .reminder {
                    Button("使用语音提醒模板") { useReminder() }.buttonStyle(.link)
                }
            }
            Text("模型仅接收口述文字、字段定义和本地时间。每次先核对，再运行。")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .sheet(isPresented: $editing) {
            ScriptFieldEditor(schema: schema) { draft.scriptParameterSchema = $0 }
        }
    }

    private func sampleField(_ label: String, _ value: String, symbol: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Label(label, systemImage: symbol).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.body.weight(.medium))
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AppTheme.Surface.subtle, in: RoundedRectangle(cornerRadius: 9))
    }
}

struct ScriptParameterBindingsView: View {
    let schema: ScriptParameterSchema
    let source: CustomCommandSourceKind

    var body: some View {
        ForEach(schema.fields, id: \.key) { field in
            HStack(spacing: 8) {
                Text(field.label).lineLimit(1)
                Text(field.kind.title).font(.caption).foregroundStyle(.secondary)
                Spacer(minLength: 2)
                Text(bindingName(field))
                    .font(.system(.callout, design: .monospaced))
                    .foregroundStyle(WorkspaceSurface.iris)
                    .textSelection(.enabled)
            }
            .font(.callout)
        }
        Text(bindingHelp).font(.caption).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func bindingName(_ field: ScriptParameterField) -> String {
        switch source {
        case .appleShortcut: field.key
        case .inlineScript: "$" + field.environmentKey
        case .scriptFile: "{{" + field.key + "}}"
        }
    }

    private var bindingHelp: String {
        switch source {
        case .appleShortcut:
            return "快捷指令输入为 JSON 文本。用「从输入中获取词典」按变量名取值。"
        case .inlineScript:
            return "标准输入是 JSON。请用双引号包住上面的环境变量，直接读取参数。"
        case .scriptFile:
            return "标准输入是 JSON。可把上面的占位符填入附加参数，每个值独立传入。"
        }
    }
}

struct ScriptFieldEditor: View {
    private struct Row: Identifiable {
        let id = UUID()
        var field: ScriptParameterField
    }

    @State private var rows: [Row]
    @Environment(\.dismiss) private var dismiss
    let apply: (ScriptParameterSchema) -> Void

    init(schema: ScriptParameterSchema, apply: @escaping (ScriptParameterSchema) -> Void) {
        _rows = State(initialValue: schema.fields.map { Row(field: $0) })
        self.apply = apply
    }

    private var schema: ScriptParameterSchema { .init(fields: rows.map(\.field)) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("从口述中提取哪些参数？").font(.title3.weight(.semibold))
            Text("每项都需要有值。用含义告诉 AI 该找什么，用变量名与脚本对应。请勿填写密码或密钥。")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Text("含义").frame(maxWidth: .infinity, alignment: .leading)
                Text("变量名").frame(width: 138, alignment: .leading)
                Text("类型").frame(width: 110, alignment: .leading)
                Color.clear.frame(width: 22, height: 1)
            }.font(.caption.weight(.medium)).foregroundStyle(.secondary)
            ScrollView {
                VStack(spacing: 10) {
                    ForEach($rows) { $row in
                        HStack(spacing: 8) {
                            TextField("例如，事项", text: $row.field.label).accessibilityLabel("参数含义")
                            TextField("title", text: $row.field.key)
                                .font(.system(.body, design: .monospaced)).frame(width: 138)
                                .accessibilityLabel("变量名")
                            Picker("类型", selection: $row.field.kind) {
                                ForEach(ScriptParameterField.Kind.allCases, id: \.self) { kind in
                                    Text(kind.title).tag(kind)
                                }
                            }.labelsHidden().frame(width: 110)
                            Button {
                                rows.removeAll { $0.id == row.id }
                            } label: {
                                Image(systemName: "minus.circle").frame(width: 22)
                            }.buttonStyle(.plain).disabled(rows.count == 1).help("移除此参数")
                        }
                    }
                }.padding(3)
            }
            .frame(height: min(260, 42 * CGFloat(rows.count) + 5))
            HStack {
                Button { rows.append(Row(field: .init(key: "", label: "", kind: .text))) } label: {
                    Label("添加参数", systemImage: "plus")
                }.disabled(rows.count >= ScriptParameterSchema.limit)
                Spacer()
                Button("使用提醒示例") { rows = ScriptParameterSchema.reminder.fields.map { Row(field: $0) } }
                    .buttonStyle(.link)
            }
            Divider()
            HStack {
                if let problem = schema.problem {
                    Text(problem).font(.caption).foregroundStyle(AppTheme.Status.warningStrong)
                }
                Spacer(minLength: 4)
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("应用") { apply(schema); dismiss() }.keyboardShortcut(.defaultAction)
                    .disabled(schema.problem != nil)
            }
        }
        .padding(22).frame(width: 536)
    }
}

struct ScriptParameterTrial: View {
    let command: ModeCustomCommand
    let provider: AIProvider?
    let model: String?
    @EnvironmentObject private var aiService: AIService
    @State private var text = ""
    @State private var trial: Trial?

    private struct Trial: Identifiable {
        let id = UUID()
        let text: String
        let command: ModeCustomCommand
        let provider: AIProvider
        let model: String?
    }

    var body: some View {
        DisclosureGroup("用文字预览（可选）") {
            HStack {
                TextField("输入一段口述", text: $text).textFieldStyle(.roundedBorder)
                Button("预览参数") {
                    guard let provider else { return }
                    trial = Trial(text: text, command: command, provider: provider, model: model)
                }
                .disabled(provider == nil || provider == .voiceInkRefine || command.parameterProblem != nil ||
                          text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            Text("点击后会调用一次所选模型，不会运行脚本或创建提醒。")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .sheet(item: $trial) { input in
            TrialSheet(input: input).environmentObject(aiService)
        }
    }

    private struct TrialSheet: View {
        let input: Trial
        @EnvironmentObject private var aiService: AIService
        @Environment(\.dismiss) private var dismiss
        @State private var proposal: ScriptParameterProposal?
        @State private var message: String?

        var body: some View {
            Group {
                if let proposal {
                    ScriptParameterReview(command: input.command, proposal: proposal, onCancel: { dismiss() })
                } else {
                    VStack(spacing: 14) {
                        if let message { Text(message) }
                        else { ProgressView("正在提取参数…") }
                        Button(message == nil ? "取消" : "关闭") { dismiss() }.keyboardShortcut(.cancelAction)
                    }.padding(24)
                }
            }
            .frame(width: 480, height: 390)
            .task(id: input.id) {
                guard let schema = input.command.parameterSchema, proposal == nil, message == nil else { return }
                do {
                    let request = try ScriptParameterRequest(schema: schema, transcript: input.text)
                    proposal = try await request.extract(using: aiService, provider: input.provider, model: input.model)
                } catch is CancellationError {
                    return
                } catch {
                    message = error.localizedDescription
                }
            }
        }
    }
}
