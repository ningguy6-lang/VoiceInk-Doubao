import AVFoundation
import AppKit
import Carbon.HIToolbox
import CoreGraphics
import Foundation
import os
import Testing
@testable import VoiceInk

struct AudioFileSlicerAndChordTests {
    @Test func wavSlicerProducesAccurateLeadingAndTrailingSegments() throws {
        let sourceURL = try makeTwoToneWAV(firstHalfSeconds: 1.5, secondHalfSeconds: 1.5)
        defer { try? FileManager.default.removeItem(at: sourceURL) }

        let sliced = try AudioFileSlicer.sliceWAV(at: sourceURL, splitAtSeconds: 1.5)
        defer { sliced.cleanupTemporaryFiles() }

        let leadingURL = try #require(sliced.leadingURL)
        let trailingURL = try #require(sliced.trailingURL)

        let leadingFile = try AVAudioFile(forReading: leadingURL)
        let trailingFile = try AVAudioFile(forReading: trailingURL)

        #expect(abs(Double(leadingFile.length) / leadingFile.processingFormat.sampleRate - 1.5) < 0.01)
        #expect(abs(Double(trailingFile.length) / trailingFile.processingFormat.sampleRate - 1.5) < 0.01)

        #expect(try firstSample(of: leadingFile) > 0.02)
        #expect(try firstSample(of: trailingFile) < -0.02)
    }

    @Test func wavSlicerSkipsSegmentsShorterThanMinimumDuration() throws {
        let sourceURL = try makeTwoToneWAV(firstHalfSeconds: 1.5, secondHalfSeconds: 1.5)
        defer { try? FileManager.default.removeItem(at: sourceURL) }

        let earlySplit = try AudioFileSlicer.sliceWAV(at: sourceURL, splitAtSeconds: 0.05)
        defer { earlySplit.cleanupTemporaryFiles() }
        #expect(earlySplit.leadingURL == nil)
        #expect(earlySplit.trailingURL != nil)

        let lateSplit = try AudioFileSlicer.sliceWAV(at: sourceURL, splitAtSeconds: 2.95)
        defer { lateSplit.cleanupTemporaryFiles() }
        #expect(lateSplit.leadingURL != nil)
        #expect(lateSplit.trailingURL == nil)
    }

