import AVFoundation
import Foundation
import Testing
import os
@testable import VoiceInk

struct RecordingRouteRecoveryTests {
    let headset = RecordingInput(id: 7, uid: "bluetooth")
    let builtIn = RecordingInput(id: 3, uid: "built-in")

    private func requireRequest(_ request: RecordingDeviceChangeRequest?,
                                sourceLocation: SourceLocation = #_sourceLocation) throws -> RecordingDeviceChangeRequest {
        try #require(request, sourceLocation: sourceLocation)
    }

    @Test func noFallbackThenSameIDReturnsWhileDetaching() throws {
        var session = RecordingDeviceSession()
        session.begin(headset)
        #expect(session.request(usable: [], candidate: nil, reason: .deviceUnavailable) == nil)
        session.start(headset)
        let loss = try requireRequest(session.request(usable: [], candidate: nil, reason: .deviceUnavailable))
        session.observe([headset])
        #expect(session.request(usable: [headset], candidate: headset, reason: .deviceUnavailable) == nil)
        #expect(session.finish(loss, using: nil) == true)
        let retry = try requireRequest(session.request(usable: [headset], candidate: headset, reason: .deviceUnavailable))
        #expect(retry.target == headset)
        #expect(session.finish(retry, using: headset) == true)
        #expect(session.request(usable: [headset], candidate: headset, reason: .deviceUnavailable) == nil)
    }

    @Test func restoresPreferredUIDAfterFallbackAndIgnoresOldCompletions() throws {
        var session = RecordingDeviceSession()
        session.start(headset)
        let fallback = try requireRequest(session.request(usable: [builtIn], candidate: builtIn, reason: .deviceUnavailable))
        #expect(session.finish(fallback, using: builtIn) == true)
        let returned = RecordingInput(id: 19, uid: headset.uid)
        let restore = try requireRequest(session.request(usable: [builtIn, returned], candidate: returned, reason: .deviceUnavailable))
        #expect(restore.rollback == builtIn)
        #expect(session.finish(restore, using: builtIn) == true)
        #expect(session.failedInputs.contains(returned))
        session.observe([builtIn])
        #expect(!session.failedInputs.contains(returned))
        let second = try requireRequest(session.request(usable: [builtIn, returned], candidate: returned, reason: .deviceUnavailable))
        session.begin(headset)
        session.start(headset)
        #expect(session.finish(second, using: returned) == false)
        #expect(session.input == headset)
    }

    @Test func reusedIDAndTargetDisappearingDuringStartupRequireAFreshUnit() throws {
        var session = RecordingDeviceSession()
        session.start(headset)
        let replacement = RecordingInput(id: headset.id, uid: "usb")
        let change = try requireRequest(session.request(usable: [replacement], candidate: replacement, reason: .deviceUnavailable))
        #expect(change.rollback == nil)
        session.observe([])
        session.observe([replacement])
        #expect(session.finish(change, using: replacement) == true)
        let restart = try requireRequest(session.request(usable: [replacement], candidate: replacement, reason: .deviceUnavailable))
        #expect(restart.target == replacement)
        #expect(session.finish(restart, using: replacement) == true)
        #expect(session.request(usable: [replacement], candidate: replacement, reason: .deviceUnavailable) == nil)
    }

    @Test func stalledBluetoothAndTransientStartFailureRemainRecoverable() throws {
        var session = RecordingDeviceSession()
        session.start(headset)
        let request = try requireRequest(session.request(usable: [headset], candidate: headset, reason: .deviceUnavailable, stalled: true))
        #expect(session.finish(request, using: nil) == true)
        #expect(session.failedInputs == [headset])
        #expect(session.request(usable: [headset], candidate: nil, reason: .deviceUnavailable) == nil)
        session.allowRetry()
        let retry = try requireRequest(session.request(usable: [headset], candidate: headset, reason: .deviceUnavailable))
        #expect(session.finish(retry, using: headset) == true)
        #expect(session.input == headset)
    }

