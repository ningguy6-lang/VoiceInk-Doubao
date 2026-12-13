// SPDX-License-Identifier: GPL-3.0-or-later
// Added for this modified fork of Beingpax/VoiceInk on 2026-12-03.
// Licensed under the GNU General Public License v3.0 (see LICENSE).

import Darwin
import Foundation

enum VoiceCommandShell: String, Codable, CaseIterable, Identifiable, Sendable {
    case zsh
    case applescript

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .zsh:
            return "Shell (zsh)"
        case .applescript:
            return "AppleScript"
        }
    }

    init(looseRawValue: String?) {
        let normalized = (looseRawValue ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        switch normalized {
        case "applescript", "osascript", "scpt":
            self = .applescript
        default:
            self = .zsh
        }
    }
}

enum VoiceCommandRiskLevel: Int, Codable, Comparable, Sendable {
    case low = 0
    case medium = 1
    case high = 2

    static func < (lhs: VoiceCommandRiskLevel, rhs: VoiceCommandRiskLevel) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    init(looseRawValue: String?) {
        let normalized = (looseRawValue ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        switch normalized {
        case "high", "danger", "dangerous", "critical", "高":
            self = .high
        case "medium", "moderate", "warn", "warning", "中":
            self = .medium
        default:
            self = .low
        }
    }

    var label: String {
        switch self {
        case .low:
            return "低风险"
        case .medium:
            return "中风险"
        case .high:
            return "高风险 · 请仔细核对"
        }
    }
}

struct VoiceCommandProposal: Equatable, Sendable {
    let spokenTranscript: String
    let summary: String
    var shell: VoiceCommandShell
    var command: String
    let aiReportedRisk: VoiceCommandRiskLevel
    let aiReason: String

    var effectiveAssessment: VoiceCommandRiskAssessment {
        VoiceCommandRiskAnalyzer.assess(
            command: command,
            shell: shell,
            aiReportedRisk: aiReportedRisk,
            aiReason: aiReason
        )
    }
}

struct VoiceCommandRiskAssessment: Equatable, Sendable {
    let level: VoiceCommandRiskLevel
    let reasons: [String]
}

enum VoiceCommandParser {
    private struct RawJSONProposal: Decodable {
        let summary: String?
        let shell: String?
        let language: String?
        let type: String?
        let command: String?
        let script: String?
        let risk: String?
        let reason: String?
    }

