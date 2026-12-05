import AVFoundation
import AppKit
import Foundation
import SwiftData
import SwiftUI
import os

private final class RealtimeAudioChunkGate: @unchecked Sendable {
    private struct State {
        var bufferedChunks: [Data] = []
        var callback: ((Data) -> Void)?
        var isActive = false
        var droppedChunks = 0
    }

    private let maxBufferedChunks = 2_048
    private let state = OSAllocatedUnfairLock(initialState: State())

    func receive(_ data: Data) {
        let callback = state.withLock { state -> ((Data) -> Void)? in
            guard state.isActive else {
                if state.bufferedChunks.count < maxBufferedChunks {
                    state.bufferedChunks.append(data)
                } else {
                    state.droppedChunks += 1
                }
                return nil
            }
            return state.callback
        }
        callback?(data)
    }

    func activate(_ callback: @escaping (Data) -> Void) -> Int {
        let initialState = state.withLock { state -> (chunks: [Data], droppedChunks: Int) in
            state.callback = callback
            state.isActive = false
            let chunks = state.bufferedChunks
            let droppedChunks = state.droppedChunks
            state.bufferedChunks.removeAll()
            state.droppedChunks = 0
            return (chunks, droppedChunks)
        }
        var chunksToSend = initialState.chunks
        var droppedChunks = initialState.droppedChunks

        while true {
            for chunk in chunksToSend {
                callback(chunk)
            }

            let nextState = state.withLock { state -> (chunks: [Data], droppedChunks: Int, finished: Bool) in
                let droppedChunks = state.droppedChunks
                state.droppedChunks = 0
                guard !state.bufferedChunks.isEmpty else {
                    state.isActive = true
                    return ([], droppedChunks, true)
                }
                let chunks = state.bufferedChunks
                state.bufferedChunks.removeAll()
                return (chunks, droppedChunks, false)
            }
            droppedChunks += nextState.droppedChunks

            if nextState.finished {
                return droppedChunks
            }
            chunksToSend = nextState.chunks
        }
    }

    func reset() -> Int {
        state.withLock { state -> Int in
            let droppedChunks = state.droppedChunks
            state.bufferedChunks.removeAll()
            state.callback = nil
            state.isActive = false
            state.droppedChunks = 0
            return droppedChunks
        }
    }
}

@MainActor
class VoiceInkEngine: NSObject, ObservableObject {
    private enum RecordingUseCase {
        case newSession
        case assistantFollowUp

        var isAssistantFollowUp: Bool {
            self == .assistantFollowUp
        }
    }

    @Published var recordingState: RecordingState = .idle {
        didSet {
            guard oldValue != recordingState else { return }
            ShortcutDiagnostics.notice("recording-state old=\(oldValue) new=\(recordingState) visible=\(recorderUIManager?.isRecorderPanelVisible ?? false) startID=\(activeRecordingStartID?.uuidString ?? "none")")
        }
    }
    @Published var shouldCancelRecording = false
    @Published var partialTranscript: String = ""
    @Published var isRecordingInstructionSegment = false
    @Published var liveSwitchBannerText: String? = nil
    var currentSession: TranscriptionSession?
    private var currentSessionTranscriptionConfiguration: TranscriptionRuntimeConfiguration?
    private var instructionSplitTimestamp: TimeInterval?
    private var detachedLeadingSession: TranscriptionSession?
    private var detachedLeadingTranscriptTask: Task<String, Error>?
    private(set) var activeRecordingStartID: UUID?
    private var activePipelineTranscriptionID: UUID?
    private var canceledPipelineTranscriptionIDs = Set<UUID>()
    private var activeRecordingUseCase: RecordingUseCase = .newSession
    private var activePipelineUseCase: RecordingUseCase = .newSession
    private var activeRecordingContextStore: RecordingContextSnapshotStore?
    private var activeRecordingContextTasks: [Task<Void, Never>] = []
    private var voiceInkRefinePreparationTask: Task<Void, Never>?
    private var idleResourceCleanupTask: Task<Void, Never>?

    let recorder = Recorder()
    var recordedFile: URL? = nil
    let recordingsDirectory: URL

    // Injected managers
    let whisperModelManager: WhisperModelManager
    let transcriptionModelManager: TranscriptionModelManager
    weak var recorderUIManager: RecorderPanelPresenting?

    let modelContext: ModelContext
    internal let serviceRegistry: TranscriptionServiceRegistry
    let enhancementService: AIEnhancementService?
    let assistantSession = AssistantSession()
    let assistantChat: AssistantChatService?
    private let pipeline: TranscriptionPipeline

    let logger = Logger(subsystem: "com.prakashjoshipax.voiceink", category: "VoiceInkEngine")

