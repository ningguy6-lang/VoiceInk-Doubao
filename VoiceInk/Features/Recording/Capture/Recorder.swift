import AVFoundation
import Combine
import CoreAudio
import Foundation
import os

struct AudioCaptureReadinessPolicy: Equatable, Sendable {
    let requireLiveSignal: Bool
    let firstCallbackTimeoutSeconds: TimeInterval
    let renderErrorGraceSeconds: TimeInterval
    let liveSignalTimeoutAfterFirstCallbackSeconds: TimeInterval
    let maxTotalWaitSeconds: TimeInterval
    let callbackStallTimeoutSeconds: TimeInterval

    static func forDevice(isBluetooth: Bool, requireLiveSignal: Bool, isRetry: Bool) -> Self {
        if isBluetooth {
            return Self(
                requireLiveSignal: requireLiveSignal,
                firstCallbackTimeoutSeconds: isRetry ? 1.5 : 1.5,
                renderErrorGraceSeconds: 0.18,
                liveSignalTimeoutAfterFirstCallbackSeconds: 1.5,
                maxTotalWaitSeconds: 2.5,
                callbackStallTimeoutSeconds: 0.7
            )
        }
        return Self(
            requireLiveSignal: false,
            firstCallbackTimeoutSeconds: 0.8,
            renderErrorGraceSeconds: 0.15,
            liveSignalTimeoutAfterFirstCallbackSeconds: 0,
            maxTotalWaitSeconds: 1.0,
            callbackStallTimeoutSeconds: 0.5
        )
    }
}

enum AudioCaptureReadinessDecision: Equatable, Sendable {
    case waiting
    case readyLiveAudio
    case readyAfterSilenceCeiling
    case failedRender(status: OSStatus)
    case formatDrifted
    case timedOutWaitingForCallbacks
    case stalledDuringWarmup
}

struct AudioCaptureReadinessTracker: Sendable {
    let policy: AudioCaptureReadinessPolicy
    let startTime: TimeInterval
    private(set) var firstCallbackTime: TimeInterval?
    private(set) var lastCallbackCount: UInt64 = 0
    private(set) var lastCallbackAdvanceTime: TimeInterval
    private(set) var firstFailureTime: TimeInterval?

    init(policy: AudioCaptureReadinessPolicy, startTime: TimeInterval) {
        self.policy = policy
        self.startTime = startTime
        self.lastCallbackAdvanceTime = startTime
    }

    mutating func evaluate(
        snapshot: CaptureReadinessSnapshot,
        formatDrifted: Bool,
        now: TimeInterval
    ) -> AudioCaptureReadinessDecision {
        let elapsed = max(0, now - startTime)

        if snapshot.capturedCallbacks > lastCallbackCount {
            if firstCallbackTime == nil {
                firstCallbackTime = now
            }
            lastCallbackCount = snapshot.capturedCallbacks
            lastCallbackAdvanceTime = now
        }

        if policy.requireLiveSignal {
            if snapshot.nonZeroSignalCallbacks > 0 {
                return .readyLiveAudio
            }
        } else if snapshot.capturedCallbacks > 0 {
            return .readyLiveAudio
        }

        let hasFailureCondition = formatDrifted || (snapshot.capturedCallbacks == 0 && snapshot.failedRenderCallbacks > 0)
        if hasFailureCondition {
            let failureStart = firstFailureTime ?? now
            firstFailureTime = failureStart
            if now - failureStart >= policy.renderErrorGraceSeconds {
                return formatDrifted ? .formatDrifted : .failedRender(status: snapshot.lastRenderError)
            }
        } else {
            firstFailureTime = nil
        }

        if snapshot.capturedCallbacks == 0 {
            if elapsed >= policy.firstCallbackTimeoutSeconds {
                return .timedOutWaitingForCallbacks
            }
            return .waiting
        }

        if now - lastCallbackAdvanceTime >= policy.callbackStallTimeoutSeconds {
            return formatDrifted ? .formatDrifted : .stalledDuringWarmup
        }

        let sinceFirstCallback = max(0, now - (firstCallbackTime ?? startTime))
        if sinceFirstCallback >= policy.liveSignalTimeoutAfterFirstCallbackSeconds
            || elapsed >= policy.maxTotalWaitSeconds
        {
            return .readyAfterSilenceCeiling
        }

        return .waiting
    }
}

