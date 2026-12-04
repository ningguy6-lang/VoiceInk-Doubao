import SwiftData
import SwiftUI

struct HistoryView: View {
    private struct PaginationCursor {
        let timestamp: Date
        let id: UUID
    }

    @Environment(\.modelContext) private var modelContext
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var searchText = ""
    @State private var detailTranscription: Transcription?
    @FocusState private var isSearchFocused: Bool
    @State private var selectedTranscriptions: Set<Transcription> = []
    @State private var showDeleteConfirmation = false
    @State private var isShowingInfo = false
    @State private var activePanel: HistoryPanel?
    @State private var displayedTranscriptions: [Transcription] = []
    @State private var isLoading = false
    @State private var hasMoreContent = true
    @State private var paginationCursor: PaginationCursor?
    @State private var isViewCurrentlyVisible = false

    // Merged efficiency statistics & insights state
    @State private var statsSummary: DashboardStatsSummary = DashboardStatsCache.shared.currentSummary() ?? .empty
    @State private var hasLoadedStats = DashboardStatsCache.shared.currentSummary() != nil
    @State private var isInsightsPresented = false
    @State private var selectedInsightPeriod: DashboardInsightPeriod = .allTime
    @State private var isModelUsagePanelPresented = false
    @State private var isModelPerformancePanelPresented = false
    @State private var statsLoadTask: Task<Void, Never>?

    private let exportService = VoiceInkCSVExportService()
    private let pageSize = 20

    @Query(Self.createLatestTranscriptionIndicatorDescriptor()) private var latestTranscriptionIndicator:
        [Transcription]

    private static func createLatestTranscriptionIndicatorDescriptor() -> FetchDescriptor<Transcription> {
        var descriptor = FetchDescriptor<Transcription>(
            sortBy: [SortDescriptor(\.timestamp, order: .reverse)]
        )
        descriptor.fetchLimit = 1
        return descriptor
    }

