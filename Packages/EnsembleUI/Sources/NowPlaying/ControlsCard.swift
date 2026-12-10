#if !os(tvOS)
import EnsembleCore
import EnsembleDesignTokens
import SwiftUI

struct ControlsCard: View {
    let viewModel: NowPlayingViewModel
    var drawerProgress: CGFloat
    var onDismissDrawer: (() -> Void)?
    let onTitleHeightChange: (CGFloat) -> Void
    private let playbackProjection: NowPlayingPlaybackProjection
    private let artworkProjection: NowPlayingArtworkProjection
    @Environment(NavigationCoordinator.self) private var navigationCoordinator
    @Environment(\.dismissViewportNowPlaying) private var dismissNowPlaying
    @Environment(\.dismiss) private var dismiss
    @Environment(\.nowPlayingMetrics) private var m
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.nowPlayingEntrance) private var entrance
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.colorScheme) private var colorScheme
    @Namespace private var heroNamespace

    private enum Piece { case artwork, title }

    init(
        viewModel: NowPlayingViewModel,
        drawerProgress: CGFloat = 0,
        onDismissDrawer: (() -> Void)? = nil,
        onTitleHeightChange: @escaping (CGFloat) -> Void
    ) {
        self.viewModel = viewModel
        self.drawerProgress = drawerProgress
        self.onDismissDrawer = onDismissDrawer
        self.onTitleHeightChange = onTitleHeightChange
        self.playbackProjection = viewModel.playbackProjection
        self.artworkProjection = viewModel.artworkProjection
    }

    var body: some View {
        let direction: CGFloat = layoutDirection == .leftToRight ? 1 : -1
        ZStack(alignment: .topLeading) {
            if reduceMotion {
                heroArtwork(size: m.artwork, compactness: 0)
                    .offset(x: direction * (m.column - m.artwork) / 2)
                    .opacity(1 - drawerProgress)
                heroArtwork(size: NowPlayingMetrics.compactArtwork, compactness: 1)
                    .opacity(drawerProgress)
                heroTitle.offset(y: m.artwork + m.identitySpacing)
                compactHeader
            } else {
                let compactSize = NowPlayingMetrics.compactArtwork
                let size = m.artwork + (compactSize - m.artwork) * drawerProgress
                let artworkX = direction * (m.column - m.artwork) / 2 * (1 - drawerProgress)

                Color.clear
                    .frame(width: size, height: size)
                    .matchedGeometryEffect(id: Piece.artwork, in: heroNamespace)
                    .offset(x: artworkX)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                heroArtwork(size: size, compactness: drawerProgress)
                    .matchedGeometryEffect(id: Piece.artwork, in: heroNamespace, properties: .position, isSource: false)

                Color.clear
                    .frame(width: m.column, height: 0)
                    .matchedGeometryEffect(id: Piece.title, in: heroNamespace)
                    .offset(y: (m.artwork + m.identitySpacing) * (1 - drawerProgress))
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                heroTitle
                    .matchedGeometryEffect(
                        id: Piece.title, in: heroNamespace, properties: .position, anchor: .top, isSource: false
                    )
                    .offset(x: direction * (compactSize + 12) * drawerProgress)
                compactHeader
                    .matchedGeometryEffect(
                        id: Piece.title, in: heroNamespace, properties: .position, anchor: .top, isSource: false
                    )
                    .offset(x: -direction * (compactSize + 12) * (1 - drawerProgress))
            }
        }
        .frame(width: m.column, height: m.heroHeight, alignment: .topLeading)
    }

    private var heroTitle: some View {
        titleBlock
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGFloat.self) {
                $0.size.height
            } action: {
                onTitleHeightChange($0)
            }
            .nowPlayingControlsEntrance()
            .opacity(1 - drawerProgress)
            .allowsHitTesting(drawerProgress == 0)
            .accessibilityHidden(drawerProgress > 0)
    }

    private var compactHeader: some View {
        NowPlayingCompactHeader(viewModel: viewModel, onShowInfo: toggleInfo)
            .nowPlayingDrawerHeaderDismiss()
            .environment(\.nowPlayingDismissDrawer, onDismissDrawer)
            .opacity(drawerProgress)
            .allowsHitTesting(onDismissDrawer != nil)
            .accessibilityHidden(onDismissDrawer == nil)
    }

    private func heroArtwork(size: CGFloat, compactness: CGFloat) -> some View {
        artwork
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: ArtworkCornerRadius.square(for: size), style: .continuous))
            .if(!EnsembleDesign.Performance.prefersReducedVisualEffects) { view in
                view.elevation(playbackProjection.isPlaying ? .lifted(tint: artworkShadowColor) : .resting)
            }
            .scaleEffect(artworkScale + (1 - artworkScale) * compactness)
            .animation(
                reduceMotion ? .easeInOut(duration: 0.2) : .spring(response: 0.55, dampingFraction: 0.7),
                value: playbackProjection.playbackState
            )
            .scaleEffect(!reduceMotion && entrance == .waiting ? 0.96 : 1)
            .animation(reduceMotion ? nil : .spring(response: 0.5, dampingFraction: 0.62), value: entrance)
            .allowsHitTesting(compactness == 0 && drawerProgress == 0)
            .accessibilityHidden(compactness > 0 || drawerProgress > 0)
    }

    private var artworkScale: CGFloat {
        !reduceMotion && playbackProjection.playbackState == .paused ? 0.86 : 1
    }

    private var artworkShadowColor: Color {
        artworkProjection.artworkPalette?.dominant?.color(brightness: colorScheme == .light ? 0.55 : 1) ?? .black
    }

    @ViewBuilder
    private var artwork: some View {
        if playbackProjection.currentTrack != nil {
            let image = artworkProjection.artworkImage
            let imageID = image.map(ObjectIdentifier.init)
            ZStack {
                ResolvedArtworkImageView(image: image)
                    .contrast(1.1)
                    .id(imageID)
                    .transition(.opacity)
            }
            .animation(.easeInOut(duration: reduceMotion ? 0.18 : 1.2), value: imageID)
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
                onShowInfo: toggleInfo,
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

    private func toggleInfo() {
        viewModel.toggleDrawer(.info, reduceMotion: reduceMotion)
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
    let onScrubberHeightChange: (CGFloat) -> Void
    @ViewBuilder let hero: () -> Hero
    @ViewBuilder let bar: () -> NowPlayingBar
    @Environment(\.nowPlayingMetrics) private var m

    var body: some View {
        VStack(spacing: m.gap) {
            hero()
                .frame(height: m.heroHeight)
            NowPlayingPlaybackGroup(viewModel: viewModel, onScrubberHeightChange: onScrubberHeightChange)
            bar().nowPlayingControlsEntrance()
        }
        .frame(width: m.column, height: m.stackHeight, alignment: .bottom)
    }
}
#endif
