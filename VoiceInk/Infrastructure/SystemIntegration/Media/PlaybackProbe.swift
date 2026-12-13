// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import MediaRemoteAdapter

@MainActor
struct PlaybackDriver {
    let current: () async -> PlaybackSnapshot?
    let pause: () async -> Bool
    let resume: () -> Void
    let delay: () -> Double
    let running: (PlaybackSnapshot.Player) -> Bool
}

struct PlaybackSnapshot: Equatable, Sendable {
    struct Player: Equatable, Sendable {
        let pid: pid_t
        let bundleID: String
    }
    let player: Player
    let playing: Bool

    // Decode only the routing fields from the adapter's one-shot reply.
    // Older versions encode PID as a string. Ignore titles, dates and artwork.
    private struct Envelope<ID: Decodable>: Decodable {
        struct Payload: Decodable {
            let bundleIdentifier: String
            let PID: ID
            let isPlaying: Bool
        }
        let payload: Payload
    }

    static func decode(_ raw: String) -> Self? {
        let bytes = Data(raw.utf8)
        let decoder = JSONDecoder()
        let player: Player
        let playing: Bool
        if let data = try? decoder.decode(Envelope<String>.self, from: bytes).payload,
           let pid = pid_t(data.PID) {
            player = Player(pid: pid, bundleID: data.bundleIdentifier)
            playing = data.isPlaying
        } else if let data = try? decoder.decode(Envelope<pid_t>.self, from: bytes).payload {
            player = Player(pid: data.PID, bundleID: data.bundleIdentifier)
            playing = data.isPlaying
        } else {
            return nil
        }
        guard player.pid > 0, !player.bundleID.isEmpty else { return nil }
        return Self(player: player, playing: playing)
    }
}

/// Use the embedded adapter's single-request mode. Avoid its persistent helper,
/// unbounded streaming decoder and image creation for an on/off decision.
enum PlaybackProbe {
    enum Operation: String { case get, pause }

    static func command(_ operation: Operation, bundle: Bundle = .main) -> CommandProcess? {
        guard let resources = bundle.resourceURL,
              let library = Bundle(for: MediaRemoteAdapter.MediaController.self).executableURL else { return nil }
        let script = resources.appendingPathComponent("MediaRemoteAdapter_MediaRemoteAdapter.bundle/Contents/Resources/run.pl")
        guard FileManager.default.isReadableFile(atPath: script.path) else { return nil }
        return CommandProcess(
            executable: URL(fileURLWithPath: "/usr/bin/perl"),
            arguments: [script.path, library.path, operation.rawValue],
            captureOutput: operation == .get,
            environment: { ShellCommandEnvironment.systemEnvironment() }
        )
    }

    @concurrent static func current() async -> PlaybackSnapshot? {
        guard let process = command(.get), let result = try? await process.run(timeout: 1) else { return nil }
        return PlaybackSnapshot.decode(result.stdout)
    }

    @concurrent static func pause() async -> Bool {
        guard let process = command(.pause) else { return false }
        return (try? await process.run(timeout: 1))?.status == 0
    }
}
