import AppKit
import Foundation
import os

@MainActor
class RecordingShortcutManager: ObservableObject {
    @Published var primaryRecordingShortcut: ShortcutSelection {
        didSet {
            UserDefaults.standard.set(primaryRecordingShortcut.rawValue, forKey: "primaryRecordingShortcut")
            refreshShortcutMonitoring(reason: "primary-selection")
        }
    }
    @Published var secondaryRecordingShortcut: ShortcutSelection {
        didSet {
            if secondaryRecordingShortcut == .none {
                ShortcutStore.setShortcut(nil, for: .secondaryRecording)
            }
            UserDefaults.standard.set(secondaryRecordingShortcut.rawValue, forKey: "secondaryRecordingShortcut")
            refreshShortcutMonitoring(reason: "secondary-selection")
        }
    }
    @Published var primaryRecordingShortcutMode: Mode {
        didSet {
            UserDefaults.standard.set(primaryRecordingShortcutMode.rawValue, forKey: "primaryRecordingShortcutMode")
            ShortcutDiagnostics.notice("configuration action=primaryRecording mode=\(primaryRecordingShortcutMode.rawValue)")
            primaryRecordingShortcutModeSource.primaryMode = primaryRecordingShortcutMode
            shortcutModeHandler.resetShortcutState(for: .primaryRecording)
            shortcutMonitor.resetShortcutStates(for: [.primaryRecording])
            modeShortcutManager.recordingModeDidChange()
            refreshShortcutMonitor(reason: "gesture-changed")
        }
    }
    @Published var secondaryRecordingShortcutMode: Mode {
        didSet {
            UserDefaults.standard.set(secondaryRecordingShortcutMode.rawValue, forKey: "secondaryRecordingShortcutMode")
            ShortcutDiagnostics.notice("configuration action=secondaryRecording mode=\(secondaryRecordingShortcutMode.rawValue)")
            shortcutModeHandler.resetShortcutState(for: .secondaryRecording)
            shortcutMonitor.resetShortcutStates(for: [.secondaryRecording])
            refreshShortcutMonitor(reason: "gesture-changed")
        }
    }
    private var engine: VoiceInkEngine
    private var recorderUIManager: RecorderUIManager
    private var recorderPanelShortcutManager: RecorderPanelShortcutManager
    private let modeShortcutManager: ModeShortcutManager
    private let shortcutMonitor: ShortcutMonitor
    private var lifecycleObservers: [NSObjectProtocol] = []
    private var shortcutChangeObserver: NSObjectProtocol?
    private let shortcutModeHandler: RecordingShortcutModeHandler
    private let primaryRecordingShortcutModeSource: RecordingShortcutModeSource

    enum Mode: String, CaseIterable, Codable {
        case toggle = "toggle"
        case pushToTalk = "pushToTalk"
        case hybrid = "hybrid"
        case doubleTap = "doubleTap"

        var displayName: String {
            switch self {
            case .toggle: return String(localized: "Toggle")
            case .pushToTalk: return String(localized: "Push to Talk")
            case .hybrid: return String(localized: "Hybrid")
            case .doubleTap: return String(localized: "Double Tap")
            }
        }
    }

    enum ShortcutSelection: String, CaseIterable {
        case none = "none"
        case custom = "custom"

        var displayName: String {
            switch self {
            case .none: return String(localized: "None")
            case .custom: return String(localized: "Custom")
            }
        }
    }

    private static func canHandleShortcutAction(for recordingState: RecordingState) -> Bool {
        recordingState != .transcribing && recordingState != .enhancing && recordingState != .busy
    }

