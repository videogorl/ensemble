#if !os(tvOS)
import EnsembleCore
import SwiftUI

public struct WaveformView: View {
    let progress: Double
    let bufferedProgress: Double
    let color: Color
    let heights: [Double]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(DependencyContainer.self) private var dependencies
    @State private var levels: WaveformLevels

    public init(progress: Double, bufferedProgress: Double = 0, color: Color, heights: [Double] = []) {
        self.progress = progress
        self.bufferedProgress = bufferedProgress
        self.color = color
        self.heights = heights
        _levels = State(initialValue: WaveformLevels(heights: heights))
    }

    public var body: some View {
        WaveformBars(levels: levels, progress: progress, bufferedProgress: bufferedProgress, color: color)
            .onChange(of: heights) { _, heights in
                let animation: Animation? =
                    reduceMotion || dependencies.powerStateMonitor.isLowPowerMode
                    ? nil
                    : .nowPlayingDrawer(reduceMotion: false)
                withAnimation(animation) { levels = WaveformLevels(heights: heights) }
            }
    }

    static func peakPreservingResample(_ source: [Double], to count: Int) -> [Double] {
        guard !source.isEmpty, count > 0 else { return [] }
        let ratio = Double(source.count) / Double(count)
        return (0..<count).map { index in
            let start = Double(index) * ratio
            if ratio <= 1 {
                let lower = min(Int(start), source.count - 1)
                let upper = min(lower + 1, source.count - 1)
                return source[lower] + (source[upper] - source[lower]) * (start - Double(lower))
            }
            let lower = Int(start)
            let upper = min(max(lower + 1, Int(Double(index + 1) * ratio)), source.count)
            return source[lower..<upper].max() ?? 0
        }
    }
}

private struct WaveformLevels: VectorArithmetic {
    static let sampleCount = 128

    var values: [Double]
    var line: Double

    init(values: [Double], line: Double) {
        self.values = values
        self.line = line
    }

    init(heights: [Double]) {
        if heights.isEmpty {
            self.init(
                values: Array(repeating: EnsembleScaffold.Waveform.emptyBarHeightRatio, count: Self.sampleCount),
                line: 1
            )
        } else {
            self.init(values: WaveformView.peakPreservingResample(heights, to: Self.sampleCount), line: 0)
        }
    }

    static let zero = WaveformLevels(values: Array(repeating: 0, count: sampleCount), line: 0)

    static func + (lhs: Self, rhs: Self) -> Self {
        Self(values: zip(lhs.values, rhs.values).map(+), line: lhs.line + rhs.line)
    }

    static func - (lhs: Self, rhs: Self) -> Self {
        Self(values: zip(lhs.values, rhs.values).map(-), line: lhs.line - rhs.line)
    }

    mutating func scale(by rhs: Double) {
        values = values.map { $0 * rhs }
        line *= rhs
    }

    var magnitudeSquared: Double {
        values.reduce(line * line) { $0 + $1 * $1 }
    }
}

private struct WaveformBars: View, Animatable {
    var levels: WaveformLevels
    let progress: Double
    let bufferedProgress: Double
    let color: Color

    var animatableData: WaveformLevels {
        get { levels }
        set { levels = newValue }
    }

    var body: some View {
        Canvas { context, size in
            let line = min(max(levels.line, 0), 1)
            if line > 0 {
                var lineContext = context
                lineContext.opacity = line
                drawProgressBar(context: lineContext, size: size)
            }
            if line < 1 {
                var barsContext = context
                barsContext.opacity = 1 - line
                drawWaveform(context: barsContext, size: size)
            }
        }
    }

    /// Draw bars in one render pass so progress ticks don't rebuild a SwiftUI
    /// shape tree for every waveform sample.
    private func drawWaveform(context: GraphicsContext, size: CGSize) {
        guard size.width > 0, size.height > 0 else { return }

        let barWidth = EnsembleScaffold.Waveform.barWidth
        let spacing = EnsembleScaffold.Waveform.barSpacing
        let count = Int((size.width + spacing) / (barWidth + spacing))
        guard count > 0 else { return }

        let samples = WaveformView.peakPreservingResample(levels.values, to: count)
        let drawnWidth = CGFloat(count) * barWidth + CGFloat(count - 1) * spacing
        let originX = ((size.width - drawnWidth) / 2).rounded()
        let maxHeight = size.height

        for (index, height) in samples.enumerated() {
            let barProgress = (Double(index) + 0.5) / Double(count)
            let isPlayed = barProgress <= progress
            let isBuffered = barProgress <= bufferedProgress
            let barHeight = max(
                EnsembleScaffold.Waveform.minimumBarHeight,
                CGFloat(min(max(height, 0), 1)) * maxHeight
            )
            let x = originX + CGFloat(index) * (barWidth + spacing)
            let y = (maxHeight - barHeight) / 2
            let rect = CGRect(x: x, y: y, width: barWidth, height: barHeight)
            let cornerRadius = min(
                EnsembleScaffold.Waveform.barCornerRadius,
                barWidth / 2,
                barHeight / 2
            )

            context.fill(
                Path(roundedRect: rect, cornerRadius: cornerRadius),
                with: .color(barColor(isPlayed: isPlayed, isBuffered: isBuffered))
            )
        }
    }

    private func drawProgressBar(context: GraphicsContext, size: CGSize) {
        guard size.width > 0, size.height > 0 else { return }
        let height = max(
            EnsembleScaffold.Waveform.minimumBarHeight,
            size.height * EnsembleScaffold.Waveform.emptyBarHeightRatio
        )
        let rect = CGRect(x: 0, y: (size.height - height) / 2, width: size.width, height: height)
        let path = Path(roundedRect: rect, cornerRadius: height / 2)
        context.fill(path, with: .color(color.opacity(EnsembleScaffold.Waveform.idleOpacity)))
        context.drawLayer { layer in
            layer.clip(to: path)
            layer.fill(
                Path(CGRect(x: 0, y: rect.minY, width: size.width * bufferedProgress, height: height)),
                with: .color(color.opacity(EnsembleScaffold.Waveform.bufferedOpacity))
            )
            layer.fill(
                Path(CGRect(x: 0, y: rect.minY, width: size.width * progress, height: height)),
                with: .color(color)
            )
        }
    }

    private func barColor(isPlayed: Bool, isBuffered: Bool) -> Color {
        if isPlayed {
            return color
        }

        if isBuffered {
            return color.opacity(EnsembleScaffold.Waveform.bufferedOpacity)
        }

        return color.opacity(EnsembleScaffold.Waveform.idleOpacity)
    }
}
#endif
