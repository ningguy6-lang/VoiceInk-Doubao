// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import Combine
import Foundation

/// Only an acknowledged pause belongs to VoiceInk. No continuous track
/// monitoring and no cached track metadata while the recorder is idle.
@MainActor
final class PlaybackController: ObservableObject {
    static let shared = PlaybackController()
    private let defaults: UserDefaults
    private let driver: PlaybackDriver

    private struct OwnedPause {
        let id = UUID()
        let player: PlaybackSnapshot.Player
        let sent: Task<Bool, Never>
    }

    private var ownedPause: OwnedPause?
    private var recordingSessionID = UUID()

    @Published var isPauseMediaEnabled: Bool {
        didSet {
            defaults.set(isPauseMediaEnabled, forKey: "isPauseMediaEnabled")
            if !isPauseMediaEnabled {
                recordingSessionID = UUID()
                ownedPause = nil
            }
        }
    }

    init(defaults: UserDefaults = .standard, driver: PlaybackDriver? = nil) {
        self.defaults = defaults
        self.driver = driver ?? PlaybackDriver(
            current: { await PlaybackProbe.current() },
            pause: { await PlaybackProbe.pause() },
            resume: { PlaybackController.sendMediaPlayPauseKey() },
            delay: { MediaController.shared.audioResumptionDelay },
            running: { player in
                guard let app = NSRunningApplication(processIdentifier: player.pid) else { return false }
                return app.bundleIdentifier == player.bundleID && !app.isTerminated
            }
        )
        isPauseMediaEnabled = defaults.bool(forKey: "isPauseMediaEnabled")
    }

    func beginRecordingSession() -> UUID {
        recordingSessionID = UUID()
        // A rapid restart inherits the previous session's pending restoration.
        return recordingSessionID
    }

    private func active(_ id: UUID) -> Bool {
        !Task.isCancelled && isPauseMediaEnabled && recordingSessionID == id
    }

    func pauseMedia(sessionID: UUID) async {
        guard active(sessionID) else { return }
        if let previous = ownedPause {
            _ = await previous.sent.value
            guard active(sessionID) else { return }
        }
        // This runs alongside microphone startup. Cancellation during the probe
        // cannot issue a late pause after the recording was released.
        guard let state = await driver.current(), active(sessionID) else { return }
        if state.player != ownedPause?.player { ownedPause = nil }
        guard state.playing, driver.running(state.player) else { return }

        // Once sent, stop must be able to await this command even if the
        // recorder cancels its pause task during a quick key release.
        let command = Task { @MainActor [weak self] in
            guard let self, self.isPauseMediaEnabled else { return false }
            return await self.driver.pause()
        }
        let pause = OwnedPause(player: state.player, sent: command)
        ownedPause = pause
        if !(await command.value), ownedPause?.id == pause.id { ownedPause = nil }
    }

    func resumeMedia(sessionID: UUID) async {
        guard active(sessionID), let pause = ownedPause else { return }
        func canRestore() -> Bool { active(sessionID) && ownedPause?.id == pause.id }
        defer { if canRestore() { ownedPause = nil } }
        guard await pause.sent.value, canRestore() else { return }
        let delay = driver.delay()
        if delay.isFinite && delay > 0 {
            do { try await Task.sleep(for: .seconds(min(delay, 60))) }
            catch { return }
        }
        guard canRestore(), let current = await driver.current(), canRestore(),
              current.player == pause.player, !current.playing, driver.running(current.player) else { return }
        driver.resume()
    }

    /// Simulate the hardware media Play/Pause key (NX_KEYTYPE_PLAY = 16).
    /// Some apps (e.g. Plexamp) ignore the MediaRemote `play` command but
    /// respond to the same HID key event the physical F8 key produces.
    private static func sendMediaPlayPauseKey() {
        func post(down: Bool) {
            let flags: UInt = down ? 0xa00 : 0xb00
            let data1 = Int((16 << 16) | ((down ? 0xa : 0xb) << 8))
            let event = NSEvent.otherEvent(
                with: .systemDefined,
                location: .zero,
                modifierFlags: NSEvent.ModifierFlags(rawValue: flags),
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                subtype: 8,
                data1: data1,
                data2: -1
            )
            event?.cgEvent?.post(tap: .cghidEventTap)
        }
        post(down: true)
        post(down: false)
    }
}
