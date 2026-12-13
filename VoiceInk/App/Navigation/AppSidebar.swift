import AppKit
import SwiftUI

struct AppSidebar: View {
    @Binding var selectedView: ViewType
    let onSearch: () -> Void

    @ObservedObject private var modeManager = ModeManager.shared
    @EnvironmentObject private var navigation: MainWindowNavigation
    @EnvironmentObject private var recordingShortcutManager: RecordingShortcutManager
    @EnvironmentObject private var enhancementService: AIEnhancementService
    @State private var isAccessibilityEnabled = ControlPermission.isGranted
    @State private var shortcutRefreshToken = 0

    var body: some View {
        ZStack(alignment: .trailing) {
            sidebarBackground
            sidebarDivider
            sidebarContent
        }
        .frame(width: 212)
        .frame(maxHeight: .infinity)
        .onAppear {
            ViewType.assertSidebarItemsCoverAllCases()
            isAccessibilityEnabled = ControlPermission.isGranted
        }
        .onReceive(LifecycleObserver.shared.publisher(for: .applicationDidBecomeActive)) { _ in
            isAccessibilityEnabled = ControlPermission.isGranted
        }
        .onReceive(NotificationCenter.default.publisher(for: ShortcutStore.shortcutDidChange)) { _ in
            shortcutRefreshToken += 1
        }
    }

    private var sidebarContent: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button(action: onSearch) {
                HStack(spacing: 7) {
                    Image(systemName: "magnifyingglass")
                    Text("全局搜索")
                    Spacer()
                    Text("⌘ K").font(.caption.monospaced())
                }
                .font(.callout)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 10)
                .frame(height: 32)
                .background(.background.opacity(0.65), in: RoundedRectangle(cornerRadius: 9))
                .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(AppTheme.Border.card))
                .contentShape(Rectangle())
            }
            .keyboardShortcut("k", modifiers: .command)
            .buttonStyle(.plain)
            .padding(.horizontal, 12)
            .padding(.vertical, 12)

            ScrollView {
                VStack(alignment: .leading, spacing: 13) {
                    sidebarGroup(title: "工作流", items: ViewType.workflowItems)
                    sidebarGroup(title: "能力配置", items: ViewType.capabilityItems)
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollIndicators(.hidden)
            .padding(.bottom, 8)

            VStack(spacing: 8) {
                if !isAccessibilityEnabled {
                    accessibilityAlertCard
                }

                liveStatusCard

                Divider()
                    .opacity(0.45)
                    .padding(.horizontal, 10)

                sidebarSection(ViewType.systemItems)
            }
            .padding(.bottom, 12)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var sidebarBackground: some View {
        VisualEffectView(material: .sidebar, blendingMode: .behindWindow)
            .ignoresSafeArea(.container, edges: .top)
    }

    private var sidebarDivider: some View {
        Rectangle()
            .fill(AppTheme.Border.control.opacity(0.55))
            .frame(width: 1)
            .ignoresSafeArea(.container, edges: .top)
    }

    private func sidebarGroup(title: String, items: [ViewType]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.tertiary)
                .padding(.horizontal, 18)
                .padding(.bottom, 1)

            sidebarSection(items)
        }
    }

    private func sidebarSection(_ items: [ViewType]) -> some View {
        VStack(spacing: 3) {
            ForEach(items) { viewType in
                SidebarItemButton(
                    viewType: viewType,
                    isSelected: selectedView == viewType
                ) {
                    selectedView = viewType
                }
            }
        }
        .padding(.horizontal, 10)
    }

    private var liveStatusCard: some View {
        let activeMode = modeManager.currentEffectiveConfiguration
        let _ = shortcutRefreshToken
        let recordingKey = recordingShortcutManager.recordingKey(for: activeMode)

        return Button {
            if let activeMode {
                navigation.openMode(activeMode.id)
            } else {
                selectedView = .modes
            }
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(activeMode != nil ? AppTheme.Status.positive : AppTheme.Status.warningStrong)
                        .frame(width: 6, height: 6)

                    Text("当前生效")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.secondary)

                    Spacer(minLength: 4)

                    if let recordingKey {
                        Text(recordingKey.shortcut.displayString)
                            .lineLimit(1)
                            .help(recordingKey.gesture.gestureTitle)
                            .font(.system(size: 10, weight: .semibold, design: .rounded))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(
                                RoundedRectangle(cornerRadius: 4, style: .continuous)
                                    .fill(AppTheme.Surface.subtle)
                            )
                    }
                }

                if let activeMode {
                    HStack(spacing: 6) {
                        ModeIconView(icon: activeMode.icon, size: activeMode.icon.kind == .emoji ? 14 : 12)
                            .frame(width: 18, height: 18)

                        Text(activeMode.name)
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                    }

                    Text(activeMode.postProcessingBadgeLabel(prompts: enhancementService.allPrompts))
                        .font(.system(size: 10.5))
                        .foregroundStyle(
                            activeMode.workflowKind == .dictation
                                ? Color.secondary
                                : activeMode.workflowKind.tintColor
                        )
                        .lineLimit(1)
                } else {
                    Text("尚未启用任何模式")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(AppTheme.Surface.control.opacity(0.65))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(AppTheme.Border.control.opacity(0.45), lineWidth: 0.75)
            )
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 10)
        .help("前往工作台查看或切换当前模式")
        .id(shortcutRefreshToken)
    }

    private var accessibilityAlertCard: some View {
        Button {
            ControlPermission.openSettings()
        } label: {
            HStack(spacing: 7) {
                Image(systemName: "hand.raised.fill")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(AppTheme.Status.warningStrong)

                VStack(alignment: .leading, spacing: 1) {
                    Text(ControlPermission.status == .chosenAppsOnly ? "仅授权了部分应用" : "快捷键与粘贴权限未开启")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.primary)
                    Text(ControlPermission.settingsName)
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }

                Spacer(minLength: 0)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(AppTheme.Status.warningStrong.opacity(0.12))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(AppTheme.Status.warningStrong.opacity(0.35), lineWidth: 0.75)
            )
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 10)
    }
}

