// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// The split marker can be cleared without losing a stream already detached.
/// At stop, ownership transfers to the pipeline before the hardware wait.
@MainActor
final class RecordingInstructionCapture {
    var timestamp: TimeInterval?
    private var session: TranscriptionSession?
    private var task: Task<String, Error>?
    var hasLeadingStream: Bool { task != nil }

    func startLeading(_ session: TranscriptionSession, audioURL: URL, vocabulary: RecordingVocabulary) {
        guard task == nil else { return }
        self.session = session
        task = Task {
            try Task.checkCancellation()
            return try await session.transcribe(audioURL: audioURL, vocabulary: vocabulary)
        }
    }

    func take() -> TranscriptionPipeline.InstructionSplitInput {
        defer {
            timestamp = nil
            task = nil
            session = nil
        }
        return .init(splitTimestamp: timestamp, leadingStreamingTask: task, leadingSession: session)
    }

    func cancel() { take().cancelLeading() }
}
