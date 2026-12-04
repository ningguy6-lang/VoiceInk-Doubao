import SwiftUI

struct AudioVisualizer: View {
    let audioMeterProvider: () -> AudioMeter
    let color: Color
    let isActive: Bool

    private let barCount = 15
    private let barWidth: CGFloat = 3
    private let barSpacing: CGFloat = 2
    private let minHeight: CGFloat = 4
    private let maxHeight: CGFloat = 28

    private let phases: [Double]
    private let centerBoosts: [Double]

    private var totalWidth: CGFloat {
        CGFloat(barCount) * barWidth + CGFloat(barCount - 1) * barSpacing
    }

    init(audioMeterProvider: @escaping () -> AudioMeter, color: Color, isActive: Bool) {
        self.audioMeterProvider = audioMeterProvider
        self.color = color
        self.isActive = isActive
        self.phases = (0..<barCount).map { Double($0) * 0.4 }
        let half = Double(barCount) / 2.0
        let halfDivisor = Double(barCount / 2)
        self.centerBoosts = (0..<barCount).map { index in
            let centerDistance = abs(Double(index) - half) / halfDivisor
            return 1.0 - (centerDistance * 0.4)
        }
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !isActive)) { context in
            let audioMeter = isActive ? audioMeterProvider() : AudioMeter(averagePower: 0, peakPower: 0)
            let time = context.date.timeIntervalSince1970
            let amplitude = isActive ? max(0, min(1, pow(audioMeter.averagePower, 0.7))) : 0

            Canvas { graphics, size in
                let fillStyle = GraphicsContext.Shading.color(color.opacity(0.85))
                let radius = barWidth / 2
                let midY = size.height / 2
                let heightRange = maxHeight - minHeight

                for index in 0..<barCount {
                    let height: CGFloat
                    if isActive {
                        let wave = sin(time * 8 + phases[index]) * 0.5 + 0.5
                        height = max(minHeight, minHeight + CGFloat(amplitude * wave * centerBoosts[index]) * heightRange)
                    } else {
                        height = minHeight
                    }
                    let x = CGFloat(index) * (barWidth + barSpacing)
                    let rect = CGRect(x: x, y: midY - height / 2, width: barWidth, height: height)
                    graphics.fill(Path(roundedRect: rect, cornerRadius: radius), with: fillStyle)
                }
            }
            .frame(width: totalWidth, height: maxHeight)
        }
    }
}

// Flat bars shown when the recorder is idle (no audio input)
struct StaticVisualizer: View {
    private let barCount = 15
    private let barWidth: CGFloat = 3
    private let barHeight: CGFloat = 4
    private let barSpacing: CGFloat = 2
    let color: Color

    private var totalWidth: CGFloat {
        CGFloat(barCount) * barWidth + CGFloat(barCount - 1) * barSpacing
    }

    var body: some View {
        Canvas { graphics, _ in
            let fillStyle = GraphicsContext.Shading.color(color.opacity(0.5))
            let radius = barWidth / 2
            for index in 0..<barCount {
                let x = CGFloat(index) * (barWidth + barSpacing)
                let rect = CGRect(x: x, y: 0, width: barWidth, height: barHeight)
                graphics.fill(Path(roundedRect: rect, cornerRadius: radius), with: fillStyle)
            }
        }
        .frame(width: totalWidth, height: barHeight)
    }
}

// MARK: - Processing Status Display

struct ProcessingStatusDisplay: View {
    enum Mode {
        case transcribing
        case enhancing
    }

    let mode: Mode
    let color: Color

    private var label: LocalizedStringKey {
        switch mode {
        case .transcribing: return "Transcribing"
        case .enhancing: return "Enhancing"
        }
    }

    private var animationSpeed: Double {
        switch mode {
        case .transcribing: return 0.18
        case .enhancing: return 0.22
        }
    }

    var body: some View {
        VStack(spacing: 4) {
            Text(label)
                .foregroundColor(color)
                .font(.system(size: 11, weight: .medium))
                .lineLimit(1)
                .minimumScaleFactor(0.5)

            ProgressAnimation(color: color, animationSpeed: animationSpeed)
        }
        .frame(height: 28)  // matches AudioVisualizer maxHeight to prevent layout shift
    }
}