    init(
        modelContext: ModelContext,
        whisperModelManager: WhisperModelManager,
        transcriptionModelManager: TranscriptionModelManager,
        enhancementService: AIEnhancementService? = nil
    ) {
        self.modelContext = modelContext
        self.whisperModelManager = whisperModelManager
        self.transcriptionModelManager = transcriptionModelManager
        self.enhancementService = enhancementService
        if let aiService = enhancementService?.getAIService() {
            self.assistantChat = AssistantChatService(
                modelContext: modelContext,
                aiService: aiService
            )
        } else {
            self.assistantChat = nil
        }

        let appSupportDirectory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("com.prakashjoshipax.VoiceInk")
        self.recordingsDirectory = appSupportDirectory.appendingPathComponent("Recordings")

        self.serviceRegistry = TranscriptionServiceRegistry(
            modelProvider: whisperModelManager,
            modelsDirectory: whisperModelManager.modelsDirectory,
            modelContext: modelContext
        )
        self.pipeline = TranscriptionPipeline(
            modelContext: modelContext,
            serviceRegistry: serviceRegistry,
            enhancementService: enhancementService
        )

        super.init()

        setupNotifications()
        createRecordingsDirectoryIfNeeded()
    }

    private func createRecordingsDirectoryIfNeeded() {
        do {
            try FileManager.default.createDirectory(
                at: recordingsDirectory, withIntermediateDirectories: true, attributes: nil)
        } catch {
            logger.error("❌ Error creating recordings directory: \(error, privacy: .public)")
        }
    }

    // MARK: - Toggle Record

