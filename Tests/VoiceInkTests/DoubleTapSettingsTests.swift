import AppKit
import SwiftUI
import SwiftData
import Carbon.HIToolbox
import XCTest
@testable import VoiceInk

final class DoubleTapSettingsTests: XCTestCase {
    @MainActor func testDoubleTapPreferencesAndSearch() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertTrue(RecordingDoubleTapSettings(defaults: defaults).holdEnabled)
        XCTAssertEqual(RecordingDoubleTapSettings(defaults: defaults).interval, 0.7)
        defaults.set(false, forKey: RecordingDoubleTapSettings.holdKey)
        defaults.set(15, forKey: RecordingDoubleTapSettings.intervalKey)
        XCTAssertFalse(RecordingDoubleTapSettings(defaults: defaults).holdEnabled)
        XCTAssertEqual(RecordingDoubleTapSettings(defaults: defaults).interval, 1.5)
        defaults.set(99, forKey: RecordingDoubleTapSettings.intervalKey)
        XCTAssertEqual(RecordingDoubleTapSettings(defaults: defaults).interval, 0.7)
        XCTAssertEqual(AppSearchIndex.results(for: "双击间隔", library: []).first?.destination, .shortcuts(.recording))
    }

    @MainActor func testLegacyLinksAndSearchOpenOneWorkspace() {
        let navigation = MainWindowNavigation()
        navigation.navigate(to: "Shortcuts")
        XCTAssertEqual(navigation.selectedView, .modes)
        XCTAssertEqual(navigation.shortcutPanel, .recording)
        navigation.openSearchResult(.init(.shortcuts, "指令切分", .shortcuts(.inSession)))
        XCTAssertEqual(navigation.shortcutPanel, .inSession)
        let id = UUID()
        navigation.openMode(id)
        XCTAssertNil(navigation.shortcutPanel)
        XCTAssertEqual(navigation.focusedModeId, id)
        navigation.openShortcuts(.reference)
        navigation.selectedView = .home
        XCTAssertNil(navigation.shortcutPanel)
        ViewType.assertSidebarItemsCoverAllCases()
    }

    @MainActor func testModeGestureInheritanceBackupAndCleanup() throws {
        let first = ShortcutAction.mode(UUID())
        let second = ShortcutAction.mode(UUID())
        let key = Shortcut.key(keyCode: UInt16(kVK_ANSI_J), modifierFlags: [.option, .control])
        let binding = RecordingGestureOverride(mode: .doubleTap,
            doubleTap: .init(holdEnabled: false, intervalTenths: 12))
        let actions = [first: key, second: Shortcut.rightCommand]
        defer { ShortcutStore.removeShortcutStorage(for: first) }
        ShortcutStore.setShortcut(key, for: first)
        XCTAssertEqual(ModeShortcutManager.recordingModes(for: actions, defaultMode: .toggle)[first], .toggle)
        ShortcutStore.setGesture(binding, for: first)
        let modes = ModeShortcutManager.recordingModes(for: actions, defaultMode: .pushToTalk)
        XCTAssertEqual(modes[first], .doubleTap)
        XCTAssertEqual(modes[second], .pushToTalk)
        XCTAssertEqual(ShortcutStore.gesture(for: first)?.doubleTap.interval, 1.2)
        XCTAssertNil(ShortcutStore.gesture(for: second))
        let backup = BackupFile(version: "1", customPrompts: [], modeConfigs: [], modeShortcuts: nil,
            vocabularyWords: nil, wordReplacements: nil, generalSettings: nil, customEmojis: nil,
            customCloudModels: nil, modeGestures: ["test": binding])
        let decoded = try JSONDecoder().decode(BackupFile.self, from: JSONEncoder().encode(backup))
        XCTAssertEqual(decoded.modeGestures?["test"], binding)
        XCTAssertNil(try JSONDecoder().decode(BackupFile.self, from: Data("{}".utf8)).modeGestures)
        ShortcutStore.setGesture(nil, for: first)
        XCTAssertEqual(ModeShortcutManager.recordingModes(for: actions, defaultMode: .hybrid)[first], .hybrid)
        XCTAssertEqual(ShortcutStore.shortcut(for: first), key)
        ShortcutStore.setGesture(binding, for: first)
        ShortcutStore.setShortcut(nil, for: first)
        XCTAssertNil(ShortcutStore.gesture(for: first))
    }

    @MainActor func testRecordingHandlerReadsTimingForThePressedMode() async throws {
        let action = ShortcutAction.mode(UUID())
        let other = ShortcutAction.mode(UUID())
        let firstKey = Shortcut.key(keyCode: UInt16(kVK_ANSI_J), modifierFlags: [.option, .control])
        let otherKey = Shortcut.key(keyCode: UInt16(kVK_ANSI_K), modifierFlags: [.option, .control])
        defer { [action, other].forEach { ShortcutStore.removeShortcutStorage(for: $0) } }
        ShortcutStore.setShortcut(firstKey, for: action)
        ShortcutStore.setShortcut(otherKey, for: other)
        ShortcutStore.setGesture(.init(mode: .doubleTap, doubleTap: .init(holdEnabled: false, intervalTenths: 12)), for: action)
        ShortcutStore.setGesture(.init(mode: .doubleTap, doubleTap: .init(holdEnabled: true, intervalTenths: 4)), for: other)
        var starts = 0
        let handler = RecordingShortcutModeHandler(
            canHandleShortcutAction: { true }, isRecorderVisible: { false }, recordingState: { .idle },
            isShortcutHeld: { _ in false }, finishHeldRecording: {}, toggleRecorderPanel: { _ in starts += 1 },
            cancelRecording: {}
        )
        for candidate in [other, action] {
            await handler.handleShortcutDown(action: candidate, eventTime: 10, mode: .doubleTap)
            await handler.handleShortcutUp(action: candidate, eventTime: 10.1, mode: .doubleTap)
            await handler.handleShortcutDown(action: candidate, eventTime: 11, mode: .doubleTap)
            XCTAssertEqual(starts, 0)
            await handler.handleShortcutUp(action: candidate, eventTime: 11.12, mode: .doubleTap)
            XCTAssertEqual(starts, candidate == action ? 1 : 0)
        }
    }

    @MainActor func testDoubleTapControlsRenderInShortcutSettings() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let modes = ["日常听写", "翻译为英文", "会议笔记"].map { ModeConfig(name: $0, isAIEnhancementEnabled: false) }
        var images = Set<Data>()
        for anchor in [ShortcutAnchor.recording, .inSession, .recent, .recording] {
            let enabled = images.isEmpty
            defaults.set(enabled, forKey: RecordingDoubleTapSettings.holdKey)
            defaults.set(enabled ? 7 : 12, forKey: RecordingDoubleTapSettings.intervalKey)
            let view = GlobalShortcutSettings(
                primaryGesture: .constant(.doubleTap), secondaryGesture: .constant(.toggle),
                configurations: modes, revision: 0, section: .constant(anchor),
                onChange: { _ in }, reorder: {}, close: {}
            ).defaultAppStorage(defaults)
            images.insert(try render(view, name: "Shortcuts-\(anchor)-\(enabled)", width: 464, height: 700))
        }
        XCTAssertEqual(images.count, 4)
    }

    @MainActor func testWorkspaceAtMinimumAndDefaultWidths() throws {
        let manager = ModeManager.shared
        let oldModes = manager.configurations
        let active = manager.activeConfiguration
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temp) }
        let whisper = WhisperModelManager(modelsDirectory: temp)
        let fluid = FluidAudioModelManager()
        let models = TranscriptionModelManager(whisperModelManager: whisper, fluidAudioModelManager: fluid)
        let storage = try ModelContainer(for: Transcription.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let ai = AIService()
        let enhancement = AIEnhancementService(aiService: ai, modelContext: storage.mainContext)
        let sample = ModeConfig(name: "日常听写", icon: .symbol("mic.fill"), isAIEnhancementEnabled: false,
                                selectedTranscriptionModelName: models.usableModels.first?.selectionKey, isDefault: true)
        let action = ShortcutAction.mode(sample.id)
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.set("doubleTap", forKey: "primaryRecordingShortcutMode")
        let saved = UserDefaults.standard.data(forKey: "modeConfigurationsV2")
        defer {
            manager.configurations = oldModes
            manager.activeConfiguration = active
            UserDefaults.standard.set(saved, forKey: "modeConfigurationsV2")
            ShortcutStore.removeShortcutStorage(for: action)
            defaults.removePersistentDomain(forName: suite)
        }
        manager.configurations = [sample,
            ModeConfig(name: "英文翻译", icon: .symbol("character.bubble"), isAIEnhancementEnabled: true),
            ModeConfig(name: "会议纪要", icon: .symbol("text.bubble"), isAIEnhancementEnabled: true),
            ModeConfig(name: "一个需要在小窗口里完整处理的很长的模式名称", isAIEnhancementEnabled: false),
            ModeConfig(name: "脚本", isAIEnhancementEnabled: false, isEnabled: false)]
        manager.activeConfiguration = sample
        ShortcutStore.setShortcut(.modifierOnly(keyCode: UInt16(kVK_Function), modifierFlags: .function), for: action)
        XCTAssertNotNil(ShortcutStore.shortcut(for: action))
        for dark in [false, true] {
            if dark { ShortcutStore.setGesture(.init(mode: .doubleTap, doubleTap: .init(holdEnabled: false, intervalTenths: 11)), for: action) }
            let view = ModeView()
                .environmentObject(MainWindowNavigation())
                .environmentObject(models).environmentObject(ai).environmentObject(enhancement)
                .defaultAppStorage(defaults)
            _ = try render(view, name: dark ? "Workspace-compact-dark" : "Workspace-light",
                           width: (dark ? AppWindowLayout.minimumWidth : AppWindowLayout.defaultWidth) - 212,
                           height: dark ? AppWindowLayout.minimumHeight : AppWindowLayout.defaultHeight, dark: dark)
        }
        _ = try render(ModeSettingsPanelView(modeManager: manager, onDismiss: {}),
                       name: "Workspace-order", width: 464, height: 700)
        let chord = Shortcut.key(keyCode: UInt16(kVK_Space), modifierFlags: [.control, .option, .command, .shift])
        ShortcutStore.setShortcut(chord, for: action)
        XCTAssertEqual(ShortcutStore.shortcut(for: action), chord)
        let longBinding = ModeView().environmentObject(MainWindowNavigation())
            .environmentObject(models).environmentObject(ai).environmentObject(enhancement)
            .defaultAppStorage(defaults)
        _ = try render(longBinding, name: "Workspace-long-key", width: 768, height: 700)
        ShortcutStore.setShortcut(nil, for: action)
        let unbound = ModeView().environmentObject(MainWindowNavigation())
            .environmentObject(models).environmentObject(ai).environmentObject(enhancement)
            .defaultAppStorage(defaults)
        _ = try render(unbound, name: "Workspace-unbound", width: 768, height: 700)

        let blueprint = QuickModeBlueprint.translateToEnglish
        let translation = ModeConfig(
            name: blueprint.defaultName, icon: blueprint.icon, isAIEnhancementEnabled: true,
            selectedPrompt: blueprint.promptId?.uuidString, selectedTranscriptionModelName: sample.selectedTranscriptionModelName,
            targetTranslationLanguage: blueprint.targetTranslationLanguage,
            customCommand: ModeCustomCommand(sourceKind: .scriptFile)
        )
        manager.configurations = [sample, translation]
        let navigation = MainWindowNavigation()
        navigation.focusedModeId = translation.id
        let probe = WorkspaceProbe()
        let workspace = ModeView().environmentObject(navigation)
            .environmentObject(models).environmentObject(ai).environmentObject(enhancement)
            .defaultAppStorage(defaults)
            .onPreferenceChange(ModePreviewKey.self) { probe.preview = $0 }
            .overlayPreferenceValue(WorkflowOptionBounds.self) { anchors in
                GeometryReader { proxy in
                    if let anchor = anchors[.customScript] {
                        Color.clear.allowsHitTesting(false)
                            .onChange(of: proxy[anchor], initial: true) { _, rect in probe.button = rect }
                    }
                }
            }
        _ = try render(workspace, name: "Workspace-unsaved-script", width: 968, height: 760) { host in
            let window = try XCTUnwrap(host.window)
            window.alphaValue = 0
            window.orderBack(nil)
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.08))
            XCTAssertEqual(probe.preview?.name, translation.name)
            let rect = try XCTUnwrap(probe.button)
            let point = host.convert(CGPoint(x: rect.midX, y: rect.midY), to: nil)
            for eventType in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = try XCTUnwrap(NSEvent.mouseEvent(
                    with: eventType, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1
                ))
                window.sendEvent(event)
            }
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.32))
            host.layoutSubtreeIfNeeded()
            XCTAssertEqual(probe.preview?.id, translation.id)
            XCTAssertEqual(probe.preview?.name, "脚本文件")
            XCTAssertEqual(probe.preview?.icon, QuickModeBlueprint.customScript.icon)
            XCTAssertEqual(probe.preview?.isUnsaved, true)
            XCTAssertEqual(manager.getConfiguration(with: translation.id)?.workflowKind, .aiTranslate)
            XCTAssertEqual(manager.currentEffectiveConfiguration?.id, sample.id)
        }
        var personal = ModeConfigDraft(mode: .edit(translation), modeManager: manager)
        personal.customName = "客户回信"
        _ = try render(ModeNameEditor(draft: personal, modes: manager.configurations, onChange: { _ in }),
                       name: "Workspace-rename", width: 340, height: 190)
        let editor = ModePipelineEditorView(mode: .addFromBlueprint(.reminder), modeManager: manager,
                                            onCreated: { _ in }, onCancelCreation: {}, onDuplicate: { _ in },
                                            onDelete: { _ in .notFound })
            .environmentObject(ModeFormWarmupStore.shared)
            .environmentObject(MainWindowNavigation()).environmentObject(models)
            .environmentObject(ai).environmentObject(enhancement).defaultAppStorage(defaults)
        _ = try render(editor, name: "Workspace-reminder", width: 968, height: 965)
        let actions = ModePipelineEditorView(mode: .addFromBlueprint(.smartActions), modeManager: manager,
                                             onCreated: { _ in }, onCancelCreation: {}, onDuplicate: { _ in },
                                             onDelete: { _ in .notFound })
            .environmentObject(ModeFormWarmupStore.shared)
            .environmentObject(MainWindowNavigation()).environmentObject(models)
            .environmentObject(ai).environmentObject(enhancement).defaultAppStorage(defaults)
        _ = try render(actions, name: "Workspace-actions", width: 968, height: 930)
        let alarm = VoiceAction(name: "设置闹钟", detail: "到点响铃",
                                command: .init(sourceKind: .appleShortcut, appleShortcutName: "测试指令",
                                               parameterSchema: .init(fields: [.init(key: "time", label: "时间", kind: .dateTime)])))
        let notes = VoiceAction(name: "记录灵感", command: .init(sourceKind: .scriptFile, scriptFilePath: "/tmp/demo.py"))
        let library = VoiceActionLibrary(actions: [.reminder, alarm, notes])
        _ = try render(VoiceActionLibraryEditor(library: .constant(library), modes: [], provider: nil, model: nil)
                        .padding(16).frame(maxHeight: .infinity).environmentObject(ai),
                       name: "Workspace-library", width: 398, height: 358)
        _ = try render(VoiceActionEditor(action: library.actions[0], library: library, save: { _ in }),
                       name: "Workspace-action-edit", width: 554, height: 630, dark: true)
        var batch = VoiceActionImport.shortcuts(["设置闹钟", "记录灵感", "日程安排", "查询天气", "开始专注"])
        batch.rows?[0].selected = true
        batch.rows?[3].selected = true
        _ = try render(VoiceActionImportView(source: batch, library: VoiceActionLibrary(), save: { _ in }),
                       name: "Workspace-batch", width: 560, height: 440)
        var mode = ModeConfigDraft(mode: .addFromBlueprint(.reminder), modeManager: manager).makeConfig(mode: .add)
        mode.useSelectedTextContext = true
        let runtime = ModeRuntimeResolver.currentEnhancementConfiguration(mode: mode, enhancementService: enhancement,
                                                                          aiService: ai)
        XCTAssertNil(runtime.prompt)
        XCTAssertFalse(runtime.useSelectedTextContext)
        XCTAssertNil(ModeRuntimeResolver.instructionEnhancementConfiguration(mode: mode, enhancementService: enhancement,
                                                                            aiService: ai))
        mode.actionLibrary = library
        mode.customCommand = nil
        let smart = ModeRuntimeResolver.currentEnhancementConfiguration(mode: mode, enhancementService: enhancement,
                                                                        aiService: ai)
        XCTAssertNil(smart.prompt)
        XCTAssertFalse(smart.useSelectedTextContext)
        XCTAssertNil(ModeRuntimeResolver.instructionEnhancementConfiguration(mode: mode, enhancementService: enhancement,
                                                                            aiService: ai))
        XCTAssertEqual(UserDefaults.standard.data(forKey: "modeConfigurationsV2"), saved,
                       "Opening the editor and changing keys must not rewrite the mode pipeline")
    }

    @MainActor func testReviewAndParameterEditorWithoutCallingAModelOrCreatingAReminder() throws {
        let request = try ScriptParameterRequest(schema: .reminder, transcript: "明天下午三点提醒我去银行")
        let command = ModeCustomCommand(command: ScriptReminder.source, parameterSchema: .reminder)
        let proposed = try request.parse(#"{"title":"去银行","time":"明天 15:00"}"#)
        _ = try render(ScriptParameterReview(command: command, proposal: proposed, actionName: "添加提醒事项", onCancel: {}),
                       name: "Workspace-auto-picked", width: 488, height: 390)
        _ = try render(ScriptParameterReview(command: command, proposal: proposed, onCancel: {},
                                             onConfirm: { _ in XCTFail("Rendering must never execute a script") }),
                       name: "Workspace-confirm", width: 488, height: 307)
        let partial = try request.parse(#"{"title":"去银行","time":null}"#)
        _ = try render(ScriptParameterReview(command: command, proposal: partial, onCancel: {},
                                             onConfirm: { _ in XCTFail("Missing values must not execute") }),
                       name: "Workspace-missing", width: 430, height: 300, dark: true)
        _ = try render(ScriptFieldEditor(schema: .reminder, apply: { _ in }),
                       name: "Workspace-fields", width: 536, height: 300)
    }

    private final class WorkspaceProbe {
        var button: CGRect?
        var preview: ModeEditorPreview?
    }

    @MainActor private func render<Content: View>(_ content: Content, name: String,
                                                 width: CGFloat, height: CGFloat, dark: Bool = false,
                                                 interact: ((NSView) throws -> Void)? = nil) throws -> Data {
        let view = content.background(Color(nsColor: .windowBackgroundColor))
            .environment(\.colorScheme, dark ? .dark : .light)
        let host = NSHostingView(rootView: view)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: height),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        defer { window.close() }
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        try interact?(host)
        XCTAssertEqual(host.bounds.width, width, accuracy: 1)
        let image = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: image)
        let png = try XCTUnwrap(image.representation(using: .png, properties: [:]))
        let snapshot = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
        snapshot.name = name
        snapshot.lifetime = .keepAlways
        add(snapshot)
        return png
    }
}
