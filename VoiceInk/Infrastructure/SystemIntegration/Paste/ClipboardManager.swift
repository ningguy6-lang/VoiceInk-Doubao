import AppKit

/// Write-only. Explicit Copy commands and a failed transcription are the only callers.
enum ClipboardManager {
    @discardableResult
    static func copyToClipboard(_ text: String) -> Bool {
        guard !text.isEmpty else { return false }
        return write(text, to: .general, localOnly: false)
    }

    static func copyFailedTranscription(_ text: String) -> Bool {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        return write(text, to: .general, localOnly: true)
    }

    static func write(_ text: String, to board: NSPasteboard, localOnly: Bool) -> Bool {
        guard !text.isEmpty else { return false }
        board.prepareForNewContents(with: localOnly ? [.currentHostOnly] : [])
        return board.setString(text, forType: .string)
    }
}
