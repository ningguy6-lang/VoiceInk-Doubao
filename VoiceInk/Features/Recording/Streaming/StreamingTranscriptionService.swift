import Foundation
import os

/// Sendable source that bridges audio chunks from any thread into an AsyncStream.
private final class AudioChunkSource: @unchecked Sendable {
    let stream: AsyncStream<Data>
    private let continuation: AsyncStream<Data>.Continuation

    init() {
        let (stream, continuation) = AsyncStream.makeStream(
            of: Data.self,
            bufferingPolicy: .bufferingOldest(2_048)
        )
        self.stream = stream
        self.continuation = continuation
    }

    deinit {
        continuation.finish()
    }

    func send(_ data: Data) -> Bool {
        switch continuation.yield(data) {
        case .enqueued(_):
            return true
        case .dropped(_), .terminated:
            return false
        @unknown default:
            return false
        }
    }

    func finish() {
        continuation.finish()
    }
}

private final class StreamingMetrics: @unchecked Sendable {
    private let lock = NSLock()
    private var receivedChunks = 0
    private var receivedBytes = 0
    private var sentChunks = 0
    private var sentBytes = 0
    private var droppedChunks = 0
    private var droppedBytes = 0

    func recordReceived(_ byteCount: Int) {
        lock.lock()
        receivedChunks += 1
        receivedBytes += byteCount
        lock.unlock()
    }

    /// Returns whether the remaining queue can still produce a complete transcript.
    func recordSent(_ byteCount: Int) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        sentChunks += 1
        sentBytes += byteCount
        return droppedChunks == 0
    }

    func recordDropped(_ byteCount: Int) {
        lock.lock()
        droppedChunks += 1
        droppedBytes += byteCount
        lock.unlock()
    }

    func snapshot() -> (
        receivedChunks: Int,
        receivedBytes: Int,
        sentChunks: Int,
        sentBytes: Int,
        droppedChunks: Int,
        droppedBytes: Int
    ) {
        lock.lock()
        defer { lock.unlock() }
        return (receivedChunks, receivedBytes, sentChunks, sentBytes, droppedChunks, droppedBytes)
    }
}

/// Lifecycle states for a streaming transcription session.
enum StreamingState {
    case idle
    case connecting
    case streaming
    case draining
    case committing
    case done
    case cancelled
}

enum StreamingStopResult {
    case finalized(text: String)
    case requiresBatchFallback
}

/// Manages a streaming transcription lifecycle: buffers audio chunks, sends them to the provider, and collects the final text.
@MainActor
class StreamingTranscriptionService {

    private let logger = Logger(subsystem: "com.prakashjoshipax.voiceink", category: "StreamingTranscriptionService")
    private var provider: StreamingTranscriptionProvider?
    private var sendTask: Task<Void, Error>?
    private var eventConsumerTask: Task<Void, Never>?
    private let chunkSource = AudioChunkSource()
    private var state: StreamingState = .idle
    private var committedText = ""
    private let fluidAudioService: FluidAudioTranscriptionService?
    private var onPartialTranscript: ((String) -> Void)?
    private let metrics = StreamingMetrics()
    private var stopStartedAt: Date?
    private var firstPartialLogged = false
    private var firstCommitLogged = false

    init(
        fluidAudioService: FluidAudioTranscriptionService? = nil,
        onPartialTranscript: ((String) -> Void)? = nil
    ) {
        self.fluidAudioService = fluidAudioService
        self.onPartialTranscript = onPartialTranscript
    }

    deinit {
        onPartialTranscript = nil
        sendTask?.cancel()
        eventConsumerTask?.cancel()
        chunkSource.finish()
        finalCommit.continuation.finish()
    }

    // Retain an early close or error even if it arrives before the recorder stops.
    private let finalCommit = AsyncThrowingStream.makeStream(of: Void.self, throwing: Error.self)

    var isActive: Bool { state == .streaming || state == .draining || state == .committing }

    /// Start a streaming transcription session for the given model.
    func startStreaming(model: any TranscriptionModel, context: TranscriptionRequestContext) async throws {
        try Task.checkCancellation()
        let start = Date()
        state = .connecting
        committedText = ""
        firstPartialLogged = false
        firstCommitLogged = false

        let provider = createProvider(for: model, vocabulary: context.vocabulary ?? RecordingVocabulary())
        self.provider = provider

        let selectedLanguage = context.language ?? "auto"
        logger.notice(
            "Streaming start requested model=\(model.displayName, privacy: .public) language=\(selectedLanguage, privacy: .public)"
        )

        try await ZoomScribeRequestOptions.$textPolishingRequested.withValue(context.zoomTextPolishingEnabled) {
            try await provider.connect(model: model, language: selectedLanguage)
        }

        // If cancel() was called while we were awaiting the connection, tear down immediately.
        if state == .cancelled {
            await provider.disconnect()
            self.provider = nil
            return
        }

        state = .streaming
        startSendLoop(provider: provider)
        startEventConsumer()

        logger.notice(
            "Streaming connected model=\(model.displayName, privacy: .public) elapsed=\(Date().timeIntervalSince(start), format: .fixed(precision: 3), privacy: .public)s"
        )
    }

