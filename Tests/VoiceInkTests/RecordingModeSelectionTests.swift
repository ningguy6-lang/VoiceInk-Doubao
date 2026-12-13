// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import Carbon.HIToolbox
import Testing
@testable import VoiceInk

@MainActor
struct RecordingModeSelectionTests {
    @Test func onlyTheLastManualChoiceAppliesToThisRecording() throws {
        let activeID = ModeManager.shared.currentEffectiveConfiguration?.id
        let savedID = UserDefaults.standard.string(forKey: "activeConfigurationId")
        let plain = ModeConfig(name: "听写", isAIEnhancementEnabled: false)
        let answer = ModeConfig(name: "回答", isAIEnhancementEnabled: true, outputMode: .respond)
        let modes = [plain, answer]
        var selection = RecordingModeSelection()
        selection.select(plain, while: .recording, isFollowUp: false)
        selection.select(answer, while: .recording, isFollowUp: false)
        let finished = selection.finish(in: modes)
        let snapshot = try #require(finished)
        #expect(snapshot.id == answer.id)
        #expect(ModeRuntimeResolver.outputConfiguration(mode: snapshot).outputMode == .respond)
        #expect(ModeRuntimeResolver.transcriptionFormattingConfiguration(mode: snapshot).mode?.id == answer.id)
        #expect(selection.id == nil)
        #expect(selection.finish(in: modes) == nil)
        #expect(ModeManager.shared.currentEffectiveConfiguration?.id == activeID)
        #expect(UserDefaults.standard.string(forKey: "activeConfigurationId") == savedID)
        selection.select(plain, while: .recording, isFollowUp: false)
        #expect(snapshot.id == answer.id)
    }

    @Test func cancellationAndUnavailableModesNeverCarryOver() {
        var target = ModeConfig(name: "翻译", isAIEnhancementEnabled: true)
        var selection = RecordingModeSelection()
        selection.select(target, while: .recording, isFollowUp: false)
        selection.reset()
        #expect(selection.finish(in: [target]) == nil)
        selection.select(target, while: .recording, isFollowUp: false)
        #expect(selection.finish(in: []) == nil)
        selection.select(target, while: .recording, isFollowUp: false)
        target.isEnabled = false
        #expect(selection.finish(in: [target]) == nil)
        selection.select(target, while: .recording, isFollowUp: false)
        #expect(selection.id == nil)
    }

    @Test func ignoresLateAndFollowUpSwitches() {
        let target = ModeConfig(name: "临时", isAIEnhancementEnabled: true)
        var selection = RecordingModeSelection()
        for state in [RecordingState.idle, .starting, .transcribing, .enhancing, .busy] {
            selection.select(target, while: state, isFollowUp: false)
            #expect(selection.id == nil)
        }
        selection.select(target, while: .recording, isFollowUp: true)
        #expect(selection.id == nil)
    }

    @Test func temporaryDigitsAreConsistentAndNeverPersisted() {
        #expect(ShortcutAction.recordingModeShortcuts.count == 10)
        #expect(ShortcutAction.recordingModeShortcut(at: -1) == nil)
        #expect(ShortcutAction.recordingModeShortcut(at: 10) == nil)
        #expect(ShortcutAction.recordingModeShortcut(at: 0)?.keyCode == UInt16(kVK_ANSI_1))
        #expect(ShortcutAction.recordingModeShortcut(at: 9)?.keyCode == UInt16(kVK_ANSI_0))
        for (index, shortcut) in ShortcutAction.recordingModeShortcuts.enumerated() {
            #expect(shortcut.modifierFlags == [.option])
            #expect(!ShortcutAction.recorderPanelMode(index).isStored)
            let conflict = ShortcutValidator.validationError(for: shortcut, action: .mode(UUID()))
            #expect(conflict == .alreadyUsedBy(ShortcutAction.recorderPanelMode(index).displayName))
        }
    }

    @Test func cancelingCaptureKeepsTheOriginalKey() throws {
        let action = ShortcutAction.mode(UUID())
        let original = Shortcut.key(keyCode: UInt16(kVK_ANSI_Y), modifierFlags: [.command, .option, .control])
        ShortcutStore.setShortcut(original, for: action)
        defer { ShortcutStore.removeShortcutStorage(for: action) }
        let recorder = ShortcutRecorderModel(recordingWindow: { nil })
        recorder.start(action: action) { _ in Issue.record("Canceled capture must never save a new shortcut") }
        #expect(ShortcutDiagnostics.isCapturing)
        #expect(ShortcutStore.shortcut(for: action) == original)
        recorder.cancel()
        #expect(!ShortcutDiagnostics.isCapturing)
        #expect(ShortcutStore.shortcut(for: action) == original)
    }

    @Test func searchDistinguishesModeAndGlobalBindings() {
        func destination(_ query: String) -> AppSearchDestination? {
            AppSearchIndex.results(for: query, library: []).first?.destination
        }
        #expect(AppSearchIndex.results(for: "模式快捷键", library: []).first?.page == .modes)
        #expect(AppSearchIndex.results(for: "全局快捷键", library: []).first?.page == .shortcuts)
        #expect(destination("主录音键") == .shortcuts(.recording))
        #expect(destination("指令切分") == .shortcuts(.inSession))
        #expect(destination("粘贴上次") == .shortcuts(.recent))
        #expect(destination("临时切换") == .shortcuts(.reference))
    }
}
