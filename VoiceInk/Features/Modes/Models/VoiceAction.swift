// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

struct VoiceAction: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var detail = ""
    var enabled = true
    var confirm = true
    var command: ModeCustomCommand

    static var reminder: Self {
        Self(name: "添加提醒事项", detail: "到指定时间提醒我做一件事", confirm: false,
             command: .init(command: ScriptReminder.source, parameterSchema: .reminder))
    }

    var schema: ScriptParameterSchema? { command.parameterSchema }

    var destination: String { command.isReminder ? "系统提醒事项" : command.sourceKind.title }

    var symbol: String {
        if command.isReminder { return "checklist" }
        switch command.sourceKind {
        case .appleShortcut: return "square.stack.3d.up.fill"
        case .scriptFile: return "doc.text"
        case .inlineScript: return "chevron.left.forwardslash.chevron.right"
        }
    }

    var problem: String? {
        if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || name.count > 60 ||
            detail.count > 200 || (name + detail).rangeOfCharacter(from: .controlCharacters.union(.newlines)) != nil {
            return "请填写简短的名称（最多 60 字）和用途（最多 200 字）。"
        }
        guard command.isConfigured else { return "请先选择快捷指令、脚本文件或填写代码。" }
        return command.parameterProblem
    }
}

struct VoiceActionLibrary: Codable, Equatable {
    var isSelected = true
    var preprocessFixedInput = false
    var actions: [VoiceAction] {
        didSet { catalog = VoiceActionCatalog() }
    }
    private(set) var catalog = VoiceActionCatalog()

    private enum CodingKeys: CodingKey { case isSelected, preprocessFixedInput, actions }

    init(isSelected: Bool = true, preprocessFixedInput: Bool = false, actions: [VoiceAction] = [.reminder]) {
        self.isSelected = isSelected
        self.preprocessFixedInput = preprocessFixedInput
        self.actions = actions
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.isSelected == rhs.isSelected && lhs.preprocessFixedInput == rhs.preprocessFixedInput
            && (lhs.catalog === rhs.catalog || lhs.actions == rhs.actions)
    }

    var enabled: [VoiceAction] { catalog.inspect(self).enabled }
    var problem: String? { catalog.inspect(self).problem }

    private func nameKey(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .widthInsensitive], locale: .current)
    }

    func nameTaken(_ name: String, except id: UUID) -> Bool {
        let key = nameKey(name)
        return actions.contains { $0.id != id && nameKey($0.name) == key }
    }

    func validateActions() -> String? {
        if !actions.contains(where: \.enabled) { return "请至少启用一个动作。" }
        var ids = Set<UUID>()
        var names = Set<String>()
        for action in actions {
            if !ids.insert(action.id).inserted { return "动作标识重复，请移除重复的动作。" }
            if !names.insert(nameKey(action.name)).inserted { return "「\(action.name)」名称重复，请分别命名。" }
            if action.enabled, let problem = action.problem { return problem }
        }
        return nil
    }
}

struct VoiceActionSelection: Equatable {
    let action: VoiceAction
    let proposal: ScriptParameterProposal

    func prepare(now: Date = Date(), zone: TimeZone = .current) throws -> CustomCommandDeliveryContext {
        guard action.enabled, action.problem == nil else { throw ScriptParameterError("动作已停用或未配置完整。") }
        return try action.command.validatedContext(proposal, values: proposal.values, now: now, zone: zone)
    }

    func isCurrent(in mode: ModeConfig?) -> Bool {
        guard let mode, mode.isEnabled, let library = mode.activeActionLibrary else { return false }
        return library.enabled.contains(action)
    }
}