    /// Buffers an audio chunk for sending. Safe to call from the recorder processing queue.
    nonisolated func sendAudioChunk(_ data: Data) {
        metrics.recordReceived(data.count)
        if !chunkSource.send(data) {
            metrics.recordDropped(data.count)
        }
    }

    /// Stops streaming and follows the provider's requested finalization path.
    func stopAndFinalize() async throws -> StreamingStopResult {
        guard let provider = provider, state == .streaming else {
            throw StreamingTranscriptionError.notConnected
        }

        if provider.stopDisposition == .useBatchFallback {
            logger.notice("Streaming provider requested full batch fallback")
            state = .done
            await cleanupStreaming()
            return .requiresBatchFallback
        }

        state = .draining
        stopStartedAt = Date()
        let beforeDrain = metrics.snapshot()
        logger.notice(
            "Streaming stop requested receivedChunks=\(beforeDrain.receivedChunks, privacy: .public) sentChunks=\(beforeDrain.sentChunks, privacy: .public) droppedChunks=\(beforeDrain.droppedChunks, privacy: .public) receivedBytes=\(beforeDrain.receivedBytes, privacy: .public) sentBytes=\(beforeDrain.sentBytes, privacy: .public) droppedBytes=\(beforeDrain.droppedBytes, privacy: .public)"
        )

        do {
            try await drainRemainingChunks()
            guard state == .draining else { throw CancellationError() }
            if metrics.snapshot().droppedChunks > 0 || provider.stopDisposition == .useBatchFallback {
                logger.warning("Stream is incomplete after sending buffered audio")
                await cleanupStreaming()
                return .requiresBatchFallback
            }

            let finalizationEvents = provider.finalizationEvents
            state = .committing
            try await provider.commit()

            let finalText: String?
            if let finalizationEvents {
                let finalization = await waitForExplicitFinalization(events: finalizationEvents)
                finalText = finalization.received ? finalization.text : nil
            } else {
                finalText = try await waitForFinalCommit()
            }
            guard state == .committing else { throw CancellationError() }
            guard let finalText else {
                logger.warning("Provider did not confirm the final audio")
                await cleanupStreaming()
                return .requiresBatchFallback
            }
            if let stopStartedAt {
                logger.notice(
                    "Streaming stop completed elapsed=\(Date().timeIntervalSince(stopStartedAt), format: .fixed(precision: 3), privacy: .public)s finalChars=\(finalText.count, privacy: .public)"
                )
            }

            state = .done
            cleanupStreamingDetached()
            return .finalized(text: finalText)
        } catch {
            await cleanupStreaming()
            throw error
        }
    }

    /// Cancels the streaming session without waiting for results.
    func cancel() {
        state = .cancelled
        onPartialTranscript = nil
        eventConsumerTask?.cancel()
        eventConsumerTask = nil
        sendTask?.cancel()
        sendTask = nil
        chunkSource.finish()

        // Clean up commit signal if waiting
        finalCommit.continuation.finish()

        let providerToDisconnect = provider
        provider = nil

        Task {
            await providerToDisconnect?.disconnect()
        }

        committedText = ""
        logger.notice("Streaming cancelled")
    }

    // MARK: - Private

    func createProvider(
        for model: any TranscriptionModel, vocabulary: RecordingVocabulary
    ) -> StreamingTranscriptionProvider {
        if model.provider == .fluidAudio {
            if FluidAudioModelManager.isNemotronModel(named: model.name) {
                return FluidAudioNemotronStreamingProvider()
            }

            if FluidAudioModelManager.isParakeetUnifiedModel(named: model.name) {
                guard let fluidAudioService else {
                    fatalError("FluidAudioTranscriptionService required for Unified streaming")
                }
                return FluidAudioUnifiedStreamingProvider(fluidAudioService: fluidAudioService)
            }

            guard let fluidAudioService else {
                fatalError(
                    "FluidAudioTranscriptionService required for FluidAudio streaming. Ensure it is passed to StreamingTranscriptionService."
                )
            }
            return FluidAudioStreamingProvider(fluidAudioService: fluidAudioService)
        }
        guard let cloudProvider = CloudProviderRegistry.provider(for: model.provider),
            let streamingProvider = cloudProvider.makeStreamingProvider(vocabulary: vocabulary)
        else {
            fatalError(
                "Unsupported streaming provider: \(model.provider). Check shouldUseRealtimeTranscription() before calling startStreaming()."
            )
        }
        return streamingProvider
    }

    /// Consumes audio chunks from the AsyncStream and sends them to the provider.
    private func startSendLoop(provider: StreamingTranscriptionProvider) {
        let source = chunkSource
        let metrics = metrics
        let logger = logger

        sendTask = Task.detached {
            for await chunk in source.stream {
                do {
                    try Task.checkCancellation()
                    try await provider.sendAudioChunk(chunk)
                    if !metrics.recordSent(chunk.count) {
                        source.finish()
                        return
                    }
                } catch {
                    metrics.recordDropped(chunk.count)
                    source.finish()
                    let desc = error.localizedDescription
                    logger.error("Failed to send audio chunk: \(desc, privacy: .private)")
                    throw error
                }
            }
        }
    }

