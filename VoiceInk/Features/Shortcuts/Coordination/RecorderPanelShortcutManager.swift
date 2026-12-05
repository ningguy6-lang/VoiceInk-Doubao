import AppKit
import Carbon.HIToolbox
import Combine
import Foundation

@MainActor
final class RecorderPanelShortcutManager: ObservableObject {
    private var recorderUIManager: RecorderUIManager
    private let heldRecordingShortcut: @Sendable () -> Shortcut?
    private var visibilityCancellable: AnyCancellable?
    private var activeModeCancellable: AnyCancellable?
    private var shortcutChangeObserver: NSObjectProtocol?
    private var settingsChangeObserver: NSObjectProtocol?
    private var modeAvailabilityObserver: NSObjectProtocol?
    private var recordingStateCancellable: AnyCancellable?
    private var observedSendKey: FinishAndSendKey
    private let visibleRecorderMonitor: ShortcutMonitor
    private var latestPanelVisible = false
    private var latestRecordingState: RecordingState = .idle
    private var latestActiveModeID: UUID?
    private var lastAppliedShortcuts: [ShortcutAction: Shortcut]?
    private var lastAppliedReservedShortcuts: [Shortcut]?

    // Double-tap Escape handling
    private var firstEscapePressTime: Date? = nil
    private let escapeDoublePressThreshold: TimeInterval = 1.5
    private var escapeTimeoutTask: Task<Void, Never>?
    private var activeEscapePressID: UUID?
    private var isEscapeConfirmationHintVisible = false

    private static let escapeConfirmationHintShownKey = "hasShownEscapeCancelConfirmationHint"

    static func resetEscapeConfirmationHint() {
        UserDefaults.standard.removeObject(forKey: escapeConfirmationHintShownKey)
    }

