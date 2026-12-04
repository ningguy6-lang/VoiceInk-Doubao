// SPDX-License-Identifier: GPL-3.0-or-later
// Added for this modified fork of Beingpax/VoiceInk on 2026-12-04.
// Licensed under the GNU General Public License v3.0 (see LICENSE).

import AppKit
import Foundation
import os

enum AppleShortcutsError: Error, LocalizedError {
    case shortcutsCLINotAvailable
    case listTimedOut
    case listFailed(String)

    var errorDescription: String? {
        switch self {
        case .shortcutsCLINotAvailable:
            return "未找到系统快捷指令命令行工具（/usr/bin/shortcuts），请确认当前 macOS 支持「快捷指令」。"
        case .listTimedOut:
            return "读取本机快捷指令列表超时，请稍后重试或手动输入名称。"
        case .listFailed(let details):
            let trimmed = details.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                return "读取本机快捷指令列表失败，可尝试手动输入快捷指令名称。"
            }
            return "读取本机快捷指令列表失败：\(String(trimmed.prefix(240)))"
        }
    }
}

enum AppleShortcutsService {
    static let shortcutsBinaryPath = "/usr/bin/shortcuts"
    static let plainTextOutputType = "public.utf8-plain-text"

    private static let logger = Logger(
        subsystem: "com.prakashjoshipax.voiceink",
        category: "AppleShortcutsService"
    )

    static var isAvailable: Bool {
        FileManager.default.isExecutableFile(atPath: shortcutsBinaryPath)
    }

    static func parseShortcutListOutput(_ rawOutput: String) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for line in rawOutput.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            if seen.insert(trimmed).inserted {
                result.append(trimmed)
            }
        }
        return result
    }

    static func buildRunArguments(
        shortcutName: String,
        inputFilePath: String,
        outputFilePath: String?
    ) -> [String] {
        var arguments = ["run", shortcutName, "-i", inputFilePath]
        if let outputFilePath, !outputFilePath.isEmpty {
            arguments.append(contentsOf: ["-o", outputFilePath, "--output-type", plainTextOutputType])
        }
        return arguments
    }

    static func listShortcuts(timeout: TimeInterval = 5) async throws -> [String] {
        guard isAvailable else {
            throw AppleShortcutsError.shortcutsCLINotAvailable
        }

        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: shortcutsBinaryPath)
                process.arguments = ["list"]
                process.standardInput = FileHandle.nullDevice

                let outputPipe = Pipe()
                let errorPipe = Pipe()
                process.standardOutput = outputPipe
                process.standardError = errorPipe

                let semaphore = DispatchSemaphore(value: 0)
                process.terminationHandler = { _ in semaphore.signal() }

                do {
                    try process.run()
                } catch {
                    continuation.resume(throwing: AppleShortcutsError.listFailed(error.localizedDescription))
                    return
                }

                let readGroup = DispatchGroup()
                let dataLock = NSLock()
                var stdoutData = Data()
                var stderrData = Data()

                readGroup.enter()
                DispatchQueue.global(qos: .utility).async {
                    let data = outputPipe.fileHandleForReading.readDataToEndOfFile()
                    dataLock.lock()
                    stdoutData = data
                    dataLock.unlock()
                    readGroup.leave()
                }

                readGroup.enter()
                DispatchQueue.global(qos: .utility).async {
                    let data = errorPipe.fileHandleForReading.readDataToEndOfFile()
                    dataLock.lock()
                    stderrData = data
                    dataLock.unlock()
                    readGroup.leave()
                }

                if semaphore.wait(timeout: .now() + timeout) == .timedOut {
                    if process.isRunning {
                        process.terminate()
                        _ = semaphore.wait(timeout: .now() + 1)
                    }
                    _ = readGroup.wait(timeout: .now() + 1)
                    continuation.resume(throwing: AppleShortcutsError.listTimedOut)
                    return
                }

                _ = readGroup.wait(timeout: .now() + 2)

                dataLock.lock()
                let stdout = String(data: stdoutData, encoding: .utf8) ?? ""
                let stderr = String(data: stderrData, encoding: .utf8) ?? ""
                dataLock.unlock()

                guard process.terminationStatus == 0 else {
                    logger.error("shortcuts list failed status=\(process.terminationStatus, privacy: .public) stderr=\(stderr, privacy: .public)")
                    continuation.resume(throwing: AppleShortcutsError.listFailed(stderr))
                    return
                }

                continuation.resume(returning: parseShortcutListOutput(stdout))
            }
        }
    }

    @MainActor
    static func openInShortcutsApp(named shortcutName: String?) {
        let trimmed = shortcutName?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let name = trimmed, !name.isEmpty, isAvailable {
            DispatchQueue.global(qos: .utility).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: shortcutsBinaryPath)
                process.arguments = ["view", name]
                process.standardInput = FileHandle.nullDevice
                process.standardOutput = FileHandle.nullDevice
                process.standardError = FileHandle.nullDevice
                do {
                    try process.run()
                } catch {
                    Task { @MainActor in
                        openShortcutsApplication()
                    }
                }
            }
            return
        }

        openShortcutsApplication()
    }

    @MainActor
    private static func openShortcutsApplication() {
        let appURL = URL(fileURLWithPath: "/System/Applications/Shortcuts.app")
        if FileManager.default.fileExists(atPath: appURL.path) {
            NSWorkspace.shared.openApplication(
                at: appURL,
                configuration: NSWorkspace.OpenConfiguration(),
                completionHandler: nil
            )
        } else if let schemeURL = URL(string: "shortcuts://") {
            NSWorkspace.shared.open(schemeURL)
        }
    }
}