    @Test @MainActor func inRecordingChordMatchesHeldModifierLetterAndIgnoresBareTyping() async throws {
        let translateID = UUID()
        let translateAction = ShortcutAction.recorderPanelSwitchMode(translateID)
        let splitAction = ShortcutAction.splitInstruction

        let heldShortcutLock = OSAllocatedUnfairLock<Shortcut?>(initialState: Shortcut.rightCommand)
        let fakeTap = OSAllocatedUnfairLock<FakeShortcutEventTap?>(initialState: nil)
        var triggeredActions: [ShortcutAction] = []

        let monitor = ShortcutMonitor(
            owner: "chord-test",
            makeEventTap: { _, handler in
                let tap = FakeShortcutEventTap(handler: handler)
                fakeTap.withLock { $0 = tap }
                return tap
            },
            isKeyDown: { _ in false },
            isShortcutPressed: { _ in heldShortcutLock.withLock { $0 != nil } },
            heldRecordingShortcut: { heldShortcutLock.withLock { $0 } },
            allowsInput: { true },
            allowsDispatch: { true }
        )
        defer { monitor.stop(reason: "test-end") }

        let started = monitor.start(
            shortcuts: [
                translateAction: Shortcut.key(keyCode: UInt16(kVK_ANSI_T), modifierFlags: [.option]),
                splitAction: Shortcut.key(keyCode: UInt16(kVK_ANSI_I), modifierFlags: [.option]),
            ],
            onShortcutDown: { action, _ in
                triggeredActions.append(action)
            },
            onShortcutUp: { _, _ in },
            reason: "test"
        )
        #expect(started)
        let tap = try #require(fakeTap.withLock { $0 })

        // 1. Holding Right Command (⌘) + tapping T triggers Translate (bound to ⌥T) and suppresses keyDown.
        let cmdTDown = try makeKeyEvent(keyCode: UInt16(kVK_ANSI_T), flags: .maskCommand, keyDown: true)
        let cmdTUp = try makeKeyEvent(keyCode: UInt16(kVK_ANSI_T), flags: .maskCommand, keyDown: false)
        #expect(tap.inject(type: .keyDown, event: cmdTDown))
        #expect(tap.inject(type: .keyUp, event: cmdTUp))

        // 2. Holding Right Command (⌘) + tapping I triggers Split Instruction (bound to ⌥I).
        let cmdIDown = try makeKeyEvent(keyCode: UInt16(kVK_ANSI_I), flags: .maskCommand, keyDown: true)
        let cmdIUp = try makeKeyEvent(keyCode: UInt16(kVK_ANSI_I), flags: .maskCommand, keyDown: false)
        #expect(tap.inject(type: .keyDown, event: cmdIDown))
        #expect(tap.inject(type: .keyUp, event: cmdIUp))

        // 3. Toggle mode (no held modifier): bare T and bare I must NOT be intercepted while typing!
        heldShortcutLock.withLock { $0 = nil }
        let bareTDown = try makeKeyEvent(keyCode: UInt16(kVK_ANSI_T), flags: [], keyDown: true)
        let bareIDown = try makeKeyEvent(keyCode: UInt16(kVK_ANSI_I), flags: [], keyDown: true)
        #expect(!tap.inject(type: .keyDown, event: bareTDown))
        #expect(!tap.inject(type: .keyDown, event: bareIDown))

        // 4. Toggle mode: explicit ⌥T still triggers Translate.
        let optTDown = try makeKeyEvent(keyCode: UInt16(kVK_ANSI_T), flags: .maskAlternate, keyDown: true)
        let optTUp = try makeKeyEvent(keyCode: UInt16(kVK_ANSI_T), flags: .maskAlternate, keyDown: false)
        #expect(tap.inject(type: .keyDown, event: optTDown))
        #expect(tap.inject(type: .keyUp, event: optTUp))

        let deadline = Date().addingTimeInterval(2.0)
        while triggeredActions.count < 3 && Date() < deadline {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        #expect(triggeredActions == [translateAction, splitAction, translateAction])
    }

    @Test @MainActor func optionNumbersWorkWithHeldModifiersAndRespectCapture() async throws {
        let holder = OSAllocatedUnfairLock<FakeShortcutEventTap?>(initialState: nil)
        let monitor = ShortcutMonitor(
            owner: "recording-number-test",
            makeEventTap: { _, handler in
                let tap = FakeShortcutEventTap(handler: handler)
                holder.withLock { $0 = tap }
                return tap
            },
            isKeyDown: { _ in false }, isShortcutPressed: { _ in true },
            heldRecordingShortcut: { .rightCommand },
            allowsInput: { true }, allowsDispatch: { true }
        )
        defer { monitor.stop(reason: "test-end") }
        let other = ShortcutAction.recorderPanelSwitchMode(UUID())
        var actions = [ShortcutAction]()
        let started = monitor.start(
            shortcuts: [
                .recorderPanelMode(0): ShortcutAction.recordingModeShortcuts[0],
                .recorderPanelMode(1): ShortcutAction.recordingModeShortcuts[1],
                other: .key(keyCode: UInt16(kVK_ANSI_2), modifierFlags: [.option, .command]),
            ],
            onShortcutDown: { action, _ in actions.append(action) },
            onShortcutUp: { _, _ in }, reason: "test"
        )
        #expect(started)
        let tap = try #require(holder.withLock { $0 })
        func press(_ code: Int, _ flags: CGEventFlags) throws -> Bool {
            let down = try makeKeyEvent(keyCode: UInt16(code), flags: flags, keyDown: true)
            let up = try makeKeyEvent(keyCode: UInt16(code), flags: flags, keyDown: false)
            let intercepted = tap.inject(type: .keyDown, event: down)
            _ = tap.inject(type: .keyUp, event: up)
            return intercepted
        }
        let editor = ShortcutRecorderModel(recordingWindow: { nil })
        editor.start(action: .mode(UUID())) { _ in Issue.record("unexpected input") }
        defer { editor.cancel() }
        #expect(try !press(kVK_ANSI_1, .maskAlternate))
        editor.cancel()
        #expect(try !press(kVK_ANSI_1, []))
        #expect(try !press(kVK_ANSI_1, .maskCommand))
        #expect(try press(kVK_ANSI_1, [.maskAlternate, .maskCommand]))
        #expect(try press(kVK_ANSI_2, [.maskAlternate, .maskCommand]))
        for _ in 0..<12 where actions.count < 2 { await Task.yield() }
        #expect(actions == [.recorderPanelMode(0), other])
    }

    // MARK: - Helpers

    private func makeTwoToneWAV(firstHalfSeconds: TimeInterval, secondHalfSeconds: TimeInterval) throws -> URL {
        let sampleRate = 16_000.0
        let format = try #require(
            AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: sampleRate, channels: 1, interleaved: true)
        )
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("voiceink-slicer-test-\(UUID().uuidString).wav")
        let file = try AVAudioFile(
            forWriting: url,
            settings: format.settings,
            commonFormat: .pcmFormatInt16,
            interleaved: true
        )

