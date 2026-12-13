// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit

/// Remember just the receiving application while ASR runs. Wait for voice
/// triggers, the final mode and the short-text bypass before reading a selection.
@MainActor
struct RecordingSelectionContext {
    private let application: pid_t?
    private let frontmost: () -> pid_t?

    init(frontmost: @escaping () -> pid_t? = { NSWorkspace.shared.frontmostApplication?.processIdentifier }) {
        self.frontmost = frontmost
        application = frontmost()
    }

    func readIfAllowed(
        configuration: EnhancementRuntimeConfiguration,
        output: OutputRuntimeConfiguration,
        latest: (UUID) -> ModeConfig? = { ModeManager.shared.getConfiguration(with: $0) },
        read: () async -> String? = { await SelectedTextService.fetchSelectedText(isEnabled: true) }
    ) async -> String? {
        guard configuration.isEnabled, configuration.useSelectedTextContext,
              let original = configuration.mode, original.id == output.mode?.id,
              original.isAIEnhancementEnabled, original.useSelectedTextContext,
              original.selectedAIProvider == nil || original.selectedAIProvider == configuration.provider?.rawValue,
              ScriptActionPlanner(output: output) == nil,
              let application, application != ProcessInfo.processInfo.processIdentifier else { return nil }
        if let model = original.selectedAIModel?.trimmingCharacters(in: .whitespacesAndNewlines),
           !model.isEmpty, configuration.provider != .localCLI, model != configuration.modelName { return nil }
        func allowed() -> Bool {
            guard !Task.isCancelled, frontmost() == application, let mode = latest(original.id) else { return false }
            return mode.isEnabled && mode.useSelectedTextContext
                && mode.selectedAIProvider == original.selectedAIProvider
                && mode.selectedAIModel == original.selectedAIModel
                && mode.isAIEnhancementEnabled == original.isAIEnhancementEnabled
                && mode.outputMode == original.outputMode && mode.activeActionLibrary == nil
                && !(mode.outputMode == .customCommand && mode.customCommand?.parameterSchema != nil)
        }
        guard allowed() else { return nil }
        let value = await read()
        return allowed() ? value : nil
    }
}
