import CoreAudio
import Foundation
import os

struct RecordingDeviceResolution {
    let deviceID: AudioDeviceID?
    let internalMicrophoneBlockedByClosedLid: Bool
}

struct RecordingInput: Hashable {
    let id: AudioDeviceID
    let uid: String
}

enum RecordingDeviceChangeReason: Equatable {
    case closedLid
    case deviceUnavailable
}

struct RecordingDeviceChangeRequest {
    let id = UUID()
    let target: RecordingInput?
    let rollback: RecordingInput?
    let reason: RecordingDeviceChangeReason
}

struct RecordingDeviceSession {
    private(set) var isActive = false
    private var started = false
    private var originalUID: String?
    private(set) var input: RecordingInput?
    private(set) var pending: RecordingDeviceChangeRequest?
    private(set) var failedInputs = Set<RecordingInput>()
    private var invalidatedTarget = false

    mutating func begin(_ route: RecordingInput) {
        self = RecordingDeviceSession()
        isActive = true
        input = route
    }

    mutating func start(_ route: RecordingInput) {
        isActive = true
        started = true
        input = route
        originalUID = route.uid
    }

    mutating func observe(_ usable: Set<RecordingInput>) {
        failedInputs.formIntersection(usable)
        if let target = pending?.target, !usable.contains(target) { invalidatedTarget = true }
    }

    mutating func allowRetry() { failedInputs.removeAll() }

    mutating func request(
        usable: Set<RecordingInput>, candidate: RecordingInput?, reason: RecordingDeviceChangeReason,
        stalled: Bool = false
    ) -> RecordingDeviceChangeRequest? {
        guard started, pending == nil else { return nil }
        let healthy = input.map(usable.contains) == true && !stalled && !invalidatedTarget
        if healthy {
            guard let candidate, candidate != input, candidate.uid == originalUID else { return nil }
        } else if input == nil && candidate == nil {
            return nil
        }
        if stalled, let input, candidate != input { failedInputs.insert(input) }
        let request = RecordingDeviceChangeRequest(target: candidate, rollback: healthy ? input : nil, reason: reason)
        invalidatedTarget = false
        pending = request
        return request
    }

    @discardableResult
    mutating func finish(_ request: RecordingDeviceChangeRequest, using route: RecordingInput?) -> Bool {
        guard pending?.id == request.id else { return false }
        if let target = request.target, route != target {
            failedInputs.insert(target)
            invalidatedTarget = false
        }
        if let rollback = request.rollback, route == nil { failedInputs.insert(rollback) }
        input = route
        pending = nil
        return true
    }
}

extension AudioDeviceManager {
    func setupRecordingDeviceRouting() {
        clamshellStateMonitor = ClamshellStateMonitor { [weak self] isClosed in
            self?.handleClamshellChange(isClosed: isClosed)
        }
    }

    func beginRecordingSetup(deviceID: AudioDeviceID) {
        recordingDeviceSession.begin(recordingInput(deviceID))
    }

    func recordingDidStart(deviceID: AudioDeviceID) {
        let startingInput = recordingDeviceSession.input
        recordingDeviceSession.start(startingInput.flatMap { $0.id == deviceID ? $0 : nil } ?? recordingInput(deviceID))
        reconcileRecordingInput()
    }

    private func recordingInput(_ id: AudioDeviceID) -> RecordingInput {
        RecordingInput(id: id, uid: availableDevices.first { $0.id == id }?.uid ?? "")
    }

    func recordingDidStop() {
        recordingDeviceSession = RecordingDeviceSession()
    }

    func resolveCurrentRecordingDevice(
        excluding excludedDeviceID: AudioDeviceID? = nil
    ) -> RecordingDeviceResolution {
        resolveCurrentRecordingDevice(excludingIDs: excludedDeviceID.map { [$0] } ?? [])
    }

