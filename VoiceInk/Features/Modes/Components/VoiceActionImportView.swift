// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Keep the local target separate from the public name the user can change before adding it.
struct VoiceActionImport: Identifiable {
    struct Row: Identifiable {
        let id = UUID()
        let target: String
        var name: String
        let command: ModeCustomCommand
        var selected: Bool

        var action: VoiceAction {
            VoiceAction(id: id, name: name.trimmingCharacters(in: .whitespacesAndNewlines), command: command)
        }
    }

    let id = UUID()
    let title: String
    var rows: [Row]?

    static func shortcuts(_ names: [String]? = nil) -> Self {
        Self(title: "从快捷指令添加", rows: names?.map { name in
            Row(target: name, name: name, command: .init(sourceKind: .appleShortcut, appleShortcutName: name),
                selected: false)
        })
    }

    static func files(_ urls: [URL]) -> Self {
        Self(title: "从脚本文件添加", rows: urls.map { url in
            Row(target: url.path, name: url.deletingPathExtension().lastPathComponent,
                command: .init(sourceKind: .scriptFile, scriptFilePath: url.path), selected: true)
        })
    }

    static func modes(_ modes: [ModeConfig]) -> Self {
        Self(title: "从已有模式复制", rows: modes.compactMap { mode in
            guard mode.outputMode == .customCommand, mode.activeActionLibrary == nil,
                  let command = mode.customCommand, command.isConfigured else { return nil }
            return Row(target: "\(mode.name) · \(command.sourceKind.title)", name: mode.name,
                       command: command, selected: false)
        })
    }
}

struct VoiceActionImportView: View {
    let source: VoiceActionImport
    let library: VoiceActionLibrary
    let save: ([VoiceAction]) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var rows: [VoiceActionImport.Row]
    @State private var loading: Bool
    @State private var error: String?
    @State private var search = ""

    init(source: VoiceActionImport, library: VoiceActionLibrary, save: @escaping ([VoiceAction]) -> Void) {
        self.source = source
        self.library = library
        self.save = save
        _rows = State(initialValue: source.rows ?? [])
        _loading = State(initialValue: source.rows == nil)
    }

    private var selected: [VoiceAction] { rows.filter(\.selected).map(\.action) }

    private var problem: String? {
        guard !selected.isEmpty else { return nil }
        return VoiceActionLibrary(actions: library.actions + selected).problem
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(source.title).font(.title3.weight(.semibold))
            Text("右侧名称用于 AI 选择动作，可以先改名。脚本和快捷指令会收到 AI 提取的 JSON 数据。")
                .font(.callout).foregroundStyle(.secondary)
            if loading {
                ProgressView("正在读取本机快捷指令…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if rows.isEmpty {
                Text(error ?? "没有找到可添加的项目。").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                TextField("搜索本机项目", text: $search).textFieldStyle(.roundedBorder)
                HStack {
                    Text("本机项目").padding(.leading, 26)
                    Spacer()
                    Text("动作名称").frame(width: 218, alignment: .leading)
                }
                .font(.caption.weight(.medium)).foregroundStyle(.secondary)
                ScrollView {
                    LazyVStack(spacing: 9) {
                        ForEach($rows) { $row in
                            if search.isEmpty || row.target.localizedCaseInsensitiveContains(search) {
                                HStack(spacing: 8) {
                                    Toggle(isOn: $row.selected) {
                                        Text(row.target).lineLimit(1).truncationMode(.middle).help(row.target)
                                    }
                                    .toggleStyle(.checkbox)
                                    Spacer(minLength: 0)
                                    TextField("动作名称", text: $row.name)
                                        .textFieldStyle(.roundedBorder).frame(width: 214)
                                        .disabled(!row.selected)
                                }
                            }
                        }
                    }
                    .padding(.vertical, 3).padding(.horizontal, 2)
                }
            }
            Text("动作名称和参数含义会提供给所选模型。新增动作默认运行前确认。")
                .font(.callout).foregroundStyle(.secondary)
            Divider()
            HStack {
                if let problem {
                    Text(problem).font(.callout).foregroundStyle(AppTheme.Status.warningStrong).lineLimit(2)
                }
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("添加所选（\(selected.count)）") {
                    save(selected)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction).disabled(loading || selected.isEmpty || problem != nil)
            }
            .controlSize(.large)
        }
        .padding(20).frame(width: 560, height: 440)
        .task {
            guard loading else { return }
            defer { loading = false }
            do {
                let names = try await AppleShortcutsService.listShortcuts()
                rows = VoiceActionImport.shortcuts(names).rows ?? []
            } catch is CancellationError {
                return
            } catch {
                self.error = "无法读取本机快捷指令，请稍后重试。"
            }
        }
    }
}
