// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import SwiftUI

@MainActor
final class ScriptParameterConfirmationController: NSObject, NSWindowDelegate {
    static let shared = ScriptParameterConfirmationController()
    private var panel: NSPanel?
    private var previousApp: NSRunningApplication?

    var hasPendingReview: Bool { panel != nil }

    func discardPendingReview() {
        previousApp = nil
        panel?.close()
    }

    func present(command: ModeCustomCommand, proposal: ScriptParameterProposal, actionName: String? = nil,
                 onConfirm: @escaping (CustomCommandDeliveryContext) -> Void) {
        guard panel == nil else {
            panel?.makeKeyAndOrderFront(nil)
            NotificationManager.shared.showNotification(title: "请先处理上一次的参数，本次未运行。", type: .warning)
            return
        }
        let previous = NSWorkspace.shared.frontmostApplication
        previousApp = previous?.bundleIdentifier == Bundle.main.bundleIdentifier ? nil : previous
        let window = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 488, height: 384),
                             styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        let review = ScriptParameterReview(command: command, proposal: proposal, actionName: actionName, onCancel: { [weak window] in
            window?.close()
        }, onConfirm: { [weak self, weak window] values in
            guard let self, let window, self.panel === window else { return }
            window.close()
            onConfirm(values)
        })
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.title = actionName == nil ? (command.isReminder ? "确认添加提醒" : "确认脚本参数") : "确认智能动作"
        window.contentView = NSHostingView(rootView: review)
        window.minSize = NSSize(width: 430, height: 314)
        let contentHeight = (command.isReminder ? 211 : 248) + (actionName == nil ? 0 : 32) + 48 * CGFloat(proposal.schema.fields.count)
        window.setContentSize(NSSize(width: 488, height: min(580, max(300, contentHeight))))
        window.level = .floating
        window.hidesOnDeactivate = false
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.center()
        panel = window
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        guard notification.object as? NSPanel === panel else { return }
        panel = nil
        previousApp?.activate(options: [])
        previousApp = nil
    }
}

struct ScriptParameterReview: View {
    let command: ModeCustomCommand
    let proposal: ScriptParameterProposal
    let actionName: String?
    let onCancel: () -> Void
    let onConfirm: ((CustomCommandDeliveryContext) -> Void)?
    @State private var values: [String: String]
    @State private var submitError: String?

    init(command: ModeCustomCommand, proposal: ScriptParameterProposal, actionName: String? = nil, onCancel: @escaping () -> Void,
         onConfirm: ((CustomCommandDeliveryContext) -> Void)? = nil) {
        self.command = command
        self.proposal = proposal
        self.actionName = actionName
        self.onCancel = onCancel
        self.onConfirm = onConfirm
        _values = State(initialValue: proposal.values)
    }

    private var target: String {
        if command.isReminder { return "添加到「提醒事项」默认列表" }
        switch command.sourceKind {
        case .appleShortcut: return "快捷指令 · " + (command.trimmedAppleShortcutName ?? "")
        case .scriptFile: return command.trimmedScriptFilePath ?? "脚本文件"
        case .inlineScript: return "运行已配置的内联代码"
        }
    }

