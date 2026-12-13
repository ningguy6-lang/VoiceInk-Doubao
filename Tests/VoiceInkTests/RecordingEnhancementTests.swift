// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import VoiceInk

@MainActor
struct RecordingEnhancementTests {
    @Test func shortTextEligibilityDoesNotBypassExplicitTasks() throws {
        let name = "VoiceInk.ShortTextTest.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(true, forKey: "SkipShortEnhancement")
        defaults.set(2, forKey: "ShortEnhancementWordThreshold")
        func skip(_ mode: ModeOutputMode, text: String = "a b", language: String? = nil) -> Bool {
            RecordingEnhancementStage.shouldSkip(
                text: text,
                configuration: .init(mode: nil, isEnabled: true, prompt: nil, provider: nil, modelName: nil,
                                     targetTranslationLanguage: language, useSelectedTextContext: false),
                output: .init(mode: nil, outputMode: mode, autoSendKey: .none, customCommand: nil),
                defaults: defaults
            )
        }
        #expect(skip(.paste))
        #expect(!skip(.paste, text: "a b c"))
        #expect(!skip(.paste, language: "en"))
        #expect(!skip(.respond))
        #expect(!skip(.customCommand))
        #expect(!skip(.voiceCommand))
        defaults.set(false, forKey: "SkipShortEnhancement")
        #expect(!skip(.paste))
    }

    @Test func boundedWordTestAgreesWithFullCount() {
        for text in ["", "  ", "你好，世界", "👋 en 中文 123", "a b c d", "a, b : c."] {
            let count = WordCounter.count(in: text)
            for limit in -1...5 {
                let result = WordCounter.hasAtMost(limit, in: text)
                #expect(result == (count <= limit))
            }
        }
    }

    @Test func noModelNeverDeliversAnAssistantQuestionOrAnUnprocessedAICommand() async throws {
        for kind in [ModeOutputMode.paste, .respond, .customCommand] {
            let mode = ModeConfig(name: "本地测试", isAIEnhancementEnabled: true, outputMode: kind,
                                  customCommand: kind == .customCommand ? .init(command: "echo") : nil)
            let output = ModeRuntimeResolver.outputConfiguration(mode: mode)
            let item = Transcription(text: "私密内容", duration: 1)
            let session = ScriptDeliverySession(id: item.id, output: output, sendAfterPaste: false, capture: { nil })
            let stage = RecordingEnhancementStage(
                service: nil, output: output, selection: .init(frontmost: { nil }),
                session: session, assistant: .inactive, vocabulary: .init()
            )
            let result = try await stage.apply(
                text: item.text, instruction: nil, transcription: item, configuration: nil,
                instructionConfiguration: { Issue.record("Unexpected split"); return nil },
                onStart: { Issue.record("Unexpected AI request") }, isCancelled: { false }
            )
            if kind == .paste {
                #expect(result.text == item.text)
            } else {
                #expect(result.text == nil)
                #expect(result.responseError != nil)
            }
            do {
                _ = try await stage.apply(
                    text: item.text, instruction: nil, transcription: item, configuration: nil,
                    instructionConfiguration: { nil }, onStart: { Issue.record("Cancelled request") },
                    isCancelled: { true }
                )
                Issue.record("Cancellation ignored")
            } catch is CancellationError {}
        }
    }
}
