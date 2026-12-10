import EnsembleCore
import SwiftUI
#if canImport(UIKit)
import UIKit
#elseif os(macOS)
import AppKit
#endif

struct NowPlayingFontSizes: Equatable {
    var album: CGFloat = 13
    var title: CGFloat = 22
    var artist: CGFloat = 17
    var caption: CGFloat = 12

    fileprivate func scaled(by scale: CGFloat) -> Self {
        Self(album: album * scale, title: title * scale, artist: artist * scale, caption: caption * scale)
    }
}

struct NowPlayingDynamicType: DynamicProperty {
    @ScaledMetric(relativeTo: .footnote) private var album = NowPlayingFontSizes().album
    @ScaledMetric(relativeTo: .title2) private var title = NowPlayingFontSizes().title
    @ScaledMetric(relativeTo: .body) private var artist = NowPlayingFontSizes().artist
    @ScaledMetric(relativeTo: .caption) private var caption = NowPlayingFontSizes().caption

    var fontSizes: NowPlayingFontSizes {
        NowPlayingFontSizes(album: album, title: title, artist: artist, caption: caption)
    }
}

struct NowPlayingMetrics: Equatable {
    static let referenceColumn: CGFloat = 340
    static let maxColumn: CGFloat = 520
    static let minimumPaneWidth: CGFloat = 340
    static let controlsPaneFraction: CGFloat = 0.46
    static let compactArtwork: CGFloat = 56
    static let topInset: CGFloat = 6
    static let drawerSpacing: CGFloat = 8
    static let reference = NowPlayingMetrics(paneWidth: 390, height: 800)

    let margin: CGFloat
    let column: CGFloat
    var artwork: CGFloat {
        let preferred = min(column * 0.9, roomForArtworkAndGaps - 2 * minimumGap)
        return max(0, min(column, max(preferred, roomForArtworkAndGaps - 2 * maximumGap)))
    }
    let stackHeight: CGFloat
    let fontSizes: NowPlayingFontSizes
    let albumLineHeight: CGFloat
    let titleLineHeight: CGFloat
    let artistLineHeight: CGFloat
    let captionLineHeight: CGFloat
    var titleLineSpacing: CGFloat { 2 * scale }
    var titleRowHeight: CGFloat { albumLineHeight + titleLineHeight + artistLineHeight + 2 * titleLineSpacing }
    var scrubberLineSpacing: CGFloat { 6 * scale }
    var scrubberHeight: CGFloat { max(44, waveformHeight + scrubberLineSpacing + captionLineHeight) }
    let minimumGap: CGFloat
    var maximumGap: CGFloat { 76 * scale }
    var gap: CGFloat {
        min(maximumGap, max(minimumGap, (roomForArtworkAndGaps - artwork) / 2))
    }
    var barGap: CGFloat { max(gap, roomForArtworkAndGaps - artwork - gap) }
    let scale: CGFloat

    var controlsWidth: CGFloat { column + margin * 2 }

    var chipSize: CGFloat { 13 * scale }
    var chipHeight: CGFloat { 30 * scale }
    var chipRowHeight: CGFloat { max(44, chipHeight) }
    var playGlyph: CGFloat { 40 * scale }
    var skipGlyph: CGFloat { 26 * scale }
    var auxGlyph: CGFloat { 17 * scale }
    var barButton: CGFloat { 48 * min(scale, 1.15) }
    var barGlyph: CGFloat { 18 * min(scale, 1.15) }
    var waveformHeight: CGFloat { 28 * scale }

    var transportHeight: CGFloat { max(64, playGlyph) }
    var identitySpacing: CGFloat { 10 * scale }
    var playbackSpacing: CGFloat { 2 * scale }
    var heroHeight: CGFloat { artwork + identitySpacing + titleRowHeight }
    private var capsuleAvailableWidth: CGFloat { column - barButton * 2 - 24 }
    var capsuleItemWidth: CGFloat {
        let items = CGFloat(NowPlayingSecondaryLayout.slotCount + 1)
        return min(barButton + 2, max(44, capsuleAvailableWidth / items))
    }
    var capsuleSlotCapacity: Int {
        min(
            NowPlayingSecondaryLayout.slotCount,
            max(0, Int(capsuleAvailableWidth / capsuleItemWidth) - 1)
        )
    }

    private var roomForArtworkAndGaps: CGFloat { stackHeight - controlsHeight }

    private var controlsHeight: CGFloat {
        titleRowHeight + identitySpacing + scrubberHeight + playbackSpacing + transportHeight + barButton
    }

    static func outerPadding(forWidth width: CGFloat) -> CGFloat {
        min(max(width * 0.03, 20), 40)
    }

    static func wide(in size: CGSize, fontSizes: NowPlayingFontSizes = .init()) -> NowPlayingMetrics {
        let outer = outerPadding(forWidth: size.width)
        let available = size.width - outer * 2
        return NowPlayingMetrics(
            paneWidth: min(
                max(minimumPaneWidth, available * controlsPaneFraction),
                available - minimumPaneWidth
            ),
            height: size.height - outer * 2,
            fontSizes: fontSizes
        )
    }

    static func isWide(paneWidth: CGFloat) -> Bool {
        paneWidth - outerPadding(forWidth: paneWidth) * 2 >= minimumPaneWidth * 2
    }

    init(paneWidth: CGFloat, height: CGFloat, fontSizes: NowPlayingFontSizes = .init()) {
        let margin = min(max(paneWidth * 0.085, 28), 72)
        let column = max(0, min(paneWidth - margin * 2, Self.maxColumn))
        self.margin = margin
        self.column = column
        let scale = min(max(column / Self.referenceColumn, 1), 1.3)
        self.scale = scale
        stackHeight = max(0, height)
        let sizes = fontSizes.scaled(by: scale)
        self.fontSizes = sizes
        albumLineHeight = Self.lineHeight(sizes.album)
        titleLineHeight = Self.lineHeight(sizes.title)
        artistLineHeight = Self.lineHeight(sizes.artist)
        captionLineHeight = Self.lineHeight(sizes.caption)
        minimumGap = min(24, max(12, height * 0.02))
    }

    private static func lineHeight(_ size: CGFloat) -> CGFloat {
        #if canImport(UIKit)
        ceil(UIFont.systemFont(ofSize: size).lineHeight)
        #elseif os(macOS)
        let font = NSFont.systemFont(ofSize: size)
        return ceil(font.ascender - font.descender + font.leading)
        #endif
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