@MainActor
class Recorder: NSObject, ObservableObject {
    @Published private(set) var isConnectingBluetoothDevice = false
    var recorder: CoreAudioRecorder?
    let logger = Logger(subsystem: "com.prakashjoshipax.voiceink", category: "Recorder")
    let deviceManager = AudioDeviceManager.shared
    private var lifecycleCancellable: AnyCancellable?
    var recordingDeviceChangeObserver: NSObjectProtocol?
    private var bluetoothPrewarmObserver: NSObjectProtocol?
    var recordingDeviceNotificationTask: Task<Void, Never>?
    private var didTouchMediaController = false
    private var didTouchPlaybackController = false
    /// Dedicated serial queue for hardware setup.
    let audioSetupQueue = DispatchQueue(label: "com.prakashjoshipax.voiceink.audioSetup", qos: .userInitiated)
    private let recordingAudioActionDelayNanoseconds: UInt64 = 220_000_000
    private let bluetoothReconnectGraceNanoseconds: UInt64 = 200_000_000
    private let captureReadinessPollIntervalNanoseconds: UInt64 = 10_000_000
    private var audioMuteTask: Task<Void, Never>?
    private var mediaPauseTask: Task<Void, Never>?
    private var audioRestorationTask: Task<Void, Never>?
    private var prepareTask: Task<Void, Never>?
    private var bluetoothStandbyExpiryTask: Task<Void, Never>?
    private var playbackSessionID: UUID?
    var activeRecordingUsesBluetooth = false
    var recordingInputMonitor: Task<Void, Never>?
    var inputUnavailableNotified = false
    private let smoothedLevels = OSAllocatedUnfairLock<(average: Float, peak: Float)>(initialState: (0, 0))

    /// Bridges a synchronous `audioSetupQueue.async` kickoff directly into async/await
    /// without paying an extra MainActor hop before hardware capture begins.
    private final class HardwareStartAttempt: @unchecked Sendable {
        private let lock = OSAllocatedUnfairLock<
            (result: Result<RecordingStartOutcome, Error>?, continuation: CheckedContinuation<RecordingStartOutcome, Error>?)
        >(initialState: (nil, nil))

        func complete(_ result: Result<RecordingStartOutcome, Error>) {
            let continuation: CheckedContinuation<RecordingStartOutcome, Error>? = lock.withLock { state in
                if let existing = state.continuation {
                    state.continuation = nil
                    return existing
                }
                state.result = result
                return nil
            }
            continuation?.resume(with: result)
        }

        func wait() async throws -> RecordingStartOutcome {
            try await withCheckedThrowingContinuation { continuation in
                let immediateResult: Result<RecordingStartOutcome, Error>? = lock.withLock { state in
                    if let result = state.result {
                        state.result = nil
                        return result
                    }
                    state.continuation = continuation
                    return nil
                }
                if let immediateResult {
                    continuation.resume(with: immediateResult)
                }
            }
        }
    }

    /// Audio chunk callback for streaming. Can be updated while recording;
    /// changes are forwarded to the live CoreAudioRecorder.
    var onAudioChunk: ((_ data: Data) -> Void)? {
        didSet { recorder?.onAudioChunk = onAudioChunk }
    }

    var recordedDurationSeconds: TimeInterval {
        recorder?.recordedDurationSeconds ?? 0
    }

    enum RecorderError: Error {
        case couldNotStartRecording
        case noUsableMicrophone(internalMicrophoneBlockedByClosedLid: Bool)
        case audioSystemNotRunning
    }