    /// Finishes the chunk source and waits for the send loop to process all remaining buffered chunks.
    private func drainRemainingChunks() async throws {
        let start = Date()
        chunkSource.finish()
        try await sendTask?.value
        sendTask = nil
        let snapshot = metrics.snapshot()
        logger.notice(
            "Streaming drain finished elapsed=\(Date().timeIntervalSince(start), format: .fixed(precision: 3), privacy: .public)s receivedChunks=\(snapshot.receivedChunks, privacy: .public) sentChunks=\(snapshot.sentChunks, privacy: .public) droppedChunks=\(snapshot.droppedChunks, privacy: .public) receivedBytes=\(snapshot.receivedBytes, privacy: .public) sentBytes=\(snapshot.sentBytes, privacy: .public) droppedBytes=\(snapshot.droppedBytes, privacy: .public)"
        )
    }

    /// Consumes transcription events throughout the session, accumulating committed segments.
    private func startEventConsumer() {
        guard let provider = provider else { return }
        let events = provider.transcriptionEvents

        eventConsumerTask = Task { [weak self] in
            for await event in events {
                guard let self, !Task.isCancelled else { return }
                switch event {
                case .committed(let text):
                    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !self.firstCommitLogged {
                        self.firstCommitLogged = true
                        let elapsed = self.stopStartedAt.map { Date().timeIntervalSince($0) } ?? 0
                        self.logger.notice(
                            "Streaming first committed event chars=\(trimmed.count, privacy: .public) stopElapsed=\(elapsed, format: .fixed(precision: 3), privacy: .public)s"
                        )
                    }
                    if !trimmed.isEmpty {
                        if !self.committedText.isEmpty { self.committedText.append(" ") }
                        self.committedText.append(trimmed)
                    }
                    if self.state == .streaming {
                        self.onPartialTranscript?(self.committedText)
                    } else if self.state == .committing {
                        self.finalCommit.continuation.yield()
                    }
                case .partial(let text):
                    if !self.firstPartialLogged {
                        self.firstPartialLogged = true
                        self.logger.notice("Streaming first partial event chars=\(text.count, privacy: .public)")
                    }
                    if self.state == .streaming {
                        let prefix = self.committedText
                        // Some providers send cumulative partials; others send only the current segment.
                        let display = prefix.isEmpty || text.hasPrefix(prefix) ? text : prefix + " " + text
                        self.onPartialTranscript?(display)
                    }
                case .sessionStarted:
                    break
                case .error(let error):
                    self.logger.error("Streaming event error: \(error, privacy: .private)")
                    self.finalCommit.continuation.finish(throwing: error)
                }
            }
            self?.finalCommit.continuation.finish()
        }
    }

    private func waitForFinalCommit() async throws -> String? {
        let timeoutNanoseconds: UInt64 = committedText.isEmpty ? 6_000_000_000 : 2_500_000_000
        let stream = finalCommit.stream
        let received = try await withThrowingTaskGroup(of: Bool.self) { group in
            group.addTask {
                for try await _ in stream { return true }
                return false
            }
            group.addTask {
                try await Task.sleep(nanoseconds: timeoutNanoseconds)
                return false
            }
            defer { group.cancelAll() }
            return try await group.next() ?? false
        }
        logger.notice("Streaming final wait finished received=\(received, privacy: .public)")
        return received ? committedText : nil
    }

    /// Waits for a provider's documented end-of-stream acknowledgement and authoritative full transcript.
    private func waitForExplicitFinalization(events: AsyncStream<String>) async -> (received: Bool, text: String) {
        let result = await withTaskGroup(of: (Bool, String).self) { group in
            group.addTask {
                for await text in events {
                    return (true, text)
                }
                return (false, "")
            }

            group.addTask {
                try? await Task.sleep(nanoseconds: 6_000_000_000)
                return (false, "")
            }

            let result = await group.next() ?? (false, "")
            group.cancelAll()
            return result
        }

        logger.notice(
            "Streaming explicit finalization finished received=\(result.0, privacy: .public) chars=\(result.1.count, privacy: .public)"
        )
        return (result.0, result.1)
    }

    private func cleanupStreaming() async {
        let providerToDisconnect = detachStreamingState()
        await providerToDisconnect?.disconnect()
    }

    private func cleanupStreamingDetached() {
        let providerToDisconnect = detachStreamingState()
        guard let providerToDisconnect else { return }
        Task.detached(priority: .utility) {
            await providerToDisconnect.disconnect()
        }
    }

    private func detachStreamingState() -> StreamingTranscriptionProvider? {
        onPartialTranscript = nil
        eventConsumerTask?.cancel()
        eventConsumerTask = nil
        sendTask?.cancel()
        sendTask = nil
        chunkSource.finish()
        finalCommit.continuation.finish()
        let providerToDisconnect = provider
        provider = nil
        state = .idle
        committedText = ""
        return providerToDisconnect
    }
}
