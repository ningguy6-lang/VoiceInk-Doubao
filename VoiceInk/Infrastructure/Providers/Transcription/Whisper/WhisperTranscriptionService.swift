import AVFoundation
import Foundation
import os

class WhisperTranscriptionService: TranscriptionService {

    private var whisperContext: WhisperContext?
    private let logger = Logger(subsystem: "com.prakashjoshipax.voiceink", category: "WhisperTranscriptionService")
    private let modelsDirectory: URL
    private weak var modelProvider: (any WhisperModelProvider)?

    init(modelsDirectory: URL, modelProvider: (any WhisperModelProvider)? = nil) {
        self.modelsDirectory = modelsDirectory
        self.modelProvider = modelProvider
    }

    func transcribe(audioURL: URL, model: any TranscriptionModel, context: TranscriptionRequestContext) async throws
        -> String
    {
        guard model.provider == .whisper else {
            throw VoiceInkEngineError.modelLoadFailed
        }

        logger.notice("Initiating local transcription for model: \(model.displayName, privacy: .public)")

        // Check if the required model is already loaded in the model provider
        if let provider = modelProvider,
            await provider.isModelLoaded,
            let loadedContext = await provider.whisperContext,
            await provider.loadedWhisperModel?.name == model.name
        {

            logger.notice("Using already loaded model: \(model.name, privacy: .public)")
            whisperContext = loadedContext
        } else {
            // Resolve the on-disk URL using the provider's availableModels (covers imports)
            let resolvedURL: URL? = await modelProvider?.availableModels.first(where: { $0.name == model.name })?.url
            guard let modelURL = resolvedURL, FileManager.default.fileExists(atPath: modelURL.path) else {
                logger.error("❌ Model file not found for: \(model.name, privacy: .public)")
                throw VoiceInkEngineError.modelLoadFailed
            }

            logger.notice("Loading model: \(model.name, privacy: .public)")
            do {
                whisperContext = try await WhisperContext.createContext(path: modelURL.path)
            } catch {
                logger.error("❌ Failed to load model: \(model.name, privacy: .public) - \(error, privacy: .private)")
                throw VoiceInkEngineError.modelLoadFailed
            }
        }

        guard let whisperContext = whisperContext else {
            logger.error("❌ Cannot transcribe: Model could not be loaded")
            throw VoiceInkEngineError.modelLoadFailed
        }

        // Read audio data
        let data = try readAudioSamples(audioURL)

        // The actor applies settings and reads the result atomically, keeping concurrent
        // recordings/imports from overwriting each other's language, hints or output.
        let text: String
        do {
            text = try await whisperContext.transcribe(samples: data, request: context)
        } catch {
            await releaseUnsharedContext(whisperContext)
            throw error
        }
        logger.notice("Whisper transcription completed successfully.")
        await releaseUnsharedContext(whisperContext)
        return text
    }

    private func releaseUnsharedContext(_ context: WhisperContext) async {
        guard await modelProvider?.whisperContext !== context else { return }
        await context.releaseResources()
        if whisperContext === context {
            whisperContext = nil
        }
    }

    private func readAudioSamples(_ url: URL) throws -> [Float] {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard data.count > 44 else { return [] }
        return data.withUnsafeBytes { raw in
            // Locate actual `data` chunk payload (handles non-44-byte WAV headers cleanly too).
            var payloadStart = 44
            var payloadCount = data.count - 44
            if raw.count >= 44,
                raw[0] == 0x52, raw[1] == 0x49, raw[2] == 0x46, raw[3] == 0x46,
                raw[8] == 0x57, raw[9] == 0x41, raw[10] == 0x56, raw[11] == 0x45
            {
                var cursor = 12
                while cursor + 8 <= raw.count {
                    let size = Int(
                        UInt32(raw[cursor + 4])
                            | (UInt32(raw[cursor + 5]) << 8)
                            | (UInt32(raw[cursor + 6]) << 16)
                            | (UInt32(raw[cursor + 7]) << 24)
                    )
                    let chunkStart = cursor + 8
                    if raw[cursor] == 0x64, raw[cursor + 1] == 0x61, raw[cursor + 2] == 0x74, raw[cursor + 3] == 0x61 {
                        payloadStart = chunkStart
                        payloadCount = min(max(0, size), raw.count - chunkStart)
                        break
                    }
                    guard size >= 0, chunkStart + size <= raw.count else { break }
                    cursor = chunkStart + size + (size & 1)
                }
            }

            let sampleCount = payloadCount / 2
            guard sampleCount > 0, let base = raw.baseAddress else { return [] }
            let scale: Float = 1.0 / 32767.0
            var floats = [Float](repeating: 0, count: sampleCount)
            for i in 0..<sampleCount {
                let sample = base.loadUnaligned(fromByteOffset: payloadStart + i * 2, as: Int16.self)
                floats[i] = max(-1.0, min(Float(Int16(littleEndian: sample)) * scale, 1.0))
            }
            return floats
        }
    }
}
