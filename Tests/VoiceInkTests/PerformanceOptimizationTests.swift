// SPDX-License-Identifier: GPL-3.0-or-later
// Added for this modified fork of Beingpax/VoiceInk on 2026-12-04.
// Licensed under the GNU General Public License v3.0 (see LICENSE).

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
}
