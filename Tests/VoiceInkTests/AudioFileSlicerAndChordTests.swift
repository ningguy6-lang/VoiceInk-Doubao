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
        var fakeTap: FakeShortcutEventTap?
        var triggeredActions: [ShortcutAction] = []

        let monitor = ShortcutMonitor(
            owner: "chord-test",
            makeEventTap: { _, handler in
                let tap = FakeShortcutEventTap(handler: handler)
                fakeTap = tap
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
        let tap = try #require(fakeTap)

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
