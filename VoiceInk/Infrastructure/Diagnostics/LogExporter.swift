import Darwin
import Foundation
import OSLog

final class LogExporter {
    static let shared = LogExporter()

    private let logger = Logger(subsystem: "com.prakashjoshipax.voiceink", category: "LogExporter")
    private let subsystem = "com.prakashjoshipax.voiceink"
    private let exportWindow: TimeInterval = 30 * 60

    private init() {
        UserDefaults.standard.removeObject(forKey: "logExporter.sessionStartDates.v1")
        logger.notice("🎙️ LogExporter initialized with a 30-minute export window")
    }

    func exportLogs() async throws -> URL {
        logger.notice("🎙️ Starting log export")

        let logs = try await fetchLogs()
        let fileURL = try saveLogsToFile(logs)

        logger.notice("🎙️ Log export completed")
        return fileURL
    }

    private func fetchLogs() async throws -> [String] {
        let exportDate = Date()
        let startDate = exportDate.addingTimeInterval(-exportWindow)
        let context = await MainActor.run {
            (systemInfo: SystemInfoService.shared.getSystemInfoString(), shortcutHealth: ShortcutDiagnostics.healthReport())
        }

        let store = try OSLogStore(scope: .currentProcessIdentifier)
        let predicate = NSPredicate(format: "subsystem == %@", subsystem)

        var logLines: [String] = []
        let dateFormatter = DateFormatter()
        dateFormatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"

        logLines.append("=== VoiceInk Diagnostic Logs ===")
        logLines.append("Export Date: \(dateFormatter.string(from: exportDate))")
        logLines.append("Subsystem: \(subsystem)")
        logLines.append("Log Window: Current process, last 30 minutes")
        logLines.append("From: \(dateFormatter.string(from: startDate))")
        logLines.append("To: \(dateFormatter.string(from: exportDate))")
        logLines.append("================================")
        logLines.append("")
        logLines.append(context.systemInfo)
        logLines.append("")
        logLines.append("=== Shortcut Health at Export (Current Process) ===")
        logLines.append(context.shortcutHealth)
        logLines.append("")

        let position = store.position(date: startDate)
        let entries = try store.getEntries(at: position, matching: predicate)
        var logCount = 0

        var budget = 2 * 1_048_576
        for entry in entries {
            guard let logEntry = entry as? OSLogEntryLog else { continue }
            guard logEntry.date >= startDate else { continue }
            if logEntry.date > exportDate { break }

            let timestamp = dateFormatter.string(from: logEntry.date)
            let level = logLevelString(logEntry.level)
            let category = logEntry.category
            let message = logEntry.composedMessage

            let line = "[\(timestamp)] [\(level)] [\(category)] [pid=\(logEntry.processIdentifier)] \(message)"
            budget -= line.utf8.count + 1
            guard budget >= 0 else {
                logLines.append("[Further entries omitted at the 2 MiB export limit]")
                break
            }
            logLines.append(line)
            logCount += 1
        }

        if logCount == 0 {
            logLines.append("No VoiceInk logs found in the last 30 minutes.")
        }

        return logLines
    }

    private func logLevelString(_ level: OSLogEntryLog.Level) -> String {
        switch level {
        case .undefined: return "UNDEFINED"
        case .debug: return "DEBUG"
        case .info: return "INFO"
        case .notice: return "NOTICE"
        case .error: return "ERROR"
        case .fault: return "FAULT"
        @unknown default: return "UNKNOWN"
        }
    }

    private func saveLogsToFile(_ logs: [String]) throws -> URL {
        let dateFormatter = DateFormatter()
        dateFormatter.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        let timestamp = dateFormatter.string(from: Date())
        let fileName = "VoiceInk_Logs_\(timestamp).log"

        guard let downloadsURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first else {
            throw NSError(
                domain: "LogExporter", code: 1, userInfo: [NSLocalizedDescriptionKey: "Downloads directory unavailable"]
            )
        }

        let fileURL = downloadsURL.appendingPathComponent(fileName)
        let content = logs.joined(separator: "\n")
        try Self.writePrivate(Data(content.utf8), to: fileURL)
        return fileURL
    }

    static func writePrivate(_ bytes: Data, to fileURL: URL) throws {
        let fd = open(fileURL.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        do {
            try file.write(contentsOf: bytes)
            try file.close()
        } catch {
            try? file.close()
            try? FileManager.default.removeItem(at: fileURL)
            throw error
        }
    }
}
