import Foundation

@MainActor
class ModeShortcutManager {
    private let shortcutMonitor: ShortcutMonitor
    private let modeProvider: @MainActor () -> RecordingShortcutManager.Mode
    private let shortcutModeHandler: RecordingShortcutModeHandler
    private var shortcutChangeObserver: NSObjectProtocol?

    init(
        recorderPanel: ShortcutMonitor,
        modeProvider: @escaping @MainActor () -> RecordingShortcutManager.Mode,
        shortcutModeHandler: RecordingShortcutModeHandler
    ) {
        self.shortcutMonitor = ShortcutMonitor(owner: "modes", recorderPanel: recorderPanel)
        self.modeProvider = modeProvider
        self.shortcutModeHandler = shortcutModeHandler

        refreshModeShortcuts(reason: "startup")

        shortcutChangeObserver = NotificationCenter.default.addObserver(
            forName: ShortcutStore.shortcutDidChange,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard
                let action = notification.object as? ShortcutAction,
                case .mode = action
            else {
                return
            }

            Task { @MainActor in
                self?.refreshModeShortcuts(reason: "store-change.\(action.storageName)")
            }
        }

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(modeShortcutAvailabilityDidChange),
            name: .modeShortcutAvailabilityDidChange,
            object: nil
        )
    }

    isolated deinit {
        NotificationCenter.default.removeObserver(self)
        if let shortcutChangeObserver {
            NotificationCenter.default.removeObserver(shortcutChangeObserver)
        }
        shortcutMonitor.stop(reason: "deinit")
    }

    @objc private func modeShortcutAvailabilityDidChange() {
        Task { @MainActor in
            refreshModeShortcuts(reason: "mode-availability")
        }
    }

    func recordingModeDidChange() {
        refreshModeShortcuts(reason: "gesture-changed")
    }

    private func refreshModeShortcuts(reason: String) {
        let shortcuts = ModeManager.shared.enabledConfigurations.reduce(into: [ShortcutAction: Shortcut]()) {
            result, config in
            let action = ShortcutAction.mode(config.id)
            if let shortcut = ShortcutStore.shortcut(for: action) {
                result[action] = shortcut
            }
        }
        // Use one snapshot for the tap worker and both edges of each gesture.
        let modes = Self.recordingModes(for: shortcuts, defaultMode: modeProvider())

        shortcutMonitor.start(
            shortcuts: shortcuts,
            recordingModes: modes,
            onShortcutDown: { [weak self] action, eventTime in
                guard let self, let mode = modes[action] else { return }
                guard let modeId = self.modeId(for: action) else {
                    ShortcutDiagnostics.notice("decision action=\(action.storageName) result=ignored reason=mode-unavailable")
                    return
                }
                await self.shortcutModeHandler.handleShortcutDown(
                    action: action,
                    eventTime: eventTime,
                    mode: mode,
                    modeId: modeId
                )
            },
            onShortcutUp: { [weak self] action, eventTime in
                guard let self, case .mode(let modeId) = action, let mode = modes[action] else { return }
                await self.shortcutModeHandler.handleShortcutUp(
                    action: action,
                    eventTime: eventTime,
                    mode: mode,
                    modeId: modeId
                )
            },
            onShortcutInterrupted: { [weak self] action, pressedAt in
                guard let self, case .mode = action else { return }
                await self.shortcutModeHandler.handleInterruption(action: action, pressedAt: pressedAt)
            },
            onDoubleTapInterrupted: { [weak self] action in
                self?.shortcutModeHandler.clearPendingDoubleTap(for: action)
            },
            onMonitoringReset: { [weak self] actions in
                self?.shortcutModeHandler.resetShortcutStates(for: actions)
            },
            onMissedRelease: { [weak self] action in
                self?.shortcutModeHandler.recoverMissedRelease(for: action)
            },
            reason: reason
        )
    }

    static func recordingModes(
        for shortcuts: [ShortcutAction: Shortcut], defaultMode: RecordingShortcutManager.Mode
    ) -> [ShortcutAction: RecordingShortcutManager.Mode] {
        shortcuts.keys.reduce(into: [:]) { modes, action in
            modes[action] = ShortcutStore.gesture(for: action)?.mode ?? defaultMode
        }
    }

    private func modeId(for action: ShortcutAction) -> UUID? {
        guard case .mode(let modeId) = action,
            let config = ModeManager.shared.getConfiguration(with: modeId),
            config.isEnabled,
            ShortcutStore.shortcut(for: .mode(config.id)) != nil
        else {
            return nil
        }

        return modeId
    }
}
