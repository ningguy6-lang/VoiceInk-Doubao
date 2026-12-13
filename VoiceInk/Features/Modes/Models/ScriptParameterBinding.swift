// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

enum ScriptReminder {
    // Static source only. Values cross the process boundary as data, never as AppleScript.
    static let inputScript = """
    use framework "Foundation"
    use scripting additions
    set argsEnv to current application's NSProcessInfo's processInfo()'s environment()
    set taskTitle to (argsEnv's objectForKey:"VOICEINK_ARG_TITLE") as text
    set stamp to (argsEnv's objectForKey:"VOICEINK_ARG_TIME") as text
    if taskTitle is "" or (length of stamp) is not 16 then error "请提供事项和提醒时间。"
    set targetTime to current date
    set day of targetTime to 1
    set year of targetTime to (text 1 thru 4 of stamp) as integer
    set month of targetTime to (text 6 thru 7 of stamp) as integer
    set day of targetTime to (text 9 thru 10 of stamp) as integer
    set time of targetTime to ((text 12 thru 13 of stamp) as integer) * 3600 + ((text 15 thru 16 of stamp) as integer) * 60
    if targetTime is less than or equal to (current date) then error "提醒时间已过。"
    """

    static let source = """
    /usr/bin/osascript <<'VOICEINK_REMINDER'
    \(inputScript)
    tell application "Reminders"
        make new reminder at end of reminders of default list with properties {name:taskTitle, due date:targetTime, remind me date:targetTime}
    end tell
    return "OK"
    VOICEINK_REMINDER
    """
}

extension ModeCustomCommand {
    var isReminder: Bool { sourceKind == .inlineScript && commandSize == ScriptReminder.source.utf8.count && command == ScriptReminder.source }

    var parameterProblem: String? {
        if isReminder && parameterSchema != .reminder { return "语音提醒需要事项和提醒时间。" }
        guard let parameterSchema else { return nil }
        if let problem = parameterSchema.problem { return problem }
        if sourceKind == .scriptFile {
            do {
                _ = try parameterSchema.fileArguments(trimmedScriptArguments, values: nil)
            } catch { return error.localizedDescription }
        }
        return nil
    }

    func validatedContext(_ proposal: ScriptParameterProposal, values: [String: String],
                          now: Date = Date(), zone: TimeZone = .current) throws -> CustomCommandDeliveryContext {
        guard proposal.zone.identifier == zone.identifier else { throw ScriptParameterError("时区已变化，请重新录音。") }
        guard isConfigured, parameterProblem == nil else { throw ScriptParameterError("动作设置已改变，请重新录音。") }
        if proposal.automaticJSON {
            guard parameterSchema == nil, !proposal.transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  try ScriptParameterSchema.automatic(keys: values.keys) == proposal.schema
            else { throw ScriptParameterError("动作参数已改变，请重新录音。") }
            // Dynamic keys are data only. No argument substitution or model-defined environment keys.
            let json = values.isEmpty ? "{}" : try proposal.schema.checked(values, now: now, zone: zone).json
            return .init(transcript: proposal.transcript, actionJSON: json)
        }
        guard let parameterSchema, parameterSchema == proposal.schema else {
            throw ScriptParameterError("动作设置已改变，请重新录音。")
        }
        return .init(parameters: try validatedParameters(values, now: now, zone: zone))
    }

    func validatedParameters(_ values: [String: String], now: Date = Date(),
                             zone: TimeZone = .current) throws -> ScriptParameterValues {
        guard isConfigured, let parameterSchema else { throw ScriptParameterError("请先配置要执行的操作和参数。") }
        if let parameterProblem { throw ScriptParameterError(parameterProblem) }
        let checked = try parameterSchema.checked(values, now: now, zone: zone, futureOnly: isReminder)
        if sourceKind == .scriptFile {
            _ = try parameterSchema.fileArguments(trimmedScriptArguments, values: checked)
        }
        return checked
    }
}

extension ScriptParameterSchema {
    /// Derive a temporary review form for one reply. This is never persisted in the action library.
    static func automatic(keys: some Sequence<String>) throws -> Self {
        let reserved: Set<String> = ["action", "command", "source", "script", "path", "executable", "shell", "args", "argv", "env"]
        let labels = ["title": "事项", "item": "项目", "amount": "金额", "time": "时间", "count": "数量",
                      "note": "备注", "text": "正文", "query": "搜索词", "start_time": "开始时间", "end_time": "结束时间"]
        let fields: [ScriptParameterField] = try keys.sorted().map { key in
            guard !reserved.contains(key) else { throw ModelReplyJSON.malformed }
            let kind: ScriptParameterField.Kind
            switch key {
            case "time", "start_time", "end_time": kind = .dateTime
            case "amount", "count": kind = .number
            default: kind = .text
            }
            return ScriptParameterField(key: key, label: labels[key] ?? key, kind: kind)
        }
        let schema = Self(fields: fields)
        guard fields.isEmpty || schema.problem == nil else { throw ModelReplyJSON.malformed }
        return schema
    }

    /// Tokenize the user's static arguments first. Substitution never changes
    /// the executable, interpreter, script path, flag names or argument count.
    func fileArguments(_ raw: String?, values: ScriptParameterValues?) throws -> [String] {
        try CustomCommandScriptFileResolver.splitArguments(raw ?? "").map { token in
            guard token.contains("{{") || token.contains("}}") else { return token }
            guard let match = token.wholeMatch(of: #/(--?[a-zA-Z][a-zA-Z0-9_-]*=)?\{\{([a-z][a-z0-9_]*)\}\}/#),
                  let field = fields.first(where: { $0.key == String(match.2) }) else {
                throw ScriptParameterError("参数占位符应单独写成 {{变量名}} 或 --选项={{变量名}}，并使用已定义的变量。")
            }
            guard let values else { return token }
            guard let value = values.values[field.key] else { throw ScriptParameterError("缺少「\(field.label)」。") }
            if let prefix = match.1 { return String(prefix) + value }
            if value.hasPrefix("-") && field.kind != .number {
                throw ScriptParameterError("「\(field.label)」不能以短横线开头，请使用 --选项={{变量名}}。")
            }
            return value
        }
    }
}