extension ViewType {
    var title: String {
        switch self {
        case .home: return "首页"
        case .insights: return "使用统计"
        case .modes: return "工作台"
        case .shortcuts: return "通用快捷键"
        case .history: return "历史记录"
        case .transcribeAudio: return "音频转写"
        case .models: return "模型中心"
        case .dictionary: return "词典与替换"
        case .audio: return "麦克风与音频"
        case .settings: return "偏好设置"
        }
    }

    static let workflowItems: [ViewType] = [
        .home,
        .modes,
        .history,
        .insights,
        .transcribeAudio,
    ]

    static let capabilityItems: [ViewType] = [
        .models,
        .dictionary,
        .audio,
    ]

    static let systemItems: [ViewType] = [
        .settings,
    ]

    static func assertSidebarItemsCoverAllCases() {
        #if DEBUG
            let sidebarItems = workflowItems + capabilityItems + systemItems
        // Shortcuts is a deep link to the workspace panel.
        let pages = allCases.filter { $0 != .shortcuts }
        assert(Set(sidebarItems) == Set(pages) && sidebarItems.count == pages.count)
        #endif
    }

    var icon: String {
        switch self {
        case .home: return "house.fill"
        case .insights: return "chart.bar.fill"
        case .modes: return "sparkles.square.fill.on.square"
        case .shortcuts: return "command"
        case .history: return "clock.arrow.circlepath"
        case .transcribeAudio: return "waveform.path"
        case .models: return "cpu"
        case .dictionary: return "text.book.closed.fill"
        case .audio: return "mic.fill"
        case .settings: return "gearshape.fill"
        }
    }

    fileprivate var sidebarIconStyle: SidebarIconStyle {
        switch self {
        case .home: return .init(background: .blue)
        case .insights: return .init(background: .purple)
        case .modes:
            return .init(background: AppTheme.Sidebar.modes)
        case .shortcuts:
            return .init(background: AppTheme.Sidebar.dashboard)
        case .history:
            return .init(background: AppTheme.Sidebar.audio)
        case .transcribeAudio:
            return .init(background: AppTheme.Sidebar.transcribeAudio)
        case .models:
            return .init(background: Color(nsColor: .systemTeal))
        case .dictionary:
            return .init(background: AppTheme.Sidebar.dictionary)
        case .audio:
            return .init(background: Color(nsColor: .systemGreen))
        case .settings:
            return .init(background: AppTheme.Sidebar.fallback)
        }
    }
}

private struct SidebarIconStyle {
    let background: Color
    var foreground: Color = .white
}

private struct SidebarItemButton: View {
    let viewType: ViewType
    let isSelected: Bool
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                SidebarIconTile(
                    systemName: viewType.icon,
                    style: viewType.sidebarIconStyle
                )

                Text(viewType.title)
                    .font(.system(size: 13.5, weight: isSelected ? .semibold : .medium))
                    .lineLimit(1)

                Spacer(minLength: 0)
            }
            .foregroundStyle(isSelected ? selectedForegroundColor : Color.primary)
            .padding(.leading, 8)
            .padding(.trailing, 10)
            .frame(height: 34)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(rowBackground)
            .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            isHovering = hovering
        }
        .help(viewType.title)
        .accessibilityLabel(viewType.title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .animation(.easeInOut(duration: 0.12), value: isSelected)
    }

    private var rowBackground: some View {
        RoundedRectangle(cornerRadius: 9, style: .continuous)
            .fill(rowBackgroundColor)
            .overlay {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(rowBorderColor, lineWidth: 1)
            }
    }

    private var rowBackgroundColor: Color {
        if isSelected {
            return Color(nsColor: .selectedContentBackgroundColor)
        }
        if isHovering {
            return Color.primary.opacity(0.05)
        }
        return .clear
    }

    private var rowBorderColor: Color {
        isSelected ? selectedForegroundColor.opacity(0.18) : .clear
    }

    private var selectedForegroundColor: Color {
        Color(nsColor: .alternateSelectedControlTextColor)
    }
}

private struct SidebarIconTile: View {
    let systemName: String
    let style: SidebarIconStyle

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(style.background)
                .overlay(alignment: .top) {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color.white.opacity(0.18))
                        .frame(height: 11)
                        .blendMode(.screen)
                }
                .overlay {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.24), lineWidth: 0.5)
                }
                .shadow(color: Color.black.opacity(0.18), radius: 1.2, y: 1)

            Image(systemName: systemName)
                .font(.system(size: 13.5, weight: .semibold))
                .symbolRenderingMode(.monochrome)
                .foregroundStyle(style.foreground)
                .shadow(color: Color.black.opacity(0.16), radius: 0.5, y: 0.5)
        }
        .frame(width: 23, height: 23)
    }
}
