import SwiftUI

struct NowPlayingMetrics: Equatable {
    static let referenceColumn: CGFloat = 340
    static let maxColumn: CGFloat = 520
    static let minimumPaneWidth: CGFloat = 340
    static let controlsPaneFraction: CGFloat = 0.46
    static let compactArtwork: CGFloat = 56
    static let titleLineSpacing: CGFloat = 2
    static let reference = NowPlayingMetrics(paneWidth: 390, height: 800)

    let margin: CGFloat
    let column: CGFloat
    var artwork: CGFloat {
        max(0, min(column, stackHeight - controlsHeight - Self.gapCount * minimumGap))
    }
    let stackHeight: CGFloat
    let titleRowHeight: CGFloat
    let scrubberHeight: CGFloat
    let minimumGap: CGFloat
    var gap: CGFloat {
        max(minimumGap, (stackHeight - controlsHeight - artwork) / Self.gapCount)
    }
    let scale: CGFloat

    var controlsWidth: CGFloat { column + margin * 2 }

    var captionSize: CGFloat { 12 * scale }
    var chipSize: CGFloat { 13 * scale }
    var chipHeight: CGFloat { 30 * scale }
    var playGlyph: CGFloat { 40 * scale }
    var skipGlyph: CGFloat { 26 * scale }
    var auxGlyph: CGFloat { 17 * scale }
    var barButton: CGFloat { 48 * min(scale, 1.15) }
    var barGlyph: CGFloat { 18 * min(scale, 1.15) }
    var waveformHeight: CGFloat { 28 * scale }

    var titleHitSlop: CGFloat {
        #if os(iOS)
        10
        #else
        0
        #endif
    }
    var transportHeight: CGFloat { max(64, playGlyph) }
    var identitySpacing: CGFloat { 10 * scale }
    var playbackSpacing: CGFloat { 2 * scale }
    var heroHeight: CGFloat { artwork + identitySpacing + titleRowHeight }
    var capsuleItemWidth: CGFloat { max(44, barButton - 2) }
    var capsuleSlotCapacity: Int {
        max(0, Int((column - barButton * 2 - 24) / capsuleItemWidth) - 1)
    }

    private static let stackHeightRatio: CGFloat = 1.95
    private static let gapCount: CGFloat = 2

    private var controlsHeight: CGFloat {
        titleRowHeight + identitySpacing + scrubberHeight + playbackSpacing + transportHeight + barButton
    }

    static func outerPadding(forWidth width: CGFloat) -> CGFloat {
        min(max(width * 0.03, 20), 40)
    }

    static func wide(in size: CGSize, titleHeight: CGFloat, scrubberHeight: CGFloat) -> NowPlayingMetrics {
        let outer = outerPadding(forWidth: size.width)
        let available = size.width - outer * 2
        return NowPlayingMetrics(
            paneWidth: min(
                max(minimumPaneWidth, available * controlsPaneFraction),
                available - minimumPaneWidth
            ),
            height: size.height - outer * 2,
            titleHeight: titleHeight,
            scrubberHeight: scrubberHeight
        )
    }

    static func isWide(paneWidth: CGFloat) -> Bool {
        paneWidth - outerPadding(forWidth: paneWidth) * 2 >= minimumPaneWidth * 2
    }

    init(paneWidth: CGFloat, height: CGFloat, titleHeight: CGFloat = 0, scrubberHeight: CGFloat = 0) {
        let margin = min(max(paneWidth * 0.085, 28), 72)
        let column = max(0, min(paneWidth - margin * 2, Self.maxColumn))
        self.margin = margin
        self.column = column
        let scale = min(max(column / Self.referenceColumn, 1), 1.3)
        self.scale = scale
        stackHeight = min(max(0, height), column * Self.stackHeightRatio)
        titleRowHeight = titleHeight > 0 ? titleHeight : 66 * scale
        self.scrubberHeight = scrubberHeight > 0 ? scrubberHeight : 50 * scale
        minimumGap = min(24, max(12, height * 0.02))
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