    init(
        recorderUIManager: RecorderUIManager,
        heldRecordingShortcut: @escaping @Sendable () -> Shortcut? = { nil }
    ) {
        self.recorderUIManager = recorderUIManager
        self.heldRecordingShortcut = heldRecordingShortcut
        self.visibleRecorderMonitor = ShortcutMonitor(owner: "recorder-panel", heldRecordingShortcut: heldRecordingShortcut)
        self.observedSendKey = FinishAndSendSettings.selectedKey
        self.latestPanelVisible = recorderUIManager.isRecorderPanelVisible
        self.latestActiveModeID = ModeManager.shared.currentEffectiveConfiguration?.id
        setupShortcutChangeObserver()
        settingsChangeObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification,
            object: UserDefaults.standard,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            MainActor.assumeIsolated {
                guard self.latestPanelVisible else { return }
                let sendKey = FinishAndSendSettings.selectedKey
                guard sendKey != self.observedSendKey else { return }
                self.observedSendKey = sendKey
                self.refreshVisibleShortcuts(reason: "send-key-changed")
            }
        }
        // Enabling or disabling modes changes which cancellation chords are reserved.
        modeAvailabilityObserver = NotificationCenter.default.addObserver(
            forName: .modeShortcutAvailabilityDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.latestPanelVisible else { return }
                self.refreshVisibleShortcuts(reason: "mode-availability")
            }
        }
        setupVisibilityObserver()
        activeModeCancellable = ModeManager.shared.$activeConfiguration.sink { [weak self] newConfig in
            guard let self else { return }
            self.latestActiveModeID = newConfig?.id ?? ModeManager.shared.currentEffectiveConfiguration?.id
            guard self.latestPanelVisible else { return }
            self.refreshVisibleShortcuts(reason: "active-mode-changed")
        }
        recordingStateCancellable = recorderUIManager.recordingStatePublisher?.sink { [weak self] state in
            guard let self else { return }
            let previousState = self.latestRecordingState
            self.latestRecordingState = state
            guard self.latestPanelVisible else { return }
            // Only refresh when actively-recording eligibility actually transitions.
            guard (previousState == .recording) != (state == .recording) else { return }
            self.refreshVisibleShortcuts(reason: "recording-state.\(state)")
        }
    }

    private func setupShortcutChangeObserver() {
        shortcutChangeObserver = NotificationCenter.default.addObserver(
            forName: ShortcutStore.shortcutDidChange,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let action = notification.object as? ShortcutAction else {
                return
            }

            // Any shortcut can reserve a cancellation chord.
            Task { @MainActor in
                guard let self else { return }
                if action == .cancelRecorder {
                    self.resetEscapeState()
                }
                guard self.latestPanelVisible else { return }
                self.refreshVisibleShortcuts(reason: "store-change.\(action.storageName)")
            }
        }
    }

    private func setupVisibilityObserver() {
        visibilityCancellable = recorderUIManager.$isRecorderPanelVisible.sink { [weak self] isVisible in
            guard let self else { return }
            self.latestPanelVisible = isVisible
            if isVisible {
                self.observedSendKey = FinishAndSendSettings.selectedKey
                self.refreshVisibleShortcuts(reason: "panel-visible")
            } else {
                self.lastAppliedShortcuts = nil
                self.lastAppliedReservedShortcuts = nil
                self.visibleRecorderMonitor.stopAsync(reason: "panel-hidden")
                self.resetEscapeState()
            }
        }
    }

    private var canUseModeShortcuts: Bool {
        !ModeManager.shared.enabledConfigurations.isEmpty
    }

    private func resetEscapeState() {
        firstEscapePressTime = nil
        activeEscapePressID = nil
        escapeTimeoutTask?.cancel()
        escapeTimeoutTask = nil

        if isEscapeConfirmationHintVisible {
            isEscapeConfirmationHintVisible = false
            NotificationManager.shared.dismissNotification()
        }
    }

    private func refreshVisibleShortcuts(reason: String) {
        guard latestPanelVisible else {
            lastAppliedShortcuts = nil
            lastAppliedReservedShortcuts = nil
            visibleRecorderMonitor.stopAsync(reason: "panel-hidden")
            resetEscapeState()
            return
        }

        let isActivelyRecording = latestRecordingState == .recording
        var shortcuts = ShortcutStore.shortcuts(for: [.cancelRecorder])

        if ShortcutStore.shortcut(for: .cancelRecorder) == nil {
            shortcuts[.recorderPanelEscape] = .key(keyCode: UInt16(kVK_Escape), modifierFlags: [])
        }

        if FinishAndSendSettings.selectedKey.isEnabled && isActivelyRecording {
            shortcuts[.recorderPanelReturn] = .key(keyCode: UInt16(kVK_Return), modifierFlags: [])
        }

        let enabledModes = ModeManager.shared.enabledConfigurations
        let activeModeID = latestActiveModeID ?? ModeManager.shared.currentEffectiveConfiguration?.id
        let isHoldingRecordingKey = heldRecordingShortcut() != nil

        if isActivelyRecording {
            // Re-use each enabled mode's assigned key shortcut for mid-recording switching.
            // In toggle mode, leave the currently active mode's own shortcut to ModeShortcutManager so it still stops recording.
            for mode in enabledModes {
                guard let modeShortcut = ShortcutStore.shortcut(for: .mode(mode.id)),
                    modeShortcut.kind == .key
                else {
                    continue
                }
                if !isHoldingRecordingKey && mode.id == activeModeID {
                    continue
                }
                shortcuts[.recorderPanelSwitchMode(mode.id)] = modeShortcut
            }

            if recorderUIManager.canSplitInstructionWhenRecording,
                let splitShortcut = resolvedSplitInstructionShortcut(enabledModes: enabledModes)
            {
                shortcuts[.splitInstruction] = splitShortcut
            }
        }

        if canUseModeShortcuts {
            for (index, keyCode) in Self.digitKeyCodes.enumerated() {
                shortcuts[.recorderPanelMode(index)] = .key(
                    keyCode: keyCode,
                    modifierFlags: [.option]
                )
            }
        }

        // Exact assignments take priority over cancellation with recording modifiers.
        let reservedActions = [ShortcutAction.primaryRecording, .secondaryRecording]
            + ShortcutAction.globalUtilityActions
            + enabledModes.map { ShortcutAction.mode($0.id) }
        let reservedShortcuts = Array(ShortcutStore.shortcuts(for: reservedActions).values)
            + shortcuts.filter { $0.key != .cancelRecorder && $0.key != .recorderPanelEscape }.map(\.value)

        if lastAppliedShortcuts == shortcuts && lastAppliedReservedShortcuts == reservedShortcuts {
            return
        }
        lastAppliedShortcuts = shortcuts
        lastAppliedReservedShortcuts = reservedShortcuts

        visibleRecorderMonitor.startAsync(
            shortcuts: shortcuts,
            reservedShortcuts: reservedShortcuts,
            onShortcutDown: { [weak self] action, _ in
                await self?.handleRecorderPanelShortcut(action)
            },
            onShortcutUp: { _, _ in },
            reason: reason
        )
    }

    private func resolvedSplitInstructionShortcut(enabledModes: [ModeConfig]) -> Shortcut? {
        if let explicit = ShortcutStore.shortcut(for: .splitInstruction) {
            return explicit
        }
        guard !ShortcutStore.isShortcutCleared(for: .splitInstruction) else {
            return nil
        }
        let fallback = ShortcutAction.defaultSplitInstructionShortcut
        let occupiedByOther =
            enabledModes.compactMap { ShortcutStore.shortcut(for: .mode($0.id)) }
            + Array(ShortcutStore.shortcuts(for: ShortcutAction.legacyKeyboardShortcutActions).values)
        if occupiedByOther.contains(where: { $0.conflicts(with: fallback) }) {
            return nil
        }
        return fallback
    }

    private func handleRecorderPanelShortcut(_ action: ShortcutAction) async {
        guard recorderUIManager.isRecorderPanelVisible else {
            ShortcutDiagnostics.notice("panel action=\(action.storageName) result=ignored reason=panel-hidden")
            return
        }

        switch action {
        case .cancelRecorder:
            guard ShortcutStore.shortcut(for: .cancelRecorder) != nil else {
                ShortcutDiagnostics.notice("panel action=cancelRecorder result=ignored reason=shortcut-cleared")
                return
            }
            ShortcutDiagnostics.notice("panel action=cancelRecorder result=cancel-requested")
            await recorderUIManager.cancelRecording()
        case .recorderPanelEscape:
            await handleEscapeShortcut()
        case .recorderPanelReturn:
            if FinishAndSendSettings.selectedKey.isEnabled {
                ShortcutDiagnostics.notice("panel action=recorderPanelReturn result=finish-and-send-requested")
                await recorderUIManager.finishRecordingAndSend()
            } else {
                ShortcutDiagnostics.notice("panel action=recorderPanelReturn result=ignored reason=send-key-disabled")
            }
        case .splitInstruction:
            ShortcutDiagnostics.notice("panel action=splitInstruction result=toggle-requested")
            await recorderUIManager.toggleInstructionSplit()
        case .recorderPanelSwitchMode(let modeID):
            ShortcutDiagnostics.notice("panel action=recorderPanelSwitchMode_\(modeID.uuidString) result=switch-requested")
            recorderUIManager.switchActiveModeDuringRecording(to: modeID)
        case .recorderPanelMode(let index):
            handleModeSelectionShortcut(index: index)
        default:
            break
        }
    }

    private func handleEscapeShortcut() async {
        guard ShortcutStore.shortcut(for: .cancelRecorder) == nil else {
            ShortcutDiagnostics.notice("panel action=recorderPanelEscape result=ignored reason=custom-cancel-shortcut")
            return
        }

        let now = Date()
        if let firstTime = firstEscapePressTime,
            now.timeIntervalSince(firstTime) <= escapeDoublePressThreshold
        {
            ShortcutDiagnostics.notice("panel action=recorderPanelEscape result=cancel-confirmed")
            resetEscapeState()
            await recorderUIManager.cancelRecording()
            return
        }

        ShortcutDiagnostics.notice("panel action=recorderPanelEscape result=waiting-confirmation")
        let escapePressID = UUID()
        firstEscapePressTime = now
        activeEscapePressID = escapePressID
        showEscapeConfirmationHintIfNeeded()
        escapeTimeoutTask = Task { [weak self] in
            do {
                try await Task.sleep(
                    nanoseconds: UInt64((self?.escapeDoublePressThreshold ?? 1.5) * 1_000_000_000)
                )
            } catch {
                return
            }

            await MainActor.run {
                guard self?.activeEscapePressID == escapePressID else { return }
                self?.firstEscapePressTime = nil
                self?.activeEscapePressID = nil
                self?.escapeTimeoutTask = nil
                self?.isEscapeConfirmationHintVisible = false
            }
        }
    }

    private func showEscapeConfirmationHintIfNeeded() {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: Self.escapeConfirmationHintShownKey) else { return }

        defaults.set(true, forKey: Self.escapeConfirmationHintShownKey)
        isEscapeConfirmationHintVisible = true
        NotificationManager.shared.showNotification(
            title: String(localized: "Press Esc again to cancel"),
            type: .info,
            duration: escapeDoublePressThreshold
        )
    }

    private func handleModeSelectionShortcut(index: Int) {
        guard canUseModeShortcuts else {
            ShortcutDiagnostics.notice("panel action=recorderPanelMode_\(index) result=ignored reason=no-enabled-modes")
            return
        }

        let modeManager = ModeManager.shared
        let availableConfigurations = modeManager.enabledConfigurations

        guard index < availableConfigurations.count else {
            ShortcutDiagnostics.notice("panel action=recorderPanelMode_\(index) result=ignored reason=mode-unavailable")
            return
        }

        let selectedConfig = availableConfigurations[index]
        ShortcutDiagnostics.notice("panel action=recorderPanelMode_\(index) result=mode-selected modeID=\(selectedConfig.id)")
        recorderUIManager.switchActiveModeDuringRecording(to: selectedConfig.id)
    }

    isolated deinit {
        if let shortcutChangeObserver {
            NotificationCenter.default.removeObserver(shortcutChangeObserver)
        }
        if let settingsChangeObserver {
            NotificationCenter.default.removeObserver(settingsChangeObserver)
        }
        if let modeAvailabilityObserver {
            NotificationCenter.default.removeObserver(modeAvailabilityObserver)
        }

        visibilityCancellable?.cancel()
        activeModeCancellable?.cancel()
        recordingStateCancellable?.cancel()
        visibleRecorderMonitor.stop(reason: "deinit")
        resetEscapeState()
    }

    private static let digitKeyCodes: [UInt16] = [
        UInt16(kVK_ANSI_1),
        UInt16(kVK_ANSI_2),
        UInt16(kVK_ANSI_3),
        UInt16(kVK_ANSI_4),
        UInt16(kVK_ANSI_5),
        UInt16(kVK_ANSI_6),
        UInt16(kVK_ANSI_7),
        UInt16(kVK_ANSI_8),
        UInt16(kVK_ANSI_9),
        UInt16(kVK_ANSI_0),
    ]
}