        func writeConstant(_ value: Int16, duration: TimeInterval) throws {
            let frames = AVAudioFrameCount((duration * sampleRate).rounded())
            let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
            buffer.frameLength = frames
            let channel = try #require(buffer.int16ChannelData?[0])
            for i in 0..<Int(frames) {
                channel[i] = value
            }
            try file.write(from: buffer)
        }

        try writeConstant(2_000, duration: firstHalfSeconds)
        try writeConstant(-2_000, duration: secondHalfSeconds)
        return url
    }

    private func firstSample(of file: AVAudioFile) throws -> Float {
        file.framePosition = 0
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 64))
        try file.read(into: buffer, frameCount: 64)
        let channel = try #require(buffer.floatChannelData?[0])
        return channel[0]
    }

    private func makeKeyEvent(keyCode: UInt16, flags: CGEventFlags, keyDown: Bool) throws -> CGEvent {
        let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: keyCode, keyDown: keyDown))
        event.flags = flags
        return event
    }
}

private final class FakeShortcutEventTap: ShortcutEventTap, @unchecked Sendable {
    var isValid = true
    var isEnabled = true
    private let handler: @Sendable (CGEventType, CGEvent) -> Bool

    init(handler: @escaping @Sendable (CGEventType, CGEvent) -> Bool) {
        self.handler = handler
    }

    func enable() {
        isEnabled = true
    }

    func stop() {
        isEnabled = false
        isValid = false
    }

    func inject(type: CGEventType, event: CGEvent) -> Bool {
        let handler = self.handler
        return ShortcutEventTapThread.shared.performAndWait {
            handler(type, event)
        }
    }
}

@MainActor
struct RecordingHoldChordTests {
    nonisolated private static let fn = Shortcut.modifierOnly(keyCode: UInt16(kVK_Function), modifierFlags: .function)

    /// Send synthetic events through the real tap worker, without posting to macOS or opening a microphone.
    @MainActor
    private final class Input {
        let monitor: ShortcutMonitor
        let tap: FakeShortcutEventTap
        let action: ShortcutAction
        private let trace = Trace()
        var events: [String] { trace.events }
        var times: [TimeInterval] { trace.times }
        var firstDownUptime: TimeInterval? { trace.firstDownUptime }
        private let panel: Input?

        init(
            _ mode: RecordingShortcutManager.Mode? = .pushToTalk,
            action: ShortcutAction = .primaryRecording,
            shortcut: Shortcut = RecordingHoldChordTests.fn,
            panel: Input? = nil,
            handler: RecordingShortcutModeHandler? = nil,
            pressed: @escaping @Sendable (Shortcut) -> Bool = { _ in true }
        ) throws {
            self.action = action
            self.panel = panel
            let holder = OSAllocatedUnfairLock<FakeShortcutEventTap?>(initialState: nil)
            monitor = ShortcutMonitor(
                owner: "hold-test-\(UUID())",
                makeEventTap: { _, handler in
                    let item = FakeShortcutEventTap(handler: handler)
                    holder.withLock { $0 = item }
                    return item
                },
                isKeyDown: { _ in true },
                isShortcutPressed: pressed,
                heldRecordingShortcut: { .modifierOnly(keyCode: UInt16(kVK_Function), modifierFlags: .function) },
                recorderPanel: panel?.monitor, allowsInput: { true }, allowsDispatch: { true }
            )
            let trace = self.trace
            let modeId: UUID?
            if case .mode(let id) = action { modeId = id } else { modeId = nil }
            _ = monitor.start(
                shortcuts: [action: shortcut],
                recordingModes: mode.map { [action: $0] } ?? [:],
                onShortcutDown: { action, time in
                    trace.add("down", time)
                    if let mode { await handler?.handleShortcutDown(action: action, eventTime: time, mode: mode, modeId: modeId) }
                },
                onShortcutUp: { action, time in
                    trace.add("up", time)
                    if let mode { await handler?.handleShortcutUp(action: action, eventTime: time, mode: mode, modeId: modeId) }
                },
                onShortcutInterrupted: { action, time in
                    trace.add("interrupt", time)
                    await handler?.handleInterruption(action: action, pressedAt: time)
                },
                onDoubleTapInterrupted: { handler?.clearPendingDoubleTap(for: $0) },
                onMonitoringReset: { handler?.resetShortcutStates(for: $0) },
                onMissedRelease: { handler?.recoverMissedRelease(for: $0) }
            )
            tap = try #require(holder.withLock { $0 })
        }

