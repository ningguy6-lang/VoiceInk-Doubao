import SwiftData
import SwiftUI

struct DashboardView: View {
    let showsInsights: Bool
    @Environment(\.modelContext) private var modelContext
    @State private var summary = DashboardStatsCache.shared.currentSummary()
    @State private var period = DashboardInsightPeriod.lastSevenDays
    @State private var revision = 0
    @State private var failed = false
    @State private var showUsage = false
    @State private var showPerformance = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if failed {
                    HStack {
                        Label("未能刷新本机统计", systemImage: "exclamationmark.triangle")
                        Button("重试") { revision += 1 }
                    }
                }
                if let summary {
                    if showsInsights {
                        DashboardInsightsView(
                            selectedPeriod: $period, summary: summary,
                            onViewModelUsage: { showUsage = true },
                            onViewModelPerformance: { showPerformance = true }
                        )
                    } else {
                        DashboardHome(summary: summary)
                    }
                } else if !failed {
                    ProgressView("正在汇总本机记录").frame(maxWidth: .infinity, minHeight: 350)
                }
            }
            .padding(24)
            .frame(maxWidth: 1110)
            .frame(maxWidth: .infinity)
        }
        .id(showsInsights)
        .onChange(of: showsInsights) { _, _ in
            showUsage = false
            showPerformance = false
        }
        .task(id: revision) {
            do {
                let refreshed = try await DashboardStatsLoader.load(from: modelContext.container)
                try Task.checkCancellation()
                summary = refreshed
                DashboardStatsCache.shared.update(refreshed)
                failed = false
            } catch {
                if !Task.isCancelled { failed = true }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .sessionMetricsDidChange)) { _ in
            DashboardStatsCache.shared.markStale()
            revision += 1
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in
            revision += 1
        }
        .sidePanel(isPresented: $showUsage) {
            ModelUsagePanel(summary: (summary ?? .empty).modelUsage(for: period)) { showUsage = false }
        }
        .sidePanel(isPresented: $showPerformance) {
            ModelPerformancePanel(summaries: (summary ?? .empty).modelPerformance(for: period)) {
                showPerformance = false
            }
        }
    }
}

private struct DashboardHome: View {
    let summary: DashboardStatsSummary
    @EnvironmentObject private var navigation: MainWindowNavigation
    @EnvironmentObject private var shortcuts: RecordingShortcutManager
    @EnvironmentObject private var enhancementService: AIEnhancementService
    @ObservedObject private var modes = ModeManager.shared
    @State private var shortcutRevision = 0

    var body: some View {
        let _ = shortcutRevision
        let mode = modes.currentEffectiveConfiguration
        let key = shortcuts.recordingKey(for: mode)
        HomeOverview(
            summary: summary, modeName: mode?.name, modeIcon: mode?.icon,
            processing: mode?.postProcessingBadgeLabel(prompts: enhancementService.allPrompts),
            shortcut: key?.shortcut.displayString, gesture: key?.gesture.gestureTitle ?? "",
            isDedicated: key?.isDedicated ?? false
        ) { page in
            if page == .modes, let mode {
                navigation.openMode(mode.id)
            } else {
                navigation.navigate(to: page)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: ShortcutStore.shortcutDidChange)) { _ in
            shortcutRevision += 1
        }
    }
}

struct HomeOverview: View {
    let summary: DashboardStatsSummary
    let modeName: String?
    let modeIcon: ModeIcon?
    let processing: String?
    let shortcut: String?
    let gesture: String
    let isDedicated: Bool
    let navigate: (ViewType) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 14) {
                Text("首页").font(.system(size: 26, weight: .bold))
                Text(Date.now, format: .dateTime.month().day().weekday(.wide))
                    .foregroundStyle(.secondary)
                Spacer()
                Button { navigate(.insights) } label: {
                    Label("查看统计", systemImage: "chart.bar.xaxis")
                        .padding(.horizontal, 8).frame(height: 30)
                }
                .buttonStyle(.bordered)
            }

            DashboardTimeSavedCard(totals: summary.total)

            HStack(spacing: 16) {
                DashboardTrendCard(summary: summary, period: .lastSevenDays)
                modeCard.frame(minWidth: 246, idealWidth: 275, maxWidth: 300)
            }
            .frame(height: 231)

            WorkspaceSectionTitle(title: "常用操作", symbol: "square.grid.2x2")
            HStack(spacing: 12) {
                quickAction(.transcribeAudio, label: "转写文件", color: WorkspaceSurface.iris)
                quickAction(.history, label: "查看历史", color: .teal)
                quickAction(.models, label: "管理模型", color: .orange)
                quickAction(.audio, label: "音频设置", color: .pink)
            }
        }
    }

    private var modeCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                WorkspaceSectionTitle(title: "当前模式", symbol: "slider.horizontal.3")
                Spacer()
                Button("工作台") { navigate(.modes) }
                    .buttonStyle(.plain)
                    .foregroundStyle(WorkspaceSurface.iris)
            }
            Button { navigate(.modes) } label: {
                HStack(spacing: 12) {
                    Group {
                        if let modeIcon {
                            ModeIconView(icon: modeIcon, size: 21, color: WorkspaceSurface.iris)
                        } else {
                            Image(systemName: "plus").font(.title2)
                        }
                    }
                    .frame(width: 45, height: 45)
                    .background(WorkspaceSurface.iris.opacity(0.1), in: RoundedRectangle(cornerRadius: 13))
                    VStack(alignment: .leading, spacing: 5) {
                        Text(modeName ?? "选择模式").font(.title3.weight(.semibold))
                        Text(processing ?? "在工作台配置语音输入").font(.callout).foregroundStyle(.secondary)
                    }
                    .lineLimit(1)
                    Spacer(minLength: 2)
                    Image(systemName: "chevron.right").foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Divider()
            Text(shortcut == nil ? "设置录音键即可快速听写" : "\(isDedicated ? "专属录音键" : "通用录音键") · \(gesture)")
                .font(.callout).foregroundStyle(.secondary).lineLimit(1)
            Button { navigate(isDedicated ? .modes : .shortcuts) } label: {
                HStack {
                    Image(systemName: "keyboard")
                    Text(shortcut ?? "设置通用录音键").lineLimit(1)
                    Spacer()
                    Image(systemName: "pencil").font(.caption)
                }
                .font(.system(size: 13, weight: .semibold, design: .rounded))
                .foregroundStyle(WorkspaceSurface.iris)
                .padding(.horizontal, 12)
                .frame(height: 34)
                .background(WorkspaceSurface.iris.opacity(0.095), in: RoundedRectangle(cornerRadius: 9))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(WorkspaceSurface())
    }

    private func quickAction(_ destination: ViewType, label: String, color: Color) -> some View {
        Button { navigate(destination) } label: {
            HStack(spacing: 9) {
                Image(systemName: destination.icon)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(color)
                    .frame(width: 32, height: 32)
                    .background(color.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
                Text(label).font(.headline).lineLimit(1)
                Spacer(minLength: 0)
                Image(systemName: "arrow.up.right").font(.caption).foregroundStyle(.tertiary)
            }
            .padding(14)
            .background(WorkspaceSurface(radius: 15))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
