// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

struct CustomCommandExecutionPlan: Equatable {
    let executableURL: URL
    let arguments: [String]
    let workingDirectoryURL: URL?
    let additionalEnvironment: [String: String]
    let interpreterLabel: String
    let previewCommand: String
}

enum CustomCommandScriptFileResolver {
    static let supportedExtensions: Set<String> = [
        "sh", "zsh", "bash", "command", "py", "scpt", "applescript", "jxa", "js", "mjs", "rb", "pl",
    ]

    static func resolve(
        filePath rawPath: String,
        arguments rawArguments: String? = nil,
        parameters: ScriptParameterValues? = nil,
        fileManager: FileManager = .default
    ) throws -> CustomCommandExecutionPlan {
        let trimmedPath = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPath.isEmpty else {
            throw CustomCommandDeliveryError.commandNotConfigured
        }

        let expandedPath = NSString(string: trimmedPath).expandingTildeInPath
        let fileURL = URL(fileURLWithPath: expandedPath).standardizedFileURL
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: fileURL.path, isDirectory: &isDirectory) else {
            throw CustomCommandDeliveryError.scriptFileNotFound(fileURL.path)
        }
        guard !isDirectory.boolValue else {
            throw CustomCommandDeliveryError.scriptFileIsDirectory(fileURL.path)
        }

        guard (try? fileURL.resolvingSymlinksInPath().resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else {
            throw CustomCommandDeliveryError.scriptFileNotExecutable(fileURL.path)
        }
        let parsedArgs = try parameters?.schema.fileArguments(rawArguments, values: parameters)
            ?? splitArguments(rawArguments ?? "")
        let ext = fileURL.pathExtension.lowercased()
        let isExecutable = fileManager.isExecutableFile(atPath: fileURL.path)
        let shebang = readShebang(at: fileURL)

        let executableURL: URL
        let runnerArgs: [String]
        let interpreterLabel: String

        if isExecutable && (shebang != nil || ext.isEmpty || ext == "command") {
            executableURL = fileURL
            runnerArgs = parsedArgs
            interpreterLabel = shebang.map { "直接执行 (\($0))" } ?? "直接执行"
        } else {
            switch ext {
            case "zsh":
                executableURL = URL(fileURLWithPath: "/bin/zsh")
                runnerArgs = [fileURL.path] + parsedArgs
                interpreterLabel = "zsh"
            case "bash":
                executableURL = URL(fileURLWithPath: "/bin/bash")
                runnerArgs = [fileURL.path] + parsedArgs
                interpreterLabel = "bash"
            case "sh", "command":
                executableURL = URL(fileURLWithPath: "/bin/zsh")
                runnerArgs = [fileURL.path] + parsedArgs
                interpreterLabel = "zsh"
            case "py":
                executableURL = URL(fileURLWithPath: "/usr/bin/env")
                runnerArgs = ["python3", fileURL.path] + parsedArgs
                interpreterLabel = "python3"
            case "scpt", "applescript":
                executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
                runnerArgs = [fileURL.path] + parsedArgs
                interpreterLabel = "osascript"
            case "jxa":
                executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
                runnerArgs = ["-l", "JavaScript", fileURL.path] + parsedArgs
                interpreterLabel = "osascript (JXA)"
            case "js", "mjs":
                executableURL = URL(fileURLWithPath: "/usr/bin/env")
                runnerArgs = ["node", fileURL.path] + parsedArgs
                interpreterLabel = "node"
            case "rb":
                executableURL = URL(fileURLWithPath: "/usr/bin/env")
                runnerArgs = ["ruby", fileURL.path] + parsedArgs
                interpreterLabel = "ruby"
            case "pl":
                executableURL = URL(fileURLWithPath: "/usr/bin/env")
                runnerArgs = ["perl", fileURL.path] + parsedArgs
                interpreterLabel = "perl"
            default:
                if isExecutable {
                    executableURL = fileURL
                    runnerArgs = parsedArgs
                    interpreterLabel = "直接执行"
                } else if let shebangTokens = parseShebangCommand(from: fileURL) {
                    executableURL = URL(fileURLWithPath: shebangTokens.executable)
                    runnerArgs = shebangTokens.arguments + [fileURL.path] + parsedArgs
                    interpreterLabel = URL(fileURLWithPath: shebangTokens.executable).lastPathComponent
                } else {
                    throw CustomCommandDeliveryError.scriptFileNotExecutable(fileURL.path)
                }
            }
        }

        let previewParts = ([executableURL.path] + runnerArgs).map(shellEscapedPreview)
        return CustomCommandExecutionPlan(
            executableURL: executableURL,
            arguments: runnerArgs,
            workingDirectoryURL: fileURL.deletingLastPathComponent(),
            additionalEnvironment: ["VOICEINK_SCRIPT_PATH": fileURL.path],
            interpreterLabel: interpreterLabel,
            previewCommand: previewParts.joined(separator: " ")
        )
    }

    static func splitArguments(_ input: String) -> [String] {
        var result: [String] = []
        var current = ""
        var quote: Character? = nil
        var isEscaping = false

        for ch in input {
            if isEscaping {
                current.append(ch)
                isEscaping = false
                continue
            }
            if ch == "\\" && quote != "'" {
                isEscaping = true
                continue
            }
            if let activeQuote = quote {
                if ch == activeQuote {
                    quote = nil
                } else {
                    current.append(ch)
                }
                continue
            }
            if ch == "\"" || ch == "'" {
                quote = ch
                continue
            }
            if ch.isWhitespace {
                if !current.isEmpty {
                    result.append(current)
                    current = ""
                }
                continue
            }
            current.append(ch)
        }

        if isEscaping {
            current.append("\\")
        }
        if !current.isEmpty {
            result.append(current)
        }
        return result
    }

    private static func readShebang(at url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: 256),
            let text = String(data: data, encoding: .utf8),
            text.hasPrefix("#!")
        else {
            return nil
        }
        let firstLine = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        let trimmed = firstLine.dropFirst(2).trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func parseShebangCommand(from url: URL) -> (executable: String, arguments: [String])? {
        guard let line = readShebang(at: url) else { return nil }
        let parts = splitArguments(line)
        guard let first = parts.first, first.hasPrefix("/") else { return nil }
        return (first, Array(parts.dropFirst()))
    }

    private static func shellEscapedPreview(_ token: String) -> String {
        if token.contains(where: { $0.isWhitespace || $0 == "\"" || $0 == "'" }) {
            let escaped = token.replacingOccurrences(of: "'", with: "'\\''")
            return "'\(escaped)'"
        }
        return token
    }
}
