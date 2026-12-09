import SwiftUI

public struct WaveformView: View {
    let progress: Double
    let bufferedProgress: Double
    let color: Color
    let heights: [Double]
    
    public init(progress: Double, bufferedProgress: Double = 0, color: Color, heights: [Double] = []) {
        self.progress = progress
        self.bufferedProgress = bufferedProgress
        self.color = color
        self.heights = heights
    }
    
    public var body: some View {
        ZStack {
            Canvas { context, size in
                drawProgressBar(context: context, size: size)
            }
            .opacity(heights.isEmpty ? 1 : 0)

            Canvas { context, size in
                drawWaveform(context: context, size: size)
            }
            .opacity(heights.isEmpty ? 0 : 1)
        }
        .animation(.easeInOut(duration: 0.25), value: heights.isEmpty)
    }

    /// Draw bars in one render pass so progress ticks don't rebuild a SwiftUI
    /// shape tree for every waveform sample.
    private func drawWaveform(context: GraphicsContext, size: CGSize) {
        guard !heights.isEmpty, size.width > 0, size.height > 0 else { return }

        let barWidth = EnsembleScaffold.Waveform.barWidth
        let spacing = EnsembleScaffold.Waveform.barSpacing
        let count = Int((size.width + spacing) / (barWidth + spacing))
        guard count > 0 else { return }

        let samples = Self.peakPreservingResample(heights, to: count)
        let drawnWidth = CGFloat(count) * barWidth + CGFloat(count - 1) * spacing
        let originX = ((size.width - drawnWidth) / 2).rounded()
        let maxHeight = size.height

        for (index, height) in samples.enumerated() {
            let barProgress = (Double(index) + 0.5) / Double(count)
            let isPlayed = barProgress <= progress
            let isBuffered = barProgress <= bufferedProgress
            let barHeight = max(
                EnsembleScaffold.Waveform.minimumBarHeight,
                CGFloat(height) * maxHeight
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
            let upper = max(lower + 1, min(Int((start + ratio).rounded(.up)), source.count))
            return source[lower..<upper].max() ?? 0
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