    override init() {
        super.init()
        if UserDefaults.standard.bool(forKey: "isPauseMediaEnabled") {
            _ = PlaybackController.shared
            didTouchPlaybackController = true
        }
        lifecycleCancellable = LifecycleObserver.shared.publisher(
            for: [.audioDeviceChanged, .systemWillSleep, .systemDidWake]
        ).sink { [weak self] event in
            Task { @MainActor in
                guard let self else { return }
                self.bluetoothStandbyExpiryTask?.cancel()
                self.bluetoothStandbyExpiryTask = nil
                self.invalidatePreparedAudioUnit()
                switch event {
                case .audioDeviceChanged:
                    self.scheduleDeferredPrepare(delayNanoseconds: 150_000_000, reason: "device-changed")
                case .systemDidWake:
                    self.scheduleDeferredPrepare(delayNanoseconds: 400_000_000, reason: "system-wake")
                default:
                    break
                }
            }
        }
        setupRecordingDeviceChangeObserver()
        bluetoothPrewarmObserver = NotificationCenter.default.addObserver(
            forName: .bluetoothMicrophonePrewarmModeChanged,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.handleBluetoothPrewarmModeChanged()
            }
        }
        scheduleDeferredPrepare(delayNanoseconds: 350_000_000, reason: "init")
    }

    func startRecording(toOutputFile url: URL) async throws {
        try await beginStartingRecording(toOutputFile: url).value
    }

    /// Dispatches CoreAudio hardware startup synchronously on `audioSetupQueue` before returning,
    /// allowing HUD rendering, mode detection, and streaming session setup to overlap with mic wake-up.
    func beginStartingRecording(toOutputFile url: URL) -> Task<Void, Error> {
        prepareTask?.cancel()
        prepareTask = nil
        bluetoothStandbyExpiryTask?.cancel()
        bluetoothStandbyExpiryTask = nil

        var initialResolution = deviceManager.resolveCurrentRecordingDevice()
        if initialResolution.deviceID == nil {
            deviceManager.refreshAvailableDevicesSynchronously()
            initialResolution = deviceManager.resolveCurrentRecordingDevice()
        }

        let playbackSessionID: UUID
        if UserDefaults.standard.bool(forKey: "isPauseMediaEnabled") || didTouchPlaybackController {
            didTouchPlaybackController = true
            playbackSessionID = PlaybackController.shared.beginRecordingSession()
        } else {
            playbackSessionID = UUID()
        }
        self.playbackSessionID = playbackSessionID

        if UserDefaults.standard.bool(forKey: "isSystemMuteEnabled") || didTouchMediaController {
            didTouchMediaController = true
            MediaController.shared.beginRecordingSession(sessionID: playbackSessionID)
        }
        audioRestorationTask?.cancel()
        audioRestorationTask = nil
        // Pause external media early (releasing Bluetooth A2DP if playing),
        // but defer system mute until after hardware start succeeds so the start chime is never muted.
        if UserDefaults.standard.bool(forKey: "isPauseMediaEnabled") {
            pauseMedia(sessionID: playbackSessionID)
        }

        let coreAudioRecorder = recorder ?? CoreAudioRecorder()
        coreAudioRecorder.onAudioChunk = onAudioChunk
        recorder = coreAudioRecorder

        let immediateDeviceID = initialResolution.deviceID
        let immediateIsBluetooth = immediateDeviceID.map { deviceManager.isBluetoothDevice($0) } ?? false
        let immediateWarmStandby = immediateIsBluetooth && coreAudioRecorder.isStandbyWarm
        isConnectingBluetoothDevice = immediateIsBluetooth && !immediateWarmStandby
        let immediateAttempt: HardwareStartAttempt?
        if let deviceID = immediateDeviceID {
            deviceManager.beginRecordingSetup(deviceID: deviceID)
            let selectedChannels = deviceManager.selectedInputChannels(for: deviceID)
            let attempt = HardwareStartAttempt()
            audioSetupQueue.async {
                do {
                    let outcome = try coreAudioRecorder.startRecording(
                        toOutputFile: url,
                        deviceID: deviceID,
                        selectedInputChannels: selectedChannels,
                        requireLiveSignal: immediateIsBluetooth
                    )
                    attempt.complete(.success(outcome))
                } catch {
                    attempt.complete(.failure(error))
                }
            }
            immediateAttempt = attempt
        } else {
            immediateAttempt = nil
        }

        return Task { @MainActor [self] in
            defer {
                if self.playbackSessionID == playbackSessionID {
                    self.isConnectingBluetoothDevice = false
                }
            }

            var deviceID: AudioDeviceID
            var resolution = initialResolution

            if let immediateDeviceID {
                deviceID = immediateDeviceID
            } else {
                // Bluetooth headsets mid-reconnect on desktops with no built-in mic can briefly report
                // zero CoreAudio input devices; give CoreAudio one short grace retry before failing.
                if !resolution.internalMicrophoneBlockedByClosedLid && deviceManager.availableDevices.isEmpty {
                    try? await Task.sleep(nanoseconds: bluetoothReconnectGraceNanoseconds)
                    guard self.playbackSessionID == playbackSessionID else {
                        throw CancellationError()
                    }
                    deviceManager.refreshAvailableDevicesSynchronously()
                    resolution = deviceManager.resolveCurrentRecordingDevice()
                }

                guard let resolvedDeviceID = resolution.deviceID else {
                    if self.playbackSessionID == playbackSessionID {
                        await stopRecording()
                    }
                    onAudioChunk = nil
                    throw RecorderError.noUsableMicrophone(
                        internalMicrophoneBlockedByClosedLid: resolution.internalMicrophoneBlockedByClosedLid
                    )
                }

                deviceID = resolvedDeviceID
                isConnectingBluetoothDevice = deviceManager.isBluetoothDevice(deviceID)
                deviceManager.beginRecordingSetup(deviceID: deviceID)
            }

            do {
                do {
                    let isBluetooth = deviceManager.isBluetoothDevice(deviceID)
                    let outcome: RecordingStartOutcome
                    if let immediateAttempt {
                        outcome = try await immediateAttempt.wait()
                    } else {
                        isConnectingBluetoothDevice = isBluetooth && !coreAudioRecorder.isStandbyWarm
                        outcome = try await startHardwareRecording(
                            coreAudioRecorder,
                            to: url,
                            deviceID: deviceID,
                            requireLiveSignal: isBluetooth
                        )
                    }
                    if isBluetooth && (!outcome.usedWarmStandby || outcome.requiresLiveSignalGate) {
                        isConnectingBluetoothDevice = true
                    }
                    try await waitForLiveCaptureReadiness(
                        coreAudioRecorder,
                        deviceID: deviceID,
                        isBluetooth: isBluetooth,
                        outcome: outcome,
                        playbackSessionID: playbackSessionID,
                        isRetry: false
                    )
                } catch is CancellationError {
                    throw CancellationError()
                } catch let initialError {
                    guard self.playbackSessionID == playbackSessionID else {
                        throw CancellationError()
                    }

                    let isClosedLidInternalMic = deviceManager.isClamshellClosed
                        && deviceManager.isInternalMicrophone(deviceID)
                    let isAudioSystemStopped = (initialError as? CoreAudioRecorderError)?.status == kAudioHardwareNotRunningError

                    var recovered = false
                    if !isClosedLidInternalMic && !isAudioSystemStopped {
                        // Bluetooth HFP microphones (e.g., earbuds waking from idle or renegotiating SCO sample rate)
                        // can transiently fail StartIO or stall before delivering audio; tear down and rebuild cleanly once.
                        logger.warning(
                            "Primary audio start failed on deviceID=\(deviceID, privacy: .public), retrying once after fresh AUHAL setup: \(initialError, privacy: .public)"
                        )
                        await withCheckedContinuation { continuation in
                            audioSetupQueue.async {
                                coreAudioRecorder.teardown()
                                continuation.resume()
                            }
                        }
                        try? await Task.sleep(nanoseconds: 120_000_000)
                        guard self.playbackSessionID == playbackSessionID else {
                            throw CancellationError()
                        }
                        deviceManager.refreshAvailableDevicesSynchronously()
                        if deviceManager.isDeviceUsableForRecording(deviceID) {
                            let retryIsBluetooth = deviceManager.isBluetoothDevice(deviceID)
                            isConnectingBluetoothDevice = retryIsBluetooth
                            do {
                                let retryOutcome = try await startHardwareRecording(
                                    coreAudioRecorder,
                                    to: url,
                                    deviceID: deviceID,
                                    requireLiveSignal: retryIsBluetooth
                                )
                                try await waitForLiveCaptureReadiness(
                                    coreAudioRecorder,
                                    deviceID: deviceID,
                                    isBluetooth: retryIsBluetooth,
                                    outcome: retryOutcome,
                                    playbackSessionID: playbackSessionID,
                                    isRetry: true
                                )
                                recovered = true
                            } catch is CancellationError {
                                throw CancellationError()
                            } catch {
                                logger.warning(
                                    "Retry audio start failed on deviceID=\(deviceID, privacy: .public): \(error, privacy: .public)"
                                )
                            }
                        }
                    }

                    if !recovered {
                        guard self.playbackSessionID == playbackSessionID else {
                            throw CancellationError()
                        }
                        await withCheckedContinuation { continuation in
                            audioSetupQueue.async {
                                coreAudioRecorder.teardown()
                                continuation.resume()
                            }
                        }
                        guard self.playbackSessionID == playbackSessionID else {
                            throw CancellationError()
                        }
                        deviceManager.refreshAvailableDevicesSynchronously()
                        let retryResolution = deviceManager.resolveCurrentRecordingDevice(excluding: deviceID)
                        guard !isAudioSystemStopped,
                            let fallbackDeviceID = retryResolution.deviceID
                        else {
                            throw initialError
                        }

                        logger.notice(
                            "Falling back from unavailable deviceID=\(deviceID, privacy: .public) to fallbackDeviceID=\(fallbackDeviceID, privacy: .public)"
                        )
                        deviceID = fallbackDeviceID
                        let fallbackIsBluetooth = deviceManager.isBluetoothDevice(fallbackDeviceID)
                        isConnectingBluetoothDevice = fallbackIsBluetooth
                        deviceManager.beginRecordingSetup(deviceID: fallbackDeviceID)
                        let fallbackOutcome = try await startHardwareRecording(
                            coreAudioRecorder,
                            to: url,
                            deviceID: fallbackDeviceID,
                            requireLiveSignal: fallbackIsBluetooth
                        )
                        try await waitForLiveCaptureReadiness(
                            coreAudioRecorder,
                            deviceID: fallbackDeviceID,
                            isBluetooth: fallbackIsBluetooth,
                            outcome: fallbackOutcome,
                            playbackSessionID: playbackSessionID,
                            isRetry: true
                        )
                    }
                }

                guard self.playbackSessionID == playbackSessionID else {
                    throw CancellationError()
                }

                isConnectingBluetoothDevice = false
                activeRecordingUsesBluetooth = deviceManager.isBluetoothDevice(deviceID)
                if UserDefaults.standard.bool(forKey: "isSystemMuteEnabled") {
                    muteSystemAudio(sessionID: playbackSessionID)
                }
                ScreenSleepPreventer.shared.startPreventingSleep()
                deviceManager.recordingDidStart(deviceID: deviceID)
                monitorRecordingInput(coreAudioRecorder)
                showRecordingDeviceNotification(for: deviceID)
                resetAudioMeter()
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                logger.error(
                    "Failed to start recording deviceID=\(deviceID, privacy: .public) file=\(url.lastPathComponent, privacy: .public) error=\(error, privacy: .public)"
                )
                if self.playbackSessionID == playbackSessionID {
                    await stopRecording()
                }
                if (error as? CoreAudioRecorderError)?.status == kAudioHardwareNotRunningError {
                    throw RecorderError.audioSystemNotRunning
                }
                throw RecorderError.couldNotStartRecording
            }
        }
    }

    private func waitForLiveCaptureReadiness(
        _ coreAudioRecorder: CoreAudioRecorder,
        deviceID: AudioDeviceID,
        isBluetooth: Bool,
        outcome: RecordingStartOutcome,
        playbackSessionID: UUID,
        isRetry: Bool
    ) async throws {
        let policy = AudioCaptureReadinessPolicy.forDevice(
            isBluetooth: isBluetooth,
            requireLiveSignal: outcome.requiresLiveSignalGate,
            isRetry: isRetry
        )
        let startTime = ProcessInfo.processInfo.systemUptime
        var tracker = AudioCaptureReadinessTracker(policy: policy, startTime: startTime)

        while true {
            try Task.checkCancellation()
            guard self.playbackSessionID == playbackSessionID else {
                throw CancellationError()
            }

            let snapshot = coreAudioRecorder.captureReadinessSnapshot
            let formatDrifted = coreAudioRecorder.hasNominalSampleRateDrifted(for: deviceID)
            let now = ProcessInfo.processInfo.systemUptime
            let elapsed = max(0, now - startTime)

            switch tracker.evaluate(snapshot: snapshot, formatDrifted: formatDrifted, now: now) {
            case .waiting:
                try await Task.sleep(nanoseconds: captureReadinessPollIntervalNanoseconds)
            case .readyLiveAudio:
                if isBluetooth || elapsed >= 0.05 {
                    logger.notice(
                        "🎙️ Capture live deviceID=\(deviceID, privacy: .public) bluetooth=\(isBluetooth, privacy: .public) warmStandby=\(outcome.usedWarmStandby, privacy: .public) elapsed=\(elapsed, format: .fixed(precision: 3), privacy: .public)s callbacks=\(snapshot.capturedCallbacks, privacy: .public) liveCallbacks=\(snapshot.nonZeroSignalCallbacks, privacy: .public)"
                    )
                }
                return
            case .readyAfterSilenceCeiling:
                coreAudioRecorder.releaseLiveSignalGate()
                logger.notice(
                    "🎙️ Capture callbacks flowing with digital silence on deviceID=\(deviceID, privacy: .public) elapsed=\(elapsed, format: .fixed(precision: 3), privacy: .public)s callbacks=\(snapshot.capturedCallbacks, privacy: .public); releasing warmup gate"
                )
                return
            case .formatDrifted:
                logger.warning(
                    "CoreAudio device sample rate drifted during start on deviceID=\(deviceID, privacy: .public) elapsed=\(elapsed, format: .fixed(precision: 3), privacy: .public)s"
                )
                throw CoreAudioRecorderError.captureFormatChangedDuringStart
            case .failedRender(let status):
                logger.warning(
                    "AudioUnitRender failed during start on deviceID=\(deviceID, privacy: .public) status=\(status, privacy: .public) failures=\(snapshot.failedRenderCallbacks, privacy: .public)"
                )
                throw CoreAudioRecorderError.renderFailedDuringStart(status: status)
            case .timedOutWaitingForCallbacks:
                logger.warning(
                    "Timed out waiting for initial audio callback on deviceID=\(deviceID, privacy: .public) bluetooth=\(isBluetooth, privacy: .public) elapsed=\(elapsed, format: .fixed(precision: 3), privacy: .public)s"
                )
                throw CoreAudioRecorderError.captureStartTimedOut
            case .stalledDuringWarmup:
                logger.warning(
                    "Audio callbacks stalled during warmup on deviceID=\(deviceID, privacy: .public) bluetooth=\(isBluetooth, privacy: .public) callbacks=\(snapshot.capturedCallbacks, privacy: .public) elapsed=\(elapsed, format: .fixed(precision: 3), privacy: .public)s"
                )
                throw CoreAudioRecorderError.captureStartTimedOut
            }
        }
    }

    func stopRecording(allowBluetoothStandby: Bool = false) async {
        recordingDeviceNotificationTask?.cancel()
        recordingDeviceNotificationTask = nil
        bluetoothStandbyExpiryTask?.cancel()
        bluetoothStandbyExpiryTask = nil
        recordingInputMonitor?.cancel()
        recordingInputMonitor = nil
        inputUnavailableNotified = false
        let routeWasSettled = deviceManager.recordingDeviceSession.pending == nil
        deviceManager.recordingDidStop()
        let stoppedSessionID = self.playbackSessionID
        self.playbackSessionID = nil
        isConnectingBluetoothDevice = false
        let usedBluetooth = activeRecordingUsesBluetooth
        activeRecordingUsesBluetooth = false
        audioMuteTask?.cancel()
        audioMuteTask = nil
        mediaPauseTask?.cancel()
        mediaPauseTask = nil

        let prewarmMode = BluetoothMicrophonePrewarmMode.current
        let shouldKeepStandby = allowBluetoothStandby && usedBluetooth && routeWasSettled && prewarmMode != .off

        // Capture current recorder to stop it on the serial hardware queue.
        let currentRecorder = self.recorder

        let keptStandby: Bool = await withCheckedContinuation { continuation in
            audioSetupQueue.async {
                let remainedStandby = currentRecorder?.stopRecording(keepStandby: shouldKeepStandby) ?? false
                continuation.resume(returning: remainedStandby)
            }
        }
        guard self.playbackSessionID == nil else { return }
        onAudioChunk = nil

        resetAudioMeter()

        audioRestorationTask?.cancel()
        let shouldRestoreMute = didTouchMediaController
        let shouldRestorePlayback = didTouchPlaybackController
        if let stoppedSessionID, (shouldRestoreMute || shouldRestorePlayback) {
            audioRestorationTask = Task {
                if shouldRestoreMute {
                    await MediaController.shared.unmuteSystemAudio(sessionID: stoppedSessionID)
                }
                if shouldRestorePlayback {
                    await PlaybackController.shared.resumeMedia(sessionID: stoppedSessionID)
                }
            }
        } else {
            audioRestorationTask = nil
        }
        ScreenSleepPreventer.shared.stopPreventingSleep()

        if keptStandby {
            if prewarmMode == .keepWarmBriefly {
                scheduleBluetoothStandbyExpiry()
            }
        } else if allowBluetoothStandby && usedBluetooth && prewarmMode == .alwaysWarm {
            scheduleDeferredPrepare(delayNanoseconds: 250_000_000, reason: "rearm-bluetooth-standby")
        }
    }

    private func muteSystemAudio(sessionID: UUID) {
        audioMuteTask?.cancel()
        audioMuteTask = Task { [weak self] in
            guard let self else { return }
            try? await Task.sleep(nanoseconds: self.recordingAudioActionDelayNanoseconds)
            guard !Task.isCancelled else { return }
            _ = await MediaController.shared.muteSystemAudio(sessionID: sessionID)
        }
    }

    private func pauseMedia(sessionID: UUID) {
        mediaPauseTask?.cancel()
        mediaPauseTask = Task {
            await PlaybackController.shared.pauseMedia(sessionID: sessionID)
        }
    }

    private func scheduleDeferredPrepare(delayNanoseconds: UInt64, reason: String) {
        prepareTask?.cancel()
        prepareTask = Task { @MainActor [weak self] in
            if delayNanoseconds > 0 {
                try? await Task.sleep(nanoseconds: delayNanoseconds)
            }
            guard !Task.isCancelled, let self, !self.deviceManager.isRecordingActive else { return }
            self.schedulePrepareForCurrentDevice(reason: reason)
        }
    }

    private func schedulePrepareForCurrentDevice(reason: String) {
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
            return
        }

        let deviceID = deviceManager.getCurrentDevice()
        guard deviceID != 0 else {
            if let recorder { audioSetupQueue.async { recorder.invalidatePreparation() } }
            return
        }

        let isBluetooth = deviceManager.isBluetoothDevice(deviceID)
        let prewarmMode = BluetoothMicrophonePrewarmMode.current
        if isBluetooth && prewarmMode != .alwaysWarm {
            // Preserve A2DP music quality while idle unless the user explicitly opted into Always Warm.
            return
        }

        let coreAudioRecorder = recorder ?? CoreAudioRecorder()
        coreAudioRecorder.onAudioChunk = onAudioChunk
        recorder = coreAudioRecorder

        let selectedChannels = deviceManager.selectedInputChannels(for: deviceID)
        audioSetupQueue.async { [logger] in
            do {
                if isBluetooth {
                    try coreAudioRecorder.startStandby(deviceID: deviceID, selectedInputChannels: selectedChannels)
                } else {
                    try coreAudioRecorder.prepare(deviceID: deviceID, selectedInputChannels: selectedChannels)
                }
            } catch {
                logger.warning(
                    "Recorder prepare failed reason=\(reason, privacy: .public) deviceID=\(deviceID, privacy: .public) error=\(error, privacy: .public)"
                )
            }
        }
    }

    private func handleBluetoothPrewarmModeChanged() {
        bluetoothStandbyExpiryTask?.cancel()
        bluetoothStandbyExpiryTask = nil
        prepareTask?.cancel()
        prepareTask = nil

        guard !deviceManager.isRecordingActive else { return }

        switch BluetoothMicrophonePrewarmMode.current {
        case .off:
            stopBluetoothStandby(reason: "setting-disabled")
        case .keepWarmBriefly:
            // If standby is already active (e.g. switched from Always Warm -> 60s hold), arm the expiry timer.
            if let coreAudioRecorder = recorder {
                audioSetupQueue.async { [weak self] in
                    let isWarm = coreAudioRecorder.isStandbyWarm
                    guard isWarm else { return }
                    Task { @MainActor [weak self] in
                        self?.scheduleBluetoothStandbyExpiry()
                    }
                }
            }
        case .alwaysWarm:
            schedulePrepareForCurrentDevice(reason: "bluetooth-prewarm-always")
        }
    }

    private func scheduleBluetoothStandbyExpiry() {
        bluetoothStandbyExpiryTask?.cancel()
        let holdSeconds = BluetoothMicrophonePrewarmMode.briefHoldDurationSeconds
        bluetoothStandbyExpiryTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(holdSeconds))
            guard !Task.isCancelled, let self,
                !self.deviceManager.isRecordingActive,
                BluetoothMicrophonePrewarmMode.current == .keepWarmBriefly
            else {
                return
            }
            self.stopBluetoothStandby(reason: "brief-hold-expired")
        }
    }

    private func stopBluetoothStandby(reason: String) {
        bluetoothStandbyExpiryTask?.cancel()
        bluetoothStandbyExpiryTask = nil
        guard let coreAudioRecorder = recorder else { return }
        audioSetupQueue.async { [logger] in
            guard coreAudioRecorder.isStandbyWarm else { return }
            coreAudioRecorder.stopStandby(teardown: true)
            logger.notice("Released Bluetooth standby warm mode reason=\(reason, privacy: .public)")
        }
    }

    private func invalidatePreparedAudioUnit() {
        guard let coreAudioRecorder = recorder else { return }
        audioSetupQueue.async {
            coreAudioRecorder.invalidatePreparation()
        }
    }

    func audioMeterSnapshot() -> AudioMeter {
        guard let recorder else {
            return AudioMeter(averagePower: 0, peakPower: 0)
        }

        // Sample audio levels (thread-safe read)
        let averagePower = recorder.averagePower
        let peakPower = recorder.peakPower

        // Normalize values
        let minVisibleDb: Float = -60.0
        let maxVisibleDb: Float = 0.0

        let normalizedAverage: Float
        if averagePower < minVisibleDb {
            normalizedAverage = 0.0
        } else if averagePower >= maxVisibleDb {
            normalizedAverage = 1.0
        } else {
            normalizedAverage = (averagePower - minVisibleDb) / (maxVisibleDb - minVisibleDb)
        }

        let normalizedPeak: Float
        if peakPower < minVisibleDb {
            normalizedPeak = 0.0
        } else if peakPower >= maxVisibleDb {
            normalizedPeak = 1.0
        } else {
            normalizedPeak = (peakPower - minVisibleDb) / (maxVisibleDb - minVisibleDb)
        }

        // Apply EMA smoothing with inline unfair lock (zero heap allocation).
        return smoothedLevels.withLock { state in
            state.average = state.average * 0.6 + normalizedAverage * 0.4
            state.peak = state.peak * 0.6 + normalizedPeak * 0.4
            return AudioMeter(
                averagePower: Double(state.average),
                peakPower: Double(state.peak)
            )
        }
    }

    private func resetAudioMeter() {
        smoothedLevels.withLock { state in
            state.average = 0
            state.peak = 0
        }
    }

    // MARK: - Cleanup

    deinit {
        recordingInputMonitor?.cancel()
        prepareTask?.cancel()
        bluetoothStandbyExpiryTask?.cancel()
        recordingDeviceNotificationTask?.cancel()
        audioMuteTask?.cancel()
        mediaPauseTask?.cancel()
        audioRestorationTask?.cancel()
        if let observer = recordingDeviceChangeObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        if let observer = bluetoothPrewarmObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        if let recorder { audioSetupQueue.async { recorder.teardown() } }
    }
}

struct AudioMeter: Equatable {
    let averagePower: Double
    let peakPower: Double
}
