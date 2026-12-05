import AppKit
import Foundation
import os

enum BrowserType {
    case safari
    case arc
    case dia
    case chrome
    case comet
    case edge
    case brave
    case opera
    case vivaldi
    case orion
    case yandex

    var scriptName: String {
        switch self {
        case .safari: return "safariURL"
        case .arc: return "arcURL"
        case .dia: return "diaURL"
        case .chrome: return "chromeURL"
        case .comet: return "cometURL"
        case .edge: return "edgeURL"
        case .brave: return "braveURL"
        case .opera: return "operaURL"
        case .vivaldi: return "vivaldiURL"
        case .orion: return "orionURL"
        case .yandex: return "yandexURL"
        }
    }

    var bundleIdentifier: String {
        switch self {
        case .safari: return "com.apple.Safari"
        case .arc: return "company.thebrowser.Browser"
        case .dia: return "company.thebrowser.dia"
        case .chrome: return "com.google.Chrome"
        case .comet: return "ai.perplexity.comet"
        case .edge: return "com.microsoft.edgemac"
        case .brave: return "com.brave.Browser"
        case .opera: return "com.operasoftware.Opera"
        case .vivaldi: return "com.vivaldi.Vivaldi"
        case .orion: return "com.kagi.kagimacOS"
        case .yandex: return "ru.yandex.desktop.yandex-browser"
        }
    }

    var displayName: String {
        switch self {
        case .safari: return "Safari"
        case .arc: return "Arc"
        case .dia: return "Dia"
        case .chrome: return "Google Chrome"
        case .comet: return "Comet"
        case .edge: return "Microsoft Edge"
        case .brave: return "Brave"
        case .opera: return "Opera"
        case .vivaldi: return "Vivaldi"
        case .orion: return "Orion"
        case .yandex: return "Yandex Browser"
        }
    }

    static var allCases: [BrowserType] {
        [.safari, .arc, .dia, .chrome, .comet, .edge, .brave, .opera, .vivaldi, .orion, .yandex]
    }

    static var installedBrowsers: [BrowserType] {
        allCases.filter { browser in
            let workspace = NSWorkspace.shared
            return workspace.urlForApplication(withBundleIdentifier: browser.bundleIdentifier) != nil
        }
    }
}

enum BrowserURLError: Error {
    case scriptNotFound
    case executionFailed
    case executionTimedOut
    case browserNotRunning
    case noActiveWindow
    case noActiveTab
}

class BrowserURLService {
    static let shared = BrowserURLService()

    private let logger = Logger(
        subsystem: "com.prakashjoshipax.voiceink",
        category: "browser.applescript"
    )
    private let scriptTimeout: TimeInterval = 1.5

    private init() {}

    func getCurrentURL(from browser: BrowserType, assumeRunning: Bool = false) async throws -> String {
        guard let scriptURL = Bundle.main.url(forResource: browser.scriptName, withExtension: "scpt") else {
            logger.error("❌ AppleScript file not found: \(browser.scriptName, privacy: .public).scpt")
            throw BrowserURLError.scriptNotFound
        }

        logger.debug("🔍 Attempting to execute AppleScript for \(browser.displayName, privacy: .public)")

        // Check if browser is running unless caller already confirmed it is frontmost.
        if !assumeRunning && !isRunning(browser) {
            logger.error("❌ Browser not running: \(browser.displayName, privacy: .public)")
            throw BrowserURLError.browserNotRunning
        }

        let task = Process()
        task.launchPath = "/usr/bin/osascript"
        task.arguments = [scriptURL.path]

        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = pipe

        do {
            logger.debug("▶️ Executing AppleScript for \(browser.displayName, privacy: .public)")
            try await runAndWaitForExit(task, browser: browser)

            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            if let output = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) {
                if output.isEmpty {
                    logger.error("❌ Empty output from AppleScript for \(browser.displayName, privacy: .public)")
                    throw BrowserURLError.noActiveTab
                }

                // Check if output contains error messages
                if output.lowercased().contains("error") {
                    logger.error(
                        "❌ AppleScript error for \(browser.displayName, privacy: .public): \(output, privacy: .private)")
                    throw BrowserURLError.executionFailed
                }

                logger.debug(
                    "✅ Successfully retrieved URL from \(browser.displayName, privacy: .public): \(output, privacy: .private)"
                )
                return output
            } else {
                logger.error("❌ Failed to decode output from AppleScript for \(browser.displayName, privacy: .public)")
                throw BrowserURLError.executionFailed
            }
        } catch let error as BrowserURLError {
            throw error
        } catch is CancellationError {
            if task.isRunning {
                task.terminate()
            }
            throw CancellationError()
        } catch {
            logger.error(
                "❌ AppleScript execution failed for \(browser.displayName, privacy: .public): \(error, privacy: .public)"
            )
            throw BrowserURLError.executionFailed
        }
    }

    private func runAndWaitForExit(_ task: Process, browser: BrowserType) async throws {
        let state = OSAllocatedUnfairLock<CheckedContinuation<Void, Error>?>(initialState: nil)
        let finished = OSAllocatedUnfairLock<Bool>(initialState: false)
        let timeoutNanoseconds = UInt64(scriptTimeout * 1_000_000_000)

        let finishOnce: @Sendable (Result<Void, Error>) -> Void = { result in
            let continuation = state.withLock { box -> CheckedContinuation<Void, Error>? in
                let c = box
                box = nil
                return c
            }
            finished.withLock { $0 = true }
            switch result {
            case .success:
                continuation?.resume()
            case .failure(let error):
                continuation?.resume(throwing: error)
            }
        }

        task.terminationHandler = { _ in
            finishOnce(.success(()))
        }

        let timeoutTask = Task { [logger] in
            try? await Task.sleep(nanoseconds: timeoutNanoseconds)
            guard !Task.isCancelled else { return }
            let alreadyFinished = finished.withLock { $0 }
            guard !alreadyFinished else { return }
            if task.isRunning {
                task.terminate()
            }
            logger.error("❌ AppleScript timed out for \(browser.displayName, privacy: .public)")
            finishOnce(.failure(BrowserURLError.executionTimedOut))
        }
        defer { timeoutTask.cancel() }

        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                let alreadyFinished = finished.withLock { $0 }
                if alreadyFinished {
                    continuation.resume()
                    return
                }
                state.withLock { $0 = continuation }
                do {
                    try task.run()
                } catch {
                    finishOnce(.failure(error))
                }
            }
        } onCancel: {
            if task.isRunning {
                task.terminate()
            }
            finishOnce(.failure(CancellationError()))
        }
    }

    func isRunning(_ browser: BrowserType) -> Bool {
        let workspace = NSWorkspace.shared
        let runningApps = workspace.runningApplications
        let isRunning = runningApps.contains { $0.bundleIdentifier == browser.bundleIdentifier }
        logger.debug("\(browser.displayName, privacy: .public) running status: \(isRunning, privacy: .public)")
        return isRunning
    }
}
