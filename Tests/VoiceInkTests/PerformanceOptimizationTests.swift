// SPDX-License-Identifier: GPL-3.0-or-later
// Added for this modified fork of Beingpax/VoiceInk on 2026-12-04.
// Licensed under the GNU General Public License v3.0 (see LICENSE).

import AVFoundation
import Carbon.HIToolbox
import Foundation
import Testing
@testable import VoiceInk

struct PerformanceOptimizationTests {
    @Test func shortcutStoreCacheConsistencyAndSpeedup() {
        let testModeID = UUID()
        let action = ShortcutAction.mode(testModeID)
        let sampleShortcut = Shortcut.key(keyCode: UInt16(kVK_ANSI_K), modifierFlags: [.option])
        defer { ShortcutStore.removeShortcutStorage(for: action) }

        ShortcutStore.removeShortcutStorage(for: action)
        #expect(ShortcutStore.shortcut(for: action) == nil)
        #expect(!ShortcutStore.isShortcutCleared(for: action))

        ShortcutStore.setShortcut(sampleShortcut, for: action)
        #expect(ShortcutStore.shortcut(for: action) == sampleShortcut)
        #expect(!ShortcutStore.isShortcutCleared(for: action))

        let iterations = 2_000
        let uncachedStart = CFAbsoluteTimeGetCurrent()
        for _ in 0..<iterations {
            _ = ShortcutStore.rawShortcut(for: action)
        }
        let uncachedElapsed = CFAbsoluteTimeGetCurrent() - uncachedStart

        let cachedStart = CFAbsoluteTimeGetCurrent()
        for _ in 0..<iterations {
            _ = ShortcutStore.shortcut(for: action)
        }
        let cachedElapsed = CFAbsoluteTimeGetCurrent() - cachedStart

        let reductionPct = uncachedElapsed > 0 ? (1.0 - cachedElapsed / uncachedElapsed) * 100.0 : 0
        print(
            String(
                format: "[Perf] ShortcutStore (%d lookups): uncached=%.3fms cached=%.3fms reduction=%.1f%%",
                iterations, uncachedElapsed * 1000, cachedElapsed * 1000, reductionPct
            )
        )
        #expect(cachedElapsed < uncachedElapsed)

        ShortcutStore.setShortcut(nil, for: action)
        #expect(ShortcutStore.shortcut(for: action) == nil)
        #expect(ShortcutStore.isShortcutCleared(for: action))

        ShortcutStore.removeShortcutStorage(for: action)
        #expect(ShortcutStore.shortcut(for: action) == nil)
        #expect(!ShortcutStore.isShortcutCleared(for: action))
    }

