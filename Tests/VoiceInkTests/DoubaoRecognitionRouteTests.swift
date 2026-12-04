import Foundation
import Testing
@testable import VoiceInk

struct DoubaoRecognitionRouteTests {
    @Test func fileAndStreamingKeysAreStrictlyIndependent() {
        let file = DoubaoRecognitionRoute.file
        let stream = DoubaoRecognitionRoute.streaming
        var stored = ["Doubao": "file-test-key"]
        #expect(DoubaoProvider().providerKey == file.credentialProvider)
        #expect(file.apiKey(using: { stored[$0] }) == "file-test-key")
        #expect(stream.apiKey(using: { stored[$0] }) == nil)

        stored[stream.credentialProvider] = "stream-test-key"
        #expect(stream.apiKey(using: { stored[$0] }) == "stream-test-key")
        #expect(file.apiKey(using: { stored[$0] }) == "file-test-key")

        stored.removeValue(forKey: file.credentialProvider)
        #expect(file.apiKey(using: { stored[$0] }) == nil)
        #expect(stream.apiKey(using: { stored[$0] }) == "stream-test-key")

        stored[file.credentialProvider] = "new-file-test-key"
        stored.removeValue(forKey: stream.credentialProvider)
        #expect(file.apiKey(using: { stored[$0] }) == "new-file-test-key")
        #expect(stream.apiKey(using: { stored[$0] }) == nil)
    }

    @Test func explicitDoubaoModelsHaveDistinctStreamingCapabilities() throws {
        let provider = DoubaoProvider()
        let fileModel = try #require(provider.models.first { $0.name == DoubaoProvider.seedASRResourceID })
        let streamModel = try #require(provider.models.first { $0.name == DoubaoProvider.seedASRStreamingModelName })
        let flashModel = try #require(provider.models.first { $0.name == DoubaoProvider.flashASRResourceID })

        #expect(!fileModel.supportsStreaming)
        #expect(!TranscriptionRealtimeSupport.isRequired(for: fileModel))
        #expect(!TranscriptionRealtimeSupport.isEnabled(for: fileModel, modeValue: true))

        #expect(streamModel.supportsStreaming)
        #expect(TranscriptionRealtimeSupport.isRequired(for: streamModel))
        #expect(TranscriptionRealtimeSupport.isEnabled(for: streamModel, modeValue: false))

        #expect(!flashModel.supportsStreaming)
        #expect(!TranscriptionRealtimeSupport.isRequired(for: flashModel))
        #expect(!TranscriptionRealtimeSupport.isEnabled(for: flashModel, modeValue: true))
    }

    @Test @MainActor func switchingInProviderWindowPersistsTheExplicitModelUsedForRecording() throws {
        let provider = DoubaoProvider()
        let fileModel = try #require(provider.models.first { $0.name == DoubaoProvider.seedASRResourceID })
        let streamModel = try #require(provider.models.first { $0.name == DoubaoProvider.seedASRStreamingModelName })
        var mode = ModeConfig(name: "Dictation", isAIEnhancementEnabled: false, selectedLanguage: "zh")
        #expect(mode.doubaoRecordingRoute == nil)

        for route in [DoubaoRecognitionRoute.streaming, .file] {
            let expectedModel = route == .streaming ? streamModel : fileModel
            mode.selectDoubaoRecordingRoute(route)
            let saved = try JSONDecoder().decode(ModeConfig.self, from: JSONEncoder().encode(mode))
            let runtime = try #require(
                ModeRuntimeResolver.transcriptionConfiguration(from: .available(mode: saved, model: expectedModel))
            )
            #expect(saved.selectedTranscriptionModelName == expectedModel.selectionKey)
            #expect(saved.doubaoRecordingRoute == route)
            #expect(runtime.isRealtimeEnabled == (route == .streaming))
            #expect(runtime.language == "zh")
        }
    }

    @Test func flashStaysOnFileUntilStreamingIsSelected() {
        var mode = ModeConfig(
            name: "Flash", isAIEnhancementEnabled: false, selectedTranscriptionModelName: DoubaoProvider.flashASRResourceID
        )
        #expect(mode.doubaoRecordingRoute == .file)
        mode.selectDoubaoRecordingRoute(.file)
        #expect(mode.selectedTranscriptionModelName == DoubaoProvider.flashASRResourceID)
        mode.selectDoubaoRecordingRoute(.streaming)
        #expect(mode.selectedTranscriptionModelName == DoubaoProvider.seedASRStreamingModelName)
        #expect(mode.isRealtimeTranscriptionEnabled)
    }
}
