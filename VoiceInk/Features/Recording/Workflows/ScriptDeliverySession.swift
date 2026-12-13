// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// The original recording owns its pending confirmation and output target.
/// Already authorized work can finish after a new recording, but cannot type.
@MainActor
final class ScriptDeliverySession {
    private static var currentID: UUID?
    private let voiceMode: ModeConfig?
    let id: UUID
    let target: Task<ScriptOutputTarget?, Never>?

    init(id: UUID, output: OutputRuntimeConfiguration, sendAfterPaste: Bool,
         capture: @MainActor () -> Task<ScriptOutputTarget?, Never>? = { ScriptOutputTarget.capture() }) {
        self.id = id
        voiceMode = output.outputMode == .voiceCommand ? output.mode : nil
        Self.currentID = id
        let needsFocus = output.outputMode == .voiceCommand || output.outputMode == .customCommand && (
            sendAfterPaste || output.customCommand?.returnsTextToCursor == true
            || output.mode?.activeActionLibrary?.actions.contains { $0.enabled && $0.command.returnsTextToCursor } == true
        )
        target = needsFocus ? capture() : nil
    }

    static func invalidate() {
        currentID = nil
        ScriptParameterConfirmationController.shared.discardPendingReview()
        VoiceCommandConfirmationController.shared.discardPendingReview()
    }

    var isCurrent: Bool { id == Self.currentID }

    static func matches(_ original: ModeConfig, latest: ModeConfig?) -> Bool {
        guard let latest, original.isEnabled, latest.isEnabled, original.id == latest.id,
              original.outputMode == latest.outputMode,
              original.outputMode == .customCommand || original.outputMode == .voiceCommand,
              original.isAIEnhancementEnabled == latest.isAIEnhancementEnabled,
              original.selectedAIProvider == latest.selectedAIProvider,
              original.selectedAIModel == latest.selectedAIModel,
              original.selectedPrompt == latest.selectedPrompt,
              original.useSelectedTextContext == latest.useSelectedTextContext else { return false }
        if original.outputMode == .voiceCommand { return true }
        if let library = original.activeActionLibrary {
            return latest.activeActionLibrary == library
        }
        return latest.activeActionLibrary == nil && latest.customCommand == original.customCommand
    }

    func canRun(_ mode: ModeConfig) -> Bool {
        isCurrent && !Task.isCancelled && Self.matches(mode, latest: ModeManager.shared.getConfiguration(with: mode.id))
    }

    var canRunVoiceCommand: Bool {
        guard let voiceMode, voiceMode.outputMode == .voiceCommand else { return false }
        return canRun(voiceMode)
    }

    func requireCurrentMode(_ mode: ModeConfig) throws {
        guard canRun(mode) else { throw ScriptParameterError("模式或动作已变更，请重新录音。") }
    }
}

extension ModeCustomCommand {
    var returnsTextToCursor: Bool { sourceKind == .appleShortcut && appleShortcutOutputHandling == .pasteOutput }
}