    @Test @MainActor func usableModelsCacheInvalidatesAutomaticallyOnKeyChangeAndSpeedsUpLookups() {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("voiceink-perf-models-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let whisperManager = WhisperModelManager(modelsDirectory: tempDir)
        let fluidManager = FluidAudioModelManager()
        let manager = TranscriptionModelManager(
            whisperModelManager: whisperManager,
            fluidAudioModelManager: fluidManager
        )

        let originalDoubaoKey = APIKeyManager.shared.getAPIKey(forProvider: "Doubao")
        defer {
            if let originalDoubaoKey {
                APIKeyManager.shared.saveAPIKey(originalDoubaoKey, forProvider: "Doubao")
            } else {
                APIKeyManager.shared.deleteAPIKey(forProvider: "Doubao")
            }
        }

        APIKeyManager.shared.deleteAPIKey(forProvider: "Doubao")
        let withoutKey = manager.usableModels.contains { $0.name == DoubaoProvider.seedASRResourceID }
        #expect(!withoutKey)

        APIKeyManager.shared.saveAPIKey("perf-test-app|perf-test-token", forProvider: "Doubao")
        let withKey = manager.usableModels.contains { $0.name == DoubaoProvider.seedASRResourceID }
        #expect(withKey)

        let iterations = 80
        let uncachedStart = CFAbsoluteTimeGetCurrent()
        for _ in 0..<iterations {
            manager.invalidateUsableModelsCache()
            _ = manager.usableModels.count
        }
        let uncachedElapsed = CFAbsoluteTimeGetCurrent() - uncachedStart

        let cachedStart = CFAbsoluteTimeGetCurrent()
        for _ in 0..<iterations {
            _ = manager.usableModels.count
        }
        let cachedElapsed = CFAbsoluteTimeGetCurrent() - cachedStart

        let reductionPct = uncachedElapsed > 0 ? (1.0 - cachedElapsed / uncachedElapsed) * 100.0 : 0
        print(
            String(
                format: "[Perf] usableModels (%d calls): uncached=%.3fms cached=%.3fms reduction=%.1f%%",
                iterations, uncachedElapsed * 1000, cachedElapsed * 1000, reductionPct
            )
        )
        #expect(cachedElapsed < uncachedElapsed)
    }

    @Test func chronologicalWindowCacheMatchesCalendarAndSpeedsUpAggregation() {
        let calendar = DashboardPeriodWindows.dashboardCalendar()
        let baseDate = Date(timeIntervalSince1970: 1_760_000_000)
        // 5,000 chronological timestamps spaced ~5 minutes apart (~17 days).
        let timestamps = (0..<5_000).map { baseDate.addingTimeInterval(Double($0) * 300) }

        let uncachedStart = CFAbsoluteTimeGetCurrent()
        var naiveHoursSum = 0
        var naiveDays = Set<Date>()
        for ts in timestamps {
            naiveDays.insert(calendar.startOfDay(for: ts))
            naiveHoursSum += calendar.component(.hour, from: ts)
        }
        let uncachedElapsed = CFAbsoluteTimeGetCurrent() - uncachedStart

        let cachedStart = CFAbsoluteTimeGetCurrent()
        var cachedHoursSum = 0
        var cachedDays = Set<Date>()
        var dayStart = Date.distantPast
        var dayStartRef: TimeInterval = .infinity
        var dayEndRef: TimeInterval = -.infinity
        var hourStartRef: TimeInterval = .infinity
        var hourEndRef: TimeInterval = -.infinity
        var hourComp = 0

        for ts in timestamps {
            let tsRef = ts.timeIntervalSinceReferenceDate
            if !(tsRef >= dayStartRef && tsRef < dayEndRef) {
                if let interval = calendar.dateInterval(of: .day, for: ts) {
                    dayStart = interval.start
                    dayStartRef = interval.start.timeIntervalSinceReferenceDate
                    dayEndRef = interval.end.timeIntervalSinceReferenceDate
                }
            }
            if !(tsRef >= hourStartRef && tsRef < hourEndRef) {
                if let interval = calendar.dateInterval(of: .hour, for: ts) {
                    hourStartRef = interval.start.timeIntervalSinceReferenceDate
                    hourEndRef = interval.end.timeIntervalSinceReferenceDate
                    hourComp = calendar.component(.hour, from: interval.start)
                }
            }
            cachedDays.insert(dayStart)
            cachedHoursSum += hourComp
        }
        let cachedElapsed = CFAbsoluteTimeGetCurrent() - cachedStart

        #expect(naiveDays == cachedDays)
        #expect(naiveHoursSum == cachedHoursSum)
        let reductionPct = uncachedElapsed > 0 ? (1.0 - cachedElapsed / uncachedElapsed) * 100.0 : 0
        print(
            String(
                format: "[Perf] Calendar aggregation (5000 records): naive=%.3fms cached=%.3fms reduction=%.1f%%",
                uncachedElapsed * 1000, cachedElapsed * 1000, reductionPct
            )
        )
        #expect(cachedElapsed < uncachedElapsed)
    }

    @Test @MainActor func lightBackgroundModeLifecycleReleasesTransientCaches() {
        AppDefaults.registerDefaults()
        let lifecycle = MainWindowLifecycle.shared
        let previousState = lifecycle.isContentMounted
        defer {
            if previousState {
                lifecycle.markOpening()
            } else {
                lifecycle.markClosed()
            }
        }

        lifecycle.markOpening()
        #expect(lifecycle.isContentMounted)

        lifecycle.markClosed()
        #expect(!lifecycle.isContentMounted)

        ModeFormWarmupStore.shared.releaseTransientCaches()
        #expect(ModeFormWarmupStore.shared.installedApps.isEmpty)
        #expect(ModeFormWarmupStore.shared.snapshot.usableTranscriptionModels.isEmpty)
    }

    @Test @MainActor func selectedTextAbortsImmediatelyWhenMenuCopyDisabled() async {
        final class StubPasteboard: SelectionPasteboard {
            var changeCount = 1
            var captureCalls = 0
            func capture() -> ClipboardSnapshot? {
                captureCalls += 1
                return nil
            }
            func readText() -> String? { nil }
            func markTransient(ifUnchangedSince changeCount: Int) -> ClipboardWriteResult { .complete(changeCount: changeCount) }
            func restore(_ snapshot: ClipboardSnapshot, ifUnchangedSince changeCount: Int) -> ClipboardWriteResult {
                .complete(changeCount: changeCount)
            }
        }

        var postCopyCalled = false
        var waitCalls = 0
        let pasteboard = StubPasteboard()
        let environment = SelectedTextCaptureEnvironment(
            hasAccessibilityPermission: { true },
            frontmostProcessID: { 99999 },
            currentProcessID: 1,
            readSelection: { _ in .unavailable },
            postCopy: { _ in
                postCopyCalled = true
                return true
            },
            uptime: { ProcessInfo.processInfo.systemUptime },
            waitForClipboardChange: { waitCalls += 1 },
            copyWait: 0.5,
            findMenuCopy: { _ in .disabled }
        )

        let start = CFAbsoluteTimeGetCurrent()
        let capture = SelectedTextCapture(environment: environment, pasteboard: pasteboard)
        let text = await capture.fetchSelectedText()
        let elapsedMs = (CFAbsoluteTimeGetCurrent() - start) * 1000

        #expect(text == nil)
        #expect(!postCopyCalled)
        #expect(waitCalls == 0)
        #expect(pasteboard.captureCalls == 0)
        print(String(format: "[Perf] SelectedText disabled Edit>Copy abort: %.3fms (saved ~500ms)", elapsedMs))
        #expect(elapsedMs < 50)
    }

    @Test @MainActor func singleModelUsabilityMatchesFullCatalogAndRunsFaster() {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("voiceink-perf-o1-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let whisperManager = WhisperModelManager(modelsDirectory: tempDir)
        let fluidManager = FluidAudioModelManager()
        let manager = TranscriptionModelManager(
            whisperModelManager: whisperManager,
            fluidAudioModelManager: fluidManager
        )
        guard let target = manager.allAvailableModels.first(where: { $0.name == DoubaoProvider.seedASRResourceID })
        else {
            Issue.record("Doubao Seed ASR model missing from catalog")
            return
        }

        let expected = manager.usableModels.contains { $0.selectionKey == target.selectionKey }
        #expect(manager.isModelUsable(target) == expected)

        let iterations = 40
        let fullScanStart = CFAbsoluteTimeGetCurrent()
        for _ in 0..<iterations {
            manager.invalidateUsableModelsCache()
            _ = manager.usableModels.contains { $0.selectionKey == target.selectionKey }
        }
        let fullScanMs = (CFAbsoluteTimeGetCurrent() - fullScanStart) * 1000

        let singleCheckStart = CFAbsoluteTimeGetCurrent()
        for _ in 0..<iterations {
            _ = manager.isModelUsable(target)
        }
        let singleCheckMs = (CFAbsoluteTimeGetCurrent() - singleCheckStart) * 1000

        print(
            String(
                format: "[Perf] Single-model usability (%d cold checks): fullScan=%.3fms o1Check=%.3fms",
                iterations, fullScanMs, singleCheckMs
            )
        )
        #expect(singleCheckMs < fullScanMs)
    }

    @Test func fastWAVHeaderDurationAndZeroTranscodeSlicerSpeed() async throws {
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("voiceink-perf-10s-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: tempURL) }

        let sampleRate: UInt32 = 16_000
        let durationSeconds = 10
        let frameCount = Int(sampleRate) * durationSeconds
        let pcmByteCount = frameCount * 2

        var wav = Data(capacity: 44 + pcmByteCount)
        func appendLE16(_ v: UInt16) {
            var le = v.littleEndian
            withUnsafeBytes(of: &le) { wav.append(contentsOf: $0) }
        }
        func appendLE32(_ v: UInt32) {
            var le = v.littleEndian
            withUnsafeBytes(of: &le) { wav.append(contentsOf: $0) }
        }
        wav.append(contentsOf: [0x52, 0x49, 0x46, 0x46])
        appendLE32(UInt32(36 + pcmByteCount))
        wav.append(contentsOf: [0x57, 0x41, 0x56, 0x45])
        wav.append(contentsOf: [0x66, 0x6D, 0x74, 0x20])
        appendLE32(16)
        appendLE16(1)
        appendLE16(1)
        appendLE32(sampleRate)
        appendLE32(sampleRate * 2)
        appendLE16(2)
        appendLE16(16)
        wav.append(contentsOf: [0x64, 0x61, 0x74, 0x61])
        appendLE32(UInt32(pcmByteCount))
        wav.append(Data(count: pcmByteCount))
        try wav.write(to: tempURL)

        let avStart = CFAbsoluteTimeGetCurrent()
        let avAsset = AVURLAsset(url: tempURL)
        let avDuration = CMTimeGetSeconds(try await avAsset.load(.duration))
        let avMs = (CFAbsoluteTimeGetCurrent() - avStart) * 1000

        let fastStart = CFAbsoluteTimeGetCurrent()
        let fastDuration = try #require(AudioFileSlicer.fastWAVDurationSeconds(at: tempURL))
        let fastMs = (CFAbsoluteTimeGetCurrent() - fastStart) * 1000

        #expect(abs(fastDuration - avDuration) < 0.001)

        let sliceStart = CFAbsoluteTimeGetCurrent()
        let sliced = try AudioFileSlicer.sliceWAV(at: tempURL, splitAtSeconds: 6.5)
        let sliceMs = (CFAbsoluteTimeGetCurrent() - sliceStart) * 1000
        defer { sliced.cleanupTemporaryFiles() }

        #expect(sliced.leadingURL != nil)
        #expect(sliced.trailingURL != nil)
        if let leadingURL = sliced.leadingURL, let trailingURL = sliced.trailingURL {
            #expect(abs((AudioFileSlicer.fastWAVDurationSeconds(at: leadingURL) ?? 0) - 6.5) < 0.01)
            #expect(abs((AudioFileSlicer.fastWAVDurationSeconds(at: trailingURL) ?? 0) - 3.5) < 0.01)
        }
        print(
            String(
                format: "[Perf] 10s WAV duration: AVURLAsset=%.3fms fastHeader=%.3fms | sliceWAV=%.3fms",
                avMs, fastMs, sliceMs
            )
        )
        #expect(fastMs < avMs)
    }

    @Test func doubaoAudioFrameSkipsZlibCompressionWhileJSONKeepsGzip() {
        let pcm = Data(repeating: 0x3A, count: 3_200)
        let audioFrame = DoubaoSAUCProtocol.buildAudioRequest(sequence: 2, audioData: pcm, isLast: false)
        // Byte 2 low nibble is compression: 0x0 = compressionNone, 0x1 = compressionGzip.
        #expect((audioFrame[2] & 0x0F) == DoubaoSAUCProtocol.compressionNone)
        #expect(audioFrame.count == 12 + pcm.count)

        let json = Data("{\"audio\":{\"format\":\"pcm\"}}".utf8)
        let initFrame = DoubaoSAUCProtocol.buildFullClientRequest(sequence: 1, jsonPayload: json)
        #expect((initFrame[2] & 0x0F) == DoubaoSAUCProtocol.compressionGzip)
    }

    @Test func precompiledOutputFilterAndCachedParagraphFormatterBenchmark() {
        let sample = "<TAG>noise</TAG> Hello [applause]   world, um, this is a fast test. Second sentence here! Third sentence here? Fourth sentence right now. Fifth sentence to test chunking."
        let filtered = TranscriptionOutputFilter.filter(sample, language: "en")
        #expect(!filtered.contains("noise"))
        #expect(!filtered.contains("[applause]"))
        #expect(!filtered.contains("  "))

        let start = CFAbsoluteTimeGetCurrent()
        for _ in 0..<200 {
            let clean = TranscriptionOutputFilter.filter(sample, language: "en")
            _ = ParagraphFormatter.format(clean)
        }
        let elapsedMs = (CFAbsoluteTimeGetCurrent() - start) * 1000
        print(String(format: "[Perf] OutputFilter + ParagraphFormatter (200 iterations): %.2fms", elapsedMs))
    }

    @Test func recordButtonSeparatesConnectingFromLiveRecording() {
        #expect(RecorderRecordButton.visualState(for: .idle) == .ready)
        #expect(RecorderRecordButton.visualState(for: .busy) == .ready)
        #expect(RecorderRecordButton.visualState(for: .starting) == .connecting)
        #expect(RecorderRecordButton.visualState(for: .recording) == .recording)
        #expect(RecorderRecordButton.visualState(for: .transcribing) == .processing)
        #expect(RecorderRecordButton.visualState(for: .enhancing) == .processing)
    }

    @Test func bluetoothMicrophonePrewarmModeDefaultsAndMetadata() {
        let key = BluetoothMicrophonePrewarmMode.settingsKey
        let previous = UserDefaults.standard.object(forKey: key)
        defer {
            if let previous {
                UserDefaults.standard.set(previous, forKey: key)
            } else {
                UserDefaults.standard.removeObject(forKey: key)
            }
        }

        UserDefaults.standard.removeObject(forKey: key)
        AppDefaults.registerDefaults()
        #expect(BluetoothMicrophonePrewarmMode.current == .off)
        #expect(BluetoothMicrophonePrewarmMode.briefHoldDurationSeconds == 60)

        for mode in BluetoothMicrophonePrewarmMode.allCases {
            UserDefaults.standard.set(mode.rawValue, forKey: key)
            #expect(BluetoothMicrophonePrewarmMode.current == mode)
            #expect(!mode.displayTitle.isEmpty)
            #expect(!mode.summaryDescription.isEmpty)
        }
    }

    @Test func coreAudioRecorderStandbyStopIsIdempotentWhenIdle() {
        let recorder = CoreAudioRecorder()
        #expect(!recorder.isStandbyWarm)
        #expect(!recorder.isCurrentlyRecording)
        #expect(!recorder.stopRecording(keepStandby: true))
        recorder.stopStandby(teardown: true)
        #expect(!recorder.isStandbyWarm)
    }
}