    private func cursorQueryDescriptor(after cursor: PaginationCursor? = nil) -> FetchDescriptor<Transcription> {
        var descriptor = FetchDescriptor<Transcription>(
            sortBy: [
                SortDescriptor(\Transcription.timestamp, order: .reverse),
                SortDescriptor(\Transcription.id, order: .reverse),
            ]
        )

        if !searchText.isEmpty {
            let query = searchText
            if let cursor {
                let cursorTimestamp = cursor.timestamp
                let cursorID = cursor.id
                descriptor.predicate = #Predicate<Transcription> { transcription in
                    (transcription.text.localizedStandardContains(query)
                        || (transcription.enhancedText?.localizedStandardContains(query) ?? false))
                        && (transcription.timestamp < cursorTimestamp
                            || (transcription.timestamp == cursorTimestamp && transcription.id < cursorID))
                }
            } else {
                descriptor.predicate = #Predicate<Transcription> { transcription in
                    transcription.text.localizedStandardContains(query)
                        || (transcription.enhancedText?.localizedStandardContains(query) ?? false)
                }
            }
        } else if let cursor {
            let cursorTimestamp = cursor.timestamp
            let cursorID = cursor.id
            descriptor.predicate = #Predicate<Transcription> { transcription in
                transcription.timestamp < cursorTimestamp
                    || (transcription.timestamp == cursorTimestamp && transcription.id < cursorID)
            }
        }

        descriptor.fetchLimit = pageSize + 1
        return descriptor
    }

    private var allSelected: Bool {
        !displayedTranscriptions.isEmpty && displayedTranscriptions.allSatisfy { selectedTranscriptions.contains($0) }
    }

    private var allTimeSaved: TimeInterval {
        DashboardTimeSaving.timeSaved(words: statsSummary.totalWords, duration: statsSummary.totalDuration)
    }

    private var selectedTotals: DashboardMetricTotals {
        statsSummary.totals(for: selectedInsightPeriod)
    }

    private var selectedTimeSavedSummary: DashboardTimeSavedSummary {
        DashboardTimeSavedSummary(
            timeSaved: DashboardTimeSaving.timeSaved(words: selectedTotals.words, duration: selectedTotals.duration),
            wordCount: selectedTotals.words,
            sessionCount: selectedTotals.count
        )
    }

    private var selectedPeakHours: DashboardPeakHoursSummary {
        statsSummary.peakHours(for: selectedInsightPeriod)
    }

    private var isPeakHoursLocked: Bool {
        selectedTotals.duration < (30 * 60) || !selectedPeakHours.hasData
    }

    private func openDetail(_ transcription: Transcription) {
        activePanel = nil
        isShowingInfo = false
        isSearchFocused = false
        detailTranscription = transcription
    }

    private func closeDetail() {
        activePanel = nil
        isShowingInfo = false
        detailTranscription = nil
        isSearchFocused = true
    }

    var body: some View {
        ZStack {
            historyContent
                .opacity(detailTranscription == nil && !isInsightsPresented ? 1 : 0)
                .allowsHitTesting(detailTranscription == nil && !isInsightsPresented)
                .disabled(detailTranscription != nil || isInsightsPresented)
                .accessibilityHidden(detailTranscription != nil || isInsightsPresented)

            if isInsightsPresented {
                insightsContent
                    .transition(.opacity)
            } else if let transcription = detailTranscription {
                TranscriptionDetailView(
                    transcription: transcription,
                    isInfoPresented: $isShowingInfo,
                    onBack: closeDetail,
                    onTranscriptionUpdated: { updated in
                        guard detailTranscription?.id == transcription.id else { return }
                        isShowingInfo = false
                        detailTranscription = updated
                    }
                )
                .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: detailTranscription?.id)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: isInsightsPresented)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea(.container, edges: .top)
        .sidePanel(
            isPresented: .init(
                get: { activePanel != nil },
                set: { if !$0 { activePanel = nil } }
            ),
            dismissOnExitCommand: false
        ) {
            panelContent
        }
        .sidePanel(isPresented: $isModelPerformancePanelPresented) {
            ModelPerformancePanel(
                summaries: statsSummary.modelPerformance(for: selectedInsightPeriod)
            ) {
                isModelPerformancePanelPresented = false
            }
        }
        .sidePanel(isPresented: $isModelUsagePanelPresented) {
            ModelUsagePanel(
                summary: statsSummary.modelUsage(for: selectedInsightPeriod)
            ) {
                isModelUsagePanelPresented = false
            }
        }
        .onExitCommand {
            if isShowingInfo {
                isShowingInfo = false
            } else if activePanel != nil {
                activePanel = nil
            } else if isInsightsPresented {
                isInsightsPresented = false
            } else if detailTranscription != nil {
                closeDetail()
            }
        }
        .alert("删除所选记录？", isPresented: $showDeleteConfirmation) {
            Button("删除", role: .destructive) {
                deleteSelectedTranscriptions()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("确定要删除已选中的 \(selectedTranscriptions.count) 条转写记录吗？此操作无法撤销。")
        }
        .onAppear {
            isViewCurrentlyVisible = true
            isSearchFocused = true
            Task { await loadInitialContent() }
            refreshStats(force: !hasLoadedStats)
        }
        .onDisappear {
            isViewCurrentlyVisible = false
            statsLoadTask?.cancel()
            statsLoadTask = nil
        }
        .onChange(of: searchText) { _, _ in
            Task {
                resetPagination()
                await loadInitialContent()
            }
        }
        .onChange(of: latestTranscriptionIndicator.first?.id) { oldId, newId in
            guard isViewCurrentlyVisible else { return }
            if newId != oldId {
                Task {
                    resetPagination()
                    await loadInitialContent()
                }
                refreshStats(force: true)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .sessionMetricsDidChange)) { _ in
            DashboardStatsCache.shared.markStale()
            if isViewCurrentlyVisible {
                refreshStats(force: true)
            }
        }
    }

    // MARK: - Insights Overlay

    private var insightsContent: some View {
        ZStack {
            AppTheme.Insights.page
                .ignoresSafeArea()
                .allowsHitTesting(false)

            ScrollView {
                DashboardInsightsView(
                    selectedPeriod: $selectedInsightPeriod,
                    dailyActivityPoints: statsSummary.dailyActivity(for: selectedInsightPeriod),
                    allTimeDailyActivityPoints: statsSummary.allTimeDailyActivity,
                    peakHoursSummary: selectedPeakHours,
                    isPeakHoursLocked: isPeakHoursLocked,
                    timeSavedSummary: selectedTimeSavedSummary,
                    modelUsage: statsSummary.modelUsage(for: selectedInsightPeriod),
                    modelPerformanceSummaries: statsSummary.modelPerformance(for: selectedInsightPeriod),
                    onBack: { isInsightsPresented = false },
                    onViewModelUsage: { isModelUsagePanelPresented = true },
                    onViewModelPerformance: { isModelPerformancePanelPresented = true }
                )
                .padding(.horizontal, 28)
                .padding(.vertical, 24)
                .frame(maxWidth: 920)
                .frame(maxWidth: .infinity)
            }
        }
    }

    // MARK: - History Content

    private var historyContent: some View {
        QuickPanelScaffold {
            if displayedTranscriptions.isEmpty && !isLoading {
                VStack(spacing: 0) {
                    if searchText.isEmpty {
                        historyStatsSummaryBar
                            .padding(.horizontal, HistoryLayout.listInset)
                            .padding(.top, HistoryLayout.listTopInset)
                    }
                    HistoryEmptyState(
                        hasSearchQuery: !searchText.isEmpty,
                        emptyMessage: "录音转写记录与处理结果会显示在这里"
                    )
                }
            } else {
                historyList
            }
        } header: {
            searchHeader
        } footer: {
            selectionBar
        }
    }

    private var searchHeader: some View {
        HistorySearchHeader(
            searchText: $searchText,
            searchFocus: $isSearchFocused,
            isSearching: isLoading
        ) {
            Spacer()

            Button {
                isInsightsPresented = true
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "chart.line.uptrend.xyaxis")
                        .font(.system(size: 11.5, weight: .semibold))
                    Text("详细洞察")
                        .font(.system(size: 12, weight: .medium))
                }
                .foregroundStyle(.primary)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(
                    Capsule().fill(AppTheme.Surface.control.opacity(0.8))
                )
                .overlay(
                    Capsule().strokeBorder(AppTheme.Border.control.opacity(0.45), lineWidth: 0.75)
                )
            }
            .buttonStyle(.plain)
            .disabled(statsSummary.totalCount == 0)
            .opacity(statsSummary.totalCount == 0 ? 0.45 : 1)
            .help("查看时间节省、热力图与各模型耗时洞察")

            HistoryIconButton(systemName: "gearshape", help: "历史与音频清理设置") {
                activePanel = .settings
            }
        }
    }

    private var historyStatsSummaryBar: some View {
        HStack(spacing: 10) {
            statTile(
                icon: "clock.badge.checkmark",
                tint: Color(nsColor: .systemGreen),
                label: "累计节省时间",
                value: hasLoadedStats
                    ? (statsSummary.totalCount > 0 ? Formatters.formattedSavedTime(allTimeSaved) : "0 分钟")
                    : "计算中…"
            )

            statTile(
                icon: "text.word.spacing",
                tint: Color(nsColor: .systemBlue),
                label: "累计转写字数",
                value: hasLoadedStats ? Formatters.formattedCompactNumber(statsSummary.totalWords) : "—"
            )

            statTile(
                icon: "waveform",
                tint: Color(nsColor: .systemIndigo),
                label: "累计录音次数",
                value: hasLoadedStats ? "\(Formatters.formattedNumber(statsSummary.totalCount)) 次" : "—"
            )

            statTile(
                icon: "flame.fill",
                tint: Color(nsColor: .systemOrange),
                label: "近 7 天活跃",
                value: hasLoadedStats ? "\(Formatters.formattedNumber(statsSummary.recentSevenDayCount)) 次" : "—"
            )
        }
        .padding(.bottom, 6)
    }

    private func statTile(icon: String, tint: Color, label: String, value: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 30, height: 30)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(tint.opacity(0.13))
                )

            VStack(alignment: .leading, spacing: 1) {
                Text(label)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Text(value)
                    .font(.system(size: 15, weight: .bold, design: .rounded))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(HistoryCardBackground())
    }

    private var selectionBar: some View {
        HStack(spacing: 8) {
            if !selectedTranscriptions.isEmpty {
                Text("已选 \(selectedTranscriptions.count) 项")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(AppTheme.Text.secondary)

                Spacer(minLength: 8)

                HistoryCommandButton("AI 分析", systemImage: "chart.bar.xaxis") {
                    activePanel = .analysis
                }

                HistoryCommandButton("导出 CSV", systemImage: "square.and.arrow.up") {
                    exportService.exportTranscriptionsToCSV(transcriptions: Array(selectedTranscriptions))
                }

                HistoryCommandButton("删除", systemImage: "trash", isDestructive: true) {
                    showDeleteConfirmation = true
                }
            }

            if allSelected {
                HistoryCommandButton("取消全选") {
                    selectedTranscriptions.removeAll()
                }
            } else {
                HistoryCommandButton("全选") {
                    Task { await selectAllTranscriptions() }
                }
                .disabled(displayedTranscriptions.isEmpty)
            }

            if selectedTranscriptions.isEmpty {
                Spacer()
            }
        }
        .padding(.horizontal, 10)
        .frame(height: HistoryLayout.actionBarHeight)
    }

    private var historyList: some View {
        HistoryList {
            if searchText.isEmpty {
                historyStatsSummaryBar
            }

            ForEach(displayedTranscriptions) { transcription in
                HistoryTranscriptionRow(
                    transcription: transcription,
                    isSelected: selectedTranscriptions.contains(transcription),
                    onSelect: { openDetail(transcription) },
                    onToggleCheck: { toggleSelection(transcription) },
                    showsCopyButton: true
                )
                .id(transcription.id)
            }

            if hasMoreContent {
                HistoryCommandButton("加载更多") {
                    Task { await loadMoreContent() }
                }
                .disabled(isLoading)
                .padding(.vertical, 8)
            }
        }
    }

    // MARK: - Side Panel

    @ViewBuilder
    private var panelContent: some View {
        if let activePanel {
            switch activePanel {
            case .analysis:
                HistoryAnalysisPanelView(
                    transcriptions: Array(selectedTranscriptions),
                    onClose: { self.activePanel = nil }
                )
                .id(selectedTranscriptions.count)
            case .settings:
                HistorySettingsPanel(onClose: { self.activePanel = nil })
            }
        }
    }

    // MARK: - Stats Loading

    private func refreshStats(force: Bool) {
        if !force, hasLoadedStats, !DashboardStatsCache.shared.shouldRefreshSnapshotAutomatically() {
            return
        }

        statsLoadTask?.cancel()
        let container = modelContext.container
        statsLoadTask = Task {
            guard let summary = try? await DashboardStatsLoader.load(from: container) else { return }
            guard !Task.isCancelled else { return }
            await MainActor.run {
                statsSummary = summary
                _ = DashboardStatsCache.shared.update(summary)
                hasLoadedStats = true
            }
        }
    }

    // MARK: - Data Loading

    @MainActor
    private func loadInitialContent() async {
        isLoading = true
        defer { isLoading = false }

        do {
            paginationCursor = nil
            let items = try modelContext.fetch(cursorQueryDescriptor())
            let page = Array(items.prefix(pageSize))
            displayedTranscriptions = page
            paginationCursor = page.last.map { PaginationCursor(timestamp: $0.timestamp, id: $0.id) }
            hasMoreContent = items.count > pageSize
        } catch {
            print("Error loading transcriptions: \(error)")
        }
    }

    @MainActor
    private func loadMoreContent() async {
        guard !isLoading, hasMoreContent, let paginationCursor else { return }

        isLoading = true
        defer { isLoading = false }

        do {
            let items = try modelContext.fetch(cursorQueryDescriptor(after: paginationCursor))
            let page = Array(items.prefix(pageSize))
            displayedTranscriptions.append(contentsOf: page)
            self.paginationCursor = page.last.map { PaginationCursor(timestamp: $0.timestamp, id: $0.id) }
            hasMoreContent = items.count > pageSize
        } catch {
            print("Error loading more transcriptions: \(error)")
        }
    }

    @MainActor
    private func resetPagination() {
        displayedTranscriptions = []
        paginationCursor = nil
        hasMoreContent = true
        isLoading = false
    }

    // MARK: - Selection & Deletion

    private func toggleSelection(_ transcription: Transcription) {
        if selectedTranscriptions.contains(transcription) {
            selectedTranscriptions.remove(transcription)
        } else {
            selectedTranscriptions.insert(transcription)
        }
    }

    private func performDeletion(for transcription: Transcription) {
        if let url = transcription.availableHistoryAudioURL {
            do {
                try FileManager.default.removeItem(at: url)
            } catch {
                print("Error deleting audio file: \(error.localizedDescription)")
            }
        }

        if detailTranscription?.id == transcription.id {
            closeDetail()
        }

        selectedTranscriptions.remove(transcription)
        modelContext.delete(transcription)
    }

    private func deleteSelectedTranscriptions() {
        for transcription in selectedTranscriptions {
            performDeletion(for: transcription)
        }
        selectedTranscriptions.removeAll()

        Task {
            do {
                try modelContext.save()
                NotificationCenter.default.post(name: .transcriptionDeleted, object: nil)
                await loadInitialContent()
                refreshStats(force: true)
            } catch {
                print("Error saving deletion: \(error.localizedDescription)")
                await loadInitialContent()
            }
        }
    }

    @MainActor
    private func selectAllTranscriptions() async {
        do {
            var allDescriptor = FetchDescriptor<Transcription>()

            if !searchText.isEmpty {
                let query = searchText
                allDescriptor.predicate = #Predicate<Transcription> { transcription in
                    transcription.text.localizedStandardContains(query)
                        || (transcription.enhancedText?.localizedStandardContains(query) ?? false)
                }
            }

            allDescriptor.propertiesToFetch = [\.id]
            let allTranscriptions = try modelContext.fetch(allDescriptor)
            selectedTranscriptions = Set(displayedTranscriptions)
            selectedTranscriptions.formUnion(allTranscriptions)
        } catch {
            print("Error selecting all transcriptions: \(error)")
        }
    }
}

private enum HistoryPanel {
    case analysis
    case settings
}