    init(engine: VoiceInkEngine, recorderUIManager: RecorderUIManager) {
        ShortcutMigration.migrateLegacyShortcutsIfNeeded()

        self.primaryRecordingShortcut = ShortcutMigration.migrateShortcutSelection(
            action: .primaryRecording,
            allowsNone: false
        )
        self.secondaryRecordingShortcut = ShortcutMigration.migrateShortcutSelection(
            action: .secondaryRecording,
            allowsNone: true
        )

        let primaryRecordingShortcutMode = ShortcutMigration.migrateShortcutMode(
            for: .primaryRecording
        )
        self.primaryRecordingShortcutMode = primaryRecordingShortcutMode
        self.secondaryRecordingShortcutMode = ShortcutMigration.migrateShortcutMode(
            for: .secondaryRecording
        )

        let shortcutModeHandler = RecordingShortcutModeHandler(
            canHandleShortcutAction: {
                Self.canHandleShortcutAction(for: engine.recordingState)
            },
            isRecorderVisible: {
                recorderUIManager.isRecorderPanelVisible
            },
            recordingState: {
                engine.recordingState
            },
            recordingStartID: { engine.activeRecordingStartID },
            isShortcutHeld: { action in
                ShortcutStore.shortcut(for: action)?.isCurrentlyPressed == true
            },
            finishHeldRecording: {
                recorderUIManager.finishHeldShortcutRecording()
            },
            toggleRecorderPanel: { modeId in
                await recorderUIManager.toggleRecorderPanel(modeId: modeId)
            },
            cancelRecording: {
                await recorderUIManager.cancelRecording()
            }
        )

        let primaryRecordingShortcutModeSource = RecordingShortcutModeSource(
            primaryMode: primaryRecordingShortcutMode
        )

        self.engine = engine
        self.recorderUIManager = recorderUIManager
        self.recorderPanelShortcutManager = RecorderPanelShortcutManager(
            recorderUIManager: recorderUIManager,
            heldRecordingShortcut: { shortcutModeHandler.heldRecordingShortcut }
        )
        self.shortcutMonitor = ShortcutMonitor(owner: "recording", recorderPanel: recorderPanelShortcutManager.visibleRecorderMonitor)
        self.shortcutModeHandler = shortcutModeHandler
        self.primaryRecordingShortcutModeSource = primaryRecordingShortcutModeSource
        self.modeShortcutManager = ModeShortcutManager(
            recorderPanel: recorderPanelShortcutManager.visibleRecorderMonitor,
            modeProvider: {
                primaryRecordingShortcutModeSource.primaryMode
            },
            shortcutModeHandler: shortcutModeHandler
        )

        shortcutChangeObserver = NotificationCenter.default.addObserver(
            forName: ShortcutStore.shortcutDidChange,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let action = (notification.object as? ShortcutAction)?.storageName ?? "unknown"
            Task { @MainActor in
                self?.refreshShortcutMonitoring(reason: "store-change.\(action)")
            }
        }

        setupLifecycleDiagnostics()
        ShortcutDiagnostics.logSessionStart()
        ShortcutDiagnostics.setRecordingContext { [weak self] in
            guard let self else { return "unavailable" }
            return "state=\(self.engine.recordingState) visible=\(self.recorderUIManager.isRecorderPanelVisible) primarySelection=\(self.primaryRecordingShortcut.rawValue) primaryMode=\(self.primaryRecordingShortcutMode.rawValue) secondarySelection=\(self.secondaryRecordingShortcut.rawValue) secondaryMode=\(self.secondaryRecordingShortcutMode.rawValue) \(self.shortcutModeHandler.diagnosticSummary)"
        }
        ShortcutDiagnostics.notice("configuration primarySelection=\(self.primaryRecordingShortcut.rawValue) primaryMode=\(self.primaryRecordingShortcutMode.rawValue) secondarySelection=\(self.secondaryRecordingShortcut.rawValue) secondaryMode=\(self.secondaryRecordingShortcutMode.rawValue)")
        ShortcutDiagnostics.observeEnvironment(reason: "startup", force: true)

        Task { @MainActor in
            self.refreshShortcutMonitoring(reason: "startup")
        }
    }

    private func refreshShortcutMonitoring(reason: String) {
        refreshShortcutMonitor(reason: reason)
    }