    @Test func queuedPCMBeforeAndAfterDisconnectMatchesWAVStreamingAndDuration() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).wav")
        defer { try? FileManager.default.removeItem(at: url) }
        let recorder = CoreAudioRecorder()
        let streamed = OSAllocatedUnfairLock(initialState: Data())
        recorder.onAudioChunk = { data in streamed.withLock { $0.append(data) } }
        try recorder.openRecordingFile(at: url)

        func feed(rate: Double, channels: [Float], blocks: Int, frames: Int) {
            recorder.allocateAudioBuffers(maxFrames: UInt32(frames), channelCount: UInt32(channels.count), inputSampleRate: rate)
            var samples = Array(repeating: channels, count: frames).flatMap { $0 }
            samples.withUnsafeMutableBytes { bytes in
                var list = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(
                    mNumberChannels: UInt32(channels.count), mDataByteSize: UInt32(bytes.count), mData: bytes.baseAddress))
                for _ in 0..<blocks {
                    recorder.enqueueInputBuffer(&list, frameCount: UInt32(frames), inputSampleRate: rate)
                }
            }
        }

        feed(rate: 48_000, channels: [-0.25], blocks: 30, frames: 257)
        try recorder.switchDevice(to: nil)
        let first = 30 * 257 / 3
        #expect(recorder.recordedDurationSeconds == Double(first) / 16_000)
        #expect(throws: CoreAudioRecorderError.self) { try recorder.switchDevice(to: 0) }
        #expect(recorder.recordedDurationSeconds == Double(first) / 16_000)

        feed(rate: 44_100, channels: [0.25, 0.75], blocks: 15, frames: 251)
        try recorder.switchDevice(to: nil)
        let second = (15 * 251) * 16_000 / 44_100
        feed(rate: 16_000, channels: [-0.75], blocks: 1, frames: 113)
        #expect(!recorder.stopRecording(keepStandby: true))
        let expected = Array(repeating: Int16(-8191), count: first) + Array(repeating: Int16(16383), count: second)
            + Array(repeating: Int16(-24575), count: 113)
        #expect(recorder.recordedDurationSeconds == Double(expected.count) / 16_000)
        let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatInt16, interleaved: true)
        #expect(file.length == Int64(expected.count))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: UInt32(file.length)))
        try file.read(into: buffer)
        let samples = try #require(buffer.int16ChannelData?[0])
        let disk = Data(bytes: samples, count: Int(buffer.frameLength) * 2)
        #expect(disk == expected.withUnsafeBytes { Data($0) })
        #expect(disk == streamed.withLock { $0 })

        let other = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).wav")
        defer { try? FileManager.default.removeItem(at: other) }
        try recorder.openRecordingFile(at: other)
        #expect(recorder.recordedDurationSeconds == 0)
        let empty = recorder.stopAndSummarize()
        #expect(empty.isSilentRecording(at: other))
        #expect(!empty.isSilentRecording(at: url))
        #expect(!recorder.stopAndSummarize().isSilentRecording(at: other))
    }

    @Test func bluetoothLiveSignalGateSuppressesPreSCOZerosAndCapturesFirstLiveFrame() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).wav")
        defer { try? FileManager.default.removeItem(at: url) }

        let recorder = CoreAudioRecorder()
        let streamed = OSAllocatedUnfairLock(initialState: Data())
        recorder.onAudioChunk = { data in streamed.withLock { $0.append(data) } }
        try recorder.openRecordingFile(at: url)
        recorder.configureReadinessForTesting(requireLiveSignal: true)
        recorder.allocateAudioBuffers(maxFrames: 320, channelCount: 1, inputSampleRate: 16_000)

        func renderBuffer(samples: [Float]) {
            var mutable = samples
            mutable.withUnsafeMutableBytes { bytes in
                var list = AudioBufferList(
                    mNumberBuffers: 1,
                    mBuffers: AudioBuffer(
                        mNumberChannels: 1,
                        mDataByteSize: UInt32(bytes.count),
                        mData: bytes.baseAddress
                    )
                )
                recorder.processCapturedRenderBuffer(&list, frameCount: UInt32(samples.count), inputSampleRate: 16_000)
            }
        }

        // Pre-SCO Bluetooth zero buffers should count as HAL callbacks without emitting audio.
        let zeroFrame = [Float](repeating: 0, count: 320)
        renderBuffer(samples: zeroFrame)
        renderBuffer(samples: zeroFrame)
        renderBuffer(samples: zeroFrame)

        let beforeLive = recorder.captureReadinessSnapshot
        #expect(beforeLive.capturedCallbacks == 3)
        #expect(beforeLive.nonZeroSignalCallbacks == 0)
        #expect(beforeLive.isAwaitingLiveSignal)
        #expect(recorder.averagePower <= -120)

        // First real Bluetooth audio frame immediately opens the gate and is preserved in full.
        let liveFrame = [Float](repeating: 0.25, count: 320)
        renderBuffer(samples: liveFrame)

        let afterLive = recorder.captureReadinessSnapshot
        #expect(afterLive.capturedCallbacks == 4)
        #expect(afterLive.nonZeroSignalCallbacks == 1)
        #expect(!afterLive.isAwaitingLiveSignal)
        #expect(recorder.averagePower > -20)

        // Subsequent silent pauses after live audio are preserved normally for speech/VAD.
        renderBuffer(samples: zeroFrame)
        let result = recorder.stopAndSummarize()
        #expect(!result.isSilentRecording(at: url))

        #expect(recorder.recordedDurationSeconds == Double(640) / 16_000)
        let expected = Array(repeating: Int16(8191), count: 320) + Array(repeating: Int16(0), count: 320)
        #expect(streamed.withLock { $0 } == expected.withUnsafeBytes { Data($0) })
    }

    @Test func bluetoothLiveSignalGateReleaseAllowsMutedHeadsetToProceed() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).wav")
        defer { try? FileManager.default.removeItem(at: url) }

        let recorder = CoreAudioRecorder()
        try recorder.openRecordingFile(at: url)
        recorder.configureReadinessForTesting(requireLiveSignal: true)
        recorder.allocateAudioBuffers(maxFrames: 160, channelCount: 1, inputSampleRate: 16_000)

        var zeroSamples = [Float](repeating: 0, count: 160)
        zeroSamples.withUnsafeMutableBytes { bytes in
            var list = AudioBufferList(
                mNumberBuffers: 1,
                mBuffers: AudioBuffer(
                    mNumberChannels: 1,
                    mDataByteSize: UInt32(bytes.count),
                    mData: bytes.baseAddress
                )
            )
            recorder.processCapturedRenderBuffer(&list, frameCount: 160, inputSampleRate: 16_000)
            #expect(recorder.captureReadinessSnapshot.isAwaitingLiveSignal)

            recorder.releaseLiveSignalGate()
            #expect(!recorder.captureReadinessSnapshot.isAwaitingLiveSignal)

            recorder.processCapturedRenderBuffer(&list, frameCount: 160, inputSampleRate: 16_000)
        }
        let result = recorder.stopAndSummarize()
        #expect(recorder.recordedDurationSeconds == Double(160) / 16_000)
        #expect(result.duration > 0 && result.isSilentRecording(at: url))
    }

    @Test func digitalSilenceUsesFinalWAVSamplesAcrossRouteChangesAndFinalDrain() throws {
        let recorder = CoreAudioRecorder()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).wav")
        defer { try? FileManager.default.removeItem(at: url) }

        func feed(_ samples: [Float], channels: UInt32 = 1, rate: Double = 16_000) {
            let frames = UInt32(samples.count) / channels
            recorder.allocateAudioBuffers(maxFrames: frames, channelCount: channels, inputSampleRate: rate)
            var samples = samples
            samples.withUnsafeMutableBytes { bytes in
                var list = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(
                    mNumberChannels: channels, mDataByteSize: UInt32(bytes.count), mData: bytes.baseAddress))
                recorder.enqueueInputBuffer(&list, frameCount: frames, inputSampleRate: rate)
            }
        }

        // Stereo cancellation and levels below a single 16-bit step both write exact zero.
        try recorder.openRecordingFile(at: url)
        feed([0.125, -0.125, 0.000001, 0.000001], channels: 2)
        let silent = recorder.stopAndSummarize()
        #expect(silent.isSilentRecording(at: url))
        #expect(silent.duration == 2.0 / 16_000)

        // Stop immediately after queuing the quietest encodable positive/negative sample.
        // It must survive even if all earlier samples were silent, or the input route changes.
        for sign: Float in [-1, 1] {
            try recorder.openRecordingFile(at: url)
            feed([Float](repeating: 0, count: 4096) + [sign * 0.00004])
            if sign < 0 {
                try recorder.switchDevice(to: nil)
                feed([Float](repeating: 0, count: 480), rate: 48_000)
            }
            let finished = recorder.stopAndSummarize()
            #expect(finished.hasNonzeroSamples && !finished.isSilentRecording(at: url))
            let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatInt16, interleaved: true)
            let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: UInt32(file.length)))
            try file.read(into: buffer)
            let data = try #require(buffer.int16ChannelData?[0])
            try #require(buffer.frameLength > 4096)
            #expect(data[4096] == Int16(sign))
        }
    }

    @Test func captureReadinessTrackerHandlesBluetoothWarmupDriftStallAndWiredFastPath() {
        // 1. Bluetooth cold start waits through 0 callbacks & all-zero callbacks until live signal arrives.
        let btPolicy = AudioCaptureReadinessPolicy.forDevice(isBluetooth: true, requireLiveSignal: true, isRetry: false)
        var btTracker = AudioCaptureReadinessTracker(policy: btPolicy, startTime: 10.0)
        #expect(
            btTracker.evaluate(
                snapshot: CaptureReadinessSnapshot(capturedCallbacks: 0, nonZeroSignalCallbacks: 0, failedRenderCallbacks: 0, lastRenderError: noErr, isAwaitingLiveSignal: true),
                formatDrifted: false,
                now: 10.4
            ) == .waiting
        )
        #expect(
            btTracker.evaluate(
                snapshot: CaptureReadinessSnapshot(capturedCallbacks: 5, nonZeroSignalCallbacks: 0, failedRenderCallbacks: 0, lastRenderError: noErr, isAwaitingLiveSignal: true),
                formatDrifted: false,
                now: 10.7
            ) == .waiting
        )
        #expect(
            btTracker.evaluate(
                snapshot: CaptureReadinessSnapshot(capturedCallbacks: 6, nonZeroSignalCallbacks: 1, failedRenderCallbacks: 0, lastRenderError: noErr, isAwaitingLiveSignal: false),
                formatDrifted: false,
                now: 10.75
            ) == .readyLiveAudio
        )

        // 2. Non-Bluetooth (wired/built-in) becomes ready immediately on first callback even if room is silent.
        let wiredPolicy = AudioCaptureReadinessPolicy.forDevice(isBluetooth: false, requireLiveSignal: false, isRetry: false)
        var wiredTracker = AudioCaptureReadinessTracker(policy: wiredPolicy, startTime: 20.0)
        #expect(
            wiredTracker.evaluate(
                snapshot: CaptureReadinessSnapshot(capturedCallbacks: 0, nonZeroSignalCallbacks: 0, failedRenderCallbacks: 0, lastRenderError: noErr, isAwaitingLiveSignal: false),
                formatDrifted: false,
                now: 20.01
            ) == .waiting
        )
        #expect(
            wiredTracker.evaluate(
                snapshot: CaptureReadinessSnapshot(capturedCallbacks: 1, nonZeroSignalCallbacks: 0, failedRenderCallbacks: 0, lastRenderError: noErr, isAwaitingLiveSignal: false),
                formatDrifted: false,
                now: 20.02
            ) == .readyLiveAudio
        )

        // 3. Bluetooth physically muted headset releases after bounded silence ceiling while callbacks keep flowing.
        var mutedTracker = AudioCaptureReadinessTracker(policy: btPolicy, startTime: 30.0)
        #expect(
            mutedTracker.evaluate(
                snapshot: CaptureReadinessSnapshot(capturedCallbacks: 1, nonZeroSignalCallbacks: 0, failedRenderCallbacks: 0, lastRenderError: noErr, isAwaitingLiveSignal: true),
                formatDrifted: false,
                now: 30.2
            ) == .waiting
        )
        #expect(
            mutedTracker.evaluate(
                snapshot: CaptureReadinessSnapshot(capturedCallbacks: 40, nonZeroSignalCallbacks: 0, failedRenderCallbacks: 0, lastRenderError: noErr, isAwaitingLiveSignal: true),
                formatDrifted: false,
                now: 31.1
            ) == .waiting
        )
        #expect(
            mutedTracker.evaluate(
                snapshot: CaptureReadinessSnapshot(capturedCallbacks: 80, nonZeroSignalCallbacks: 0, failedRenderCallbacks: 0, lastRenderError: noErr, isAwaitingLiveSignal: true),
                formatDrifted: false,
                now: 31.75
            ) == .readyAfterSilenceCeiling
        )

        // 4. Bluetooth mid-handshake sample-rate drift fails fast so Recorder rebuilds AUHAL.
        var driftTracker = AudioCaptureReadinessTracker(policy: btPolicy, startTime: 40.0)
        #expect(
            driftTracker.evaluate(
                snapshot: CaptureReadinessSnapshot(capturedCallbacks: 0, nonZeroSignalCallbacks: 0, failedRenderCallbacks: 0, lastRenderError: noErr, isAwaitingLiveSignal: true),
                formatDrifted: true,
                now: 40.05
            ) == .waiting
        )
        #expect(
            driftTracker.evaluate(
                snapshot: CaptureReadinessSnapshot(capturedCallbacks: 0, nonZeroSignalCallbacks: 0, failedRenderCallbacks: 0, lastRenderError: noErr, isAwaitingLiveSignal: true),
                formatDrifted: true,
                now: 40.25
            ) == .formatDrifted
        )

        // 5. Render error fails fast after grace window.
        var renderErrTracker = AudioCaptureReadinessTracker(policy: btPolicy, startTime: 50.0)
        #expect(
            renderErrTracker.evaluate(
                snapshot: CaptureReadinessSnapshot(capturedCallbacks: 0, nonZeroSignalCallbacks: 0, failedRenderCallbacks: 2, lastRenderError: -10863, isAwaitingLiveSignal: true),
                formatDrifted: false,
                now: 50.05
            ) == .waiting
        )
        #expect(
            renderErrTracker.evaluate(
                snapshot: CaptureReadinessSnapshot(capturedCallbacks: 0, nonZeroSignalCallbacks: 0, failedRenderCallbacks: 5, lastRenderError: -10863, isAwaitingLiveSignal: true),
                formatDrifted: false,
                now: 50.25
            ) == .failedRender(status: -10863)
        )

        // 6. Stall during warmup (callbacks stop advancing) is detected rather than waiting forever.
        var stallTracker = AudioCaptureReadinessTracker(policy: btPolicy, startTime: 60.0)
        #expect(
            stallTracker.evaluate(
                snapshot: CaptureReadinessSnapshot(capturedCallbacks: 2, nonZeroSignalCallbacks: 0, failedRenderCallbacks: 0, lastRenderError: noErr, isAwaitingLiveSignal: true),
                formatDrifted: false,
                now: 60.2
            ) == .waiting
        )
        #expect(
            stallTracker.evaluate(
                snapshot: CaptureReadinessSnapshot(capturedCallbacks: 2, nonZeroSignalCallbacks: 0, failedRenderCallbacks: 0, lastRenderError: noErr, isAwaitingLiveSignal: true),
                formatDrifted: false,
                now: 60.95
            ) == .stalledDuringWarmup
        )

        // 7. Complete silence / no callbacks times out cleanly.
        var timeoutTracker = AudioCaptureReadinessTracker(policy: btPolicy, startTime: 70.0)
        #expect(
            timeoutTracker.evaluate(
                snapshot: CaptureReadinessSnapshot(capturedCallbacks: 0, nonZeroSignalCallbacks: 0, failedRenderCallbacks: 0, lastRenderError: noErr, isAwaitingLiveSignal: true),
                formatDrifted: false,
                now: 71.6
            ) == .timedOutWaitingForCallbacks
        )
    }

    @Test @MainActor func hybridLongHoldReleasedWhileConnectingCancelsInsteadOfHandsFree() async {
        var visible = false
        var state: RecordingState = .idle
        var toggleCount = 0

        let handler = RecordingShortcutModeHandler(
            canHandleShortcutAction: { true },
            isRecorderVisible: { visible },
            recordingState: { state },
            isShortcutHeld: { _ in false },
            finishHeldRecording: {},
            toggleRecorderPanel: { _ in
                toggleCount += 1
                if !visible {
                    visible = true
                    state = .starting
                } else if state == .starting {
                    visible = false
                    state = .idle
                }
            },
            cancelRecording: {
                visible = false
                state = .idle
            }
        )

        // Long hold (>= 0.5s) released while still connecting Bluetooth should cancel.
        await handler.handleShortcutDown(action: .primaryRecording, eventTime: 100.0, mode: .hybrid)
        #expect(visible && state == .starting && toggleCount == 1)
        await handler.handleShortcutUp(action: .primaryRecording, eventTime: 100.65, mode: .hybrid)
        #expect(!visible && state == .idle && toggleCount == 2)

        // Short tap (< 0.5s) released while connecting should stay running hands-free.
        await handler.handleShortcutDown(action: .primaryRecording, eventTime: 110.0, mode: .hybrid)
        #expect(visible && state == .starting && toggleCount == 3)
        await handler.handleShortcutUp(action: .primaryRecording, eventTime: 110.15, mode: .hybrid)
        #expect(visible && state == .starting && toggleCount == 3)
    }
}