    private func resolveCurrentRecordingDevice(excludingIDs excluded: Set<AudioDeviceID>) -> RecordingDeviceResolution {
        let preferredCandidates = preferredRecordingDeviceIDs()
        let preferredAvailableDevice = preferredCandidates.first(where: isOperationalInputDevice)
        let internalMicrophoneBlockedByClosedLid = isClamshellClosed
            && preferredAvailableDevice.map(isInternalMicrophone) == true

        // Fast path: pick the first usable preferred device without enumerating fallbacks.
        if let preferredUsable = preferredCandidates.first(where: {
            !excluded.contains($0) && isDeviceUsableForRecording($0)
        }) {
            return RecordingDeviceResolution(
                deviceID: preferredUsable,
                internalMicrophoneBlockedByClosedLid: internalMicrophoneBlockedByClosedLid
            )
        }

        var seen = Set(preferredCandidates)
        let fallbackDeviceID = fallbackRecordingDeviceIDs().first { deviceID in
            guard !excluded.contains(deviceID), seen.insert(deviceID).inserted else { return false }
            return isDeviceUsableForRecording(deviceID)
        }

        return RecordingDeviceResolution(
            deviceID: fallbackDeviceID,
            internalMicrophoneBlockedByClosedLid: internalMicrophoneBlockedByClosedLid
        )
    }

    func getCurrentDevice() -> AudioDeviceID {
        resolveCurrentRecordingDevice().deviceID ?? 0
    }

    func findBestAvailableDevice() -> AudioDeviceID? {
        fallbackRecordingDeviceIDs().first(where: isDeviceUsableForRecording)
    }

    func isDeviceUsableForRecording(_ deviceID: AudioDeviceID) -> Bool {
        isOperationalInputDevice(deviceID)
            && !(isClamshellClosed && isInternalMicrophone(deviceID))
    }

    private func preferredRecordingDeviceIDs() -> [AudioDeviceID] {
        switch inputMode {
        case .systemDefault:
            return getSystemDefaultDevice().map { [$0] } ?? []
        case .custom:
            let savedUID = UserDefaults.standard.selectedAudioDeviceUID ?? ""
            let savedModelUID = UserDefaults.standard.selectedAudioDeviceModelUID
            var candidates = findAvailableDevice(uid: savedUID, modelUID: savedModelUID).map { [$0.id] } ?? []
            if let selectedDeviceID, !candidates.contains(selectedDeviceID) {
                candidates.append(selectedDeviceID)
            }
            return candidates
        case .prioritized:
            return prioritizedDevices.sorted { $0.priority < $1.priority }.compactMap { device in
                findAvailableDevice(uid: device.id, modelUID: device.modelUID)?.id
            }
        }
    }

    private func fallbackRecordingDeviceIDs() -> [AudioDeviceID] {
        var internalMicrophones: [AudioDeviceID] = []
        var otherInputs: [AudioDeviceID] = []
        internalMicrophones.reserveCapacity(availableDevices.count)
        otherInputs.reserveCapacity(availableDevices.count)
        for device in availableDevices {
            if isInternalMicrophone(device.id) {
                internalMicrophones.append(device.id)
            } else {
                otherInputs.append(device.id)
            }
        }
        return isClamshellClosed ? otherInputs + internalMicrophones : internalMicrophones + otherInputs
    }

    func isOperationalInputDevice(_ deviceID: AudioDeviceID) -> Bool {
        availableDevices.contains { $0.id == deviceID }
    }

    private func handleClamshellChange(isClosed: Bool) {
        logger.notice("Clamshell state changed: \(isClosed ? "closed" : "open", privacy: .public)")

        guard isRecordingActive else {
            notifyDeviceChange()
            return
        }
        reconcileRecordingInput(reason: isClosed ? .closedLid : .deviceUnavailable)
    }

    func reconcileRecordingInput(reason: RecordingDeviceChangeReason = .deviceUnavailable, stalled: Bool = false) {
        guard isRecordingActive else { return }
        let usable = Set(availableDevices.compactMap { device in
            isDeviceUsableForRecording(device.id) ? RecordingInput(id: device.id, uid: device.uid) : nil
        })
        recordingDeviceSession.observe(usable)
        guard recordingDeviceSession.pending == nil else { return }
        let excluded = Set(recordingDeviceSession.failedInputs.map(\.id))
        var target: AudioDeviceID?
        if stalled, let id = activeRecordingDeviceID {
            target = resolveCurrentRecordingDevice(excludingIDs: excluded.union([id])).deviceID
        }
        if target == nil { target = resolveCurrentRecordingDevice(excludingIDs: excluded).deviceID }
        if let request = recordingDeviceSession.request(usable: usable, candidate: target.map(recordingInput),
                                                        reason: reason, stalled: stalled) {
            NotificationCenter.default.post(name: .recordingDeviceChangeRequired, object: request)
        }
    }
}