    /// Parses LLM output into a structured command proposal.
    /// Supports strict JSON, fenced JSON, reasoning tags (`<think>...</think>`),
    /// and graceful fallback when a model outputs a bare fenced/plain command.
    static func parse(rawOutput: String, spokenTranscript: String) -> VoiceCommandProposal {
        let strippedThinking = stripThinkingBlocks(from: rawOutput)
        let trimmed = strippedThinking.trimmingCharacters(in: .whitespacesAndNewlines)

        if let jsonCandidate = extractJSONObject(from: trimmed),
            let data = jsonCandidate.data(using: .utf8),
            let decoded = try? JSONDecoder().decode(RawJSONProposal.self, from: data)
        {
            let resolvedCommand = (decoded.command ?? decoded.script ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let resolvedShell = VoiceCommandShell(
                looseRawValue: decoded.shell ?? decoded.language ?? decoded.type
            )
            let resolvedSummary = (decoded.summary ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let resolvedReason = (decoded.reason ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let reportedRisk = VoiceCommandRiskLevel(looseRawValue: decoded.risk)

            return VoiceCommandProposal(
                spokenTranscript: spokenTranscript,
                summary: resolvedSummary.isEmpty ? "AI 生成的本地执行指令" : resolvedSummary,
                shell: resolvedShell,
                command: resolvedCommand,
                aiReportedRisk: reportedRisk,
                aiReason: resolvedReason
            )
        }

        // Fallback: extract fenced code block if present, otherwise treat cleaned text as command.
        if let fenced = extractFirstFencedBlock(from: trimmed) {
            let inferredShell = inferShell(languageHint: fenced.language, command: fenced.code)
            return VoiceCommandProposal(
                spokenTranscript: spokenTranscript,
                summary: "AI 生成的本地执行指令（非结构化输出，请核对后执行）",
                shell: inferredShell,
                command: fenced.code,
                aiReportedRisk: .medium,
                aiReason: ""
            )
        }

        let inferredShell = inferShell(languageHint: nil, command: trimmed)
        return VoiceCommandProposal(
            spokenTranscript: spokenTranscript,
            summary: "AI 生成的本地执行指令（请核对后执行）",
            shell: inferredShell,
            command: trimmed,
            aiReportedRisk: .medium,
            aiReason: ""
        )
    }

    private static func stripThinkingBlocks(from text: String) -> String {
        guard let regex = try? NSRegularExpression(
            pattern: "<think>[\\s\\S]*?</think>",
            options: [.caseInsensitive]
        ) else {
            return text
        }
        let range = NSRange(text.startIndex..., in: text)
        return regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: "")
    }

    private static func extractJSONObject(from text: String) -> String? {
        let unfenced: String
        if let fenced = extractFirstFencedBlock(from: text),
            fenced.language.isEmpty || fenced.language.lowercased() == "json"
        {
            unfenced = fenced.code
        } else {
            unfenced = text
        }

        guard let start = unfenced.firstIndex(of: "{"),
            let end = unfenced.lastIndex(of: "}"),
            start <= end
        else {
            return nil
        }
        return String(unfenced[start...end])
    }

    private static func extractFirstFencedBlock(from text: String) -> (language: String, code: String)? {
        guard let regex = try? NSRegularExpression(
            pattern: "```([A-Za-z0-9_-]*)\\s*\\n([\\s\\S]*?)```",
            options: []
        ) else {
            return nil
        }
        let range = NSRange(text.startIndex..., in: text)
        guard let match = regex.firstMatch(in: text, options: [], range: range),
            let codeRange = Range(match.range(at: 2), in: text)
        else {
            return nil
        }
        let language: String
        if let langRange = Range(match.range(at: 1), in: text) {
            language = String(text[langRange]).trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            language = ""
        }
        let code = String(text[codeRange]).trimmingCharacters(in: .whitespacesAndNewlines)
        return (language, code)
    }

    private static func inferShell(languageHint: String?, command: String) -> VoiceCommandShell {
        if let hint = languageHint?.lowercased(), !hint.isEmpty {
            if hint == "applescript" || hint == "osascript" {
                return .applescript
            }
            return .zsh
        }
        let lowered = command.lowercased()
        if lowered.contains("tell application ") && !lowered.contains("osascript") {
            return .applescript
        }
        return .zsh
    }
}

enum VoiceCommandRiskAnalyzer {
    private struct Rule {
        let pattern: String
        let level: VoiceCommandRiskLevel
        let reason: String
    }

    private static let rules: [Rule] = [
        // High-risk rules
        Rule(pattern: #"(^|[;&|\s])sudo(\s|$)"#, level: .high, reason: "请求管理员权限（sudo）"),
        Rule(
            pattern: #"(^|[;&|\s])rm\s+[^\n]*(-[a-zA-Z]*[rf][a-zA-Z]*|--recursive|--force)"#,
            level: .high,
            reason: "包含强制或递归删除文件（rm -r / -f）"
        ),
        Rule(pattern: #"(^|[;&|\s])(mkfs|newfs|diskutil\s+erase|dd\s+if=)"#, level: .high, reason: "涉及磁盘底层写入或格式化"),
        Rule(pattern: #"(^|[;&|\s])(shutdown|reboot|halt|poweroff)(\s|$)"#, level: .high, reason: "涉及关机或重启系统"),
        Rule(pattern: #"\|\s*(sh|bash|zsh|python|python3|osascript)(\s|$)"#, level: .high, reason: "通过管道直接执行远程或动态脚本"),
        Rule(pattern: #"(^|[;&|\s])eval(\s|$)"#, level: .high, reason: "包含动态求值执行（eval）"),
        Rule(pattern: #"(^|[;&|\s])chmod\s+[^\n]*777"#, level: .high, reason: "将文件权限修改为全局可读写（chmod 777）"),
        Rule(pattern: #"(^|[;&|\s])security\s+(delete-|dump-keychain|find-generic-password)"#, level: .high, reason: "访问或修改系统钥匙串"),
        Rule(pattern: #"(^|[;&|\s])defaults\s+delete(\s|$)"#, level: .high, reason: "删除系统或应用偏好配置"),
        Rule(pattern: #"(^|[;&|\s])launchctl\s+(remove|bootout|unload)(\s|$)"#, level: .high, reason: "停止或移除系统后台服务"),
        Rule(pattern: #"do\s+shell\s+script\s+.*with\s+administrator\s+privileges"#, level: .high, reason: "AppleScript 请求管理员权限"),

        // Medium-risk rules
        Rule(pattern: #"(^|[;&|\s])rm(\s|$)"#, level: .medium, reason: "包含删除文件操作（rm）"),
        Rule(pattern: #"(^|[;&|\s])(mv|cp|chmod|chown|unlink)(\s|$)"#, level: .medium, reason: "会移动、覆盖或修改本地文件/权限"),
        Rule(pattern: #"(^|[;&|\s])(kill|pkill|killall)(\s|$)"#, level: .medium, reason: "会终止正在运行的进程或应用"),
        Rule(pattern: #"(^|[;&|\s])defaults\s+write(\s|$)"#, level: .medium, reason: "会修改系统或应用偏好设置"),
        Rule(pattern: #"(^|[;&|\s])git\s+(push|reset|clean|checkout\s+--|rebase)(\s|$)"#, level: .medium, reason: "会修改 Git 仓库历史或推送远端"),
        Rule(pattern: #"(^|[;&|\s])(curl|wget)\s+[^\n]*(-X\s*(POST|PUT|PATCH|DELETE)|-d\s|--data)"#, level: .medium, reason: "会向外部网络发送写入请求"),
        Rule(pattern: #"(^|[;&|\s])brew\s+(uninstall|remove|upgrade)(\s|$)"#, level: .medium, reason: "会卸载或变更本地软件包"),
        Rule(pattern: #"tell\s+application\s+\"system\s+events\""#, level: .medium, reason: "通过 System Events 模拟系统键盘/界面操作"),
        Rule(pattern: #"delete\s+(file|folder|every|item)"#, level: .medium, reason: "AppleScript 包含删除操作"),
        Rule(pattern: #"(^|[^0-9])>(>)?\s*[^\s&]"#, level: .medium, reason: "包含文件重定向写入（> / >>）"),
    ]

    static func assess(
        command: String,
        shell _: VoiceCommandShell,
        aiReportedRisk: VoiceCommandRiskLevel = .low,
        aiReason: String = ""
    ) -> VoiceCommandRiskAssessment {
        let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return VoiceCommandRiskAssessment(level: aiReportedRisk, reasons: aiReason.isEmpty ? [] : [aiReason])
        }

        var highestLevel = aiReportedRisk
        var matchedReasons: [String] = []

        if !aiReason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            matchedReasons.append(aiReason.trimmingCharacters(in: .whitespacesAndNewlines))
        }

        let range = NSRange(trimmed.startIndex..., in: trimmed)
        for rule in rules {
            guard let regex = try? NSRegularExpression(pattern: rule.pattern, options: [.caseInsensitive]) else {
                continue
            }
            if regex.firstMatch(in: trimmed, options: [], range: range) != nil {
                if rule.level > highestLevel {
                    highestLevel = rule.level
                }
                if !matchedReasons.contains(rule.reason) {
                    matchedReasons.append(rule.reason)
                }
            }
        }

        return VoiceCommandRiskAssessment(level: highestLevel, reasons: matchedReasons)
    }
}