        private final class Trace {
            var events = [String]()
            var times = [TimeInterval]()
            var firstDownUptime: TimeInterval?

            func add(_ kind: String, _ time: TimeInterval) {
                if kind == "down", firstDownUptime == nil { firstDownUptime = ProcessInfo.processInfo.systemUptime }
                events.append(kind)
                times.append(time)
            }
        }

        @discardableResult
        func send(_ code: Int, _ flags: CGEventFlags, _ type: CGEventType = .flagsChanged, at seconds: Double = 100) throws -> Bool {
            let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: UInt16(code), keyDown: type != .keyUp))
            event.flags = flags
            event.timestamp = UInt64(seconds * 1_000_000_000)
            if panel?.tap.inject(type: type, event: event) == true { return true }
            return tap.inject(type: type, event: event)
        }

        func waitForDown() async throws {
            for _ in 0..<100 where events.isEmpty { try await Task.sleep(for: .milliseconds(15)) }
            #expect(events == ["down"])
        }

        func fnTap(_ down: Double, _ up: Double) throws {
            try send(kVK_Function, .maskSecondaryFn, at: down)
            try send(kVK_Function, [], at: up)
        }

        func waitForEvents(_ count: Int) async throws {
            for _ in 0..<100 where events.count < count { try await Task.sleep(for: .milliseconds(10)) }
            try #require(events.count == count)
        }
    }

    @MainActor
    private final class DoubleTapRecorder {
        var settings = RecordingDoubleTapSettings()
        var state = RecordingState.idle
        var session: UUID?
        var starts: [UUID?] = []
        var finishes = 0
        var cancellations = 0

        func handler() -> RecordingShortcutModeHandler {
            RecordingShortcutModeHandler(
                canHandleShortcutAction: { true },
                isRecorderVisible: { self.session != nil },
                recordingState: { self.state },
                recordingStartID: { self.session },
                doubleTapSettings: { _ in self.settings },
                isShortcutHeld: { _ in false },
                finishHeldRecording: { self.finish() },
                toggleRecorderPanel: { modeID in
                    if self.state == .idle {
                        self.starts.append(modeID)
                        self.session = UUID()
                        self.state = .starting
                    } else {
                        self.finish()
                    }
                },
                cancelRecording: { self.cancel() }
            )
        }

        private func finish() {
            if state == .starting { cancel(); return }
            finishes += 1
            session = nil
            state = .idle
        }

        private func cancel() {
            cancellations += 1
            session = nil
            state = .idle
        }
    }

    @Test func doubleTapStartsOnSecondFnDownAndReleasesOnlyItsOwnMode() async throws {
        let recorder = DoubleTapRecorder()
        let modeID = UUID()
        let input = try Input(.doubleTap, action: .mode(modeID), handler: recorder.handler())
        try input.fnTap(10, 10.1)
        try await input.waitForEvents(2)
        #expect(recorder.starts.isEmpty)
        try input.send(kVK_Function, .maskSecondaryFn, at: 10.235)
        try await input.waitForEvents(3)
        #expect(recorder.starts == [modeID] && recorder.state == .starting)
        recorder.state = .recording
        try input.send(kVK_Function, [], at: 11.390)
        try await input.waitForEvents(4)
        #expect(recorder.state == .idle && recorder.finishes == 1 && recorder.cancellations == 0)
    }

    @Test func doubleTapUsesReleaseToDownGapAndShortSecondPressStaysHandsFree() async throws {
        let recorder = DoubleTapRecorder()
        let input = try Input(.doubleTap, handler: recorder.handler())
        try input.fnTap(10, 10.1)
        try input.fnTap(10.79, 10.93)
        try await input.waitForEvents(4)
        #expect(recorder.state == .starting && recorder.starts.count == 1)
        recorder.state = .recording
        try input.fnTap(11, 11.06)
        try await input.waitForEvents(6)
        #expect(recorder.state == .recording && recorder.finishes == 0)
        try input.fnTap(12, 12.1)
        try await input.waitForEvents(8)
        #expect(recorder.state == .idle && recorder.finishes == 1)
    }

    @Test func doubleTapHalfSecondReleaseCancelsBluetoothStartupButNeverAReplacementSession() async throws {
        let recorder = DoubleTapRecorder()
        let input = try Input(.doubleTap, handler: recorder.handler())
        try input.fnTap(10, 10.1)
        try input.fnTap(10.25, 10.75)
        try await input.waitForEvents(4)
        #expect(recorder.cancellations == 1 && recorder.state == .idle && recorder.finishes == 0)
        try input.fnTap(12, 12.1)
        try input.send(kVK_Function, .maskSecondaryFn, at: 12.28)
        try await input.waitForEvents(7)
        let replacement = UUID()
        recorder.session = replacement
        recorder.state = .recording
        try input.send(kVK_Function, [], at: 14)
        try await input.waitForEvents(8)
        #expect(recorder.session == replacement && recorder.finishes == 0 && recorder.cancellations == 1)
    }

    @Test func holdAfterHandsFreeDoubleTapStopsOnReleaseAcrossBluetoothStartup() async throws {
        let recorder = DoubleTapRecorder()
        let modeID = UUID()
        let input = try Input(.doubleTap, action: .mode(modeID), handler: recorder.handler())
        try input.fnTap(10, 10.1)
        try input.fnTap(10.18, 10.31)
        try await input.waitForEvents(4)
        try input.send(kVK_Function, .maskSecondaryFn, at: 10.48)
        try await input.waitForEvents(5)
        #expect(recorder.state == .starting && recorder.starts == [modeID])
        recorder.state = .recording
        try input.send(kVK_Function, [], at: 17.9)
        try await input.waitForEvents(6)
        #expect(recorder.state == .idle && recorder.finishes == 1 && recorder.cancellations == 0)
    }

    @Test func strayTapDuringStartupIsIgnoredButHoldCancelsEvenBeforeAudioArrives() async throws {
        let recorder = DoubleTapRecorder()
        let input = try Input(.doubleTap, handler: recorder.handler())
        try input.fnTap(10, 10.1)
        try input.fnTap(10.18, 10.31)
        try input.fnTap(10.4, 10.5)
        try await input.waitForEvents(6)
        #expect(recorder.state == .starting && recorder.cancellations == 0)
        try input.fnTap(10.61, 11.13)
        try await input.waitForEvents(8)
        #expect(recorder.cancellations == 1 && recorder.starts.count == 1 && recorder.state == .idle)
    }

    @Test func intentionalTapAfterTheGuardCancelsSlowStartupEvenWithHoldDisabled() async throws {
        let recorder = DoubleTapRecorder()
        recorder.settings = RecordingDoubleTapSettings(holdEnabled: false, intervalTenths: 7)
        let input = try Input(.doubleTap, handler: recorder.handler())
        try input.fnTap(10, 10.1)
        try input.fnTap(10.18, 10.31)
        try input.fnTap(10.4, 10.99)
        try await input.waitForEvents(6)
        #expect(recorder.state == .starting && recorder.starts.count == 1)
        try input.fnTap(11.3, 11.4)
        try await input.waitForEvents(8)
        #expect(recorder.state == .idle && recorder.cancellations == 1)
    }

    @Test func holdDuringStartupNeverStopsAReplacementTake() async throws {
        let recorder = DoubleTapRecorder()
        let input = try Input(.doubleTap, handler: recorder.handler())
        try input.fnTap(10, 10.1)
        try input.fnTap(10.18, 10.31)
        try input.send(kVK_Function, .maskSecondaryFn, at: 10.48)
        try await input.waitForEvents(5)
        let replacement = UUID()
        recorder.session = replacement
        recorder.state = .recording
        try input.send(kVK_Function, [], at: 17.9)
        try await input.waitForEvents(6)
        #expect(recorder.session == replacement && recorder.finishes == 0 && recorder.cancellations == 0)
    }

    @Test func guardAgainstAnExtraTapDoesNotDiscardARealHoldOnFastMicrophones() async throws {
        let recorder = DoubleTapRecorder()
        let input = try Input(.doubleTap, handler: recorder.handler())
        try input.fnTap(10, 10.1)
        try input.fnTap(10.18, 10.31)
        try await input.waitForEvents(4)
        recorder.state = .recording
        try input.fnTap(10.4, 10.95)
        try await input.waitForEvents(6)
        #expect(recorder.finishes == 1 && recorder.state == .idle)
    }

    @Test func doubleTapHoldSwitchAndAdjustableGapApplyWithoutRebinding() async throws {
        let recorder = DoubleTapRecorder()
        recorder.settings = RecordingDoubleTapSettings(holdEnabled: false, intervalTenths: 3)
        let input = try Input(.doubleTap, action: .secondaryRecording, handler: recorder.handler())
        try input.fnTap(10, 10.1)
        try input.fnTap(10.41, 10.5)
        try input.send(kVK_Function, .maskSecondaryFn, at: 10.65)
        try await input.waitForEvents(5)
        #expect(recorder.starts.isEmpty)
        try input.send(kVK_Function, [], at: 11.15)
        try await input.waitForEvents(6)
        #expect(recorder.starts.isEmpty)
        recorder.settings = RecordingDoubleTapSettings(holdEnabled: false, intervalTenths: 12)
        try input.fnTap(12, 12.1)
        try input.send(kVK_Function, .maskSecondaryFn, at: 13.25)
        try await input.waitForEvents(9)
        #expect(recorder.starts.isEmpty)
        try input.send(kVK_Function, [], at: 13.4)
        try await input.waitForEvents(10)
        #expect(recorder.starts.count == 1 && recorder.state == .starting)
        recorder.state = .recording
        try input.fnTap(14.2, 14.28)
        try await input.waitForEvents(12)
        #expect(recorder.finishes == 1)
        recorder.settings = RecordingDoubleTapSettings()
        try input.fnTap(15, 15.05)
        try input.send(kVK_Function, .maskSecondaryFn, at: 15.3)
        try await input.waitForEvents(15)
        #expect(recorder.starts.count == 2)
        try input.send(kVK_Function, [], at: 15.4)
        try await input.waitForEvents(16)
        #expect(recorder.state == .starting && recorder.cancellations == 0)
    }

    @Test func doubleTapAcceptsQueuedReleaseAtConfirmationAndResetsOnMonitoringChange() async throws {
        let recorder = DoubleTapRecorder()
        let input = try Input(.doubleTap, handler: recorder.handler(), pressed: { _ in false })
        try input.fnTap(10, 10.1)
        try await input.waitForEvents(2)
        input.monitor.resetShortcutStates(for: [input.action])
        try input.fnTap(10.2, 10.3)
        try await input.waitForEvents(4)
        try input.send(kVK_Function, .maskSecondaryFn, at: 10.5)
        try await Task.sleep(for: .milliseconds(150))
        #expect(recorder.starts.isEmpty)
        try input.send(kVK_Function, [], at: 10.580)
        try await input.waitForEvents(6)
        #expect(recorder.starts.count == 1 && recorder.state == .starting)
    }

    @Test func doubleTapRejectsSoloHoldsAndInterveningKeysOrModifiers() async throws {
        let recorder = DoubleTapRecorder()
        let input = try Input(.doubleTap, handler: recorder.handler())
        try input.fnTap(10, 11)
        try input.fnTap(11.1, 11.2)
        try input.send(kVK_ANSI_A, [], .keyDown, at: 11.3)
        try input.send(kVK_ANSI_A, [], .keyUp, at: 11.4)
        try input.fnTap(11.5, 11.6)
        try input.send(kVK_Shift, .maskShift, at: 11.7)
        try input.send(kVK_Shift, [], at: 11.8)
        try input.fnTap(11.9, 12)
        try input.send(kVK_Function, .maskSecondaryFn, at: 12.1)
        try input.send(kVK_Option, [.maskSecondaryFn, .maskAlternate], at: 12.12)
        try input.send(kVK_Option, .maskSecondaryFn, at: 12.14)
        try input.send(kVK_Function, [], at: 12.16)
        try input.fnTap(12.2, 12.3)
        try await input.waitForEvents(10)
        #expect(recorder.starts.isEmpty)
        try input.send(kVK_Function, .maskSecondaryFn, at: 12.4)
        try await input.waitForEvents(11)
        #expect(recorder.starts.count == 1)
        try input.send(kVK_ANSI_A, .maskSecondaryFn, .keyDown, at: 12.6)
        try input.send(kVK_Function, [], at: 12.7)
        try await input.waitForEvents(12)
        #expect(recorder.state == .idle && recorder.cancellations == 1 && recorder.finishes == 0)
    }

    @Test func fnHoldConfirmsBeforeTheOldDelayWithoutFiringImmediately() async throws {
        var delays: [TimeInterval] = []
        for _ in 0..<7 {
            let input = try Input(action: .mode(UUID()))
            let start = ProcessInfo.processInfo.systemUptime
            try input.send(kVK_Function, .maskSecondaryFn, at: start)
            try await input.waitForDown()
            let down = try #require(input.firstDownUptime)
            delays.append(down - start)
            try input.send(kVK_Function, [], at: down + 0.5)
        }
        // Measure delivery on the main actor, excluding the polling interval and audio hardware.
        let median = delays.sorted()[delays.count / 2]
        print("Fn confirmation (7 synthetic holds), median ms =", median * 1000)
        #expect(median >= 0.070 && median < 0.180)
    }

    @Test func hybridTapCrossingConfirmationStaysHandsFreeAndNextClickStops() async throws {
        var state: RecordingState = .idle
        var toggles = 0
        let handler = RecordingShortcutModeHandler(
            canHandleShortcutAction: { true },
            isRecorderVisible: { state != .idle },
            recordingState: { state },
            isShortcutHeld: { _ in false },
            finishHeldRecording: { Issue.record("unexpected hold finish") },
            toggleRecorderPanel: { _ in
                toggles += 1
                state = state == .idle ? .starting : .idle
            },
            cancelRecording: { Issue.record("unexpected interruption") }
        )
        let input = try Input(.hybrid, action: .mode(UUID()), handler: handler)
        try input.send(kVK_Function, .maskSecondaryFn, at: 10)
        try await input.waitForDown()
        try input.send(kVK_Function, [], at: 10.150)
        for _ in 0..<20 where input.events.count < 2 { await Task.yield() }
        #expect(state == .starting && toggles == 1)
        state = .recording
        try input.send(kVK_Function, .maskSecondaryFn, at: 12)
        try input.send(kVK_Function, [], at: 12.040)
        for _ in 0..<20 where input.events.count < 4 { await Task.yield() }
        #expect(state == .idle && toggles == 2)
        #expect(input.events == ["down", "up", "down", "up"])
    }

    @Test func chordBeforeConfirmationNeverStartsOrRearms() async throws {
        let input = try Input(action: .mode(UUID()))
        try input.send(kVK_Function, .maskSecondaryFn)
        #expect(try !input.send(kVK_ANSI_A, .maskSecondaryFn, .keyDown))
        try input.send(kVK_ANSI_A, .maskSecondaryFn, .keyUp)
        try await Task.sleep(for: .milliseconds(300))
        #expect(input.events.isEmpty)
        try input.send(kVK_Function, [])
        try input.send(kVK_Function, .maskSecondaryFn)
        try input.send(kVK_Shift, [.maskSecondaryFn, .maskShift])
        try input.send(kVK_Shift, .maskSecondaryFn)
        try await Task.sleep(for: .milliseconds(300))
        try input.send(kVK_Function, [])
        await Task.yield()
        #expect(input.events.isEmpty)
        // A new, clean press starts once and uses the physical down timestamp.
        try input.send(kVK_Function, .maskSecondaryFn, at: 102)
        try await input.waitForDown()
        try input.send(kVK_Function, [], at: 103)
        try await Task.sleep(for: .milliseconds(30))
        #expect(input.events == ["down", "up"])
        #expect(input.times == [102, 103])
    }

    @Test func preHeldKeyQuickTapResetAndMissingPhysicalHoldCannotStart() async throws {
        let input = try Input()
        try input.send(kVK_ANSI_A, [], .keyDown)
        try input.send(kVK_Function, .maskSecondaryFn)
        try input.send(kVK_ANSI_A, .maskSecondaryFn, .keyUp)
        let short = try Input()
        try short.send(kVK_Function, .maskSecondaryFn)
        try short.send(kVK_Function, [])
        let reset = try Input()
        try reset.send(kVK_Function, .maskSecondaryFn)
        reset.monitor.resetShortcutStates(for: [reset.action])
        let lost = try Input(pressed: { _ in false })
        try lost.send(kVK_Function, .maskSecondaryFn)
        try await Task.sleep(for: .milliseconds(350))
        #expect([input, short, reset, lost].allSatisfy { $0.events.isEmpty })
    }

    @Test func earlyAdditionalKeyAlsoBlocksKeyboardPushToTalk() async throws {
        let input = try Input(action: .secondaryRecording, shortcut: .key(keyCode: UInt16(kVK_Space), modifierFlags: .control))
        #expect(try input.send(kVK_Space, .maskControl, .keyDown))
        #expect(try !input.send(kVK_ANSI_B, .maskControl, .keyDown))
        try await Task.sleep(for: .milliseconds(300))
        try input.send(kVK_Space, .maskControl, .keyUp)
        await Task.yield()
        #expect(input.events.isEmpty)
    }

    @Test func lateUnboundKeyOrModifierInterruptsExactlyOnce() async throws {
        let letter = try Input()
        let modifier = try Input()
        try letter.send(kVK_Function, .maskSecondaryFn)
        try modifier.send(kVK_Function, .maskSecondaryFn)
        try await letter.waitForDown()
        try await modifier.waitForDown()
        #expect(try !letter.send(kVK_ANSI_B, .maskSecondaryFn, .keyDown, at: 107))
        try letter.send(kVK_ANSI_B, .maskSecondaryFn, .keyDown, at: 108)
        try modifier.send(kVK_Shift, [.maskShift, .maskSecondaryFn], at: 107)
        for input in [letter, modifier] {
            try input.send(kVK_Function, [], at: 109)
            try await Task.sleep(for: .milliseconds(30))
            #expect(input.events == ["down", "interrupt"])
            #expect(input.times == [100, 100])
        }
    }

    @Test func liveOptionNumberIsAllowedButUnfinishedChordCancels() async throws {
        let panel = try Input(nil, action: .recorderPanelMode(0), shortcut: ShortcutAction.recordingModeShortcuts[0])
        let input = try Input(panel: panel)
        try input.send(kVK_Function, .maskSecondaryFn)
        try await input.waitForDown()
        let chord: CGEventFlags = [.maskSecondaryFn, .maskAlternate]
        try input.send(kVK_Option, chord)
        #expect(try input.send(kVK_ANSI_1, chord, .keyDown))
        #expect(try input.send(kVK_ANSI_1, chord, .keyUp))
        try input.send(kVK_Option, .maskSecondaryFn)
        try input.send(kVK_Function, [])
        try await Task.sleep(for: .milliseconds(30))
        #expect(panel.events == ["down", "up"])
        #expect(input.events == ["down", "up"])

        let second = try Input(panel: panel)
        try second.send(kVK_Function, .maskSecondaryFn)
        try await second.waitForDown()
        try second.send(kVK_Option, chord)
        try second.send(kVK_Function, .maskAlternate)
        try second.send(kVK_Option, [])
        try await Task.sleep(for: .milliseconds(30))
        #expect(second.events == ["down", "interrupt"])
    }

    @Test func interruptionOnlyCancelsTheSessionStartedByThisPress() async {
        var session: UUID?
        var starts = 0
        var cancellations = 0
        let handler = RecordingShortcutModeHandler(
            canHandleShortcutAction: { true },
            isRecorderVisible: { session != nil },
            recordingState: { session == nil ? .idle : .recording },
            recordingStartID: { session },
            isShortcutHeld: { _ in false },
            finishHeldRecording: { Issue.record("unexpected finish") },
            toggleRecorderPanel: { _ in
                starts += 1
                session = UUID()
            },
            cancelRecording: {
                cancellations += 1
                session = nil
            }
        )
        let action = ShortcutAction.mode(UUID())
        await handler.handleShortcutDown(action: action, eventTime: 1, mode: .pushToTalk)
        await handler.handleInterruption(action: action, pressedAt: 1)
        await handler.handleShortcutUp(action: action, eventTime: 4, mode: .pushToTalk)
        #expect(session == nil && cancellations == 1 && starts == 1)

        await handler.handleShortcutDown(action: action, eventTime: 5, mode: .pushToTalk)
        let replacement = UUID()
        session = replacement
        await handler.handleInterruption(action: action, pressedAt: 5)
        await handler.handleShortcutUp(action: action, eventTime: 8, mode: .pushToTalk)
        #expect(session == replacement && cancellations == 1 && starts == 2)

        await handler.handleShortcutDown(action: action, eventTime: 9, mode: .pushToTalk)
        await handler.handleInterruption(action: action, pressedAt: 9)
        await handler.handleShortcutUp(action: action, eventTime: 10, mode: .pushToTalk)
        #expect(session == replacement && cancellations == 1 && starts == 2)
    }

    @Test func tapGesturesStillAcceptCleanFnAndIgnoreGlobeEcho() async throws {
        for mode in [RecordingShortcutManager.Mode.hybrid, .toggle, .doubleTap] {
            let input = try Input(mode)
            try input.send(kVK_Function, .maskSecondaryFn)
            try input.send(kVK_ANSI_A, .maskSecondaryFn, .keyDown)
            try input.send(kVK_Function, [])
            try input.send(kVK_ANSI_A, [], .keyUp)
            try input.send(kVK_Function, .maskSecondaryFn, at: 101)
            try input.send(Int(Shortcut.globeKeyCode), .maskSecondaryFn, .keyDown)
            try input.send(Int(Shortcut.globeKeyCode), [], .keyUp)
            try input.send(kVK_Function, [], at: 101.125)
            try await Task.sleep(for: .milliseconds(30))
            #expect(input.events == ["down", "up"])
            #expect(input.times == [101, 101.125])
        }
    }
}
