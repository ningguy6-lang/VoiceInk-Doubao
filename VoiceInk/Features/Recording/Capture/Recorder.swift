import AVFoundation
import Combine
import CoreAudio
import Foundation
import os

@MainActor
class Recorder: NSObject, ObservableObject {
    var recorder: CoreAudioRecorder?
    let logger = Logger(subsystem: "com.prakashjoshipax.voiceink", category: "Recorder")
    let deviceManager = AudioDeviceManager.shared
    private var lifecycleCancellable: AnyCancellable?
    var recordingDeviceChangeObserver: NSObjectProtocol?
    var recordingDeviceNotificationTask: Task<Void, Never>?
    private var didTouchMediaController = false
    private var didTouchPlaybackController = false
    /// Dedicated serial queue for hardware setup.
    let audioSetupQueue = DispatchQueue(label: "com.prakashjoshipax.voiceink.audioSetup", qos: .userInitiated)
    private let recordingAudioActionDelayNanoseconds: UInt64 = 220_000_000
    private var audioMuteTask: Task<Void, Never>?
    private var mediaPauseTask: Task<Void, Never>?
    private var audioRestorationTask: Task<Void, Never>?
    private var prepareTask: Task<Void, Never>?
    private var playbackSessionID: UUID?
    private let smoothedLevels = OSAllocatedUnfairLock<(average: Float, peak: Float)>(initialState: (0, 0))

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
        scheduleDeferredPrepare(delayNanoseconds: 350_000_000, reason: "init")
    }

    func startRecording(toOutputFile url: URL) async throws {
        prepareTask?.cancel()
        prepareTask = nil

        var resolution = deviceManager.resolveCurrentRecordingDevice()
        if resolution.deviceID == nil {
            deviceManager.refreshAvailableDevicesSynchronously()
            resolution = deviceManager.resolveCurrentRecordingDevice()
        }
        guard var deviceID = resolution.deviceID else {
            onAudioChunk = nil
            throw RecorderError.noUsableMicrophone(
                internalMicrophoneBlockedByClosedLid: resolution.internalMicrophoneBlockedByClosedLid
            )
        }

        deviceManager.beginRecordingSetup(deviceID: deviceID)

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
        if UserDefaults.standard.bool(forKey: "isPauseMediaEnabled") {
            pauseMedia(sessionID: playbackSessionID)
        }
        if UserDefaults.standard.bool(forKey: "isSystemMuteEnabled") {
            muteSystemAudio(sessionID: playbackSessionID)
        }

        let coreAudioRecorder = recorder ?? CoreAudioRecorder()
        coreAudioRecorder.onAudioChunk = onAudioChunk
        recorder = coreAudioRecorder

        do {
            do {
                try await startHardwareRecording(coreAudioRecorder, to: url, deviceID: deviceID)
            } catch let initialError {
                let isClosedLidInternalMic = deviceManager.isClamshellClosed
                    && deviceManager.isInternalMicrophone(deviceID)
                let isAudioSystemStopped = (initialError as? CoreAudioRecorderError)?.status == kAudioHardwareNotRunningError

                var recovered = false
                if !isClosedLidInternalMic && !isAudioSystemStopped {
                    // Bluetooth HFP microphones (e.g., earbuds waking from idle) can transiently fail StartIO once.
                    logger.warning(
                        "Primary audio start failed on deviceID=\(deviceID, privacy: .public), retrying once after fresh AUHAL setup: \(initialError, privacy: .public)"
                    )
                    await withCheckedContinuation { continuation in
                        audioSetupQueue.async {
                            coreAudioRecorder.invalidatePreparation()
                            continuation.resume()
                        }
                    }
                    try? await Task.sleep(nanoseconds: 120_000_000)
                    deviceManager.refreshAvailableDevicesSynchronously()
                    if deviceManager.isDeviceUsableForRecording(deviceID) {
                        if (try? await startHardwareRecording(coreAudioRecorder, to: url, deviceID: deviceID)) != nil {
                            recovered = true
                        }
                    }
                }

                if !recovered {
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
                    deviceManager.beginRecordingSetup(deviceID: fallbackDeviceID)
                    try await startHardwareRecording(coreAudioRecorder, to: url, deviceID: fallbackDeviceID)
                }
            }

            ScreenSleepPreventer.shared.startPreventingSleep()
            deviceManager.recordingDidStart(deviceID: deviceID)
            showRecordingDeviceNotification(for: deviceID)
            resetAudioMeter()
        } catch {
            logger.error(
                "Failed to start recording deviceID=\(deviceID, privacy: .public) file=\(url.lastPathComponent, privacy: .public) error=\(error, privacy: .public)"
            )
            await stopRecording()
            if (error as? CoreAudioRecorderError)?.status == kAudioHardwareNotRunningError {
                throw RecorderError.audioSystemNotRunning
            }
            throw RecorderError.couldNotStartRecording
        }
    }

    func stopRecording() async {
        recordingDeviceNotificationTask?.cancel()
        recordingDeviceNotificationTask = nil
        let playbackSessionID = self.playbackSessionID
        audioMuteTask?.cancel()
        audioMuteTask = nil
        mediaPauseTask?.cancel()
        mediaPauseTask = nil
        // Capture current recorder to stop it on the serial hardware queue.
        let currentRecorder = self.recorder

        await withCheckedContinuation { continuation in
            audioSetupQueue.async {
                currentRecorder?.stopRecording()
                continuation.resume()
            }
        }
        guard self.playbackSessionID == playbackSessionID else { return }
        onAudioChunk = nil

        resetAudioMeter()

        audioRestorationTask?.cancel()
        let shouldRestoreMute = didTouchMediaController
        let shouldRestorePlayback = didTouchPlaybackController
        if let playbackSessionID, (shouldRestoreMute || shouldRestorePlayback) {
            audioRestorationTask = Task {
                if shouldRestoreMute {
                    await MediaController.shared.unmuteSystemAudio(sessionID: playbackSessionID)
                }
                if shouldRestorePlayback {
                    await PlaybackController.shared.resumeMedia(sessionID: playbackSessionID)
                }
            }
        } else {
            audioRestorationTask = nil
        }
        ScreenSleepPreventer.shared.stopPreventingSleep()
        deviceManager.recordingDidStop()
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
            recorder?.teardown()
            return
        }

        // Never pre-open Bluetooth mics while idle; AUHAL initialization triggers A2DP->HFP SCO switch.
        guard !deviceManager.isBluetoothDevice(deviceID) else {
            return
        }

        let coreAudioRecorder = recorder ?? CoreAudioRecorder()
        coreAudioRecorder.onAudioChunk = onAudioChunk
        recorder = coreAudioRecorder

        let selectedChannels = deviceManager.selectedInputChannels(for: deviceID)
        audioSetupQueue.async { [logger] in
            do {
                try coreAudioRecorder.prepare(deviceID: deviceID, selectedInputChannels: selectedChannels)
            } catch {
                logger.warning(
                    "Recorder prepare failed reason=\(reason, privacy: .public) deviceID=\(deviceID, privacy: .public) error=\(error, privacy: .public)"
                )
            }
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
        prepareTask?.cancel()
        recordingDeviceNotificationTask?.cancel()
        audioMuteTask?.cancel()
        mediaPauseTask?.cancel()
        audioRestorationTask?.cancel()
        if let observer = recordingDeviceChangeObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        recorder?.teardown()
    }
}

struct AudioMeter: Equatable {
    let averagePower: Double
    let peakPower: Double
}
