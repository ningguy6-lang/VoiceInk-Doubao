// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import SwiftUI

struct VoiceActionLibraryEditor: View {
    @Binding var library: VoiceActionLibrary
    let modes: [ModeConfig]
    let provider: AIProvider?
    let model: String?
    @EnvironmentObject private var aiService: AIService
    @State private var search = ""
    @State private var editing: VoiceAction?
    @State private var importing: VoiceActionImport?
    @State private var removing: VoiceAction?
    @State private var utterance = ""
    @State private var trial: Trial?

    private var filtered: [VoiceAction] {
        guard library.actions.count > 5, !search.isEmpty else { return library.actions }
        return library.actions.filter { ($0.name + " " + $0.detail).localizedCaseInsensitiveContains(search) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Text("动作库").font(.body.weight(.semibold))
                Text("\(library.enabled.count) 项启用").font(.caption).foregroundStyle(.secondary)
                Spacer(minLength: 0)
                importMenu
                Button {
                    editing = VoiceAction(name: "", command: .init(sourceKind: .appleShortcut))
                } label: {
                    Label("添加动作", systemImage: "plus")
                }
                .controlSize(.small)
            }
            Text("按录音键说出需求，AI 自动选择动作并填写参数。每次说一件事。")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if library.actions.count > 5 {
                TextField("搜索名称或用途", text: $search).textFieldStyle(.roundedBorder)
            }
            if filtered.isEmpty {
                Text(library.actions.isEmpty ? "添加一个脚本或快捷指令开始使用。" : "没有符合条件的动作。")
                    .font(.callout).foregroundStyle(.secondary).padding(.vertical, 6)
            } else if filtered.count > 5 {
                ScrollView { actionRows }.frame(height: 268)
            } else {
                actionRows
            }
            if !library.actions.isEmpty && library.enabled.isEmpty {
                Text("所有动作已关闭，录音不会调用模型选择动作。").font(.caption).foregroundStyle(.secondary)
            }
            if library.enabled.contains(where: { $0.command.isReminder }) {
                Label("例如说“明天下午五点提醒我拿快递”", systemImage: "mic")
                    .font(.callout).foregroundStyle(.secondary)
            }
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                DisclosureGroup("用文字预览（可选）") {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            TextField("输入一句需求", text: $utterance).textFieldStyle(.roundedBorder)
                            Button("预览结果") {
                                guard let provider else { return }
                                trial = Trial(library: library, text: utterance, provider: provider, model: model)
                            }
                            .disabled(library.problem != nil || provider == nil || provider == .voiceInkRefine ||
                                      utterance.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                        Text("调用一次模型查看所选动作和参数，不执行。平时直接按录音键即可。")
                            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.top, 5)
                }
                InfoTip("所选模型会收到本次文字、本地时间、已启用动作的名称、用途和已有字段定义。脚本源码和路径留在本机。")
            }
            .font(.callout)
        }
        .sheet(item: $editing) { action in
            VoiceActionEditor(action: action, library: library) { updated in
                if let index = library.actions.firstIndex(where: { $0.id == updated.id }) {
                    library.actions[index] = updated
                } else {
                    library.actions.append(updated)
                }
                search = ""
            }
        }
        .sheet(item: $importing) { source in
            VoiceActionImportView(source: source, library: library) { actions in
                library.actions.append(contentsOf: actions)
                search = ""
            }
        }
        .sheet(item: $trial) { input in
            TrialView(input: input).environmentObject(aiService)
        }
        .confirmationDialog("从动作库移除「\(removing?.name ?? "")」？", isPresented: Binding(
            get: { removing != nil }, set: { if !$0 { removing = nil } }
        ), titleVisibility: .visible, presenting: removing) { action in
            Button("移除", role: .destructive) { library.actions.removeAll { $0.id == action.id } }
            Button("取消", role: .cancel) {}
        } message: { _ in
            Text("不会删除本地脚本文件或系统快捷指令。")
        }
    }

    private var importMenu: some View {
        Menu("导入") {
            Button("批量选择快捷指令…") { importing = .shortcuts() }
            Button("批量选择脚本文件…") {
                let panel = NSOpenPanel()
                panel.title = "选择本地脚本文件"
                panel.prompt = "下一步"
                panel.canChooseDirectories = false
                panel.allowsMultipleSelection = true
                if panel.runModal() == .OK { importing = .files(panel.urls) }
            }
            let existing = VoiceActionImport.modes(modes)
            if existing.rows?.isEmpty == false {
                Button("从已有模式复制…") { importing = existing }
            }
            if !library.actions.contains(where: { $0.command.isReminder }) {
                Divider()
                Button("内置 · 添加提醒事项") { editing = .reminder }
            }
        }
        .menuStyle(.borderlessButton).fixedSize().controlSize(.small)
        .help("批量添加快捷指令或脚本文件")
    }

    private var actionRows: some View {
        LazyVStack(spacing: 1) {
            ForEach(filtered) { action in
                actionRow(action)
            }
        }
        .background(AppTheme.Surface.subtle, in: RoundedRectangle(cornerRadius: 10))
    }

    private func actionRow(_ action: VoiceAction) -> some View {
        HStack(spacing: 10) {
            Button { editing = action } label: {
                HStack(spacing: 9) {
                    Image(systemName: action.symbol).font(.system(size: 15, weight: .medium))
                        .frame(width: 27, height: 30).foregroundStyle(WorkspaceSurface.iris)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(action.name).font(.body.weight(.medium)).lineLimit(1)
                        Text(summary(action)).font(.caption).lineLimit(1).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "pencil").foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain).opacity(action.enabled ? 1 : 0.55)
            .help("编辑「\(action.name)」").accessibilityLabel("编辑「\(action.name)」")
            Toggle("启用「\(action.name)」", isOn: Binding(
                get: { action.enabled },
                set: { enabled in
                    if let index = library.actions.firstIndex(where: { $0.id == action.id }) {
                        library.actions[index].enabled = enabled
                    }
                }
            ))
            .toggleStyle(.switch).labelsHidden().controlSize(.small)
            Button { removing = action } label: { Image(systemName: "trash") }
                .buttonStyle(.plain).foregroundStyle(.secondary).help("从动作库移除")
                .accessibilityLabel("移除「\(action.name)」")
        }
        .padding(.horizontal, 11).padding(.vertical, 9)
    }

    private func summary(_ action: VoiceAction) -> String {
        let input = action.schema.map { "AI 填写" + $0.fields.map(\.label).joined(separator: "、") } ?? "AI 自动填参"
        let rule = action.enabled ? (action.confirm ? "运行前确认" : "直接运行") : "已停用"
        return [rule, input].joined(separator: " · ")
    }

    private struct Trial: Identifiable {
        let id = UUID()
        let library: VoiceActionLibrary
        let text: String
        let provider: AIProvider
        let model: String?
    }

    private struct TrialView: View {
        let input: Trial
        @EnvironmentObject private var aiService: AIService
        @Environment(\.dismiss) private var dismiss
        @State private var selection: VoiceActionSelection?
        @State private var message: String?

        var body: some View {
            Group {
                if let selection {
                    ScriptParameterReview(command: selection.action.command, proposal: selection.proposal,
                                          actionName: selection.action.name, onCancel: { dismiss() })
                } else {
                    VStack(spacing: 14) {
                        if let message { Text(message) }
                        else { ProgressView("正在匹配动作…") }
                        Button(message == nil ? "取消" : "关闭") { dismiss() }.keyboardShortcut(.cancelAction)
                    }.padding(24)
                }
            }
            .frame(width: 488, height: 390)
            .task(id: input.id) {
                guard selection == nil, message == nil else { return }
                do {
                    let router = try await VoiceActionRouter.prepared(library: input.library, text: input.text)
                    selection = try await router.select(ai: aiService, provider: input.provider, model: input.model)
                } catch is CancellationError {
                    return
                } catch {
                    message = error.localizedDescription
                }
            }
        }
    }
}
