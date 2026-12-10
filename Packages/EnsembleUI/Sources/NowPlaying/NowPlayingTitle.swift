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
        VStack(alignment: .leading, spacing: NowPlayingMetrics.titleLineSpacing) {
            Button(action: onShowInfo) {
                MarqueeText(
                    text: track.title,
                    font: .system(size: titleBase * m.scale),
                    color: EnsembleDesign.Color.primaryText,
                    fontWeight: .bold
                )
                .frame(minHeight: m.titleTargetHeight)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(track.title)
            .accessibilityHint("Shows track info")

            if let artist = track.artistName, !artist.isEmpty {
                subtitleLine(
                    text: artist,
                    destination: track.artistRatingKey.map {
                        .artist(id: $0, sourceKey: track.sourceCompositeKey)
                    },
                    hint: "Opens artist"
                )
            }

            if let album = track.albumName, !album.isEmpty {
                subtitleLine(
                    text: album,
                    destination: NavigationCoordinator.Destination.album(for: track),
                    hint: "Opens album"
                )
            }
        }
        .frame(width: m.column, height: m.titleRowHeight, alignment: .leading)
    }

    @ViewBuilder
    private func subtitleLine(
        text: String,
        destination: NavigationCoordinator.Destination?,
        hint: LocalizedStringKey
    ) -> some View {
        let marquee = MarqueeText(
            text: text,
            font: .system(size: subtitleBase * m.scale),
            color: EnsembleDesign.Color.primaryText.opacity(
                EnsembleScaffold.NowPlaying.inactiveControlOpacity)
        )
        if let destination {
            Button {
                onOpen(destination)
            } label: {
                marquee
                    .frame(minHeight: m.titleTargetHeight)
                    .contentShape(Rectangle())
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
