#if !os(tvOS)
import EnsembleCore
import EnsembleDesignTokens
import SwiftUI

struct ControlsCard: View {
    let viewModel: NowPlayingViewModel
    let navigation: NowPlayingCardNavigation
    private let playbackProjection: NowPlayingPlaybackProjection
    private let artworkProjection: NowPlayingArtworkProjection
    @Environment(NavigationCoordinator.self) private var navigationCoordinator
    @Environment(\.dismissViewportNowPlaying) private var dismissNowPlaying
    @Environment(\.dismiss) private var dismiss
    @Environment(\.nowPlayingMetrics) private var m
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.nowPlayingEntrance) private var entrance

    init(viewModel: NowPlayingViewModel, navigation: NowPlayingCardNavigation) {
        self.viewModel = viewModel
        self.navigation = navigation
        self.playbackProjection = viewModel.playbackProjection
        self.artworkProjection = viewModel.artworkProjection
    }

    var body: some View {
        VStack(spacing: m.gap) {
            artwork
                .frame(width: m.artwork, height: m.artwork)
                .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                .if(!EnsembleDesign.Performance.prefersReducedVisualEffects) { view in
                    view.elevation(playbackProjection.isPlaying ? .lifted(tint: .black) : .resting)
                }
                .scaleEffect(artworkScale)
                .animation(
                    reduceMotion ? .easeInOut(duration: 0.2) : .spring(response: 0.55, dampingFraction: 0.7),
                    value: playbackProjection.playbackState
                )
                .scaleEffect(!reduceMotion && entrance == .waiting ? 0.96 : 1)
            titleBlock.nowPlayingControlsEntrance()
        }
        .frame(width: m.column, height: m.heroHeight)
    }

    private var cornerRadius: CGFloat {
        ArtworkCornerRadius.square(for: m.artwork)
    }

    private var artworkScale: CGFloat {
        !reduceMotion && playbackProjection.playbackState == .paused ? 0.86 : 1
    }

    @ViewBuilder
    private var artwork: some View {
        if playbackProjection.currentTrack != nil {
            ResolvedArtworkImageView(image: artworkProjection.artworkImage)
                .contrast(1.1)
                .favoriteArtworkFeedback(isEnabled: canFavoriteArtwork) {
                    guard let track = playbackProjection.currentTrack,
                        !viewModel.isTrackFavorited(track)
                    else { return }
                    Task { await viewModel.setTrackFavorite(true, for: track) }
                }
        } else {
            Rectangle()
                .fill(EnsembleDesign.Color.primaryText.opacity(EnsembleScaffold.NowPlaying.emptyArtworkFillOpacity))
                .overlay(
                    Image(systemName: EnsembleDesign.Icon.musicNote)
                        .font(EnsembleDesign.Typography.emptyStateIcon)
                        .foregroundColor(
                            EnsembleDesign.Color.primaryText.opacity(
                                EnsembleScaffold.NowPlaying.emptyArtworkIconOpacity))
                )
        }
    }

    @ViewBuilder
    private var titleBlock: some View {
        if let track = playbackProjection.currentTrack {
            NowPlayingTitleRow(
                track: track,
                onShowInfo: { navigation.show(.info) },
                onOpen: open
            )
        } else {
            VStack(spacing: EnsembleScaffold.NowPlaying.secondaryControlsStackSpacing) {
                Text("Nothing Playing")
                    .font(EnsembleDesign.Typography.sectionTitle)
                    .foregroundColor(EnsembleDesign.Color.primaryText)
                Text("Play music from your library to start listening")
                    .font(EnsembleDesign.Typography.stateMessage)
                    .foregroundColor(EnsembleDesign.Color.secondaryText)
                    .multilineTextAlignment(.center)
            }
            .frame(width: m.column, height: m.titleRowHeight)
        }
    }

    private var canFavoriteArtwork: Bool {
        guard let track = playbackProjection.currentTrack else { return false }
        return viewModel.isTrackFavorited(track)
            || track.actionAvailability(for: .favorite, isFavorited: false).isAvailable
    }

    private func open(_ destination: NavigationCoordinator.Destination) {
        navigationCoordinator.navigateFromNowPlaying(to: destination)
        if let dismissNowPlaying {
            dismissNowPlaying()
        } else {
            dismiss()
        }
    }
}
struct NowPlayingControlsStack<Hero: View>: View {
    let viewModel: NowPlayingViewModel
    @ViewBuilder let hero: () -> Hero
    @ViewBuilder let bar: () -> NowPlayingBar
    @Environment(\.nowPlayingMetrics) private var m

    var body: some View {
        VStack(spacing: m.gap) {
            hero()
                .frame(height: m.heroHeight)
            NowPlayingPlaybackGroup(viewModel: viewModel)
            bar().nowPlayingControlsEntrance()
        }
        .frame(width: m.column, height: m.stackHeight)
    }
}
#endif
