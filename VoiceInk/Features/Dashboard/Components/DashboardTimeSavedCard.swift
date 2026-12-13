import SwiftUI

struct DashboardTimeSavedCard: View {
    let totals: DashboardMetricTotals
    var compact = false

    private var saved: TimeInterval {
        DashboardTimeSaving.timeSaved(words: totals.words, duration: totals.duration)
    }

    var body: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 10) {
                Label(compact ? "预计节省时间" : "累计节省时间", systemImage: "clock.badge.checkmark")
                    .font(.headline)
                Text(Self.duration(saved))
                    .font(.system(size: compact ? 28 : 38, weight: .bold, design: .rounded))
                    .minimumScaleFactor(0.58).lineLimit(1)
                    .contentTransition(.numericText())
                Text("按每分钟键入 40 词估算").font(.callout).opacity(0.84)
            }
            .frame(minWidth: compact ? 188 : 228, maxWidth: .infinity, alignment: .leading)
            .help("按每分钟键入 40 词计算打字时间，再扣除录音时长。")
            ForEach(metrics) { metric in
                VStack(alignment: .leading, spacing: 10) {
                    Label(metric.title, systemImage: metric.symbol)
                        .font(.callout.weight(.medium))
                    Text(metric.value)
                        .font(.system(size: 22, weight: .semibold, design: .rounded))
                        .minimumScaleFactor(0.64)
                        .contentTransition(.numericText())
                }
                .lineLimit(1)
                .padding(.leading, 14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .overlay(alignment: .leading) { Rectangle().fill(.white.opacity(0.24)).frame(width: 1) }
                .accessibilityElement(children: .combine)
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 26)
        .frame(height: compact ? 132 : 168)
        .background {
            LinearGradient(colors: [
                Color(red: 0.16, green: 0.17, blue: 0.47),
                Color(red: 0.26, green: 0.29, blue: 0.69),
                Color(red: 0.37, green: 0.31, blue: 0.70)
            ], startPoint: .topLeading, endPoint: .bottomTrailing)
            VoiceRibbon()
        }
        .clipShape(RoundedRectangle(cornerRadius: 21, style: .continuous))
    }

    private static func duration(_ interval: TimeInterval) -> String {
        if interval <= 0 { return "0 分钟" }
        if interval < 60 { return "\(max(1, Int(interval))) 秒" }
        let minutes = Int(interval / 60)
        if minutes < 60 { return "\(minutes) 分钟" }
        let hours = Formatters.formattedNumber(minutes / 60)
        return minutes % 60 == 0 ? "\(hours) 小时" : "\(hours) 小时 \(minutes % 60) 分"
    }

    private struct Metric: Identifiable {
        var id: String { title }
        let title: String
        let symbol: String
        let value: String
    }

    private var metrics: [Metric] {
        [
            Metric(title: "转写字词", symbol: "text.alignleft", value: Formatters.formattedNumber(totals.words)),
            Metric(title: "录音时长", symbol: "waveform", value: Self.duration(totals.duration)),
            Metric(title: "转写次数", symbol: "mic", value: Formatters.formattedNumber(totals.count))
        ]
    }
}

/// A decorative waveform, independent of recordings and microphone input.
private struct VoiceRibbon: View {
    var body: some View {
        Canvas { context, size in
            for line in 0..<19 {
                var path = Path()
                let phase = CGFloat(line) / 18
                for step in 0...140 {
                    let t = CGFloat(step) / 140
                    let amplitude = 0.045 + 0.09 * t
                    let wave = sin(t * 14 + phase * 2.4) * amplitude
                    let point = CGPoint(x: size.width * t,
                                        y: size.height * (0.9 + wave + 0.11 * phase - t * 0.14))
                    if step == 0 { path.move(to: point) } else { path.addLine(to: point) }
                }
                context.stroke(path, with: .linearGradient(
                    Gradient(colors: [.clear, .cyan.opacity(0.14), .white.opacity(0.25)]),
                    startPoint: .zero, endPoint: CGPoint(x: size.width, y: 0)
                ), lineWidth: 0.75)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
