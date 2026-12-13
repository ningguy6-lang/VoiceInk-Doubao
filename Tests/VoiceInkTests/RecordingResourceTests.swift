// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import VoiceInk

struct RecordingResourceTests {
    @Test func startupBufferLimitsBytesAsWellAsChunkCount() {
        let gate = RealtimeAudioChunkGate()
        gate.receive(Data(repeating: 1, count: RealtimeAudioChunkGate.byteLimit))
        gate.receive(Data([2]))
        var counts = [Int]()
        let dropped = gate.activate { counts.append($0.count) }
        #expect(counts == [RealtimeAudioChunkGate.byteLimit] && dropped == 1)
        gate.receive(Data([3]))
        #expect(counts == [RealtimeAudioChunkGate.byteLimit, 1])
        _ = gate.reset()
        gate.receive(Data([4]))
        #expect(gate.activate { counts.append($0.count) } == 0)
        #expect(counts == [RealtimeAudioChunkGate.byteLimit, 1, 1])
    }

    @Test func resetDuringFlushDoesNotDeliverMoreOldAudioOrConsumeNewSession() {
        let gate = RealtimeAudioChunkGate()
        gate.receive(Data([1]))
        gate.receive(Data([2]))
        var received = [UInt8]()
        _ = gate.activate { bytes in
            received += bytes
            _ = gate.reset()
            gate.receive(Data([3]))
        }
        #expect(received == [1])
        _ = gate.activate { received += $0 }
        #expect(received == [1, 3])
    }

    @Test @MainActor func splitOwnershipTransfersOnce() {
        let split = RecordingInstructionCapture()
        split.timestamp = 3.5
        let received = split.take()
        #expect(received.splitTimestamp == 3.5 && split.timestamp == nil)
        split.timestamp = 1.25
        split.cancel()
        #expect(split.take().splitTimestamp == nil)
        #expect(received.splitTimestamp == 3.5)
    }
}
