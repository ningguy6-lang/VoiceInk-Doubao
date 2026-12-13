// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import VoiceInk

@MainActor
struct PlaybackControllerTests {
    private final class FakePlayer {
        var snapshot: PlaybackSnapshot? = .init(player: .init(pid: 123, bundleID: "test.player"), playing: true)
        var queries = 0
        var pauses = 0
        var resumes = 0
        var succeeded = true
        var running = true
        var onRead: (() -> Void)?

        var driver: PlaybackDriver {
            PlaybackDriver(
                current: {
                    self.queries += 1
                    self.onRead?()
                    return self.snapshot
                },
                pause: { self.pauses += 1; return self.succeeded },
                resume: { self.resumes += 1 }, delay: { 0 }, running: { _ in self.running }
            )
        }
    }

    private func withPlayer(enabled: Bool = true, _ work: (FakePlayer, PlaybackController) async -> Void) async throws {
        let name = "Test.Playback.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(enabled, forKey: "isPauseMediaEnabled")
        let fake = FakePlayer()
        let controller = PlaybackController(defaults: defaults, driver: fake.driver)
        #expect(fake.queries == 0 && fake.pauses == 0)
        await work(fake, controller)
    }

    @Test func noHelperDuringIdleOrWhenDisabled() async throws {
        try await withPlayer(enabled: false) { player, controller in
            let session = controller.beginRecordingSession()
            await controller.pauseMedia(sessionID: session)
            await controller.resumeMedia(sessionID: session)
            controller.isPauseMediaEnabled = true
            #expect(player.queries == 0 && player.pauses == 0 && player.resumes == 0)
        }
    }

    @Test func resumeOnlyOurOwnPauseOnce() async throws {
        try await withPlayer { player, controller in
            let session = controller.beginRecordingSession()
            await controller.pauseMedia(sessionID: session)
            player.snapshot = .init(player: .init(pid: 123, bundleID: "test.player"), playing: false)
            await controller.resumeMedia(sessionID: session)
            await controller.resumeMedia(sessionID: session)
            #expect(player.queries == 2 && player.pauses == 1 && player.resumes == 1)
        }
    }

    @Test func neverResumeAnotherPlayerOrAfterUserResumes() async throws {
        for variant in 0..<6 {
            try await withPlayer { player, controller in
                let session = controller.beginRecordingSession()
                player.succeeded = variant != 5
                await controller.pauseMedia(sessionID: session)
                switch variant {
                case 0: player.snapshot = nil
                case 1: player.snapshot = .init(player: .init(pid: 321, bundleID: "test.player"), playing: false)
                case 2: player.snapshot = .init(player: .init(pid: 123, bundleID: "other"), playing: false)
                case 3: break
                case 4: player.running = false
                    player.snapshot = .init(player: .init(pid: 123, bundleID: "test.player"), playing: false)
                default: player.snapshot = .init(player: .init(pid: 123, bundleID: "test.player"), playing: false)
                }
                await controller.resumeMedia(sessionID: session)
                #expect(player.resumes == 0)
            }
        }
    }

    @Test func switchingRecordingDuringProbeAndRestorationDoesNotToggleAnotherSession() async throws {
        try await withPlayer { player, controller in
            let first = controller.beginRecordingSession()
            player.onRead = { _ = controller.beginRecordingSession() }
            await controller.pauseMedia(sessionID: first)
            #expect(player.pauses == 0)
            player.onRead = nil
            let second = controller.beginRecordingSession()
            await controller.pauseMedia(sessionID: second)
            player.snapshot = .init(player: .init(pid: 123, bundleID: "test.player"), playing: false)
            let third = controller.beginRecordingSession()
            await controller.resumeMedia(sessionID: second)
            #expect(player.resumes == 0)
            await controller.pauseMedia(sessionID: third)
            await controller.resumeMedia(sessionID: third)
            #expect(player.pauses == 1 && player.resumes == 1)
        }
    }

    @Test func adapterUsesOnlySingleQueriesAndSkipsInconclusiveState() throws {
        // Inspect the packaged helper paths only. No call to playback APIs.
        let get = try #require(PlaybackProbe.command(.get))
        let pause = try #require(PlaybackProbe.command(.pause))
        #expect(get.arguments.last == "get" && pause.arguments.last == "pause")
        #expect(get.arguments[1].contains("MediaRemoteAdapter.framework/"))
        #expect(get.captureOutput && !pause.captureOutput)
        #expect(PlaybackSnapshot.decode("NIL") == nil)
        #expect(PlaybackSnapshot.decode(#"{"payload":{"isPlaying":true}}"#) == nil)
        #expect(PlaybackSnapshot.decode(#"{"payload":{"PID":"0","bundleIdentifier":"x","isPlaying":false}}"#) == nil)
        for pid in ["123", "\"123\""] {
            let data = #"{"payload":{"title":"synthetic","artworkDataBase64":"bogus","PID":\#(pid),"bundleIdentifier":"x","isPlaying":true}}"#
            let parsed = PlaybackSnapshot.decode(data)
            #expect(parsed == PlaybackSnapshot(player: .init(pid: 123, bundleID: "x"), playing: true))
        }
    }
}
