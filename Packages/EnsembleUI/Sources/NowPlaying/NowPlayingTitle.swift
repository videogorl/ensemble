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

    var body: some View {
        Button(action: onShowInfo) {
            VStack(alignment: .leading, spacing: 2) {
                MarqueeText(
                    text: track.title,
                    font: .system(size: titleBase * m.scale),
                    color: EnsembleDesign.Color.primaryText,
                    fontWeight: .bold
                )
                if let artist = track.artistName {
                    MarqueeText(
                        text: artist,
                        font: .system(size: subtitleBase * m.scale),
                        color: EnsembleDesign.Color.primaryText.opacity(
                            EnsembleScaffold.NowPlaying.inactiveControlOpacity)
                    )
                }
            }
            .frame(width: m.column, height: m.titleRowHeight, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Shows track info")
        .contextMenu {
            if let artistId = track.artistRatingKey {
                Button {
                    onOpen(.artist(id: artistId, sourceKey: track.sourceCompositeKey))
                } label: {
                    MediaActionLabel(kind: .goToArtist)
                }
            }
            if let album = NavigationCoordinator.Destination.album(for: track) {
                Button {
                    onOpen(album)
                } label: {
                    MediaActionLabel(kind: .goToAlbum)
                }
            }
        }
    }
}

struct NowPlayingCompactHeader: View {
    let viewModel: NowPlayingViewModel
    private let artworkProjection: NowPlayingArtworkProjection
    private let playbackProjection: NowPlayingPlaybackProjection
    @Environment(\.nowPlayingMetrics) private var m

    init(viewModel: NowPlayingViewModel) {
        self.viewModel = viewModel
        self.artworkProjection = viewModel.artworkProjection
        self.playbackProjection = viewModel.playbackProjection
    }

    var body: some View {
        HStack(spacing: 12) {
            ResolvedArtworkImageView(image: artworkProjection.artworkImage)
                .frame(width: 56, height: 56)
                .clipShape(RoundedRectangle(cornerRadius: ArtworkCornerRadius.square(for: 56), style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(playbackProjection.currentTrack?.title ?? "Nothing Playing")
                    .font(.headline)
                    .foregroundStyle(EnsembleDesign.Color.primaryText)
                    .lineLimit(1)
                if let artist = playbackProjection.currentTrack?.artistName {
                    Text(artist)
                        .font(.subheadline)
                        .foregroundStyle(
                            EnsembleDesign.Color.primaryText.opacity(EnsembleScaffold.NowPlaying.inactiveControlOpacity)
                        )
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
        .frame(width: m.column)
    }
}
#endif
