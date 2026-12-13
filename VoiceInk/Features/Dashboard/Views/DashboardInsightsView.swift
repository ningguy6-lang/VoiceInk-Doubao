import SwiftUI

struct DashboardInsightsView: View {
    @Binding var selectedPeriod: DashboardInsightPeriod
    let summary: DashboardStatsSummary
    var onBack: (() -> Void)? = nil
    let onViewModelUsage: () -> Void
    let onViewModelPerformance: () -> Void

    var body: some View {
        let totals = summary.totals(for: selectedPeriod)
        let peak = summary.peakHours(for: selectedPeriod)
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                if let onBack {
                    Button(action: onBack) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 12, weight: .semibold))
                            .frame(width: 36, height: 36)
                    }
                    .buttonStyle(DashboardInsightButtonStyle())
                    .help("返回历史记录")
                    .accessibilityLabel("返回历史记录")
                }
                Text("使用统计").font(.system(size: 26, weight: .bold)).fixedSize()
                BillingButton()
                InsightPeriodPicker(title: "统计时段", selection: $selectedPeriod)
            }
            DashboardTimeSavedCard(totals: totals, compact: true)
            HStack(spacing: 16) {
                DashboardTrendCard(summary: summary, period: selectedPeriod)
                DashboardPeakHoursCard(peak: peak)
                    .frame(minWidth: 250, idealWidth: 275, maxWidth: 300)
            }
            .frame(height: 236)
            DashboardActivityCalendarCard(
                points: summary.allTimeDailyActivity,
                selectedPoints: summary.dailyActivity(for: selectedPeriod),
                period: selectedPeriod
            )
            ModelUsageCard(summary: summary.modelUsage(for: selectedPeriod), onViewMore: onViewModelUsage)
            ModelPerformanceCard(summaries: summary.modelPerformance(for: selectedPeriod),
                                 onViewMore: onViewModelPerformance)
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }
}
