import Foundation
import Testing
@testable import VoiceInk

@MainActor
struct StreamingReliabilityTests {
    private let model = DeepgramProvider().models[0]
    private let context = TranscriptionRequestContext(language: "en", prompt: nil)

    @Test func overflowBeforeConnectionRequiresTheFullRecording() async throws {
        let service = TestStreamingService(provider: TestProvider())
        for _ in 0..<2_049 { service.sendAudioChunk(Data([1, 0])) }
        try await service.startStreaming(model: model, context: context)
        let result = try await service.stopAndFinalize()
        if case .finalized = result { Issue.record("Audio was discarded before the connection opened") }
    }

    @Test func failedSendDuringDrainCannotProduceASuccessfulTranscript() async throws {
        let service = TestStreamingService(provider: TestProvider(.failSend))
        try await service.startStreaming(model: model, context: context)
        service.sendAudioChunk(Data([1, 0]))
        await #expect(throws: StreamingTranscriptionError.self) {
            _ = try await service.stopAndFinalize()
        }
    }

    @Test func cleanStreamRetainsItsFinalText() async throws {
        let service = TestStreamingService(provider: TestProvider())
        service.sendAudioChunk(Data([1, 0]))
        try await service.startStreaming(model: model, context: context)
        let result = try await service.stopAndFinalize()
        guard case .finalized(let text) = result else {
            Issue.record("All audio arrived")
            return
        }
        #expect(text == "final text")
    }

    @Test func closingWithoutACommitDoesNotFinalizeAnEarlierSegment() async throws {
        let preview = AsyncStream.makeStream(of: String.self)
        let provider = TestProvider(.closeWithoutCommit)
        let service = TestStreamingService(provider: provider) { preview.continuation.yield($0) }
        try await service.startStreaming(model: model, context: context)
        var iterator = preview.stream.makeAsyncIterator()
        #expect(await iterator.next() == "earlier segment")
        let result = try await service.stopAndFinalize()
        if case .finalized = result { Issue.record("The last audio was never acknowledged") }
    }

    @Test func aProviderErrorCannotBeOverwrittenByALaterCommit() async throws {
        let service = TestStreamingService(provider: TestProvider(.serverError))
        try await service.startStreaming(model: model, context: context)
        do {
            _ = try await service.stopAndFinalize()
            Issue.record("A provider error was lost")
        } catch StreamingTranscriptionError.serverError(let detail) {
            #expect(detail == "stream ended early")
        }
    }

    @Test func aConfirmedSilentRecordingIsAValidEmptyResult() async throws {
        let service = TestStreamingService(provider: TestProvider(.silentCommit))
        try await service.startStreaming(model: model, context: context)
        let result = try await service.stopAndFinalize()
        guard case .finalized(let text) = result else {
            Issue.record("Confirmed silence should finish the session")
            return
        }
        #expect(text.isEmpty)
    }

    @Test func liveModelsWithFileRecoveryCanTranscribeInstructionSlices() throws {
        let mistral = try #require(MistralProvider().models.first { $0.supportsStreaming })
        let doubao = try #require(DoubaoProvider().models.first { $0.supportsStreaming })
        #expect(TranscriptionRealtimeSupport.isRequired(for: mistral))
        #expect(TranscriptionRealtimeSupport.supportsFileTranscription(for: mistral))
        #expect(!TranscriptionRealtimeSupport.supportsFileTranscription(for: doubao))
        #expect(!TranscriptionRealtimeSupport.supportsFileTranscription(for: CartesiaProvider().models[0]))
    }

    @Test func losingAudioInTheStartupGateUsesTheRecordedFile() async throws {
        let gate = RealtimeAudioChunkGate()
        for _ in 0..<2_049 { gate.receive(Data([2, 0])) }
        let session = StreamingTranscriptionSession(
            streamingService: TestStreamingService(provider: TestProvider()), fallbackService: BatchService()
        )
        session.prepare(configuration: configuration(for: model), vocabulary: RecordingVocabulary(), audioGate: gate)
        let result = try await session.transcribe(audioURL: URL(fileURLWithPath: "/fixture.wav"), vocabulary: RecordingVocabulary())
        #expect(result == "batch fixture.wav")
    }

    @Test func immediateStopOfStreamingOnlyModelsPreservesTheTransportError() async throws {
        let doubao = try #require(DoubaoProvider().models.first { $0.name == DoubaoProvider.seedASRStreamingModelName })
        for model in [doubao, CartesiaProvider().models[0]] {
            let gate = RealtimeAudioChunkGate()
            gate.receive(Data([2, 0]))
            let session = StreamingTranscriptionSession(
                streamingService: TestStreamingService(provider: TestProvider(.failSend)), fallbackService: BatchService()
            )
            session.prepare(configuration: configuration(for: model), vocabulary: RecordingVocabulary(), audioGate: gate)
            do {
                _ = try await session.transcribe(audioURL: URL(fileURLWithPath: "/fixture.wav"), vocabulary: RecordingVocabulary())
                Issue.record("The streaming-only session accepted incomplete audio or attempted a batch request")
            } catch StreamingTranscriptionError.notConnected {}
        }
    }

    private func configuration(for model: CloudModel) -> TranscriptionRuntimeConfiguration {
        TranscriptionRuntimeConfiguration(
            mode: ModeConfig(name: "Test", isAIEnhancementEnabled: false), model: model,
            language: "en", isRealtimeEnabled: true
        )
    }
}

@MainActor
private final class TestStreamingService: StreamingTranscriptionService {
    let testProvider: TestProvider

    init(provider: TestProvider, onPartialTranscript: ((String) -> Void)? = nil) {
        testProvider = provider
        super.init(onPartialTranscript: onPartialTranscript)
    }

    override func createProvider(for model: any TranscriptionModel, vocabulary: RecordingVocabulary)
        -> StreamingTranscriptionProvider {
        testProvider
    }
}

private final class TestProvider: StreamingTranscriptionProvider {
    private let events = AsyncStream.makeStream(of: StreamingTranscriptionEvent.self)
    private let final = AsyncStream.makeStream(of: String.self)
    enum Behavior { case complete, failSend, closeWithoutCommit, serverError, silentCommit }
    private let behavior: Behavior
    var transcriptionEvents: AsyncStream<StreamingTranscriptionEvent> { events.stream }
    var finalizationEvents: AsyncStream<String>? {
        behavior == .complete || behavior == .failSend ? final.stream : nil
    }

    init(_ behavior: Behavior = .complete) {
        self.behavior = behavior
    }

    func connect(model: any TranscriptionModel, language: String?) async throws {
        if behavior == .closeWithoutCommit { events.continuation.yield(.committed(text: "earlier segment")) }
        if behavior == .serverError {
            events.continuation.yield(.error(StreamingTranscriptionError.serverError("stream ended early")))
        }
    }

    func sendAudioChunk(_ data: Data) async throws {
        if behavior == .failSend { throw StreamingTranscriptionError.notConnected }
    }

    func commit() async throws {
        switch behavior {
        case .closeWithoutCommit: events.continuation.finish()
        case .serverError, .silentCommit: events.continuation.yield(.committed(text: ""))
        case .complete, .failSend: final.continuation.yield("final text")
        }
    }

    func disconnect() async {
        events.continuation.finish()
        final.continuation.finish()
    }
}

private struct BatchService: TranscriptionService {
    func transcribe(audioURL: URL, model: any TranscriptionModel, context: TranscriptionRequestContext) async throws -> String {
        "batch " + audioURL.lastPathComponent
    }
}
