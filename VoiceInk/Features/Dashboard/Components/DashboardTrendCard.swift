import Charts
import SwiftUI

struct DashboardTrendCard: View {
    let summary: DashboardStatsSummary
    let period: DashboardInsightPeriod
    @State private var selectedBucket: String?
    private var selection: Int? { selectedBucket.flatMap { Int($0) } }

    private var points: [DashboardProductivityPoint] { summary.productivity(for: period) }

    private var caption: String {
        if let selection, points.indices.contains(selection) {
            let point = points[selection]
            return "\(point.accessibilityLabel) · \(Formatters.formattedNumber(point.words)) 字词"
        }
        let total = summary.totals(for: period)
        if period == .lastSevenDays {
            let delta = total.words - summary.previousSevenDayWords
            if summary.previousSevenDayWords > 0 {
                if delta == 0 { return "与前 7 天持平" }
                return "比前 7 天\(delta > 0 ? "多" : "少") \(Formatters.formattedNumber(abs(delta))) 字词"
            }
            return "活跃 \(points.filter { $0.words > 0 }.count) 天"
        }
        return "\(Formatters.formattedNumber(total.count)) 次转写"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                WorkspaceSectionTitle(title: period == .lastSevenDays ? "近 7 天" : "转写趋势",
                                      symbol: "chart.bar.fill")
                Spacer(minLength: 8)
                Text(caption).font(.callout).foregroundStyle(.secondary).lineLimit(1)
            }
            if points.contains(where: { $0.words > 0 }) {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text(Formatters.formattedNumber(summary.totals(for: period).words))
                        .font(.system(size: 26, weight: .bold, design: .rounded))
                    Text("字词").foregroundStyle(.secondary)
                }
                chart
            } else {
                VStack(spacing: 10) {
                    Image(systemName: "waveform").font(.largeTitle).foregroundStyle(WorkspaceSurface.iris)
                    Text("这段时间没有转写记录").foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(WorkspaceSurface())
        .onChange(of: period) { _, _ in selectedBucket = nil }
    }

    private var chart: some View {
        let data = points
        let step = max(1, Int(ceil(Double(data.count) / 7)))
        let ticks = stride(from: 0, to: data.count, by: step).map(String.init)
        let peak = max(2, data.map(\.words).max() ?? 0)
        let unit = max(1, Int(pow(10.0, floor(log10(Double(peak))) - 1)))
        let midpoint = Int(ceil(Double(peak) / Double(2 * unit))) * unit
        return Chart(data.indices, id: \.self) { index in
            let point = data[index]
            BarMark(x: .value("日期", String(index)), y: .value("字词", point.words), width: .ratio(0.56))
                .cornerRadius(5)
                .foregroundStyle(WorkspaceSurface.iris)
                .opacity(selection == nil || selection == index ? 1 : 0.43)
                .accessibilityLabel(point.accessibilityLabel)
                .accessibilityValue("\(point.words) 字词")
        }
        .chartYScale(domain: 0...(2 * midpoint))
        .chartXAxis {
            AxisMarks(values: ticks) { value in
                if let bucket = value.as(String.self), let index = Int(bucket), data.indices.contains(index) {
                    AxisValueLabel { Text(data[index].label).font(.caption) }
                }
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading, values: [0, midpoint, 2 * midpoint]) { value in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 0.55, dash: [3, 3]))
                if let words = value.as(Int.self) {
                    AxisValueLabel { Text(Formatters.formattedAxisValue(words)).font(.caption) }
                }
            }
        }
        .chartXSelection(value: $selectedBucket)
        .onHover { inside in if !inside { selectedBucket = nil } }
    }
}

struct DashboardPeakHoursCard: View {
    let peak: DashboardPeakHoursSummary
    @State private var hovered: Int?

    private var focused: DashboardHourlyActivityPoint? {
        guard let hovered else { return nil }
        return peak.hourlyActivity.first { $0.hour == hovered }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            WorkspaceSectionTitle(title: "活跃时段", symbol: "clock")
            if peak.hasData {
                VStack(alignment: .leading, spacing: 4) {
                    Text(window)
                        .font(.system(size: 23, weight: .bold, design: .rounded))
                        .monospacedDigit()
                    Text("\(Formatters.formattedNumber(focused?.wordCount ?? peak.wordCount)) 字词 · \(focused?.sessionCount ?? peak.sessionCount) 次转写")
                        .font(.callout).foregroundStyle(.secondary)
                }
                GeometryReader { proxy in
                    let maximum = max(1, peak.hourlyActivity.map(\.wordCount).max() ?? 0)
                    HStack(alignment: .bottom, spacing: 3) {
                        ForEach(peak.hourlyActivity) { point in
                            let ratio = CGFloat(point.wordCount) / CGFloat(maximum)
                            let highlight = hovered.map { $0 == point.hour }
                                ?? (point.hour == peak.startHour || point.hour == (peak.startHour + 1) % 24)
                            Capsule()
                                .fill(WorkspaceSurface.iris.opacity(highlight ? 1 : (point.wordCount > 0 ? 0.48 : 0.12)))
                                .frame(height: max(4, proxy.size.height * ratio))
                                .frame(maxHeight: .infinity, alignment: .bottom)
                                .contentShape(Rectangle())
                                .onHover { inside in
                                    if inside { hovered = point.hour }
                                    else if hovered == point.hour { hovered = nil }
                                }
                                .accessibilityLabel("\(point.hour) 时，\(point.wordCount) 字词")
                        }
                    }
                }
                HStack(spacing: 0) {
                    ForEach([0, 6, 12, 18], id: \.self) { hour in
                        Text(String(format: "%02d", hour)).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    Text("24")
                }
                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            } else {
                Text("有记录后会显示最常用的两小时")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(WorkspaceSurface())
        .help("按转写字词数统计最活跃的连续两小时，悬停查看每小时的数据。")
    }

    private var window: String {
        let start = focused?.hour ?? peak.startHour
        let end = focused.map { ($0.hour + 1) % 24 } ?? peak.endHour
        return String(format: "%02d:00 – %02d:00", start, end)
    }
}
