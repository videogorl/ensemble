#if !os(tvOS)
import EnsembleCore
import EnsembleDesignTokens
import SwiftUI

struct NowPlayingTitleRow: View {
    let track: Track
    let onShowInfo: () -> Void
    let onOpen: (NavigationCoordinator.Destination) -> Void
    @Environment(\.nowPlayingMetrics) private var m
    @ScaledMetric(relativeTo: .title2) private var titleBase: CGFloat = 22
    @ScaledMetric(relativeTo: .body) private var subtitleBase: CGFloat = 17
    @ScaledMetric(relativeTo: .footnote) private var albumBase: CGFloat = 13

    var body: some View {
        VStack(alignment: .leading, spacing: NowPlayingMetrics.titleLineSpacing) {
            if let album = track.albumName, !album.isEmpty {
                line(
                    MarqueeText(
                        text: album,
                        font: .system(size: albumBase * m.scale),
                        color: EnsembleDesign.Color.primaryText.opacity(
                            EnsembleScaffold.NowPlaying.supportingTextOpacity),
                        fontWeight: .medium
                    ),
                    text: album,
                    hint: "Opens album",
                    action: NavigationCoordinator.Destination.album(for: track).map { album in { onOpen(album) } }
                )
            }

            line(
                MarqueeText(
                    text: track.title,
                    font: .system(size: titleBase * m.scale),
                    color: EnsembleDesign.Color.primaryText,
                    fontWeight: .bold
                ),
                text: track.title,
                hint: "Shows track info",
                action: onShowInfo
            )

            if let artist = track.artistName, !artist.isEmpty {
                line(
                    MarqueeText(
                        text: artist,
                        font: .system(size: subtitleBase * m.scale),
                        color: EnsembleDesign.Color.primaryText.opacity(
                            EnsembleScaffold.NowPlaying.inactiveControlOpacity)
                    ),
                    text: artist,
                    hint: "Opens artist",
                    action: track.artistRatingKey.map { id in
                        { onOpen(.artist(id: id, sourceKey: track.sourceCompositeKey)) }
                    }
                )
            }
        }
        .frame(width: m.column, alignment: .leading)
        .frame(minHeight: m.titleRowHeight)
    }

    @ViewBuilder
    private func line(
        _ marquee: MarqueeText,
        text: String,
        hint: LocalizedStringKey,
        action: (() -> Void)?
    ) -> some View {
        if let action {
            Button(action: action) {
                marquee
                    .padding(.vertical, m.titleHitSlop)
                    .contentShape(Rectangle())
                    .padding(.vertical, -m.titleHitSlop)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(text)
            .accessibilityHint(hint)
        } else {
            marquee
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(text)
        }
    }
}

struct NowPlayingCompactHeader: View {
    let onShowInfo: () -> Void
    private let playbackProjection: NowPlayingPlaybackProjection
    @Environment(\.nowPlayingMetrics) private var m

    init(viewModel: NowPlayingViewModel, onShowInfo: @escaping () -> Void) {
        self.onShowInfo = onShowInfo
        self.playbackProjection = viewModel.playbackProjection
    }

    var body: some View {
        HStack(spacing: 12) {
            Color.clear
                .frame(width: NowPlayingMetrics.compactArtwork)
                .accessibilityHidden(true)
            Button(action: onShowInfo) {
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
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Shows track info")
            .disabled(playbackProjection.currentTrack == nil)
        }
        .frame(width: m.column, height: NowPlayingMetrics.compactArtwork)
    }
}
#endif