    private func refreshShortcutMonitor(reason: String) {
        let primaryShortcut = primaryRecordingShortcut == .custom ? ShortcutStore.shortcut(for: .primaryRecording) : nil
        let secondaryShortcut =
            secondaryRecordingShortcut == .custom ? ShortcutStore.shortcut(for: .secondaryRecording) : nil
        var shortcuts = ShortcutStore.shortcuts(for: ShortcutAction.globalUtilityActions)
        var recordingModes = [ShortcutAction: Mode]()

        if let primaryShortcut {
            shortcuts[.primaryRecording] = primaryShortcut
            recordingModes[.primaryRecording] = primaryRecordingShortcutMode
        }

        if let secondaryShortcut {
            shortcuts[.secondaryRecording] = secondaryShortcut
            recordingModes[.secondaryRecording] = secondaryRecordingShortcutMode
        }

        shortcutMonitor.start(
            shortcuts: shortcuts,
            recordingModes: recordingModes,
            onShortcutDown: { [weak self] action, eventTime in
                guard let self else { return }
                guard let mode = self.recordingMode(for: action) else { return }
                await self.shortcutModeHandler.handleShortcutDown(
                    action: action,
                    eventTime: eventTime,
                    mode: mode
                )
            },
            onShortcutUp: { [weak self] action, eventTime in
                guard let self else { return }
                if let mode = self.recordingMode(for: action) {
                    await self.shortcutModeHandler.handleShortcutUp(
                        action: action,
                        eventTime: eventTime,
                        mode: mode
                    )
                } else {
                    await self.handleGlobalShortcut(action)
                }
            },
            onShortcutInterrupted: { [weak self] action, pressedAt in
                guard let self, self.recordingMode(for: action) != nil else { return }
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

    private func recordingMode(for action: ShortcutAction) -> Mode? {
        switch action {
        case .primaryRecording:
            return primaryRecordingShortcutMode
        case .secondaryRecording:
            return secondaryRecordingShortcutMode
        default:
            return nil
        }
    }

    private func handleGlobalShortcut(_ action: ShortcutAction) async {
        ShortcutDiagnostics.notice("utility action=\(action.storageName) result=requested")
        switch action {
        case .pasteLastTranscription:
            LastTranscriptionService.pasteLastTranscription(from: engine.modelContext)
        case .pasteLastEnhancement:
            LastTranscriptionService.pasteLastEnhancement(from: engine.modelContext)
        case .retryLastTranscription:
            LastTranscriptionService.retryLastTranscription(
                from: engine.modelContext,
                transcriptionModelManager: engine.transcriptionModelManager,
                serviceRegistry: engine.serviceRegistry,
                enhancementService: engine.enhancementService
            )
        case .openQuickHistory:
            QuickHistoryController.shared.show(modelContext: engine.modelContext, engine: engine)
        case .quickAddToDictionary:
            DictionaryQuickAddManager.shared.toggle(modelContainer: engine.modelContext.container)
        default:
            break
        }
    }

    private func removeAllMonitoring(reason: String) {
        shortcutMonitor.stop(reason: reason)
    }

    struct RecordingKey {
        let shortcut: Shortcut
        let gesture: Mode
        let isDedicated: Bool
    }

    /// The home card and sidebar should offer a usable key even if there is no primary binding.
    func recordingKey(for mode: ModeConfig?) -> RecordingKey? {
        if let mode, mode.isEnabled, let key = ShortcutStore.shortcut(for: .mode(mode.id)) {
            let gesture = ShortcutStore.gesture(for: .mode(mode.id))?.mode ?? primaryRecordingShortcutMode
            return .init(shortcut: key, gesture: gesture, isDedicated: true)
        }
        if primaryRecordingShortcut == .custom, let key = ShortcutStore.shortcut(for: .primaryRecording) {
            return .init(shortcut: key, gesture: primaryRecordingShortcutMode, isDedicated: false)
        }
        if secondaryRecordingShortcut == .custom, let key = ShortcutStore.shortcut(for: .secondaryRecording) {
            return .init(shortcut: key, gesture: secondaryRecordingShortcutMode, isDedicated: false)
        }
        return nil
    }

    func updateShortcutStatus() {
        // Called when a shortcut changes
        refreshShortcutMonitoring(reason: "status-update")
    }

    private func setupLifecycleDiagnostics() {
        let center = NSWorkspace.shared.notificationCenter
        for (name, reason) in [
            (NSWorkspace.willSleepNotification, "sleep"),
            (NSWorkspace.didWakeNotification, "wake"),
            (NSWorkspace.sessionDidResignActiveNotification, "session-inactive"),
            (NSWorkspace.sessionDidBecomeActiveNotification, "session-active"),
        ] {
            lifecycleObservers.append(center.addObserver(forName: name, object: nil, queue: .main) { _ in
                Task { @MainActor in
                    ShortcutDiagnostics.observeEnvironment(reason: reason, force: true)
                }
            })
        }
    }

    isolated deinit {
        if let shortcutChangeObserver {
            NotificationCenter.default.removeObserver(shortcutChangeObserver)
        }

        for observer in lifecycleObservers {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
        removeAllMonitoring(reason: "deinit")
    }
}

@MainActor
private final class RecordingShortcutModeSource {
    var primaryMode: RecordingShortcutManager.Mode

    init(primaryMode: RecordingShortcutManager.Mode) {
        self.primaryMode = primaryMode
    }
}

struct RecordingDoubleTapSettings: Codable, Equatable {
    static let holdKey = "recordingDoubleTapHoldEnabled"
    static let intervalKey = "recordingDoubleTapIntervalTenths"
    static let defaultInterval = 7
    static let intervalRange = 3...15

    let holdEnabled: Bool
    let intervalTenths: Int
    var interval: TimeInterval { Double(intervalTenths) / 10 }

    init(holdEnabled: Bool = true, intervalTenths: Int = Self.defaultInterval) {
        self.holdEnabled = holdEnabled
        self.intervalTenths = Self.intervalRange.contains(intervalTenths) ? intervalTenths : Self.defaultInterval
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(holdEnabled: try values.decode(Bool.self, forKey: .holdEnabled),
                  intervalTenths: try values.decode(Int.self, forKey: .intervalTenths))
    }

    init(defaults: UserDefaults) {
        self.init(holdEnabled: defaults.object(forKey: Self.holdKey) as? Bool ?? true,
                  intervalTenths: defaults.integer(forKey: Self.intervalKey))
    }

    static var current: Self { Self(defaults: .standard) }
}

@MainActor
final class RecordingShortcutModeHandler {
    // Tap callbacks read this snapshot without waiting for the main actor.
    private nonisolated let heldShortcut = OSAllocatedUnfairLock<Shortcut?>(initialState: nil)

    nonisolated var heldRecordingShortcut: Shortcut? { heldShortcut.withLock { $0 } }

    private let canHandleShortcutAction: @MainActor () -> Bool
    private let isRecorderVisible: @MainActor () -> Bool
    private let recordingState: @MainActor () -> RecordingState
    private let recordingStartID: @MainActor () -> UUID?
    private let doubleTapSettings: @MainActor (ShortcutAction) -> RecordingDoubleTapSettings
    private let isShortcutHeld: @MainActor (ShortcutAction) -> Bool
    private let finishHeldRecording: @MainActor () -> Void
    private let toggleRecorderPanel: @MainActor (UUID?) async -> Void
    private let cancelRecording: @MainActor () async -> Void

    private var shortcutPressStartTime: TimeInterval?
    private var isHandsFreeRecording = false
    private var isShortcutPressed = false
    private var activeRecordingShortcutAction: ShortcutAction?
    private var activeRecordingShortcutMode: RecordingShortcutManager.Mode?
    private var heldRecordingID: UUID?
    private var interruptedRecordingActions: [ShortcutAction: TimeInterval] = [:]
    private var activeShortcutCanCancelAccidentalStart = false
    private enum DoubleTapPress {
        case first, secondTap, secondWithHold, stop
    }
    private var doubleTapPress: DoubleTapPress?
    private var stateRevision: UInt64 = 0
    private var pendingDoubleTapReleaseTimes: [ShortcutAction: TimeInterval] = [:]
    private var doubleTapTriggerTimes: [ShortcutAction: (time: TimeInterval, session: UUID?)] = [:]

    private let hybridPressThreshold: TimeInterval = 0.5
    // Changing the gap between taps must not lengthen a tap or delay stopping a take.
    private let maximumTapDuration: TimeInterval = 0.7
    private let extraTapGuard: TimeInterval = 0.7

    init(
        canHandleShortcutAction: @escaping @MainActor () -> Bool,
        isRecorderVisible: @escaping @MainActor () -> Bool,
        recordingState: @escaping @MainActor () -> RecordingState,
        recordingStartID: @escaping @MainActor () -> UUID? = { nil },
        doubleTapSettings: @escaping @MainActor (ShortcutAction) -> RecordingDoubleTapSettings = {
            ShortcutStore.gesture(for: $0)?.doubleTap ?? .current
        },
        isShortcutHeld: @escaping @MainActor (ShortcutAction) -> Bool,
        finishHeldRecording: @escaping @MainActor () -> Void,
        toggleRecorderPanel: @escaping @MainActor (UUID?) async -> Void,
        cancelRecording: @escaping @MainActor () async -> Void
    ) {
        self.canHandleShortcutAction = canHandleShortcutAction
        self.isRecorderVisible = isRecorderVisible
        self.recordingState = recordingState
        self.recordingStartID = recordingStartID
        self.doubleTapSettings = doubleTapSettings
        self.isShortcutHeld = isShortcutHeld
        self.finishHeldRecording = finishHeldRecording
        self.toggleRecorderPanel = toggleRecorderPanel
        self.cancelRecording = cancelRecording
    }

    func reset() {
        heldShortcut.withLock { $0 = nil }
        stateRevision &+= 1
        isShortcutPressed = false
        shortcutPressStartTime = nil
        isHandsFreeRecording = false
        activeRecordingShortcutAction = nil
        activeRecordingShortcutMode = nil
        heldRecordingID = nil
        interruptedRecordingActions.removeAll()
        activeShortcutCanCancelAccidentalStart = false
        doubleTapPress = nil
        clearPendingDoubleTaps()
    }

    func clearPendingDoubleTaps() {
        pendingDoubleTapReleaseTimes.removeAll()
        doubleTapTriggerTimes.removeAll()
    }

    func clearPendingDoubleTap(for action: ShortcutAction) {
        if pendingDoubleTapReleaseTimes.removeValue(forKey: action) != nil {
            logDecision(action, phase: "double-tap", result: "pending-cleared")
        }
    }

    func resetShortcutState(for action: ShortcutAction) {
        resetShortcutStates(for: [action])
    }

    func resetShortcutStates(for actions: Set<ShortcutAction>) {
        resetShortcutStates(for: actions, preservingRecording: false)
    }

    func recoverMissedRelease(for action: ShortcutAction) {
        logDecision(action, phase: "recovery", result: "missed-release")
        // Recover the gesture without stopping the recording.
        resetShortcutStates(for: [action], preservingRecording: true)
    }

    private func resetShortcutStates(for actions: Set<ShortcutAction>, preservingRecording: Bool) {
        for action in actions {
            pendingDoubleTapReleaseTimes.removeValue(forKey: action)
            doubleTapTriggerTimes.removeValue(forKey: action)
            interruptedRecordingActions.removeValue(forKey: action)
        }
        guard let activeRecordingShortcutAction, actions.contains(activeRecordingShortcutAction) else { return }
        heldShortcut.withLock { $0 = nil }
        let wasHoldMode = activeRecordingShortcutMode == .pushToTalk || activeRecordingShortcutMode == .hybrid
        // Finish held recordings when monitoring resets.
        let state = recordingState()
        let shouldFinishHeldRecording = !preservingRecording && isRecorderVisible()
            && wasHoldMode && heldRecordingID == recordingStartID()
            && (state == .starting || state == .recording || (state == .idle && activeShortcutCanCancelAccidentalStart))
        logDecision(activeRecordingShortcutAction, phase: "reset", result: shouldFinishHeldRecording ? "finish-held-recording" : "clear-press", detail: "preservingRecording=\(preservingRecording)")
        stateRevision &+= 1
        isShortcutPressed = false
        shortcutPressStartTime = nil
        self.activeRecordingShortcutAction = nil
        activeRecordingShortcutMode = nil
        heldRecordingID = nil
        activeShortcutCanCancelAccidentalStart = false
        doubleTapPress = nil
        isHandsFreeRecording = isRecorderVisible()
            && (preservingRecording || !wasHoldMode)
        if shouldFinishHeldRecording {
            finishHeldRecording()
        }
    }

    private func lastTrigger(for action: ShortcutAction) -> TimeInterval? {
        guard let trigger = doubleTapTriggerTimes[action], trigger.session == recordingStartID() else { return nil }
        return trigger.time
    }

    private func classifyDoubleTap(_ action: ShortcutAction, pressedAt: TimeInterval) -> DoubleTapPress? {
        let firstRelease = pendingDoubleTapReleaseTimes.removeValue(forKey: action)
        if isRecorderVisible() && recordingState() == .recording { return .stop }
        let settings = doubleTapSettings(action)
        if recordingState() == .starting {
            // A hold can begin before Bluetooth is ready. Only the shortcut that started
            // this take can take it over, and a stray short tap must leave it alone.
            guard isRecorderVisible(), isHandsFreeRecording,
                recordingStartID() != nil, lastTrigger(for: action) != nil else { return nil }
            return .stop
        }
        // Measure the gap between physical presses, excluding both the hold and the chord guard.
        guard let firstRelease, pressedAt >= firstRelease, pressedAt <= firstRelease + settings.interval else {
            return .first
        }
        return settings.holdEnabled ? .secondWithHold : .secondTap
    }

    func handleShortcutDown(
        action: ShortcutAction,
        eventTime: TimeInterval,
        mode: RecordingShortcutManager.Mode,
        modeId: UUID? = nil
    ) async {
        if isShortcutPressed, let activeAction = activeRecordingShortcutAction {
            guard !isShortcutHeld(activeAction) else {
                logDecision(action, phase: "down", result: "ignored-held-shortcut")
                return
            }
            // Let a fresh press take over the active recording.
            resetShortcutStates(for: [activeAction], preservingRecording: true)
        }

        if interruptedRecordingActions.removeValue(forKey: action) == eventTime {
            logDecision(action, phase: "down", result: "ignored-interrupted")
            return
        }

        let tap = mode == .doubleTap ? classifyDoubleTap(action, pressedAt: eventTime) : nil
        if mode == .doubleTap && (!canHandleShortcutAction() || tap == nil) {
            logDecision(action, phase: "down", result: "ignored-engine-state")
            clearPendingDoubleTap(for: action)
            return
        }

        stateRevision &+= 1
        isShortcutPressed = true
        doubleTapPress = tap
        // Only an accepted second press can own a hold. Reuse hybrid release, reset and
        // cancellation semantics, including the guard against a replacement recording.
        let pressMode: RecordingShortcutManager.Mode = doubleTapPress == .secondWithHold ? .hybrid : mode
        let shortcut = pressMode != .doubleTap && canHandleShortcutAction() ? ShortcutStore.shortcut(for: action) : nil
        heldShortcut.withLock { $0 = shortcut }
        activeRecordingShortcutAction = action
        activeRecordingShortcutMode = pressMode
        activeShortcutCanCancelAccidentalStart = pressMode != .doubleTap && canCurrentShortcutPressCancelAccidentalStart
        shortcutPressStartTime = eventTime
        let pressRevision = stateRevision
        defer {
            // The recorder assigns its ID during the toggle. An old physical press must never
            // stop or cancel a different session started while the key was still down.
            if stateRevision == pressRevision && isShortcutPressed {
                heldRecordingID = recordingStartID()
            }
        }

        switch mode {
        case .toggle:
            guard canHandleShortcutAction() else {
                logDecision(action, phase: "down", result: "ignored-engine-state", detail: "mode=toggle")
                return
            }
            logDecision(action, phase: "down", result: "toggle-recorder", detail: "mode=toggle")
            await toggleRecorderPanel(modeId)

        case .hybrid:
            if isHandsFreeRecording {
                isHandsFreeRecording = false
                guard canHandleShortcutAction() else {
                    logDecision(action, phase: "recording", result: "ignored-engine-state")
                    return
                }
                // The hands-free flag can outlive its recording; log what the toggle will actually do.
                let isRunning = recordingState() == .starting || recordingState() == .recording
                logDecision(action, phase: "down", result: isRunning ? "stop-hands-free" : "toggle-recorder", detail: "mode=\(mode.rawValue)")
                await toggleRecorderPanel(modeId)
                return
            }

            if !isRecorderVisible() {
                guard canHandleShortcutAction() else {
                    logDecision(action, phase: "recording", result: "ignored-engine-state")
                    return
                }
                logDecision(action, phase: "down", result: "start-recording", detail: "mode=\(mode.rawValue)")
                await toggleRecorderPanel(modeId)
            } else {
                logDecision(action, phase: "down", result: "wait-for-release", detail: "mode=\(mode.rawValue)")
            }

        case .pushToTalk:
            if !isRecorderVisible() {
                guard canHandleShortcutAction() else {
                    logDecision(action, phase: "recording", result: "ignored-engine-state")
                    return
                }
                logDecision(action, phase: "down", result: "start-recording", detail: "mode=pushToTalk")
                await toggleRecorderPanel(modeId)
            } else {
                logDecision(action, phase: "down", result: "recorder-already-visible", detail: "mode=pushToTalk")
            }

        case .doubleTap:
            if doubleTapPress == .secondWithHold {
                isHandsFreeRecording = false
                logDecision(action, phase: "down", result: "double-tap-triggered", detail: "holdEnabled=true")
                await toggleRecorderPanel(modeId)
            }
        }
    }

    func handleShortcutUp(
        action: ShortcutAction,
        eventTime: TimeInterval,
        mode: RecordingShortcutManager.Mode,
        modeId: UUID? = nil
    ) async {
        guard isShortcutPressed, activeRecordingShortcutAction == action else {
            logDecision(action, phase: "up", result: "ignored-no-matching-press")
            return
        }
        guard let pressedAt = shortcutPressStartTime, eventTime >= pressedAt else { return }
        let pressMode = activeRecordingShortcutMode ?? mode
        let tap = doubleTapPress
        if pressMode != .toggle, heldRecordingID != recordingStartID() {
            resetShortcutStates(for: [action], preservingRecording: true)
            return
        }
        let pressDuration = eventTime - pressedAt
        heldShortcut.withLock { $0 = nil }
        shortcutPressStartTime = nil
        isShortcutPressed = false
        activeRecordingShortcutAction = nil
        activeRecordingShortcutMode = nil
        heldRecordingID = nil
        activeShortcutCanCancelAccidentalStart = false
        doubleTapPress = nil
        let releaseRevision = stateRevision

        switch pressMode {
        case .toggle:
            // Release clears the toggle shortcut's pressed state.
            isHandsFreeRecording = isRecorderVisible() && (recordingState() == .starting || recordingState() == .recording)
            logDecision(action, phase: "up", result: "toggle-release", detail: "mode=toggle")

        case .pushToTalk:
            if isRecorderVisible() {
                guard canHandleShortcutAction() else {
                    logDecision(action, phase: "recording", result: "ignored-engine-state")
                    return
                }
                logDecision(action, phase: "up", result: "stop-recording", detail: "mode=pushToTalk")
                await toggleRecorderPanel(modeId)
            } else {
                logDecision(action, phase: "up", result: "recorder-hidden", detail: "mode=pushToTalk")
            }

        case .hybrid:
            let state = recordingState()
            if eventTime >= pressedAt + hybridPressThreshold && (state == .recording || state == .starting) {
                guard canHandleShortcutAction() else {
                    logDecision(action, phase: "recording", result: "ignored-engine-state")
                    return
                }
                let result = state == .starting ? "cancel-starting" : "stop-recording"
                logDecision(action, phase: "up", result: result, detail: "mode=hybrid duration=\(String(format: "%.3f", pressDuration))")
                await toggleRecorderPanel(modeId)
            } else {
                if tap == .secondWithHold {
                    guard state == .recording || state == .starting else { return }
                    doubleTapTriggerTimes[action] = (eventTime, recordingStartID())
                }
                logDecision(action, phase: "up", result: "hands-free", detail: "mode=hybrid duration=\(String(format: "%.3f", pressDuration))")
                isHandsFreeRecording = true
            }

        case .doubleTap:
            guard canHandleShortcutAction(), recordingState() != .starting || tap == .stop else {
                logDecision(action, phase: "up", result: "ignored-engine-state", detail: "mode=doubleTap")
                clearPendingDoubleTap(for: action)
                break
            }
            if tap == .stop {
                let held = doubleTapSettings(action).holdEnabled && eventTime >= pressedAt + hybridPressThreshold
                guard isRecorderVisible(), recordingState() == .recording || recordingState() == .starting else { break }
                if recordingState() == .starting && !held && eventTime >= pressedAt + hybridPressThreshold { break }
                if !held, let triggeredAt = lastTrigger(for: action),
                    eventTime - triggeredAt >= 0,
                    eventTime - triggeredAt <= extraTapGuard
                {
                    // An extra tap of the starting double tap must not stop the new recording.
                    logDecision(action, phase: "up", result: "ignored-extra-tap", detail: "sinceTrigger=\(String(format: "%.3f", eventTime - triggeredAt))")
                    break
                }
                // The double tap guards starts only; one tap stops a running recording.
                logDecision(action, phase: "up", result: held ? "hold-release-stop" : "single-tap-stop", detail: "mode=doubleTap")
                await toggleRecorderPanel(modeId)
                if stateRevision == releaseRevision {
                    isHandsFreeRecording = isRecorderVisible()
                }
            } else if recordingState() != .idle || eventTime > pressedAt + maximumTapDuration {
                logDecision(action, phase: "up", result: "ignored-tap-duration", detail: "duration=\(String(format: "%.3f", pressDuration))")
            } else if tap == .secondTap {
                // With hold disabled, releasing a held key must not start a hands-free recording.
                guard eventTime < pressedAt + hybridPressThreshold else {
                    logDecision(action, phase: "up", result: "ignored-hold-disabled")
                    break
                }
                logDecision(action, phase: "up", result: "double-tap-triggered", detail: "holdEnabled=false")
                await toggleRecorderPanel(modeId)
                if stateRevision == releaseRevision {
                    doubleTapTriggerTimes[action] = (eventTime, recordingStartID())
                    isHandsFreeRecording = isRecorderVisible()
                }
            } else {
                logDecision(action, phase: "up", result: "waiting-second-tap")
                pendingDoubleTapReleaseTimes[action] = eventTime
            }
        }
    }

    func handleInterruption(action: ShortcutAction, pressedAt: TimeInterval) async {
        guard isShortcutPressed, activeRecordingShortcutAction == action else {
            if canCurrentShortcutPressCancelAccidentalStart {
                interruptedRecordingActions[action] = pressedAt
                logDecision(action, phase: "interrupted", result: "queued-before-press")
            } else {
                logDecision(action, phase: "interrupted", result: "ignored-inactive")
            }
            return
        }

        guard shortcutPressStartTime == pressedAt else { return }

        if activeRecordingShortcutMode == .doubleTap {
            heldShortcut.withLock { $0 = nil }
            logDecision(action, phase: "interrupted", result: "clear-double-tap")
            stateRevision &+= 1
            isShortcutPressed = false
            shortcutPressStartTime = nil
            activeRecordingShortcutAction = nil
            activeRecordingShortcutMode = nil
            activeShortcutCanCancelAccidentalStart = false
            doubleTapPress = nil
            heldRecordingID = nil
            pendingDoubleTapReleaseTimes.removeValue(forKey: action)
            return
        }

        guard activeShortcutCanCancelAccidentalStart, heldRecordingID == recordingStartID(),
            recordingState() == .starting || recordingState() == .recording
        else {
            logDecision(action, phase: "interrupted", result: "ignored-existing-recording")
            resetShortcutStates(for: [action], preservingRecording: true)
            return
        }

        logDecision(action, phase: "interrupted", result: "cancel-accidental-start")
        reset()
        await cancelRecording()
    }

    private func logDecision(_ action: ShortcutAction, phase: String, result: String, detail: String = "") {
        ShortcutDiagnostics.notice("decision action=\(action.storageName) phase=\(phase) result=\(result) state=\(recordingState()) visible=\(isRecorderVisible()) active=\(activeRecordingShortcutAction?.storageName ?? "none") \(detail)")
    }

    var diagnosticSummary: String {
        "pressed=\(isShortcutPressed) handsFree=\(isHandsFreeRecording) active=\(activeRecordingShortcutAction?.storageName ?? "none") pendingDoubleTaps=\(pendingDoubleTapReleaseTimes.keys.map(\.storageName).sorted().joined(separator: ","))"
    }

    private var canCurrentShortcutPressCancelAccidentalStart: Bool {
        !isRecorderVisible() && recordingState() == .idle
    }
}
