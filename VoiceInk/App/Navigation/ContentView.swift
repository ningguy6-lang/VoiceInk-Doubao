import OSLog
import SwiftUI

enum ViewType: String, CaseIterable, Identifiable {
    case modes = "Modes"
    case shortcuts = "Shortcuts"
    case history = "History"
    case transcribeAudio = "Transcribe Audio"
    case models = "AI Models"
    case dictionary = "Dictionary"
    case audio = "Audio"
    case settings = "Settings"

    var id: String { rawValue }

    static func resolve(destination: String) -> ViewType? {
        if destination == "Dashboard" {
            return .modes
        }
        return ViewType(rawValue: destination)
    }
}

final class MainWindowNavigation: ObservableObject {
    static let shared = MainWindowNavigation()

    @Published var selectedView: ViewType = .modes
    @Published var dictionarySettingsRequested = false
    @Published var focusedModeId: UUID?

    private init() {}

    func navigate(to destination: String) {
        guard let viewType = ViewType.resolve(destination: destination) else {
            return
        }

        navigate(to: viewType)
    }

    func navigate(to destination: ViewType) {
        selectedView = destination
    }

    func openMode(_ modeId: UUID) {
        focusedModeId = modeId
        navigate(to: .modes)
    }

    func openDictionarySettings() {
        dictionarySettingsRequested = true
        navigate(to: .dictionary)
    }
}

struct ContentView: View {
    private let logger = Logger(subsystem: "com.prakashjoshipax.voiceink", category: "ContentView")
    private static let detailBackgroundTintOpacity = 0.50
    @EnvironmentObject private var navigation: MainWindowNavigation

    var body: some View {
        HStack(spacing: 0) {
            AppSidebar(selectedView: $navigation.selectedView)

            detailContent
        }
        .frame(minWidth: AppWindowLayout.minimumWidth, minHeight: AppWindowLayout.minimumHeight)
        .onAppear {
            logger.notice("ContentView appeared")
        }
        .onDisappear {
            logger.notice("ContentView disappeared")
        }
        .onReceive(NotificationCenter.default.publisher(for: .navigateToDestination)) { notification in
            if let destination = notification.userInfo?["destination"] as? String {
                logger.notice("navigateToDestination received: \(destination, privacy: .public)")
                navigation.navigate(to: destination)
            }
        }
    }

    @ViewBuilder
    private var detailContent: some View {
        detailView(for: navigation.selectedView)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(detailBackground)
    }

    private var detailBackground: some View {
        ZStack {
            VisualEffectView(
                material: .sidebar,
                blendingMode: .behindWindow
            )

            AppTheme.Surface.window
                .opacity(Self.detailBackgroundTintOpacity)
        }
        .ignoresSafeArea(.container, edges: .top)
    }

    @ViewBuilder
    private func detailView(for viewType: ViewType) -> some View {
        switch viewType {
        case .modes:
            ModeView()
        case .shortcuts:
            ShortcutsHubView()
        case .history:
            HistoryView()
        case .transcribeAudio:
            AudioTranscribeView()
        case .models:
            ModelManagementView()
        case .dictionary:
            DictionarySettingsView()
        case .audio:
            AudioSetupView()
        case .settings:
            SettingsView()
        }
    }
}
