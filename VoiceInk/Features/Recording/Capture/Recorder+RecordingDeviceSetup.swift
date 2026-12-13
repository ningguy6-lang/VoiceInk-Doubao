import CoreAudio
import Foundation
import os

extension Recorder {
    func setupRecordingDeviceChangeObserver() {
        recordingDeviceChangeObserver = NotificationCenter.default.addObserver(
            forName: .recordingDeviceChangeRequired,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            Task {
                await self?.handleRecordingDeviceChange(notification)
            }
        }
    }

    func startHardwareRecording(
        _ recorder: CoreAudioRecorder,
        to url: URL,
        deviceID: AudioDeviceID,
        requireLiveSignal: Bool = false
    ) async throws -> RecordingStartOutcome {
        let selectedChannels = deviceManager.selectedInputChannels(for: deviceID)
        return try await withCheckedThrowingContinuation {
            (continuation: CheckedContinuation<RecordingStartOutcome, Error>) in
            audioSetupQueue.async {
                do {
                    let outcome = try recorder.startRecording(
                        toOutputFile: url,
                        deviceID: deviceID,
                        selectedInputChannels: selectedChannels,
                        requireLiveSignal: requireLiveSignal
                    )
                    continuation.resume(returning: outcome)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    func showRecordingDeviceNotification(
        for deviceID: AudioDeviceID,
        isDeviceSwitch: Bool = false
    ) {
        guard let device = deviceManager.availableDevices.first(where: { $0.id == deviceID }) else {
            return
        }

        // Core Audio object IDs can change on reconnect, or be reused for another input.
        // Compare the stable UID for every route, including closed-lid fallbacks.
        let lastDeviceUID = UserDefaults.standard.string(forKey: "lastUsedMicrophoneDeviceUID")
        guard isDeviceSwitch || device.uid != lastDeviceUID else { return }

        recordingDeviceNotificationTask?.cancel()
        // Let the caller finish recording startup before constructing the notification window.
        recordingDeviceNotificationTask = Task { @MainActor [weak self] in
            guard let self, !Task.isCancelled,
                self.deviceManager.isRecordingActive,
                self.deviceManager.activeRecordingDeviceID == deviceID
            else { return }

            let title = isDeviceSwitch ? String(localized: "Switched to: %@") : String(localized: "Using: %@")
            NotificationManager.shared.showNotification(
                title: String(format: title, device.name),
                type: .info
            )
            UserDefaults.standard.set(device.uid, forKey: "lastUsedMicrophoneDeviceUID")
            self.recordingDeviceNotificationTask = nil
        }
    }

    private func handleRecordingDeviceChange(_ notification: Notification) async {
        guard recordingInputMonitor != nil, let request = notification.object as? RecordingDeviceChangeRequest,
              deviceManager.recordingDeviceSession.pending?.id == request.id, let recorder else { return }
        let channels = request.target.flatMap { deviceManager.selectedInputChannels(for: $0.id) }
        let rollbackChannels = request.rollback.flatMap { deviceManager.selectedInputChannels(for: $0.id) }
        let (route, audioStopped): (RecordingInput?, Bool) = await withCheckedContinuation { continuation in
            audioSetupQueue.async { [logger] in
                do {
                    try recorder.switchDevice(to: request.target?.id, expectedUID: request.target?.uid, selectedInputChannels: channels)
                    continuation.resume(returning: (request.target, false))
                } catch {
                    logger.error("Failed to switch recording input: \(error, privacy: .private)")
                    var stopped = CoreAudioRecorderError.isAudioSystemNotRunning(error)
                    if let rollback = request.rollback {
                        do {
                            try recorder.switchDevice(to: rollback.id, expectedUID: rollback.uid, selectedInputChannels: rollbackChannels)
                            continuation.resume(returning: (rollback, false))
                            return
                        } catch {
                            stopped = stopped || CoreAudioRecorderError.isAudioSystemNotRunning(error)
                            logger.error("Failed to restore recording input: \(error, privacy: .private)")
                        }
                    }
                    continuation.resume(returning: (nil, stopped))
                }
            }
        }
        guard deviceManager.recordingDeviceSession.finish(request, using: route) else { return }
        activeRecordingUsesBluetooth = route.map { deviceManager.isBluetoothDevice($0.id) } ?? false
        // A device can disappear or return while HAL starts. Reconcile against the latest list.
        deviceManager.reconcileRecordingInput()
        if let route {
            inputUnavailableNotified = false
            if route == request.target { showRecordingDeviceNotification(for: route.id, isDeviceSwitch: true) }
        } else if deviceManager.recordingDeviceSession.pending == nil && !inputUnavailableNotified {
            inputUnavailableNotified = true
            showNoFallbackNotification(reason: request.reason, audioStopped: audioStopped)
        }
    }

    func monitorRecordingInput(_ recorder: CoreAudioRecorder) {
        recordingInputMonitor?.cancel()
        recordingInputMonitor = Task { @MainActor [weak self, weak recorder] in
            var previousRoute: RecordingInput?
            var previousProgress: UInt64 = 0
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                guard let self, let recorder, self.deviceManager.isRecordingActive else { return }
                let session = self.deviceManager.recordingDeviceSession
                let progress = recorder.captureProgress
                let stalled = self.activeRecordingUsesBluetooth && session.input == previousRoute
                    && progress == previousProgress
                if session.pending == nil && (session.input == nil || stalled) {
                    // HFP can stop delivering callbacks while its Core Audio object is still listed.
                    self.deviceManager.refreshAvailableDevicesSynchronously()
                    if session.input == nil { self.deviceManager.recordingDeviceSession.allowRetry() }
                    self.deviceManager.reconcileRecordingInput(stalled: stalled)
                }
                previousRoute = session.pending == nil ? session.input : nil
                previousProgress = progress
            }
        }
    }

    private func showNoFallbackNotification(reason: RecordingDeviceChangeReason, audioStopped: Bool) {
        let presentation = audioStopped ? AudioInputFailurePresentation.audioSystemNotRunning()
            : AudioInputFailurePresentation.noUsableMicrophone(
                internalMicrophoneBlockedByClosedLid: reason == .closedLid
            )
        NotificationManager.shared.showNotification(
            title: audioStopped || reason == .closedLid ? presentation.title
                : String(localized: "Recording paused. Capture will resume when a microphone is available."),
            type: .error,
            duration: 7.0,
            actionButton: (presentation.actionLabel, presentation.action)
        )
    }

}
