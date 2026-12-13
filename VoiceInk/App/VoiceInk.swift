import AppIntents
import AppKit
import FluidAudio
import OSLog
import SwiftData
import SwiftUI

struct VoiceInkApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    let container: ModelContainer

    // Retain managers without re-evaluating the root App scenes on every recording, download, or AI state tick.
    // Child views observe them selectively via `@EnvironmentObject`.
    @State private var engine: VoiceInkEngine
    @State private var whisperModelManager: WhisperModelManager
    @State private var fluidAudioModelManager: FluidAudioModelManager
    @State private var transcriptionModelManager: TranscriptionModelManager
    @State private var recorderUIManager: RecorderUIManager
    @State private var recordingShortcutManager: RecordingShortcutManager
    @StateObject private var menuBarManager: MenuBarManager
    @State private var mainWindowNavigation = MainWindowNavigation.shared
    @StateObject private var mainWindowLifecycle = MainWindowLifecycle.shared
    @State private var aiService: AIService
    @State private var enhancementService: AIEnhancementService
    @State private var prewarmService: ModelPrewarmService
    @AppStorage(OnboardingSettings.completedV2Key) private var hasCompletedOnboardingV2 = false
    @State private var showMenuBarIcon = true
    @State private var didShowLaunchReminders = false

    private static let cachedMenuBarIcon: NSImage = {
        let image = (NSImage(named: "menuBarIcon") ?? NSImage()).copy() as? NSImage ?? NSImage()
        if image.size.width > 0, image.size.height > 0 {
            let ratio = image.size.height / image.size.width
            image.size = NSSize(width: 22 / ratio, height: 22)
        }
        return image
    }()

    init() {
        // Disable HTTP response caching — prevents API responses from being stored in Cache.db
        URLCache.shared = URLCache(memoryCapacity: 0, diskCapacity: 0)

        AppDefaults.registerDefaults()
        if let login = UserDefaults.standard.object(forKey: FullBackupSettings.restoredLoginPreference) as? Bool {
            LaunchAtLoginManager.shared.setEnabled(login)
            UserDefaults.standard.removeObject(forKey: FullBackupSettings.restoredLoginPreference)
        }
        StreamingKeysMigration.migrateSonioxV6()
        AppLanguagePreference.applyStored()
        AppAppearancePreference.applyStored()
        OnboardingV2Migration.prepareIfNeeded()

        let logger = Logger(subsystem: "com.prakashjoshipax.voiceink", category: "Initialization")
        // Keep existing model order stable; append new models after synced entities.
        let schema = Self.storageSchema
        let resolvedContainer: ModelContainer

        // Attempt 1: Try persistent storage
        do {
            resolvedContainer = try Self.createPersistentContainer(schema: schema, logger: logger)
        } catch let persistentError {
            // Attempt 2: Try in-memory storage
            do {
                resolvedContainer = try Self.createInMemoryContainer(schema: schema, logger: logger)
                logger.warning("Using in-memory storage as fallback. Data will not persist between sessions.")

                DispatchQueue.main.async {
                    let alert = NSAlert()
                    alert.messageText = String(localized: "Storage Warning")
                    alert.informativeText = String(
                        localized:
                            "VoiceInk couldn't access its storage location. Your transcriptions will not be saved between sessions."
                    )
                    alert.alertStyle = .warning
                    alert.addButton(withTitle: String(localized: "OK"))
                    alert.runModal()
                }
            } catch let memoryError {
                let persistentDetail = Self.fullErrorDescription(persistentError)
                let memoryDetail = Self.fullErrorDescription(memoryError)
                logger.critical(
                    "❌ All ModelContainer init attempts failed.\nPersistent:\n\(persistentDetail, privacy: .public)\nIn-memory:\n\(memoryDetail, privacy: .public)"
                )
                fatalError(
                    "VoiceInk failed to initialize storage.\nPersistent:\n\(persistentDetail)\nIn-memory:\n\(memoryDetail)"
                )
            }
        }

        container = resolvedContainer

        // Initialize services with proper sharing of instances
        let aiService = AIService()
        _aiService = State(initialValue: aiService)

        let enhancementService = AIEnhancementService(aiService: aiService, modelContext: resolvedContainer.mainContext)
        _enhancementService = State(initialValue: enhancementService)

        // 1. Create modelsDirectory URL
        let appSupportDirectory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("com.prakashjoshipax.VoiceInk")
        let modelsDirectory = appSupportDirectory.appendingPathComponent("WhisperModels")

        // 2. Create model managers
        let whisperModelManager = WhisperModelManager(modelsDirectory: modelsDirectory)
        let fluidAudioModelManager = FluidAudioModelManager()
        let transcriptionModelManager = TranscriptionModelManager(
            whisperModelManager: whisperModelManager,
            fluidAudioModelManager: fluidAudioModelManager,
            deferInitialModelLoad: true
        )

        // 3. Create UI manager
        let recorderUIManager = RecorderUIManager()

        // 4. Create engine
        let engine = VoiceInkEngine(
            modelContext: resolvedContainer.mainContext,
            whisperModelManager: whisperModelManager,
            transcriptionModelManager: transcriptionModelManager,
            enhancementService: enhancementService
        )

        // 5. Configure circular deps
        recorderUIManager.configure(engine: engine, recorder: engine.recorder)
        engine.recorderUIManager = recorderUIManager

        // 6. Initialize model state
        // Migration and refreshAllAvailableModels must run before restoring the saved selection so renamed keys are remapped.
        StreamingKeysMigration.run()
        whisperModelManager.createModelsDirectoryIfNeeded()
        whisperModelManager.loadAvailableModels()
        transcriptionModelManager.refreshAllAvailableModels()
        if transcriptionModelManager.currentTranscriptionModel == nil {
            transcriptionModelManager.loadCurrentTranscriptionModel()
        }

        _whisperModelManager = State(initialValue: whisperModelManager)
        _fluidAudioModelManager = State(initialValue: fluidAudioModelManager)
        _transcriptionModelManager = State(initialValue: transcriptionModelManager)
        _recorderUIManager = State(initialValue: recorderUIManager)
        _engine = State(initialValue: engine)

        // 7. Create other services that depend on engine
        let recordingShortcutManager = RecordingShortcutManager(engine: engine, recorderUIManager: recorderUIManager)
        _recordingShortcutManager = State(initialValue: recordingShortcutManager)

        let menuBarManager = MenuBarManager()
        _menuBarManager = StateObject(wrappedValue: menuBarManager)
        menuBarManager.configure(engine: engine)

        let prewarmService = ModelPrewarmService(
            transcriptionModelManager: transcriptionModelManager,
            serviceRegistry: engine.serviceRegistry
        )
        _prewarmService = State(initialValue: prewarmService)

        appDelegate.menuBarManager = menuBarManager
        appDelegate.onAppWillTerminate = { [weak engine, weak whisperModelManager] in
            Task { @MainActor in
                await engine?.cleanupResources()
                whisperModelManager?.unloadModel()
                AudioCleanupManager.shared.stopAutomaticCleanup()
            }
        }

        // Defer non-critical launch housekeeping until after the app finishes entering idle background mode.
        let mainContext = resolvedContainer.mainContext
        let statsMigrationTask = SessionMetricMigrationService.shared.runStatsMigrationIfNeeded(
            modelContainer: resolvedContainer)
        Task(priority: .utility) { @MainActor in
            // Warm sound players off the first hotkey press.
            _ = SoundManager.shared

            await AutoLearnService.shared.configure(modelContainer: resolvedContainer) { suggestions in
                AutoLearnSuggestionController.shared.update(suggestions)
            }

            // Only probe local Ollama at launch if Ollama is actively selected by user or an enabled mode.
            let usesOllama = aiService.selectedProvider == .ollama
                || ModeManager.shared.enabledConfigurations.contains { $0.selectedAIProvider == AIProvider.ollama.rawValue }
            if usesOllama {
                aiService.refreshOllamaAvailabilityInBackground()
            }
            await aiService.fetchOpenRouterModelsIfNeededForMigration()

            DictionaryService.cleanUpDictionaryContent(context: mainContext, source: "launch")
            AppShortcuts.updateAppShortcutParameters()

            await statsMigrationTask?.value
            TranscriptionAutoCleanupService.shared.startMonitoring(modelContext: mainContext)

            if !UserDefaults.standard.bool(forKey: CleanupSettingsKeys.isTranscriptionCleanupEnabled)
                && UserDefaults.standard.bool(forKey: CleanupSettingsKeys.isAudioCleanupEnabled)
            {
                await AudioCleanupManager.shared.runAutomaticCleanupIfNeeded(modelContext: mainContext)
                AudioCleanupManager.shared.startAutomaticCleanup(modelContext: mainContext)
            }

            let tokenBackfillTask = SessionMetricMigrationService.shared.runEnhancementTokenBackfillIfNeeded(
                modelContainer: resolvedContainer)
            await tokenBackfillTask?.value
        }
    }

    // MARK: - Container Creation Helpers

    nonisolated private static func fullErrorDescription(_ error: Error, depth: Int = 0) -> String {
        let ns = error as NSError
        let indent = String(repeating: "  ", count: depth)
        var lines: [String] = []
        lines.append("\(indent)[\(ns.domain) \(ns.code)] \(ns.localizedDescription)")
        for (key, value) in ns.userInfo {
            let keyStr = "\(key)"
            if keyStr == NSUnderlyingErrorKey || keyStr == "NSDetailedErrors" { continue }
            lines.append("\(indent)  \(keyStr): \(value)")
        }
        if let underlying = ns.userInfo[NSUnderlyingErrorKey] as? Error {
            lines.append("\(indent)  Underlying:")
            lines.append(fullErrorDescription(underlying, depth: depth + 2))
        }
        if let details = ns.userInfo["NSDetailedErrors"] as? [Error] {
            lines.append("\(indent)  DetailedErrors (\(details.count)):")
            for (i, detail) in details.enumerated() {
                lines.append("\(indent)    [\(i)]:")
                lines.append(fullErrorDescription(detail, depth: depth + 3))
            }
        }
        return lines.joined(separator: "\n")
    }

    nonisolated static var storageSchema: Schema {
        Schema([Transcription.self, VocabularyWord.self, WordReplacement.self, SessionMetric.self])
    }

    nonisolated static func createPersistentContainer(
        schema: Schema, logger: Logger, at appSupportURL: URL = FullBackupLocations.current.appData
    ) throws -> ModelContainer {
        try FileManager.default.createDirectory(at: appSupportURL, withIntermediateDirectories: true)

        let defaultStoreURL = appSupportURL.appendingPathComponent("default.store")
        let dictionaryStoreURL = appSupportURL.appendingPathComponent("dictionary.store")
        let statsStoreURL = appSupportURL.appendingPathComponent("stats.store")

        let transcriptSchema = Schema([Transcription.self])
        let transcriptConfig = ModelConfiguration(
            "default",
            schema: transcriptSchema,
            url: defaultStoreURL,
            cloudKitDatabase: .none
        )

        let dictionarySchema = Schema([VocabularyWord.self, WordReplacement.self])
        let dictionaryConfig = ModelConfiguration(
            "dictionary",
            schema: dictionarySchema,
            url: dictionaryStoreURL,
            cloudKitDatabase: .none
        )

        let statsSchema = Schema([SessionMetric.self])
        let statsConfig = ModelConfiguration(
            "stats",
            schema: statsSchema,
            url: statsStoreURL,
            cloudKitDatabase: .none
        )

        do {
            return try ModelContainer(for: schema, configurations: transcriptConfig, dictionaryConfig, statsConfig)
        } catch {
            logger.error(
                "❌ Failed to create persistent ModelContainer:\n\(Self.fullErrorDescription(error), privacy: .public)")
            throw error
        }
    }

    private static func createInMemoryContainer(schema: Schema, logger: Logger) throws -> ModelContainer {
        let transcriptSchema = Schema([Transcription.self])
        let transcriptConfig = ModelConfiguration("default", schema: transcriptSchema, isStoredInMemoryOnly: true)

        let dictionarySchema = Schema([VocabularyWord.self, WordReplacement.self])
        let dictionaryConfig = ModelConfiguration("dictionary", schema: dictionarySchema, isStoredInMemoryOnly: true)

        let statsSchema = Schema([SessionMetric.self])
        let statsConfig = ModelConfiguration("stats", schema: statsSchema, isStoredInMemoryOnly: true)

        do {
            return try ModelContainer(for: schema, configurations: transcriptConfig, dictionaryConfig, statsConfig)
        } catch {
            logger.error(
                "❌ Failed to create in-memory ModelContainer:\n\(Self.fullErrorDescription(error), privacy: .public)")
            throw error
        }
    }

    var body: some Scene {
        Window("VoiceInk", id: AppWindowID.main) {
            Group {
                if !mainWindowLifecycle.isContentMounted {
                    Color.clear
                        .frame(width: 1, height: 1)
                        .background(
                            WindowAccessor { window in
                                if window.isVisible {
                                    WindowManager.shared.configureWindow(window)
                                }
                            }
                        )
                } else if hasCompletedOnboardingV2 {
                    ContentView()
                        .environmentObject(engine)
                        .environmentObject(whisperModelManager)
                        .environmentObject(fluidAudioModelManager)
                        .environmentObject(transcriptionModelManager)
                        .environmentObject(recorderUIManager)
                        .environmentObject(recordingShortcutManager)
                        .environmentObject(menuBarManager)
                        .environmentObject(mainWindowNavigation)
                        .environmentObject(aiService)
                        .environmentObject(enhancementService)
                        .modelContainer(container)
                        .onAppear {
                            showLaunchRemindersIfNeeded()

                            // Process any pending open-file request now that the main ContentView is ready.
                            if let pendingURL = appDelegate.pendingOpenFileURL {
                                NotificationCenter.default.post(
                                    name: .navigateToDestination, object: nil,
                                    userInfo: ["destination": "Transcribe Audio"])
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                                    NotificationCenter.default.post(
                                        name: .openFileForTranscription, object: nil, userInfo: ["url": pendingURL])
                                }
                                appDelegate.pendingOpenFileURL = nil
                            }
                        }
                        .background(
                            WindowAccessor { window in
                                WindowManager.shared.configureWindow(window)
                            }
                        )
                } else {
                    OnboardingView(hasCompletedOnboardingV2: $hasCompletedOnboardingV2)
                        .environmentObject(fluidAudioModelManager)
                        .environmentObject(transcriptionModelManager)
                        .environmentObject(aiService)
                        .environmentObject(enhancementService)
                        .frame(minWidth: AppWindowLayout.minimumWidth, minHeight: AppWindowLayout.minimumHeight)
                        .background(
                            WindowAccessor { window in
                                WindowManager.shared.configureWindow(window)
                            })
                }
            }
        }
        .defaultLaunchBehavior(.suppressed)
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: AppWindowLayout.defaultWidth, height: AppWindowLayout.defaultHeight)
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(replacing: .newItem) {}
        }

        MenuBarExtra(isInserted: $showMenuBarIcon) {
            MenuBarView()
                .environmentObject(engine)
                .environmentObject(whisperModelManager)
                .environmentObject(fluidAudioModelManager)
                .environmentObject(transcriptionModelManager)
                .environmentObject(recorderUIManager)
                .environmentObject(recordingShortcutManager)
                .environmentObject(menuBarManager)
                .environmentObject(mainWindowNavigation)
                .environmentObject(aiService)
                .environmentObject(enhancementService)
        } label: {
            Image(nsImage: Self.cachedMenuBarIcon)
                .background(
                    MainWindowRequestBridge(
                        menuBarManager: menuBarManager,
                        appDelegate: appDelegate,
                        onAppLaunched: showLaunchRemindersIfNeeded
                    )
                )
        }
        .menuBarExtraStyle(.menu)

        #if DEBUG
            WindowGroup("Debug") {
                Button("Toggle Menu Bar Only") {
                    menuBarManager.isMenuBarOnly.toggle()
                }
            }
        #endif
    }

    /// Only one notification fits on screen, so show at most one launch reminder.
    private func showLaunchRemindersIfNeeded() {
        guard !didShowLaunchReminders else { return }
        didShowLaunchReminders = true

        switch ControlPermission.status {
        case .granted:
            break
        case .chosenAppsOnly:
            NotificationManager.shared.showNotification(
                title: String(localized: "VoiceInk needs full access to work properly."),
                type: .warning,
                duration: 7.0,
                actionButton: (String(localized: "Open Settings"), ControlPermission.openSettings)
            )
            return
        case .notGranted:
            NotificationManager.shared.showNotification(
                title: String(localized: "Allow VoiceInk in \(ControlPermission.settingsName)"),
                type: .warning,
                duration: 7.0,
                actionButton: (String(localized: "Open Settings"), ControlPermission.openSettings)
            )
            return
        }

        if !ModeManager.shared.hasEnabledConfiguration {
            NotificationManager.shared.showNotification(
                title: String(localized: "No mode configured"),
                type: .warning,
                duration: 7.0,
                actionButton: (String(localized: "Manage Modes"), ModeSetupNavigator.openModesSettings)
            )
        }
    }
}

