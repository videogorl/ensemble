#if !os(tvOS)
import EnsembleCore
import EnsembleDesignTokens
import SwiftUI

struct NowPlayingTitleRow: View {
    let track: Track
    let onOpen: (NavigationCoordinator.Destination) -> Void
    @Environment(\.nowPlayingMetrics) private var m
    #if os(iOS)
    @Environment(\.nowPlayingCoverDrag) private var coverDrag
    #endif

    var body: some View {
        VStack(alignment: .leading, spacing: m.titleLineSpacing) {
            if let album = track.albumName, !album.isEmpty {
                line(
                    MarqueeText(
                        text: album,
                        font: .system(size: m.fontSizes.album),
                        color: EnsembleDesign.Color.primaryText.opacity(0.45)
                    ),
                    label: Text("Album, \(album)"),
                    height: m.albumLineHeight,
                    hitAlignment: .bottomLeading,
                    sortPriority: 1,
                    hint: "Opens album",
                    action: NavigationCoordinator.Destination.album(for: track).map { album in { onOpen(album) } }
                )
            } else {
                Color.clear.frame(height: m.albumLineHeight).accessibilityHidden(true)
            }

            MarqueeText(
                text: track.title,
                font: .system(size: m.fontSizes.title),
                color: EnsembleDesign.Color.primaryText,
                fontWeight: .bold
            )
            .frame(height: m.titleLineHeight)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: track.title))
            .accessibilitySortPriority(3)

            if let artist = track.artistName, !artist.isEmpty {
                line(
                    MarqueeText(
                        text: artist,
                        font: .system(size: m.fontSizes.artist),
                        color: EnsembleDesign.Color.primaryText.opacity(
                            EnsembleScaffold.NowPlaying.inactiveControlOpacity)
                    ),
                    label: Text(verbatim: artist),
                    height: m.artistLineHeight,
                    hitAlignment: .topLeading,
                    sortPriority: 2,
                    hint: "Opens artist",
                    action: track.artistRatingKey.map { id in
                        { onOpen(.artist(id: id, sourceKey: track.sourceCompositeKey)) }
                    }
                )
            } else {
                Color.clear.frame(height: m.artistLineHeight).accessibilityHidden(true)
            }
        }
        .frame(width: m.column, alignment: .leading)
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private func line(
        _ marquee: MarqueeText,
        label: Text,
        height: CGFloat,
        hitAlignment: Alignment,
        sortPriority: Double,
        hint: LocalizedStringKey,
        action: (() -> Void)?
    ) -> some View {
        if let action {
            #if os(iOS)
            let hitHeight = max(44, height)
            let bounds = CGRect(x: 0, y: 0, width: m.column, height: hitHeight)
            marquee
                .frame(height: height)
                .accessibilityHidden(true)
                .overlay(alignment: hitAlignment) {
                    Color.clear
                        .frame(width: m.column, height: hitHeight)
                        .contentShape(Rectangle())
                        .gesture(
                            DragGesture(minimumDistance: 10).exclusively(
                                before: SpatialTapGesture().onEnded { value in
                                    guard bounds.contains(value.location),
                                        (coverDrag?.offset.wrappedValue ?? 0) == 0
                                    else { return }
                                    action()
                                }
                            )
                        )
                        .accessibilityElement()
                        .accessibilityAddTraits(.isButton)
                        .accessibilityLabel(label)
                        .accessibilitySortPriority(sortPriority)
                        .accessibilityHint(hint)
                        .accessibilityAction { action() }
                }
            #else
            Button(action: action) {
                marquee
                    .frame(height: height)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(label)
            .accessibilitySortPriority(sortPriority)
            .accessibilityHint(hint)
            #endif
        } else {
            marquee
                .frame(height: height)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(label)
                .accessibilitySortPriority(sortPriority)
        }
    }
}

struct NowPlayingCompactHeader: View {
    let action: (() -> Void)?
    let hint: LocalizedStringKey
    private let playbackProjection: NowPlayingPlaybackProjection
    @Environment(\.nowPlayingMetrics) private var m

    init(viewModel: NowPlayingViewModel, action: (() -> Void)?, hint: LocalizedStringKey) {
        self.action = action
        self.hint = hint
        self.playbackProjection = viewModel.playbackProjection
    }

    var body: some View {
        if let action {
            Button(action: action) { label }
                .buttonStyle(.plain)
                .accessibilityHint(hint)
        } else {
            label.accessibilityElement(children: .combine)
        }
    }

    private var label: some View {
        HStack(spacing: 12) {
            Color.clear
                .frame(width: NowPlayingMetrics.compactArtwork)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(playbackProjection.currentTrack?.title ?? "Nothing Playing")
                    .font(.headline)
                    .foregroundStyle(EnsembleDesign.Color.primaryText)
                    .lineLimit(1)
                if let artist = playbackProjection.currentTrack?.artistName {
                    Text(artist)
                        .font(.subheadline)
                        .foregroundStyle(
                            EnsembleDesign.Color.primaryText.opacity(
                                EnsembleScaffold.NowPlaying.inactiveControlOpacity)
                        )
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        }
        .frame(width: m.column, height: NowPlayingMetrics.compactArtwork)
        .contentShape(Rectangle())
    }
}
#endif
