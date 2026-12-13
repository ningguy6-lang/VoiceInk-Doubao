// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import CoreAudio
import SwiftData
import Testing
@testable import VoiceInk

@MainActor
struct UpstreamIntegrationTests {
    @Test func blankRecognitionCannotTriggerSpaceOrSend() {
        for text in ["", "  ", "\n\t\r\n", "\u{3000}"] {
            #expect(TranscriptionDelivery.pasteText(text, appendSpace: true) == nil)
            #expect(TranscriptionDelivery.pasteText(text, appendSpace: false) == nil)
        }
        #expect(TranscriptionDelivery.pasteText("  保留缩进", appendSpace: true) == "  保留缩进 ")
    }

    @Test func urlMayContainErrorAndScriptFailureCannotPassAsURL() throws {
        let address = "https://example.org/error?q=Error#errors"
        let result = try BrowserURLService.parseScriptOutput(Data((address + "\n").utf8), status: 0)
        #expect(result == address)
        #expect(throws: BrowserURLError.executionFailed) {
            _ = try BrowserURLService.parseScriptOutput(Data(address.utf8), status: 1)
        }
        #expect(throws: BrowserURLError.noActiveTab) {
            _ = try BrowserURLService.parseScriptOutput(Data(" \n".utf8), status: 0)
        }
    }

    @Test func permissionStatusAccountsForLimitedGrantsOnlyOnNewSystems() {
        #expect(ControlPermission.resolve(trusted: false, requiresScope: true, trustedForAllApps: true) == .notGranted)
        #expect(ControlPermission.resolve(trusted: true, requiresScope: false, trustedForAllApps: false) == .granted)
        #expect(ControlPermission.resolve(trusted: true, requiresScope: true, trustedForAllApps: false) == .chosenAppsOnly)
        #expect(ControlPermission.resolve(trusted: true, requiresScope: true, trustedForAllApps: true) == .granted)
    }

    @Test func onlyStoppedAudioOffersRestart() {
        let stopped = CoreAudioRecorderError.failedToSetDevice(status: kAudioHardwareNotRunningError)
        let unavailable = CoreAudioRecorderError.failedToStart(status: kAudioHardwareBadDeviceError)
        #expect(CoreAudioRecorderError.isAudioSystemNotRunning(stopped))
        #expect(!CoreAudioRecorderError.isAudioSystemNotRunning(unavailable))
        #expect(!CoreAudioRecorderError.isAudioSystemNotRunning(CancellationError()))
    }

    @Test func automaticCopyRequiresAnUnsentCurrentTranscription() {
        typealias Result = CursorPaster.PasteResult
        var writes: [String] = []
        func attempt(_ result: Result, text: String? = "本次转写", enabled: Bool = true, current: Bool = true) -> Bool {
            result.copyIfFailed(transcription: text, enabled: enabled, isCurrent: current) {
                writes.append($0)
                return true
            }
        }
        #expect(!attempt(.commandPosted))
        #expect(!attempt(.commandPartiallyPosted))
        #expect(!attempt(.interrupted))
        #expect(!attempt(.commandNotPosted, text: "  \n"))
        #expect(!attempt(.commandNotPosted, text: nil))
        #expect(!attempt(.commandNotPosted, current: false))
        #expect(!attempt(.commandNotPosted, enabled: false))
        #expect(writes.isEmpty)
        #expect(attempt(.commandNotPosted))
        #expect(writes == ["本次转写"])
        for result in [Result.commandNotPosted, .commandPartiallyPosted, .interrupted] {
            #expect(!CursorPaster.PasteOutcome(result: result).canSend)
        }
        let stale = CursorPaster.PasteOutcome(result: .commandPosted, targetPID: -1, requestID: UUID())
        #expect(!stale.canSend)
    }

    @Test func failureCopyReplacesOnlyAnIsolatedTestBoardWithPlainText() {
        let board = NSPasteboard(name: .init("VoiceInkTests.\(UUID())"))
        defer { board.releaseGlobally() }
        board.clearContents()
        board.setData(Data(repeating: 1, count: 128), forType: .png)
        #expect(ClipboardManager.write("测试", to: board, localOnly: true))
        #expect(board.string(forType: .string) == "测试")
        #expect(board.data(forType: .png) == nil)
    }

    @Test func cancelledDeliveryCannotWriteOrSend() async {
        let task = Task { @MainActor in
            withUnsafeCurrentTask { $0?.cancel() }
            var wrote = false
            let result = CursorPaster.PasteResult.commandNotPosted.copyIfFailed(
                transcription: "取消", enabled: true, isCurrent: true
            ) { _ in
                wrote = true
                return true
            }
            return result || wrote
        }
        let wrote = await task.value
        #expect(!wrote)
    }

    @Test func legacyPastePreferencesAlwaysResolveToTyping() throws {
        let suite = "VoiceInkTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        for raw in ["default", "appleScript", "unknown", "directTyping", "remoteTyping"] {
            defaults.set(raw, forKey: PasteMethod.userDefaultsKey)
            defaults.set(true, forKey: "useAppleScriptPaste")
            defaults.set(true, forKey: "restoreClipboardAfterPaste")
            PasteMethod.migrateLegacyUserDefaultIfNeeded(in: defaults)
            let expected: PasteMethod = raw == "remoteTyping" ? .remoteTyping : .directTyping
            #expect(PasteMethod.current(in: defaults) == expected)
            #expect(defaults.string(forKey: PasteMethod.userDefaultsKey) == expected.rawValue)
            #expect(defaults.object(forKey: "restoreClipboardAfterPaste") == nil)
        }
    }

    @Test func oldModeCannotReenableRemovedContextSources() throws {
        let mode = ModeConfig(name: "旧配置", isAIEnhancementEnabled: true)
        let encoded = try JSONEncoder().encode(mode)
        var old = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        old["useSelectedTextContext"] = nil
        old["useClipboardContext"] = true
        old["useScreenCapture"] = true
        let decoded = try JSONDecoder().decode(ModeConfig.self, from: JSONSerialization.data(withJSONObject: old))
        #expect(!decoded.useSelectedTextContext)
        let data = try JSONEncoder().encode(decoded)
        let saved = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(saved["useClipboardContext"] == nil)
        #expect(saved["useScreenCapture"] == nil)
        #expect(OnboardingPermissionKind.allCases == [.microphone, .accessibility])
    }

    @Test func unfilteredHistoryRequiresOptInAndHonorsImmediateCleanup() throws {
        let suite = "VoiceInkTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        func saved(_ raw: String) -> String? {
            Transcription.storedRawText(raw, processedText: "处理后", defaults: defaults)
        }
        #expect(saved("处理前") == nil)
        defaults.set(true, forKey: Transcription.rawHistoryKey)
        #expect(saved("处理前") == "处理前")
        #expect(saved("处理后") == nil)
        #expect(saved("  \n") == nil)
        defaults.set(true, forKey: CleanupSettingsKeys.isTranscriptionCleanupEnabled)
        defaults.set(0, forKey: CleanupSettingsKeys.transcriptionRetentionMinutes)
        #expect(saved("处理前") == nil)
        defaults.set(60, forKey: CleanupSettingsKeys.transcriptionRetentionMinutes)
        #expect(saved("处理前") == "处理前")
        let item = Transcription(text: "处理后", duration: 1)
        item.rawText = saved("处理前")
        item.markAsCanceledTranscription()
        #expect(item.rawText == nil)
    }

    @Test func existingHistoryMigratesWithoutInventingOriginalText() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = directory.appendingPathComponent("history.store")
        let id = UUID()
        try autoreleasepool {
            let container = try ModelContainer(for: LegacyHistory.Transcription.self,
                                               configurations: ModelConfiguration(url: store, cloudKitDatabase: .none))
            let item = LegacyHistory.Transcription()
            item.id = id
            item.text = "已有记录"
            item.enhancedText = "处理后的记录"
            item.modeName = "测试模式"
            container.mainContext.insert(item)
            try container.mainContext.save()
        }
        let container = try ModelContainer(for: Transcription.self,
                                           configurations: ModelConfiguration(url: store, cloudKitDatabase: .none))
        let records = try container.mainContext.fetch(FetchDescriptor<Transcription>())
        try #require(records.count == 1)
        let migrated = records[0]
        #expect(migrated.id == id)
        #expect(migrated.text == "已有记录")
        #expect(migrated.enhancedText == "处理后的记录")
        #expect(migrated.modeName == "测试模式")
        #expect(migrated.rawText == nil)
    }

    @Test func changesPreserveChineseGraphemesAndSpacing() throws {
        let lines = HistoryTextDiff.lines(from: "会议\r\n今天九点开会 👩🏽‍💻  好", to: "会议\n今天十点开会 👩🏽‍💻  好")
        try #require(lines.count == 2)
        #expect(lines[0].kind == .same)
        #expect(lines[1].kind == .changed)
        let changed = String(lines[1].text.characters)
        #expect(changed.hasPrefix("今天"))
        #expect(changed.contains("九") && changed.contains("十"))
        #expect(changed.hasSuffix("点开会 👩🏽‍💻  好"))
        #expect(changed.count == "今天九十点开会 👩🏽‍💻  好".count)
    }

    @Test func largeChangesFallBackToWholeRows() {
        let rows = HistoryTextDiff.lines(from: String(repeating: "甲", count: 3000),
                                        to: String(repeating: "乙", count: 3000))
        #expect(rows.map(\.kind) == [.removed, .added])
    }

    @Test func searchFindsControlsAndModeNamesWithoutIndexingUserText() {
        let id = UUID()
        let library = [AppSearchResult(.modes, "语音备忘", .mode(id))]
        func first(_ value: String) -> AppSearchDestination? {
            AppSearchIndex.results(for: value, library: library).first?.destination
        }
        #expect(first("录音 音量") == .audio(.sounds))
        #expect(first("WEBdav") == .settings(.general))
        #expect(first("原文") == .historySettings)
        #expect(first("语音备忘") == .mode(id))
        #expect(first("https://example.org/private-endpoint") == nil)
        #expect(first("以下是转写正文中的一句话") == nil)
        #expect(ViewType.resolve(destination: "Home") == .home)
        #expect(ViewType.resolve(destination: "Insights") == .insights)
    }

    @Test func localAndCloudModelCategoriesPreserveForkProviders() {
        #expect(ModelProvider.whisper.isLocalRecognition)
        #expect(!ModelProvider.doubao.isLocalRecognition)
        let catalog = ProviderDescriptor.catalog
        #expect(catalog.first?.providerKey.lowercased() == "doubao")
        #expect(catalog.first?.hasTranscription == true)
        #expect(catalog.contains { $0.providerKey.lowercased() == "deepseek" && $0.hasEnhancement })
        #expect(Set(catalog.map(\.id)).count == catalog.count)
    }

    @Test func volumesAreBoundedAndStoredIndependently() {
        #expect(CustomSoundManager.SoundType.start.volumeKey != CustomSoundManager.SoundType.stop.volumeKey)
        #expect(CustomSoundManager.clampedVolume(-1) == 0)
        #expect(CustomSoundManager.clampedVolume(0.34) == 0.34)
        #expect(CustomSoundManager.clampedVolume(2) == 1)
        #expect(CustomSoundManager.clampedVolume(.nan) == 1)
    }

    @Test func dashboardLoadsPeriodTotalsWithoutTranscriptions() async throws {
        let config = ModelConfiguration(isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: SessionMetric.self, configurations: config)
        for daysAgo in [0, 4, 9] {
            let timestamp = Calendar.current.date(byAdding: .day, value: -daysAgo, to: Date())!
            container.mainContext.insert(SessionMetric(
                transcriptionId: UUID(), timestamp: timestamp, wordCount: 120, audioDuration: 40,
                transcriptionModelName: "Test Model", transcriptionDuration: 2,
                speedFactor: 20, modeName: nil, aiEnhancementModelName: nil, enhancementDuration: nil
            ))
        }
        try container.mainContext.save()
        let stats = try await DashboardStatsLoader.load(from: container)
        #expect(stats.totals(for: .today).words == 120)
        #expect(stats.totals(for: .lastSevenDays).words == 240)
        #expect(stats.previousSevenDayWords == 120)
        #expect(stats.totalWords == 360)
        #expect(stats.productivity(for: .lastSevenDays).reduce(0) { $0 + $1.words } == 240)
        #expect(stats.modelUsage(for: .lastSevenDays).transcriptionModels.first?.sessionCount == 2)
    }
}

// Mirror the pre-v2.30 fork schema in a disposable store, never the user's database.
private enum LegacyHistory {
    @Model
    final class Transcription {
        var id: UUID = UUID()
        var text: String = ""
        var enhancedText: String?
        var timestamp: Date = Date()
        var duration: TimeInterval = 0
        var audioFileURL: String?
        var transcriptionModelName: String?
        var aiEnhancementModelName: String?
        var promptName: String?
        var transcriptionDuration: TimeInterval?
        var enhancementDuration: TimeInterval?
        var aiRequestSystemMessage: String?
        var aiRequestUserMessage: String?
        @Attribute(originalName: "powerModeName")
        var modeName: String?
        @Attribute(originalName: "powerModeEmoji")
        var modeEmoji: String?
        var transcriptionStatus: String?

        init() {}
    }
}
