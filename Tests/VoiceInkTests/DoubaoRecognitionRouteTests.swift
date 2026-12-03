import Foundation
import Testing
@testable import VoiceInk

struct DoubaoRecognitionRouteTests {
    @Test func existingFileKeyCanBeSharedAndStreamingOverrideIsIndependent() {
        let file = DoubaoRecognitionRoute.file
        let stream = DoubaoRecognitionRoute.streaming
        var stored = ["Doubao": "shared-test-key"]
        #expect(DoubaoProvider().providerKey == file.credentialProvider)
        #expect(file.apiKey(using: { stored[$0] }) == "shared-test-key")
        #expect(stream.apiKey(using: { stored[$0] }) == "shared-test-key")

        stored[stream.credentialProvider] = "stream-test-key"
        #expect(stream.apiKey(using: { stored[$0] }) == "stream-test-key")
        #expect(file.apiKey(using: { stored[$0] }) == "shared-test-key")

        stored.removeValue(forKey: file.credentialProvider)
        #expect(file.apiKey(using: { stored[$0] }) == nil)
        #expect(stream.apiKey(using: { stored[$0] }) == "stream-test-key")
        stored[file.credentialProvider] = "new-file-test-key"
        stored.removeValue(forKey: stream.credentialProvider)
        #expect(stream.apiKey(using: { stored[$0] }) == "new-file-test-key")
    }

    @Test @MainActor func switchingInProviderWindowPersistsTheModeUsedForRecording() throws {
        let provider = DoubaoProvider()
        let seed = try #require(provider.models.first { $0.name == DoubaoProvider.seedASRResourceID })
        var mode = ModeConfig(name: "Dictation", isAIEnhancementEnabled: false, selectedLanguage: "zh")
        #expect(mode.doubaoRecordingRoute == nil)

        for route in [DoubaoRecognitionRoute.streaming, .file] {
            mode.selectDoubaoRecordingRoute(route)
            let saved = try JSONDecoder().decode(ModeConfig.self, from: JSONEncoder().encode(mode))
            let runtime = try #require(ModeRuntimeResolver.transcriptionConfiguration(from: .available(mode: saved, model: seed)))
            #expect(saved.selectedTranscriptionModelName == seed.selectionKey)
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
        #expect(mode.selectedTranscriptionModelName == DoubaoProvider.seedASRResourceID)
        #expect(mode.isRealtimeTranscriptionEnabled)
    }
}
