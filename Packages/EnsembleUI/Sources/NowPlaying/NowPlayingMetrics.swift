import SwiftUI

struct NowPlayingMetrics: Equatable {
    static let referenceColumn: CGFloat = 340
    static let maxColumn: CGFloat = 520
    static let minColumn: CGFloat = 240
    static let minimumPaneWidth: CGFloat = 340
    static let wideAspectRatio: CGFloat = 0.8
    static let controlsPaneFraction: CGFloat = 0.46
    static let compactArtwork: CGFloat = 56
    static let titleLineSpacing: CGFloat = 2
    static let reference = NowPlayingMetrics(paneWidth: 390, height: 800)

    let margin: CGFloat
    let column: CGFloat
    var artwork: CGFloat {
        max(0, min(column, stackHeight - controlsHeight - Self.gapCount * Self.minimumGap))
    }
    let stackHeight: CGFloat
    var gap: CGFloat {
        max(Self.minimumGap, (stackHeight - controlsHeight - artwork) / Self.gapCount)
    }
    let scale: CGFloat

    var controlsWidth: CGFloat { column + margin * 2 }

    var titleSize: CGFloat { 22 * scale }
    var subtitleSize: CGFloat { 17 * scale }
    var captionSize: CGFloat { 12 * scale }
    var chipSize: CGFloat { 13 * scale }
    var chipHeight: CGFloat { 30 * scale }
    var playGlyph: CGFloat { 40 * scale }
    var skipGlyph: CGFloat { 26 * scale }
    var auxGlyph: CGFloat { 17 * scale }
    var barButton: CGFloat { 48 * min(scale, 1.15) }
    var barGlyph: CGFloat { 18 * min(scale, 1.15) }
    var waveformHeight: CGFloat { 28 * scale }

    var titleTargetHeight: CGFloat {
        #if os(iOS)
        44
        #else
        0
        #endif
    }
    var titleRowHeight: CGFloat { max(82 * scale, titleTargetHeight * 3 + Self.titleLineSpacing * 2) }
    var scrubberHeight: CGFloat { waveformHeight + 22 * scale }
    var transportHeight: CGFloat { max(64, playGlyph + 24) }
    var heroHeight: CGFloat { artwork + gap + titleRowHeight }
    var capsuleItemWidth: CGFloat { max(44, barButton - 2) }
    var capsuleSlotCapacity: Int {
        max(0, Int((column - barButton * 2 - 24) / capsuleItemWidth) - 1)
    }

    private static let minimumGap: CGFloat = 12
    private static let stackHeightRatio: CGFloat = 1.95
    private static let gapCount: CGFloat = 4

    private var controlsHeight: CGFloat { titleRowHeight + scrubberHeight + transportHeight + barButton }

    private var fullArtworkStackHeight: CGFloat {
        column + controlsHeight + Self.gapCount * Self.minimumGap
    }

    static func outerPadding(forWidth width: CGFloat) -> CGFloat {
        min(max(width * 0.03, 20), 40)
    }

    static func wide(in size: CGSize) -> NowPlayingMetrics {
        let outer = outerPadding(forWidth: size.width)
        let available = size.width - outer * 2
        return NowPlayingMetrics(
            paneWidth: min(
                max(Self.minimumPaneWidth, available * controlsPaneFraction),
                available - Self.minimumPaneWidth
            ),
            height: size.height - outer * 2
        )
    }

    static func isWide(_ size: CGSize) -> Bool {
        guard size.width >= size.height * wideAspectRatio else { return false }
        let controls = wide(in: size).controlsWidth
        let detail = size.width - outerPadding(forWidth: size.width) * 2 - controls
        return min(controls, detail) >= minimumPaneWidth
    }

    private static func scale(forColumn column: CGFloat) -> CGFloat {
        min(max(column / referenceColumn, 1), 1.3)
    }

    private init(margin: CGFloat, column: CGFloat, height: CGFloat) {
        self.margin = margin
        self.column = column
        scale = Self.scale(forColumn: column)
        stackHeight = min(max(0, height), column * Self.stackHeightRatio)
    }

    init(paneWidth: CGFloat, height: CGFloat) {
        let margin = min(max(paneWidth * 0.085, 28), 72)
        let widthColumn = max(0, min(paneWidth - margin * 2, Self.maxColumn))
        let widest = Self(margin: margin, column: widthColumn, height: height)
        guard widest.fullArtworkStackHeight > height else {
            self = widest
            return
        }

        var lower = min(Self.minColumn, widthColumn)
        var upper = widthColumn
        while upper - lower > 0.01 {
            let middle = (lower + upper) / 2
            let metrics = Self(margin: margin, column: middle, height: height)
            if metrics.fullArtworkStackHeight <= height {
                lower = middle
            } else {
                upper = middle
            }
        }
        self.init(margin: margin, column: lower, height: height)
    }

}

private struct NowPlayingMetricsKey: EnvironmentKey {
    static let defaultValue = NowPlayingMetrics.reference
}

extension EnvironmentValues {
    var nowPlayingMetrics: NowPlayingMetrics {
        get { self[NowPlayingMetricsKey.self] }
        set { self[NowPlayingMetricsKey.self] = newValue }
    }
}

extension View {
    @ViewBuilder
    func nowPlayingSoftScrollEdges() -> some View {
        #if os(iOS) || os(macOS)
        if #available(iOS 26.0, macOS 26.0, *) {
            scrollEdgeEffectStyle(.soft, for: .all)
        } else {
            self
        }
        #else
        self
        #endif
    }
}