    private var issue: String? {
        do {
            _ = try command.validatedContext(proposal, values: values)
            return submitError
        } catch {
            return error.localizedDescription
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: command.isReminder ? "bell.badge.fill" : "slider.horizontal.3")
                    .font(.system(size: 18)).foregroundStyle(WorkspaceSurface.iris)
                    .frame(width: 38, height: 38)
                    .background(WorkspaceSurface.iris.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
                VStack(alignment: .leading, spacing: 3) {
                    Text(actionName.map { (onConfirm == nil ? "匹配预览 · " : "即将运行 · ") + $0 } ?? (onConfirm == nil ? "参数预览" : target))
                        .font(.headline).lineLimit(2).truncationMode(.middle).help(target)
                    if actionName != nil {
                        Text(target).font(.callout).foregroundStyle(.secondary).lineLimit(2).truncationMode(.middle)
                    }
                    Text(onConfirm == nil ? "仅预览，不会运行或保存修改。" : (proposal.schema.fields.isEmpty ? "这次动作不需要额外参数。" : "请核对 AI 提取的内容，可直接修改。"))
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 13) {
                    Text(proposal.transcript)
                        .font(.body).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12).background(AppTheme.Surface.subtle, in: RoundedRectangle(cornerRadius: 10))
                        .textSelection(.enabled)
                    ForEach(proposal.schema.fields, id: \.key) { field in
                        HStack(spacing: 12) {
                            Text(field.label).fontWeight(.medium)
                                .frame(width: 90, alignment: .leading)
                                .lineLimit(2).help(field.label)
                            fieldInput(field)
                        }
                        .frame(minHeight: 34)
                    }
                    if !command.isReminder {
                        DisclosureGroup("查看传入数据和执行内容") {
                            VStack(alignment: .leading, spacing: 8) {
                                if let checked = try? command.validatedContext(proposal, values: values, zone: proposal.zone) {
                                    Text(checked.standardInput)
                                }
                                if command.sourceKind == .inlineScript {
                                    Text(command.command)
                                } else if command.sourceKind == .scriptFile {
                                    Text(command.scriptFilePath ?? "")
                                    Text(command.scriptArguments ?? "")
                                } else {
                                    Text(command.appleShortcutName ?? "")
                                }
                            }
                            .textSelection(.enabled).font(.system(.callout, design: .monospaced))
                            .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 6)
                        }
                        .font(.callout)
                    }
                }.padding(.horizontal, 2)
            }
            Divider()
            HStack(spacing: 10) {
                if let issue {
                    Text(issue).foregroundStyle(AppTheme.Status.warningStrong)
                        .font(.callout).fixedSize(horizontal: false, vertical: true)
                } else if onConfirm != nil {
                    Text("确认后仅运行一次").font(.callout).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Button(onConfirm == nil ? "关闭预览" : "取消", action: onCancel)
                    .keyboardShortcut(.cancelAction)
                if let onConfirm {
                    Button(command.isReminder ? "添加提醒" : "确认运行") {
                        do {
                            onConfirm(try command.validatedContext(proposal, values: values))
                        } catch { submitError = error.localizedDescription }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(issue != nil)
                }
            }
            .controlSize(.large)
        }
        .padding(20)
        .onChange(of: values) { _, _ in submitError = nil }
        .environment(\.timeZone, proposal.zone)
    }

    @ViewBuilder private func fieldInput(_ field: ScriptParameterField) -> some View {
        let value = Binding<String>(get: { values[field.key] ?? "" }, set: { values[field.key] = $0 })
        if field.kind == .dateTime, let date = ScriptLocalTime.parse(value.wrappedValue, zone: proposal.zone) {
            let formatter = ScriptLocalTime.formatter(zone: proposal.zone)
            DatePicker(field.label, selection: Binding(get: { date }, set: { value.wrappedValue = formatter.string(from: $0) }),
                       displayedComponents: [.date, .hourAndMinute])
                .labelsHidden().datePickerStyle(.field)
            if let relative = ScriptLocalTime.dates(relativeTo: Date(), zone: proposal.zone)
                .first(where: { value.wrappedValue.hasPrefix($0.date + " ") }) {
                Text(relative.day).font(.callout.weight(.medium)).foregroundStyle(WorkspaceSurface.iris)
            }
            Spacer(minLength: 0)
        } else {
            TextField(field.kind == .dateTime ? "年-月-日 时:分" : "请补充" + field.label, text: value)
                .accessibilityLabel(field.label)
                .textFieldStyle(.roundedBorder).controlSize(.large)
            if field.kind == .dateTime {
                Button("选择时间") {
                    value.wrappedValue = ScriptLocalTime.formatter(zone: proposal.zone)
                        .string(from: Date().addingTimeInterval(3600))
                }
            }
        }
    }
}
