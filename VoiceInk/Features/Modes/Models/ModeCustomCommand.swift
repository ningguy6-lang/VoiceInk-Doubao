// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

enum CustomCommandSourceKind: String, Codable, CaseIterable, Identifiable {
    case appleShortcut
    case scriptFile
    case inlineScript

    var id: String { rawValue }

    var title: String {
        switch self {
        case .appleShortcut: return "快捷指令"
        case .scriptFile: return "脚本文件"
        case .inlineScript: return "内联代码"
        }
    }
}

enum AppleShortcutOutputHandling: String, Codable, CaseIterable, Identifiable {
    case ignore
    case pasteOutput
    case copyOutput

    var id: String { rawValue }

    var title: String {
        switch self {
        case .ignore: return "仅运行（不粘贴返回结果）"
        case .pasteOutput: return "将返回文本粘贴到光标"
        case .copyOutput: return "显示通知，点按复制结果"
        }
    }
}

struct ModeCustomCommand: Codable, Equatable {
    var sourceKind: CustomCommandSourceKind
    private var inlineSource: InlineScriptSource
    var command: String {
        get { (try? inlineSource.text()) ?? "" }
        set { inlineSource = InlineScriptSource(newValue) }
    }
    var commandSize: Int { inlineSource.byteCount }
    var scriptFilePath: String?
    var scriptArguments: String?
    var appleShortcutName: String?
    var appleShortcutOutputHandling: AppleShortcutOutputHandling
    var parameterSchema: ScriptParameterSchema?
    var timeLimits: CommandTimeLimits

    var timeLimit: CommandTimeLimit { timeLimits[sourceKind] }

    func hasSameConfigurationIgnoringTimeLimits(as other: Self) -> Bool {
        var copy = self
        copy.timeLimits = other.timeLimits
        return copy == other
    }

    enum CodingKeys: String, CodingKey {
        case sourceKind
        case command
        case scriptFilePath
        case scriptArguments
        case appleShortcutName
        case appleShortcutOutputHandling
        case parameterSchema
        case timeLimits
    }

    init(
        sourceKind: CustomCommandSourceKind = .inlineScript,
        command: String = "",
        scriptFilePath: String? = nil,
        scriptArguments: String? = nil,
        appleShortcutName: String? = nil,
        appleShortcutOutputHandling: AppleShortcutOutputHandling = .ignore,
        parameterSchema: ScriptParameterSchema? = nil,
        timeLimits: CommandTimeLimits = .init()
    ) {
        self.sourceKind = sourceKind
        self.inlineSource = InlineScriptSource(command)
        self.scriptFilePath = scriptFilePath
        self.scriptArguments = scriptArguments
        self.appleShortcutName = appleShortcutName
        self.appleShortcutOutputHandling = appleShortcutOutputHandling
        self.parameterSchema = parameterSchema
        self.timeLimits = timeLimits
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let decodedPath = try container.decodeIfPresent(String.self, forKey: .scriptFilePath)
        let decodedCommand = try container.decodeIfPresent(String.self, forKey: .command) ?? ""
        let decodedArgs = try container.decodeIfPresent(String.self, forKey: .scriptArguments)
        let decodedShortcutName = try container.decodeIfPresent(String.self, forKey: .appleShortcutName)
        let decodedOutputHandling =
            try container.decodeIfPresent(AppleShortcutOutputHandling.self, forKey: .appleShortcutOutputHandling)
            ?? .ignore
        if let kind = try container.decodeIfPresent(CustomCommandSourceKind.self, forKey: .sourceKind) {
            sourceKind = kind
        } else if let name = decodedShortcutName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            sourceKind = .appleShortcut
        } else if let path = decodedPath?.trimmingCharacters(in: .whitespacesAndNewlines), !path.isEmpty {
            sourceKind = .scriptFile
        } else {
            sourceKind = .inlineScript
        }
        inlineSource = InlineScriptSource(decodedCommand, compact: true)
        scriptFilePath = decodedPath
        scriptArguments = decodedArgs
        appleShortcutName = decodedShortcutName
        appleShortcutOutputHandling = decodedOutputHandling
        parameterSchema = try container.decodeIfPresent(ScriptParameterSchema.self, forKey: .parameterSchema)
        timeLimits = try container.decodeIfPresent(CommandTimeLimits.self, forKey: .timeLimits) ?? .init()
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(sourceKind, forKey: .sourceKind)
        try container.encode(inlineSource.text(), forKey: .command)
        try container.encodeIfPresent(scriptFilePath, forKey: .scriptFilePath)
        try container.encodeIfPresent(scriptArguments, forKey: .scriptArguments)
        try container.encodeIfPresent(appleShortcutName, forKey: .appleShortcutName)
        try container.encodeIfPresent(parameterSchema, forKey: .parameterSchema)
        if timeLimits != CommandTimeLimits() {
            try container.encode(timeLimits, forKey: .timeLimits)
        }
        if sourceKind == .appleShortcut || appleShortcutOutputHandling != .ignore {
            try container.encode(appleShortcutOutputHandling, forKey: .appleShortcutOutputHandling)
        }
    }

    var trimmedCommand: String? {
        let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    var trimmedScriptFilePath: String? {
        let trimmed = scriptFilePath?.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed?.isEmpty == false ? trimmed : nil
    }

    var trimmedScriptArguments: String? {
        let trimmed = scriptArguments?.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed?.isEmpty == false ? trimmed : nil
    }

    var trimmedAppleShortcutName: String? {
        let trimmed = appleShortcutName?.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed?.isEmpty == false ? trimmed : nil
    }

    var isConfigured: Bool {
        switch sourceKind {
        case .appleShortcut:
            return trimmedAppleShortcutName != nil
        case .scriptFile:
            return trimmedScriptFilePath != nil
        case .inlineScript:
            return inlineSource.isConfigured
        }
    }

    var scriptFileName: String? {
        guard let path = trimmedScriptFilePath else { return nil }
        let name = URL(fileURLWithPath: path).lastPathComponent
        return name.isEmpty ? nil : name
    }
}
