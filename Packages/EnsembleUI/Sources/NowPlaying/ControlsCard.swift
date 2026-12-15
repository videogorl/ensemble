#if !os(tvOS)
import EnsembleCore
import EnsembleDesignTokens
import SwiftUI

extension EnvironmentValues {
    var nowPlayingShowsArtworkRow: Bool {
        nowPlayingArtistPhoto != nil || nowPlayingUsesVisualizerBackdrop
    }
}

struct ControlsCard: View {
    let viewModel: NowPlayingViewModel
    var drawerProgress: CGFloat = 0
    var onDismissDrawer: (() -> Void)?
    @Environment(\.nowPlayingShowsArtworkRow) private var showsArtworkRow
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ControlsCardStage(
            viewModel: viewModel,
            drawerProgress: drawerProgress,
            rowProgress: showsArtworkRow ? 1 : 0,
            onDismissDrawer: onDismissDrawer
        )
        .animation(.nowPlayingDrawer(reduceMotion: reduceMotion), value: showsArtworkRow)
    }
}

private struct ControlsCardStage: View, Animatable {
    let viewModel: NowPlayingViewModel
    var drawerProgress: CGFloat
    var rowProgress: CGFloat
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
    @Environment(\.nowPlayingShowsArtworkRow) private var showsArtworkRow

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(drawerProgress, rowProgress) }
        set {
            drawerProgress = newValue.first
            rowProgress = newValue.second
        }
    }

    init(
        viewModel: NowPlayingViewModel,
        drawerProgress: CGFloat,
        rowProgress: CGFloat,
        onDismissDrawer: (() -> Void)?
    ) {
        self.viewModel = viewModel
        self.drawerProgress = drawerProgress
        self.rowProgress = rowProgress
        self.onDismissDrawer = onDismissDrawer
        self.playbackProjection = viewModel.playbackProjection
        self.artworkProjection = viewModel.artworkProjection
    }

    var body: some View {
        let direction: CGFloat = layoutDirection == .leftToRight ? 1 : -1
        let progress = min(max(drawerProgress, 0), 1)
        let docked = min(progress / 0.8, 1)
        let row = min(max(rowProgress, 0), 1)
        let compactSize = NowPlayingMetrics.compactArtwork
        let heroX = direction * (m.column - m.artwork) / 2
        ZStack(alignment: .topLeading) {
            if reduceMotion {
                heroArtwork(size: m.artwork, compactness: 0, x: heroX)
                    .offset(y: m.artworkTop)
                    .opacity((1 - docked) * (1 - row))
                if docked > 0 && row < 1 {
                    heroArtwork(size: compactSize, compactness: 1)
                        .offset(y: m.compactArtworkInset)
                        .opacity(docked * (1 - row))
                }
                if row > 0 {
                    heroArtwork(size: compactSize, compactness: 1)
                        .offset(y: m.compactRowTop + m.compactArtworkInset)
                        .opacity(row)
                }
            } else {
                let dockedSize = m.artwork + (compactSize - m.artwork) * docked
                let dockedY = m.artworkTop + (m.compactArtworkInset - m.artworkTop) * docked
                heroArtwork(
                    size: dockedSize + (compactSize - dockedSize) * row,
                    compactness: docked + (1 - docked) * row,
                    x: heroX * (1 - docked) * (1 - row)
                )
                .offset(y: dockedY + (m.compactRowTop + m.compactArtworkInset - dockedY) * row)
            }
            heroTitle
                .offset(y: m.artworkAreaHeight)
                .opacity(max(0, 1 - progress / 0.3) * (1 - row))
            compactHeader(isActive: !showsArtworkRow && onDismissDrawer != nil && drawerProgress >= 1)
                .opacity(max(0, (progress - 0.8) / 0.2) * (1 - row))
            compactHeader(isActive: showsArtworkRow && (drawerProgress == 0 || onDismissDrawer != nil))
                .offset(y: m.compactRowTop)
                .opacity(row)
        }
        .frame(width: m.column, height: m.heroHeight, alignment: .topLeading)
    }

    private var heroTitle: some View {
        titleBlock
            .frame(height: m.titleRowHeight)
            .nowPlayingPresentationControls()
            .allowsHitTesting(!showsArtworkRow && drawerProgress <= 0)
            .accessibilityHidden(showsArtworkRow || drawerProgress > 0)
    }

    private func compactHeader(isActive: Bool) -> some View {
        NowPlayingCompactHeader(
            viewModel: viewModel,
            action: onDismissDrawer ?? openArtist,
            hint: onDismissDrawer == nil ? "Opens artist" : "Closes the drawer"
        )
        .nowPlayingPresentationControls()
        .allowsHitTesting(isActive)
        .accessibilityHidden(!isActive)
    }

    private var openArtist: (() -> Void)? {
        guard let track = playbackProjection.currentTrack, let id = track.artistRatingKey else { return nil }
        return { open(.artist(id: id, sourceKey: track.sourceCompositeKey)) }
    }

    private func heroArtwork(size: CGFloat, compactness: CGFloat, x: CGFloat = 0) -> some View {
        let isPaused = playbackProjection.playbackState == .paused
        let pauseScale: CGFloat = !reduceMotion && isPaused ? 0.86 : 1
        let scale = pauseScale + (1 - pauseScale) * compactness
        let playPauseAnimation: Animation =
            reduceMotion ? .easeInOut(duration: 0.2) : .spring(response: 0.55, dampingFraction: 0.7)
        return Color.clear
            .frame(width: size, height: size)
            .overlay {
                GeometryReader { geometry in
                    let source = presentationMotion?.source
                    let target = geometry.frame(in: .named(NowPlayingCoverSpace.presentation))
                    let closed = 1 - (presentationMotion?.progress ?? 1)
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
                        .opacity(source == nil ? 1 - closed : 1)
                }
            }
            .allowsHitTesting(
                !showsArtworkRow && compactness == 0 && drawerProgress == 0 && presentationMotion?.isVisible != false
            )
            .accessibilityHidden(
                showsArtworkRow || compactness > 0 || drawerProgress > 0 || presentationMotion?.isVisible == false)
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
