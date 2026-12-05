import CoreAudio
import Foundation

@MainActor
final class MediaController: ObservableObject {

    static let shared = MediaController()

    // Keep responsibility across rapid recordings, including output-device changes.
    private var mutedDevices: Set<AudioDeviceID> = []
    private var recordingSessionID = UUID()

    @Published var isSystemMuteEnabled: Bool = UserDefaults.standard.bool(forKey: "isSystemMuteEnabled") {
        didSet { UserDefaults.standard.set(isSystemMuteEnabled, forKey: "isSystemMuteEnabled") }
    }

    @Published var audioResumptionDelay: Double = UserDefaults.standard.double(forKey: "audioResumptionDelay") {
        didSet { UserDefaults.standard.set(audioResumptionDelay, forKey: "audioResumptionDelay") }
    }

    private init() {}

    func beginRecordingSession(sessionID: UUID) {
        // Invalidate delayed restoration before the recorder's 220 ms mute delay.
        recordingSessionID = sessionID
    }

    func muteSystemAudio(sessionID: UUID) async -> Bool {
        guard sessionID == recordingSessionID, !Task.isCancelled, isSystemMuteEnabled else { return false }
        let outcome = await Task.detached(priority: .userInitiated) { () -> (AudioDeviceID?, Bool) in
            guard let deviceID = Self.getDefaultOutputDevice(),
                let currentlyMuted = Self.isSystemAudioMuted(deviceID: deviceID)
            else {
                return (nil, false)
            }
            if currentlyMuted {
                return (nil, true)
            }
            let ok = Self.setSystemMuted(true, deviceID: deviceID)
            return (ok ? deviceID : nil, ok)
        }.value

        guard sessionID == recordingSessionID, !Task.isCancelled else {
            if let mutedDeviceID = outcome.0 {
                Task.detached(priority: .userInitiated) {
                    _ = Self.setSystemMuted(false, deviceID: mutedDeviceID)
                }
            }
            return false
        }
        if let mutedDeviceID = outcome.0 {
            mutedDevices.insert(mutedDeviceID)
        }
        return outcome.1
    }

    func unmuteSystemAudio(sessionID: UUID) async {
        guard sessionID == recordingSessionID, !Task.isCancelled, !mutedDevices.isEmpty else { return }
        let delay = audioResumptionDelay
        if delay > 0 {
            do {
                try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            } catch {
                return
            }
        }
        guard sessionID == recordingSessionID, !Task.isCancelled else { return }

        // Restore the devices we actually muted, rather than the current default.
        // Restore ownership even if the preference was disabled during recording.
        let targets = Array(mutedDevices)
        let unmuted = await Task.detached(priority: .userInitiated) {
            targets.filter { Self.setSystemMuted(false, deviceID: $0) }
        }.value
        for deviceID in unmuted {
            mutedDevices.remove(deviceID)
        }
    }

    private nonisolated static func getDefaultOutputDevice() -> AudioDeviceID? {
        var deviceID = AudioDeviceID(0)
        var propertySize = UInt32(MemoryLayout<AudioDeviceID>.size)

        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &propertySize,
            &deviceID
        )

        return status == noErr && deviceID != kAudioObjectUnknown ? deviceID : nil
    }

    private nonisolated static func isSystemAudioMuted(deviceID: AudioDeviceID) -> Bool? {
        var muted: UInt32 = 0
        var propertySize = UInt32(MemoryLayout<UInt32>.size)

        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )

        if !AudioObjectHasProperty(deviceID, &address) {
            address.mElement = 0
            if !AudioObjectHasProperty(deviceID, &address) { return nil }
        }

        let status = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &propertySize, &muted)
        return status == noErr ? muted != 0 : nil
    }

    private nonisolated static func setSystemMuted(_ muted: Bool, deviceID: AudioDeviceID) -> Bool {
        var muteValue: UInt32 = muted ? 1 : 0
        let propertySize = UInt32(MemoryLayout<UInt32>.size)

        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )

        if !AudioObjectHasProperty(deviceID, &address) {
            address.mElement = 0
            if !AudioObjectHasProperty(deviceID, &address) { return false }
        }

        var isSettable: DarwinBoolean = false
        var status = AudioObjectIsPropertySettable(deviceID, &address, &isSettable)
        if status != noErr || !isSettable.boolValue { return false }

        status = AudioObjectSetPropertyData(deviceID, &address, 0, nil, propertySize, &muteValue)
        return status == noErr
    }
}
