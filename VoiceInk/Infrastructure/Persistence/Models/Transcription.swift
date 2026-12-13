import Foundation
import SwiftData

enum TranscriptionStatus: String, Codable {
    case pending
    case completed
    case failed
    case canceled
}

@Model
final class Transcription {
    static let canceledTranscriptionText = "The transcription was canceled."

    var id: UUID = UUID()
    var text: String = ""
    // Optional for lightweight migration. Kept only with explicit consent.
    var rawText: String?
    var enhancedText: String?
    var timestamp: Date = Date()
    var duration: TimeInterval = 0
    var audioFileURL: String?
    var transcriptionModelName: String?
    var aiEnhancementModelName: String?
    var promptName: String?
    var transcriptionDuration: TimeInterval?
    var enhancementDuration: TimeInterval?
    var aiRequestSystemMessage: String?
    var aiRequestUserMessage: String?
    @Attribute(originalName: "powerModeName")
    var modeName: String?
    @Attribute(originalName: "powerModeEmoji")
    var modeEmoji: String?
    var transcriptionStatus: String?

    init(
        text: String,
        duration: TimeInterval,
        rawText: String? = nil,
        enhancedText: String? = nil,
        audioFileURL: String? = nil,
        transcriptionModelName: String? = nil,
        aiEnhancementModelName: String? = nil,
        promptName: String? = nil,
        transcriptionDuration: TimeInterval? = nil,
        enhancementDuration: TimeInterval? = nil,
        aiRequestSystemMessage: String? = nil,
        aiRequestUserMessage: String? = nil,
        modeName: String? = nil,
        modeEmoji: String? = nil,
        transcriptionStatus: TranscriptionStatus = .pending
    ) {
        self.id = UUID()
        self.text = text
        self.rawText = Self.storedRawText(rawText, processedText: text)
        self.enhancedText = enhancedText
        self.timestamp = Date()
        self.duration = duration
        self.audioFileURL = audioFileURL
        self.transcriptionModelName = transcriptionModelName
        self.aiEnhancementModelName = aiEnhancementModelName
        self.promptName = promptName
        self.transcriptionDuration = transcriptionDuration
        self.enhancementDuration = enhancementDuration
        self.aiRequestSystemMessage = aiRequestSystemMessage
        self.aiRequestUserMessage = aiRequestUserMessage
        self.modeName = modeName
        self.modeEmoji = modeEmoji
        self.transcriptionStatus = transcriptionStatus.rawValue
    }

    static let rawHistoryKey = "SaveRawRecognitionHistory"

    static func storedRawText(_ raw: String?, processedText: String, defaults: UserDefaults = .standard) -> String? {
        guard defaults.bool(forKey: rawHistoryKey),
              !(defaults.bool(forKey: CleanupSettingsKeys.isTranscriptionCleanupEnabled)
                && defaults.integer(forKey: CleanupSettingsKeys.transcriptionRetentionMinutes) == 0),
              let raw, raw != processedText, !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return raw
    }

    func markAsCanceledTranscription(
        duration: TimeInterval? = nil,
        modelName: String? = nil
    ) {
        text = Self.canceledTranscriptionText
        rawText = nil
        enhancedText = nil
        transcriptionStatus = TranscriptionStatus.canceled.rawValue
        if let duration {
            self.duration = duration
        }
        if let modelName {
            transcriptionModelName = modelName
        }
        // Keep enhancement metadata when cancellation happens after an AI attempt.
        transcriptionDuration = nil
        aiRequestSystemMessage = nil
        aiRequestUserMessage = nil
    }

    /// Insert a finished import or retranscription once its private audio copy is ready.
    @MainActor
    func insertCompleted(withAudioAt destination: URL, in context: ModelContext, writeAudio: () throws -> Void) throws {
        let files = FileManager.default
        try files.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try writeAudio()
        audioFileURL = destination.absoluteString
        transcriptionStatus = TranscriptionStatus.completed.rawValue
        context.insert(self)
        do {
            try context.save()
        } catch {
            context.delete(self)
            try? files.removeItem(at: destination)
            throw error
        }
        NotificationCenter.default.post(name: .transcriptionCreated, object: self)
        NotificationCenter.default.post(name: .transcriptionCompleted, object: self)
    }
}