    func toggleRecord(modeId: UUID? = nil, isAssistantFollowUp: Bool = false, sendAfterPaste: Bool = false) async {
        if recordingState == .starting {
            await cancelRecording()
            return
        }

        if recordingState == .recording {
            // Stopping the hardware suspends. Keep all inputs tied to this recording
            // before cancellation or a new recording can replace the shared state.
            let audioURL = recordedFile
            let contextStore = activeRecordingContextStore
            let contextCaptureTasks = activeRecordingContextTasks
            let session = currentSession
            let transcriptionConfiguration = currentSessionTranscriptionConfiguration
                ?? ModeRuntimeResolver.transcriptionConfiguration(transcriptionModelManager: transcriptionModelManager)
            let splitInput = TranscriptionPipeline.InstructionSplitInput(
                splitTimestamp: instructionSplitTimestamp,
                leadingStreamingTask: detachedLeadingTranscriptTask,
                leadingSession: detachedLeadingSession
            )
            let transcription = audioURL.map {
                makeRecordingTranscription(for: $0, text: "", duration: 0, transcriptionStatus: .pending)
            }
            activePipelineUseCase = activeRecordingUseCase
            activeRecordingUseCase = .newSession
            activeRecordingStartID = nil
            partialTranscript = ""
            isRecordingInstructionSegment = false
            liveSwitchBannerText = nil
            instructionSplitTimestamp = nil
            detachedLeadingSession = nil
            detachedLeadingTranscriptTask = nil
            recordingState = .transcribing
            await recorder.stopRecording(allowBluetoothStandby: true)
            let recordedDuration = recorder.recordedDurationSeconds

            guard recordedFile == audioURL else {
                contextStore?.vocabularyPreparation.finish()
                contextCaptureTasks.forEach { $0.cancel() }
                session?.cancel()
                splitInput.cancelLeading()
                if let transcription {
                    await saveCanceledRecording(transcription)
                }
                return
            }

            if let audioURL, let transcription {
                if !shouldCancelRecording {
                    modelContext.insert(transcription)
                    NotificationCenter.default.post(name: .transcriptionCreated, object: transcription)

                    await runPipeline(
                        on: transcription,
                        audioURL: audioURL,
                        recordedDuration: recordedDuration > 0 ? recordedDuration : nil,
                        transcriptionConfiguration: transcriptionConfiguration,
                        session: session,
                        instructionSplit: splitInput,
                        contextStore: contextStore,
                        contextCaptureTasks: contextCaptureTasks,
                        sendAfterPaste: sendAfterPaste
                    )
                } else {
                    splitInput.cancelLeading()
                    await finishActiveRecorderCancellation()
                }
            } else {
                splitInput.cancelLeading()
                cancelCurrentSession()
                if !shouldCancelRecording {
                    logger.error("❌ No recorded file found after stopping recording")
                }
                recordingState = .idle
                await cleanupResources()
            }
        } else {
            idleResourceCleanupTask?.cancel()
            idleResourceCleanupTask = nil
            let canContinueAssistantSession = isAssistantFollowUp && assistantSession.canSendFollowUp
            let recordingUseCase: RecordingUseCase = canContinueAssistantSession ? .assistantFollowUp : .newSession

            activePipelineTranscriptionID = nil
            shouldCancelRecording = false
            partialTranscript = ""
            isRecordingInstructionSegment = false
            liveSwitchBannerText = nil
            instructionSplitTimestamp = nil
            cancelDetachedLeadingSession()
            activeRecordingUseCase = recordingUseCase
            clearActiveRecordingContext()

            if !recordingUseCase.isAssistantFollowUp {
                assistantSession.reset()
            }

            guard ModeManager.shared.hasEnabledConfiguration else {
                await failRecordingPreflight(
                    title: String(localized: "No mode configured"),
                    actionLabel: String(localized: "Manage Modes"),
                    action: ModeSetupNavigator.openModesSettings
                )
                return
            }
            guard recorderUIManager?.isRecorderPanelVisible ?? false else {
                await cancelRecording()
                return
            }

            let startID = UUID()
            let permanentURL = recordingsDirectory.appendingPathComponent("\(UUID().uuidString).wav")
            recordedFile = permanentURL
            activeRecordingStartID = startID
            recordingState = .starting

            let realtimeAudioGate = RealtimeAudioChunkGate()
            recorder.onAudioChunk = realtimeAudioGate.receive

            // Dispatch CoreAudio hardware start immediately on this MainActor turn so mic wake-up
            // (and Bluetooth HFP/SCO handshake) overlaps with HUD layout, mode resolution, and streaming setup.
            let hardwareStartTask = recorder.beginStartingRecording(toOutputFile: permanentURL)

            Task { @MainActor [self] in
                guard self.activeRecordingStartID == startID, !self.shouldCancelRecording else {
                    hardwareStartTask.cancel()
                    return
                }
                guard self.recorderUIManager?.isRecorderPanelVisible ?? false else {
                    hardwareStartTask.cancel()
                    await self.cancelRecording()
                    return
                }
                let activeModeTask = ActiveWindowService.shared.beginApplyingConfiguration(modeId: modeId) {
                    [weak self] in
                    guard let self else { return false }
                    return self.activeRecordingStartID == startID && !self.shouldCancelRecording
                }

                // Speculatively open the realtime streaming session in parallel with AUHAL start
                // whenever no website URL trigger can change the transcription model.
                let canSpeculativelyConnect = modeId != nil || !ModeManager.shared.hasEnabledURLTriggers
                var speculativeSession: TranscriptionSession?
                var speculativeConfig: TranscriptionRuntimeConfiguration?
                var speculativePrepareTask: Task<((Data) -> Void)?, Error>?

                if canSpeculativelyConnect,
                    let quickConfig = ModeRuntimeResolver.transcriptionConfiguration(
                        transcriptionModelManager: self.transcriptionModelManager
                    ),
                    self.serviceRegistry.shouldUseRealtimeTranscription(for: quickConfig)
                {
                    let clipboardText = SelectedTextService.captureClipboardText()
                    self.startRecordingContextCapture(
                        language: quickConfig.language,
                        clipboardText: clipboardText
                    )
                    if let contextStore = self.activeRecordingContextStore {
                        let session = self.serviceRegistry.createSession(
                            for: quickConfig,
                            onPartialTranscript: { [weak self] partial in
                                Task { @MainActor in
                                    guard let self,
                                        self.activeRecordingStartID == startID,
                                        self.recordingState == .recording
                                    else {
                                        return
                                    }
                                    self.partialTranscript = partial
                                }
                            }
                        )
                        speculativeSession = session
                        speculativeConfig = quickConfig
                        self.currentSession = session
                        self.currentSessionTranscriptionConfiguration = quickConfig
                        let initialVocabulary = contextStore.vocabularyPreparation.current
                        speculativePrepareTask = Task { @MainActor in
                            try await session.prepare(
                                configuration: quickConfig,
                                vocabulary: initialVocabulary
                            )
                        }
                    }
                }

                do {
                    try await hardwareStartTask.value

                    guard self.activeRecordingStartID == startID,
                        self.recorderUIManager?.isRecorderPanelVisible ?? false,
                        !self.shouldCancelRecording
                    else {
                        ShortcutDiagnostics.notice("recording-start result=aborted startID=\(startID) currentStart=\(self.activeRecordingStartID == startID) visible=\(self.recorderUIManager?.isRecorderPanelVisible ?? false) cancelled=\(self.shouldCancelRecording)")
                        activeModeTask.cancel()
                        speculativePrepareTask?.cancel()
                        speculativeSession?.cancel()
                        let shouldKeepRecordingFile = self.shouldCancelRecording
                        if self.activeRecordingStartID == startID {
                            await self.recorder.stopRecording()
                            if !shouldKeepRecordingFile {
                                self.recordedFile = nil
                            }
                            self.currentSession = nil
                            self.currentSessionTranscriptionConfiguration = nil
                            self.clearActiveRecordingContext()
                            self.recordingState = .idle
                            self.activeRecordingStartID = nil
                        }
                        return
                    }

                    self.recordingState = .recording
                    SoundManager.shared.playStartSound()

                    // Retire any prior Auto Learn paste session asynchronously so it never blocks streaming connect.
                    if AutoLearnSettings.isEnabled {
                        Task {
                            await AutoLearnService.shared.recordingDidStart()
                        }
                    }

                    await activeModeTask.value

                    guard self.recordingState == .recording,
                        self.activeRecordingStartID == startID,
                        !self.shouldCancelRecording
                    else {
                        speculativePrepareTask?.cancel()
                        speculativeSession?.cancel()
                        return
                    }

                    let transcriptionConfiguration: TranscriptionRuntimeConfiguration
                    if let speculativeConfig {
                        transcriptionConfiguration = speculativeConfig
                    } else {
                        let modelResolution = ModeRuntimeResolver.transcriptionModelResolution(
                            transcriptionModelManager: self.transcriptionModelManager
                        )
                        guard
                            let resolved = ModeRuntimeResolver.transcriptionConfiguration(
                                from: modelResolution
                            )
                        else {
                            let failure = self.recordingModelFailure(for: modelResolution)
                            NotificationManager.shared.showNotification(
                                title: failure.title,
                                type: .error,
                                duration: 7.0,
                                actionButton: (failure.actionLabel, failure.action)
                            )
                            await self.recorder.stopRecording()
                            try? FileManager.default.removeItem(at: permanentURL)
                            self.recordedFile = nil
                            self.recordingState = .idle
                            self.activeRecordingStartID = nil
                            self.clearActiveRecordingContext()
                            await self.cleanupResources()
                            await self.recorderUIManager?.dismissRecorderPanel()
                            return
                        }
                        transcriptionConfiguration = resolved
                    }

                    if self.activeRecordingContextStore == nil {
                        let clipboardText = SelectedTextService.captureClipboardText()
                        self.startRecordingContextCapture(
                            language: transcriptionConfiguration.language,
                            clipboardText: clipboardText
                        )
                    }

                    if let speculativePrepareTask {
                        let realCallback = try await speculativePrepareTask.value
                        guard self.recordingState == .recording,
                            self.activeRecordingStartID == startID,
                            !self.shouldCancelRecording
                        else {
                            speculativeSession?.cancel()
                            return
                        }
                        if let realCallback {
                            let droppedStartupChunks = realtimeAudioGate.activate(realCallback)
                            if droppedStartupChunks > 0 {
                                self.logger.warning(
                                    "Realtime startup audio gate dropped \(droppedStartupChunks, privacy: .public) chunks before streaming became active"
                                )
                            }
                        } else {
                            _ = realtimeAudioGate.reset()
                            self.recorder.onAudioChunk = nil
                        }
                    } else if self.serviceRegistry.shouldUseRealtimeTranscription(for: transcriptionConfiguration),
                        let contextStore = self.activeRecordingContextStore
                    {
                        let session = self.serviceRegistry.createSession(
                            for: transcriptionConfiguration,
                            onPartialTranscript: { [weak self] partial in
                                Task { @MainActor in
                                    guard let self,
                                        self.activeRecordingStartID == startID,
                                        self.recordingState == .recording
                                    else {
                                        return
                                    }
                                    self.partialTranscript = partial
                                }
                            }
                        )
                        self.currentSession = session
                        self.currentSessionTranscriptionConfiguration = transcriptionConfiguration
                        let realCallback = try await session.prepare(
                            configuration: transcriptionConfiguration,
                            vocabulary: contextStore.vocabularyPreparation.current
                        )

                        if let realCallback {
                            let droppedStartupChunks = realtimeAudioGate.activate(realCallback)
                            if droppedStartupChunks > 0 {
                                self.logger.warning(
                                    "Realtime startup audio gate dropped \(droppedStartupChunks, privacy: .public) chunks before streaming became active"
                                )
                            }
                        } else {
                            _ = realtimeAudioGate.reset()
                            self.recorder.onAudioChunk = nil
                        }
                    } else {
                        self.currentSession = nil
                        self.currentSessionTranscriptionConfiguration = nil
                        self.recorder.onAudioChunk = nil
                        _ = realtimeAudioGate.reset()
                    }

                    self.scheduleVoiceInkRefinePreparation(for: startID)

                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        let currentModel = transcriptionConfiguration.model

                        if currentModel.provider == .whisper {
                            if let localWhisperModel = self.whisperModelManager.availableModels.first(where: {
                                $0.name == currentModel.name
                            }),
                                self.whisperModelManager.whisperContext == nil
                            {
                                do {
                                    try await self.whisperModelManager.loadModel(localWhisperModel)
                                } catch {
                                    self.logger.error("❌ Model loading failed: \(error, privacy: .public)")
                                }
                            }
                        } else if let fluidAudioModel = currentModel as? FluidAudioModel {
                            // Unified streaming does not need the offline encoder.
                            if transcriptionConfiguration.isRealtimeEnabled,
                                FluidAudioModelManager.isParakeetUnifiedModel(named: fluidAudioModel.name)
                            {
                                return
                            }
                            try? await self.serviceRegistry.fluidAudioTranscriptionService.loadModel(
                                for: fluidAudioModel)
                        } else if let transcribeCppModel = currentModel as? TranscribeCppModel {
                            try? await self.serviceRegistry.transcribeCppTranscriptionService.loadModel(
                                for: transcribeCppModel)
                        }
                    }
                } catch is CancellationError where self.activeRecordingStartID != startID || self.shouldCancelRecording {
                    activeModeTask.cancel()
                    speculativePrepareTask?.cancel()
                    speculativeSession?.cancel()
                    return
                } catch {
                    activeModeTask.cancel()
                    speculativePrepareTask?.cancel()
                    speculativeSession?.cancel()
                    self.logger.error("Recording failed to start: \(error, privacy: .public)")
                    let audioFailure = self.recordingAudioFailure(for: error)
                    if audioFailure == nil {
                        await self.recorder.stopRecording()
                    }
                    self.cancelCurrentSession()
                    if let recordedFile = self.recordedFile {
                        try? FileManager.default.removeItem(at: recordedFile)
                    }
                    self.recordingState = .idle
                    self.recordedFile = nil
                    self.activeRecordingStartID = nil
                    self.clearActiveRecordingContext()
                    await self.cleanupResources()
                    if let failure = audioFailure {
                        NotificationManager.shared.showNotification(
                            title: failure.title,
                            type: .error,
                            duration: 7.0,
                            actionButton: (failure.actionLabel, failure.action)
                        )
                    } else {
                        NotificationManager.shared.showNotification(
                            title: String(localized: "Recording failed to start"), type: .error)
                    }
                    await self.recorderUIManager?.dismissRecorderPanel()
                }
            }
        }
    }

    @MainActor
    private func recordingModelFailure(
        for resolution: ModeTranscriptionModelResolution
    ) -> (title: String, actionLabel: String, action: () -> Void) {
        switch resolution {
        case .noMode:
            return (
                String(localized: "No mode configured"),
                String(localized: "Manage Modes"),
                ModeSetupNavigator.openModesSettings
            )
        case .noSelection(let mode):
            return (
                String(
                    format: String(localized: "No transcription model is selected for the '%@' mode"),
                    mode.name
                ),
                String(localized: "Manage Modes"),
                ModeSetupNavigator.openModesSettings
            )
        case .modelNotFound(let mode):
            return (
                String(
                    format: String(localized: "The transcription model selected for the '%@' mode is unavailable"),
                    mode.name
                ),
                String(localized: "Manage Modes"),
                ModeSetupNavigator.openModesSettings
            )
        case .unavailable(let mode, let model), .available(let mode, let model):
            return (
                String(
                    format: String(localized: "'%@' is not available for the %@ mode"),
                    model.displayName,
                    mode.name
                ),
                String(localized: "Manage AI Models"),
                ModeSetupNavigator.openModelsSettings
            )
        }
    }

    @MainActor
    private func failRecordingPreflight(
        title: String,
        actionLabel: String,
        action: @escaping () -> Void
    ) async {
        logger.error("❌ Recording preflight failed: \(title, privacy: .public)")
        activeRecordingStartID = nil
        recordedFile = nil
        recordingState = .idle
        NotificationManager.shared.showNotification(
            title: title,
            type: .error,
            duration: 7.0,
            actionButton: (actionLabel, action)
        )
        await recorderUIManager?.dismissRecorderPanel()
    }

    // MARK: - Recording Context

    private func startRecordingContextCapture(language: String, clipboardText: String?) {
        clearActiveRecordingContext()

        let store = RecordingContextSnapshotStore(
            savedVocabulary: CustomVocabularyService.shared.loadSavedVocabulary(from: modelContext)
        )
        store.updateClipboardText(clipboardText)
        activeRecordingContextStore = store
        activeRecordingContextTasks = RecordingContextCaptureService.startCapture(
            into: store,
            language: language
        )
    }

    private func clearActiveRecordingContext() {
        activeRecordingContextStore?.vocabularyPreparation.finish()
        activeRecordingContextTasks.forEach { $0.cancel() }
        activeRecordingContextTasks.removeAll()
        activeRecordingContextStore = nil
    }

    // MARK: - Mid-Recording Mode Switching & Instruction Split

    var canSplitInstructionDuringRecording: Bool {
        recordingState == .recording && !activeRecordingUseCase.isAssistantFollowUp
    }

    var canSplitInstructionWhenRecording: Bool {
        !activeRecordingUseCase.isAssistantFollowUp
    }

    func switchActiveModeDuringRecording(to modeID: UUID) {
        guard let config = ModeManager.shared.getConfiguration(with: modeID), config.isEnabled else {
            return
        }
        if ModeManager.shared.currentEffectiveConfiguration?.id != config.id {
            ModeManager.shared.setActiveConfiguration(config)
        }
        liveSwitchBannerText = "→ \(config.name)"
        logger.notice(
            "Mid-recording mode switched to mode=\(config.id.uuidString, privacy: .public) name=\(config.name, privacy: .private)"
        )
    }

    func toggleInstructionSplit() async {
        guard canSplitInstructionDuringRecording else { return }

        if instructionSplitTimestamp != nil {
            instructionSplitTimestamp = nil
            isRecordingInstructionSegment = false
            logger.notice("Mid-recording instruction split cleared")
            return
        }

        let splitSeconds = recorder.recordedDurationSeconds
        instructionSplitTimestamp = splitSeconds
        isRecordingInstructionSegment = true
        logger.notice(
            "Mid-recording instruction split marked at \(splitSeconds, format: .fixed(precision: 3), privacy: .public)s"
        )

        // For streaming-only models (which cannot re-transcribe WAV slices offline), finalize the
        // leading live stream in the background and start a fresh streaming session for the instruction.
        guard detachedLeadingTranscriptTask == nil,
            let config = currentSessionTranscriptionConfiguration,
            TranscriptionRealtimeSupport.isRequired(for: config.model),
            let existingSession = currentSession,
            let audioURL = recordedFile,
            let startID = activeRecordingStartID
        else {
            return
        }

        let currentVocabulary = activeRecordingContextStore?.vocabularyPreparation.current
            ?? CustomVocabularyService.shared.loadSavedVocabulary(from: modelContext)
        detachedLeadingSession = existingSession
        detachedLeadingTranscriptTask = Task {
            try await existingSession.transcribe(audioURL: audioURL, vocabulary: currentVocabulary)
        }

        let nextGate = RealtimeAudioChunkGate()
        recorder.onAudioChunk = nextGate.receive
        partialTranscript = ""

        let nextSession = serviceRegistry.createSession(
            for: config,
            onPartialTranscript: { [weak self] partial in
                Task { @MainActor in
                    guard let self,
                        self.activeRecordingStartID == startID,
                        self.recordingState == .recording
                    else {
                        return
                    }
                    self.partialTranscript = partial
                }
            }
        )
        currentSession = nextSession

        do {
            if let callback = try await nextSession.prepare(configuration: config, vocabulary: currentVocabulary) {
                _ = nextGate.activate(callback)
            } else {
                _ = nextGate.reset()
                recorder.onAudioChunk = nil
            }
        } catch {
            logger.error("Failed to start trailing streaming session after instruction split: \(error, privacy: .public)")
            _ = nextGate.reset()
            recorder.onAudioChunk = nil
        }
    }

    // MARK: - Pipeline Dispatch

    private func runPipeline(
        on transcription: Transcription,
        audioURL: URL,
        recordedDuration: TimeInterval?,
        transcriptionConfiguration: TranscriptionRuntimeConfiguration?,
        session: TranscriptionSession?,
        instructionSplit: TranscriptionPipeline.InstructionSplitInput,
        contextStore: RecordingContextSnapshotStore?,
        contextCaptureTasks: [Task<Void, Never>],
        sendAfterPaste: Bool
    ) async {
        defer { contextCaptureTasks.forEach { $0.cancel() } }
        guard let transcriptionConfiguration else {
            instructionSplit.cancelLeading()
            contextStore?.vocabularyPreparation.finish()
            transcription.text = String(localized: "Transcription Failed: No model selected")
            transcription.transcriptionStatus = TranscriptionStatus.failed.rawValue
            try? modelContext.save()
            recordingState = .idle
            activePipelineUseCase = .newSession
            return
        }

        let transcriptionID = transcription.id
        activePipelineTranscriptionID = transcriptionID
        let shouldCancel = { [weak self] in
            guard let self else { return false }
            return self.canceledPipelineTranscriptionIDs.contains(transcriptionID)
                || (self.activePipelineTranscriptionID == transcriptionID && self.shouldCancelRecording)
        }

        let vocabularyPreparation = contextStore?.vocabularyPreparation ?? RecordingVocabularyPreparation(
            savedVocabulary: CustomVocabularyService.shared.loadSavedVocabulary(from: modelContext)
        )

        await pipeline.run(
            transcription: transcription,
            audioURL: audioURL,
            recordedDuration: recordedDuration,
            transcriptionConfiguration: transcriptionConfiguration,
            formattingConfiguration: {
                ModeRuntimeResolver.transcriptionFormattingConfiguration()
            },
            session: session,
            instructionSplit: instructionSplit,
            triggerWordModeSelection: { [weak self] text in
                self?.selectTriggerWordModeIfNeeded(for: text)
            },
            enhancementConfiguration: { [weak self] in
                guard let self,
                    let enhancementService = self.enhancementService,
                    let aiService = enhancementService.getAIService()
                else {
                    return nil
                }
                return ModeRuntimeResolver.currentEnhancementConfiguration(
                    enhancementService: enhancementService,
                    aiService: aiService
                )
            },
            instructionEnhancementConfiguration: { [weak self] in
                guard let self,
                    let enhancementService = self.enhancementService,
                    let aiService = enhancementService.getAIService()
                else {
                    return nil
                }
                return ModeRuntimeResolver.instructionEnhancementConfiguration(
                    enhancementService: enhancementService,
                    aiService: aiService
                )
            },
            vocabularyPreparation: vocabularyPreparation,
            recordingContextSnapshot: {
                contextStore?.snapshot
            },
            cancelContextCapture: {
                contextCaptureTasks.forEach { $0.cancel() }
            },
            outputConfiguration: {
                ModeRuntimeResolver.outputConfiguration()
            },
            sendAfterPaste: sendAfterPaste,
            onStateChange: { [weak self] state in
                guard let self, self.activePipelineTranscriptionID == transcriptionID else { return }
                self.recordingState = state
            },
            shouldCancel: shouldCancel,
            onCancel: { [weak self, session] in
                guard let self else { return }
                instructionSplit.cancelLeading()
                self.cancelPipelineSession(transcriptionID: transcriptionID, session: session)
            },
            onDismiss: { [weak self] in
                guard let self, self.activePipelineTranscriptionID == transcriptionID else { return }
                await self.recorderUIManager?.dismissRecorderPanel()
            },
            assistant: TranscriptionPipeline.AssistantHooks(
                isFollowUp: activePipelineUseCase.isAssistantFollowUp,
                sendFollowUp: { [weak self] text, transcription in
                    guard let self, self.activePipelineTranscriptionID == transcriptionID else { return }
                    await self.sendAssistantFollowUp(text, transcription: transcription)
                },
                startResponse: { [weak self] transcript, configuration in
                    guard let self, self.activePipelineTranscriptionID == transcriptionID else { return }
                    self.assistantSession.beginInitialResponse(
                        transcript: transcript,
                        provider: configuration.provider,
                        modelName: configuration.modelName ?? configuration.provider?.defaultModel,
                        modeName: configuration.mode?.name,
                        modeEmoji: configuration.mode?.icon.value,
                        promptName: configuration.prompt?.title
                    )
                },
                showResponse: { [weak self] response, systemPrompt in
                    guard let self, self.activePipelineTranscriptionID == transcriptionID else { return }
                    await self.completeAssistantResponse(response, systemPrompt: systemPrompt)
                },
                failResponse: { [weak self] message in
                    guard let self, self.activePipelineTranscriptionID == transcriptionID else { return }
                    self.assistantSession.fail(message)
                }
            )
        )

        defer {
            canceledPipelineTranscriptionIDs.remove(transcriptionID)
        }

        guard activePipelineTranscriptionID == transcriptionID else { return }
        await finishRecorderSession()
        guard activePipelineTranscriptionID == transcriptionID else { return }

        activePipelineTranscriptionID = nil
        currentSession = nil
        currentSessionTranscriptionConfiguration = nil
        recordedFile = nil
        shouldCancelRecording = false
        activePipelineUseCase = .newSession
        clearActiveRecordingContext()

        if recordingState == .transcribing || recordingState == .enhancing || recordingState == .busy {
            recordingState = .idle
        }
        // Keep loaded local ASR models warm across consecutive dictations, releasing automatically after idle timeout.
        scheduleIdleResourceCleanup()
    }

    private func selectTriggerWordModeIfNeeded(for text: String) -> String? {
        guard let (triggeredMode, processedText) = ModeManager.shared.getConfigurationForTriggerWord(text) else {
            return nil
        }

        ModeManager.shared.setActiveConfiguration(triggeredMode)
        return processedText
    }

    // MARK: - Cancellation

    func cancelRecording() async {
        let shouldFinishSessionImmediately: Bool
        switch recordingState {
        case .starting, .recording:
            requestRecordingCancellation()
            await finishActiveRecorderCancellation()
            shouldFinishSessionImmediately = false
        case .transcribing, .enhancing:
            requestRecordingCancellation()
            partialTranscript = ""
            recordingState = .idle
            shouldFinishSessionImmediately = false
        case .idle, .busy:
            partialTranscript = ""
            shouldCancelRecording = false
            recordingState = .idle
            shouldFinishSessionImmediately = true
        }

        if shouldFinishSessionImmediately {
            await finishRecorderSession()
        }
    }

    func resetRecordingSession() async {
        cancelCurrentSession()
        activeRecordingStartID = nil
        activePipelineTranscriptionID = nil
        canceledPipelineTranscriptionIDs.removeAll()
        shouldCancelRecording = false
        partialTranscript = ""
        isRecordingInstructionSegment = false
        liveSwitchBannerText = nil
        instructionSplitTimestamp = nil
        cancelDetachedLeadingSession()
        assistantSession.reset()
        activeRecordingUseCase = .newSession
        activePipelineUseCase = .newSession
        clearActiveRecordingContext()
        await recorder.stopRecording()
        recordedFile = nil
        recordingState = .idle
        await cleanupResources()
    }

    private func requestRecordingCancellation() {
        shouldCancelRecording = true

        if (recordingState == .transcribing || recordingState == .enhancing),
            let activePipelineTranscriptionID
        {
            canceledPipelineTranscriptionIDs.insert(activePipelineTranscriptionID)
        }

        cancelCurrentSession()
    }

    private func finishActiveRecorderCancellation() async {
        activeRecordingStartID = nil
        clearActiveRecordingContext()
        await recorder.stopRecording()
        await saveCanceledRecording()
        recordedFile = nil
        partialTranscript = ""
        isRecordingInstructionSegment = false
        liveSwitchBannerText = nil
        instructionSplitTimestamp = nil
        cancelDetachedLeadingSession()
        recordingState = .idle
        await cleanupResources()
    }

    private func saveCanceledRecording() async {
        guard let recordedFile else { return }

        let transcription = makeRecordingTranscription(
            for: recordedFile,
            text: Transcription.canceledTranscriptionText,
            duration: 0,
            transcriptionStatus: .canceled
        )
        await saveCanceledRecording(transcription)
    }

    private func saveCanceledRecording(_ transcription: Transcription) async {
        guard let audioFileURL = transcription.audioFileURL,
            let audioURL = URL(string: audioFileURL),
            FileManager.default.fileExists(atPath: audioURL.path)
        else { return }

        let duration = await AudioFileMetadata.duration(for: audioURL)
        transcription.markAsCanceledTranscription(duration: duration)

        modelContext.insert(transcription)

        do {
            try modelContext.save()
            NotificationCenter.default.post(name: .transcriptionCreated, object: transcription)
        } catch {
            logger.error("Failed to save canceled recording: \(error, privacy: .public)")
        }
    }

    private func makeRecordingTranscription(
        for audioURL: URL,
        text: String,
        duration: TimeInterval,
        transcriptionStatus: TranscriptionStatus
    ) -> Transcription {
        let modeMetadata = currentModeMetadata()

        return Transcription(
            text: text,
            duration: duration,
            audioFileURL: audioURL.absoluteString,
            transcriptionModelName: ModeRuntimeResolver.transcriptionConfiguration(
                transcriptionModelManager: transcriptionModelManager
            )?.model.displayName,
            modeName: modeMetadata.name,
            modeEmoji: modeMetadata.emoji,
            transcriptionStatus: transcriptionStatus
        )
    }

    private func currentModeMetadata() -> (name: String?, emoji: String?) {
        guard let mode = ModeManager.shared.currentEffectiveConfiguration,
            mode.isEnabled
        else {
            return (nil, nil)
        }

        return (mode.name, mode.icon.value)
    }

    private func scheduleVoiceInkRefinePreparation(for recordingStartID: UUID) {
        voiceInkRefinePreparationTask?.cancel()

        voiceInkRefinePreparationTask = Task { @MainActor [weak self] in
            guard let self,
                self.recordingState == .recording,
                self.activeRecordingStartID == recordingStartID,
                !self.shouldCancelRecording,
                let enhancementService = self.enhancementService,
                let aiService = enhancementService.getAIService()
            else {
                return
            }

            let initialConfiguration = ModeRuntimeResolver.currentEnhancementConfiguration(
                enhancementService: enhancementService,
                aiService: aiService
            )
            guard initialConfiguration.isEnabled,
                initialConfiguration.provider == .voiceInkRefine
            else {
                return
            }

            // Preserve an already-warm XPC model immediately, while retaining the
            // debounce below before any new model preparation begins.
            await aiService.voiceInkRefineService.keepPreparedModelWarmForRecording()

            do {
                try await Task.sleep(for: .milliseconds(200))
            } catch {
                return
            }

            guard self.recordingState == .recording,
                self.activeRecordingStartID == recordingStartID,
                !self.shouldCancelRecording
            else {
                return
            }

            let configuration = ModeRuntimeResolver.currentEnhancementConfiguration(
                enhancementService: enhancementService,
                aiService: aiService
            )
            guard configuration.isEnabled, configuration.provider == .voiceInkRefine else {
                return
            }

            await aiService.voiceInkRefineService.prepareForRecording()
        }
    }

    // MARK: - Resource Cleanup

    private func cancelPipelineSession(transcriptionID: UUID, session: TranscriptionSession?) {
        session?.cancel()

        guard activePipelineTranscriptionID == transcriptionID else {
            logger.notice("Skipping stale pipeline cleanup")
            return
        }

        currentSession = nil
        currentSessionTranscriptionConfiguration = nil
    }

    private func cancelCurrentSession() {
        currentSession?.cancel()
        currentSession = nil
        currentSessionTranscriptionConfiguration = nil
        isRecordingInstructionSegment = false
        liveSwitchBannerText = nil
        instructionSplitTimestamp = nil
        cancelDetachedLeadingSession()
    }

    private func cancelDetachedLeadingSession() {
        detachedLeadingTranscriptTask?.cancel()
        detachedLeadingTranscriptTask = nil
        detachedLeadingSession?.cancel()
        detachedLeadingSession = nil
    }

    private func finishRecorderSession() async {
        let preparationTask = voiceInkRefinePreparationTask
        voiceInkRefinePreparationTask = nil
        preparationTask?.cancel()
        enhancementService?.clearCapturedContexts()

        await preparationTask?.value
        await enhancementService?
            .getAIService()?
            .voiceInkRefineService
            .unloadPreparedModelIfNeeded()
    }

    private func scheduleIdleResourceCleanup() {
        idleResourceCleanupTask?.cancel()
        idleResourceCleanupTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: .seconds(90))
            } catch {
                return
            }
            guard !Task.isCancelled, let self,
                self.recordingState == .idle,
                self.activeRecordingStartID == nil,
                self.activePipelineTranscriptionID == nil
            else {
                return
            }
            await self.cleanupResources()
        }
    }

    func cleanupResources() async {
        idleResourceCleanupTask?.cancel()
        idleResourceCleanupTask = nil
        logger.notice("cleanupResources: releasing model resources")
        activeRecordingStartID = nil
        activeRecordingUseCase = .newSession
        await finishRecorderSession()
        await whisperModelManager.cleanupResources()
        await serviceRegistry.cleanup()
        logger.notice("cleanupResources: completed")
    }

    // MARK: - Notification Handling

    func setupNotifications() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handlePromptChange),
            name: .promptDidChange,
            object: nil
        )
    }

    @objc func handlePromptChange() {
        Task {
            let currentPrompt =
                UserDefaults.standard.string(forKey: "TranscriptionPrompt")
                ?? whisperModelManager.whisperPrompt.transcriptionPrompt
            if let context = whisperModelManager.whisperContext {
                await context.setPrompt(currentPrompt)
            }
        }
    }
}

enum AudioFileMetadata {
    static func duration(for url: URL) async -> TimeInterval {
        if let fastSeconds = AudioFileSlicer.fastWAVDurationSeconds(at: url), fastSeconds.isFinite, fastSeconds > 0 {
            return fastSeconds
        }
        let asset = AVURLAsset(url: url)
        guard let duration = try? await asset.load(.duration) else { return 0 }
        let seconds = CMTimeGetSeconds(duration)
        return seconds.isFinite ? seconds : 0
    }
}
