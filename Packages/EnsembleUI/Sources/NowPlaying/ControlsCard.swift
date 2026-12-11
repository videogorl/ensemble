#if !os(tvOS)
import EnsembleCore
import EnsembleDesignTokens
import SwiftUI

struct ControlsCard: View, Animatable {
    let viewModel: NowPlayingViewModel
    var drawerProgress: CGFloat
    var onDismissDrawer: (() -> Void)?
    private let playbackProjection: NowPlayingPlaybackProjection
    private let artworkProjection: NowPlayingArtworkProjection
    @Environment(NavigationCoordinator.self) private var navigationCoordinator
    @Environment(\.dismissViewportNowPlaying) private var dismissNowPlaying
    @Environment(\.dismiss) private var dismiss
    @Environment(\.nowPlayingMetrics) private var m
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.nowPlayingPresentationMotion) private var presentationMotion
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.nowPlayingArtistPhoto) private var artistPhoto
    @Environment(\.nowPlayingUsesVisualizerBackdrop) private var usesVisualizerBackdrop

    var animatableData: CGFloat {
        get { drawerProgress }
        set { drawerProgress = newValue }
    }

    init(
        viewModel: NowPlayingViewModel,
        drawerProgress: CGFloat = 0,
        onDismissDrawer: (() -> Void)? = nil
    ) {
        self.viewModel = viewModel
        self.drawerProgress = drawerProgress
        self.onDismissDrawer = onDismissDrawer
        self.playbackProjection = viewModel.playbackProjection
        self.artworkProjection = viewModel.artworkProjection
    }

    private var hidesHeroArtwork: Bool {
        artistPhoto != nil || usesVisualizerBackdrop
    }

    var body: some View {
        let direction: CGFloat = layoutDirection == .leftToRight ? 1 : -1
        let progress = min(max(drawerProgress, 0), 1)
        let artworkProgress = min(progress / 0.8, 1)
        let fadesInPlace = reduceMotion || hidesHeroArtwork
        let compactSize = NowPlayingMetrics.compactArtwork
        let heroSize = fadesInPlace ? m.artwork : m.artwork + (compactSize - m.artwork) * artworkProgress
        let heroX = direction * (m.column - m.artwork) / 2 * (fadesInPlace ? 1 : 1 - artworkProgress)
        let heroY = m.artworkTop * (fadesInPlace ? 1 : 1 - artworkProgress)
        ZStack(alignment: .topLeading) {
            heroArtwork(size: heroSize, compactness: fadesInPlace ? 0 : artworkProgress, x: heroX)
                .offset(y: heroY)
                .opacity(fadesInPlace ? 1 - artworkProgress : 1)
            if fadesInPlace && artworkProgress > 0 {
                heroArtwork(size: compactSize, compactness: 1)
                    .opacity(artworkProgress)
            }
            heroTitle
                .offset(y: m.artworkAreaHeight)
                .opacity(max(0, 1 - progress / 0.3))
            compactHeader
                .opacity(max(0, (progress - 0.8) / 0.2))
        }
        .frame(width: m.column, height: m.heroHeight, alignment: .topLeading)
    }

    private var heroTitle: some View {
        titleBlock
            .frame(height: m.titleRowHeight)
            .nowPlayingPresentationControls()
            .allowsHitTesting(drawerProgress <= 0)
            .accessibilityHidden(drawerProgress > 0)
    }

    private var compactHeader: some View {
        NowPlayingCompactHeader(viewModel: viewModel) { onDismissDrawer?() }
            .nowPlayingPresentationControls()
            .allowsHitTesting(onDismissDrawer != nil && drawerProgress >= 1)
            .accessibilityHidden(onDismissDrawer == nil || drawerProgress < 1)
    }

    private func heroArtwork(size: CGFloat, compactness: CGFloat, x: CGFloat = 0) -> some View {
        let isPaused = playbackProjection.playbackState == .paused
        let pauseScale: CGFloat = !reduceMotion && isPaused ? 0.86 : 1
        let scale = pauseScale + (1 - pauseScale) * compactness
        let hidesHeroArtwork = self.hidesHeroArtwork
        let playPauseAnimation: Animation =
            reduceMotion ? .easeInOut(duration: 0.2) : .spring(response: 0.55, dampingFraction: 0.7)
        return Color.clear
            .frame(width: size, height: size)
            .overlay {
                GeometryReader { geometry in
                    let source = presentationMotion?.source
                    let target = geometry.frame(in: .named(NowPlayingCoverSpace.presentation))
                    let closed = 1 - (presentationMotion?.progress ?? 1)
                    let opacity = hidesHeroArtwork ? max(compactness, 1 - (1 - closed) / 0.7) : 1
                    let travel = presentationMotion?.surfaceTravel ?? 0
                    let appearanceScale = source.map { scale + ($0.width / max(1, size) - scale) * closed } ?? scale
                    let radius = ArtworkCornerRadius.square(for: size)
                    let cornerRadius =
                        source.map {
                            radius + (ArtworkCornerRadius.square(for: $0.width) * size / max(1, $0.width) - radius)
                                * closed
                        } ?? radius
                    let showsElevation = closed < 0.92 && !EnsembleDesign.Performance.prefersReducedVisualEffects
                    let elevationProgress = Double(isPaused ? 0 : 1) * Double(1 - compactness)

                    artwork
                        .frame(width: size, height: size)
                        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                        .elevation(
                            from: .resting,
                            to: .lifted(tint: artworkShadowColor),
                            progress: elevationProgress,
                            opacity: showsElevation ? 1 : 0
                        )
                        .scaleEffect(scale)
                        .animation(playPauseAnimation, value: isPaused)
                        .scaleEffect(appearanceScale / scale)
                        .offset(
                            x: source.map { x + ($0.midX - target.midX - x) * closed } ?? x,
                            y: source.map { ($0.midY - target.midY - travel) * closed } ?? 0
                        )
                        .opacity(Double(opacity * (source == nil ? 1 - closed : 1)))
                        .animation(reduceMotion ? nil : .nowPlayingArtistPhoto, value: hidesHeroArtwork)
                }
            }
            .allowsHitTesting(
                !hidesHeroArtwork && compactness == 0 && drawerProgress == 0 && presentationMotion?.isVisible != false
            )
            .accessibilityHidden(
                hidesHeroArtwork || compactness > 0 || drawerProgress > 0 || presentationMotion?.isVisible == false)
    }

    private var artworkShadowColor: Color {
        artworkProjection.artworkPalette?.dominant?.color(brightness: colorScheme == .light ? 0.55 : 1) ?? .black
    }

    private var artwork: some View {
        ResolvedArtworkImageView(image: artworkProjection.artworkImage)
            .favoriteArtworkFeedback(isEnabled: canFavoriteArtwork) {
                guard let track = playbackProjection.currentTrack,
                    !viewModel.isTrackFavorited(track)
                else { return }
                Task { await viewModel.setTrackFavorite(true, for: track) }
            }
    }

    @ViewBuilder
    private var titleBlock: some View {
        if let track = playbackProjection.currentTrack {
            NowPlayingTitleRow(
                track: track,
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
            .frame(width: m.column)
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
        VStack(spacing: 0) {
            hero()
                .frame(height: m.heroHeight + m.groupGap, alignment: .top)
            NowPlayingPlaybackGroup(viewModel: viewModel)
                .nowPlayingAccentScope()
                .nowPlayingPresentationControls()
            bar()
                .nowPlayingPresentationControls()
                .padding(.top, m.groupGap)
        }
        .frame(width: m.column, height: m.stackHeight, alignment: .bottom)
    }
}
#endif