private struct MainWindowRequestBridge: View {
    @Environment(\.openWindow) private var openWindow
    let menuBarManager: MenuBarManager
    let appDelegate: AppDelegate
    let onAppLaunched: () -> Void
    @State private var didHandleLaunchWindow = false

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .onAppear {
                guard !didHandleLaunchWindow else { return }
                didHandleLaunchWindow = true

                onAppLaunched()

                let onboardingDone = UserDefaults.standard.bool(forKey: OnboardingSettings.completedV2Key)
                let launchSilently = UserDefaults.standard.bool(
                    forKey: BackgroundWindowSettings.launchSilentlyInMenuBarKey
                )
                let hasPendingFile = appDelegate.pendingOpenFileURL != nil

                if !onboardingDone || hasPendingFile || (!launchSilently && !menuBarManager.isMenuBarOnly) {
                    presentMainWindow()
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .showMainWindowRequested)) { _ in
                presentMainWindow()
            }
    }

    private func presentMainWindow() {
        let existingWindow = WindowManager.shared.currentMainWindow()
        menuBarManager.activateForPresentedWindow()
        WindowManager.shared.prepareForUserRequestedMainWindow()
        openWindow(id: AppWindowID.main)
        if existingWindow != nil {
            WindowManager.shared.showMainWindow()
        }
    }
}

struct WindowAccessor: NSViewRepresentable {
    let callback: (NSWindow) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        notifyWindowIfNeeded(for: view, context: context)
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        notifyWindowIfNeeded(for: nsView, context: context)
    }

    private func notifyWindowIfNeeded(for view: NSView, context: Context) {
        DispatchQueue.main.async {
            if let window = view.window,
                context.coordinator.window !== window
            {
                context.coordinator.window = window
                callback(window)
            }
        }
    }

    final class Coordinator {
        weak var window: NSWindow?
    }
}
