#if !os(tvOS)
import EnsembleDesignTokens
import EnsembleCore
import SwiftUI

// MARK: - MiniPlayer

/// Layout shell for the mini player pill. Does NOT observe NowPlayingViewModel —
/// sub-views (MiniPlayerTrackInfo, MiniPlayerControls, MiniPlayerBackground) each
/// own a scoped @ObservedObject so only the relevant slice of UI re-renders on
/// NVM publishes. This prevents the full body (gestures, context menu, background)
/// from re-evaluating on every 0.5s playback tick.
public struct MiniPlayer: View {
    public enum SurfaceStyle {
        case automatic
    }

    let viewModel: NowPlayingViewModel
    let onTap: () -> Void

    @Environment(NavigationCoordinator.self) private var navigationCoordinator
    #if os(iOS)
    @Environment(\.miniPlayerSurfaceFrameChanged) private var surfaceFrameChanged
    #endif
    @State private var verticalOffset: CGFloat = 0
    @State private var playlistActionRequest: PlaylistActionPresentationRequest?

    private let isFloating: Bool
    private let showsWaveform: Bool
    private let waveformColor: Color
    private let horizontalPadding: CGFloat
    private let surfaceStyle: SurfaceStyle
    private let pillCornerRadius: CGFloat = EnsembleScaffold.MiniPlayer.cornerRadius

    public init(
        viewModel: NowPlayingViewModel,
        isFloating: Bool = false,
        showsWaveform: Bool = false,
        waveformColor: Color = .primary,
        horizontalPadding: CGFloat? = nil,
        surfaceStyle: SurfaceStyle = .automatic,
        onTap: @escaping () -> Void
    ) {
        self.viewModel = viewModel
        self.isFloating = isFloating
        self.showsWaveform = showsWaveform
        self.waveformColor = waveformColor
        self.horizontalPadding = horizontalPadding ?? (
            isFloating
                ? EnsembleScaffold.MiniPlayer.floatingHorizontalPadding
                : EnsembleScaffold.MiniPlayer.inlineHorizontalPadding
        )
        self.surfaceStyle = surfaceStyle
        self.onTap = onTap
    }

    public var body: some View {
        // Branch on OS version for surface treatment, then apply shared interaction modifiers.
        pillContent
            .frame(maxWidth: .infinity)
            .modifier(MiniPlayerSurface(style: surfaceStyle, cornerRadius: pillCornerRadius))
        .contentShape(RoundedRectangle(cornerRadius: pillCornerRadius))
        #if os(iOS)
        .onGeometryChange(for: CGRect.self) {
            $0.frame(in: .global)
        } action: { frame in
            surfaceFrameChanged?(frame.isEmpty ? nil : frame, showsWaveform)
        }
        #endif
        .background {
            Color.clear
                .contentShape(RoundedRectangle(cornerRadius: pillCornerRadius))
                .onTapGesture(perform: onTap)
        }
        .modifier(
            MiniPlayerSwipeModifier(
                animation: .spring(),
                onChange: { translation in
                    if translation.height < 0 {
                        verticalOffset = translation.height * EnsembleScaffold.MiniPlayer.verticalSwipeRubberBandFactor
                    }
                },
                onCommit: { translation in
                    if translation.height < -EnsembleScaffold.MiniPlayer.verticalOpenThreshold { onTap() }
                },
                reset: { verticalOffset = 0 }
            )
        )
        .padding(.horizontal, horizontalPadding)
        .padding(.bottom, isFloating ? 0 : EnsembleScaffold.MiniPlayer.inlineBottomPadding)
        .offset(y: verticalOffset)
        .contextMenu {
            // Context menu closures are evaluated lazily on long press,
            // so they read the live viewModel values without needing observation.
            if let track = viewModel.currentTrack {
                TrackActionsContextMenu(
                    track: track,
                    nowPlayingVM: viewModel,
                    context: .miniPlayer,
                    onAddToPlaylist: { selectedTrack in
                        playlistActionRequest = PlaylistActionPresentationHost.request(for: [selectedTrack])
                    },
                    onGoToAlbum: {
                        if let destination = NavigationCoordinator.Destination.album(for: track) {
                            navigationCoordinator.navigateFromMenu(
                                to: destination
                            )
                        }
                    },
                    onGoToArtist: {
                        if let artistId = track.artistRatingKey {
                            navigationCoordinator.navigateFromMenu(
                                to: .artist(id: artistId, sourceKey: track.sourceCompositeKey)
                            )
                        }
                    },
                        playlistRemoval: viewModel.currentPlaylistRemoval
                )

                Section {
                    Button {
                        onTap()
                    } label: {
                        Label("Show Now Playing", systemImage: EnsembleDesign.Icon.playlist)
                    }
                }
            }
        }
        .playlistActionPresentation(request: $playlistActionRequest, nowPlayingVM: viewModel)
    }

    // MARK: - Pill Content

    /// Composed of scoped sub-views so observation stays local.
    /// The parent body (above) doesn't re-evaluate when NVM publishes.
    private var pillContent: some View {
        MiniPlayerTrackInfo(
            playbackProjection: viewModel.playbackProjection,
            artworkProjection: viewModel.artworkProjection,
            viewModel: viewModel,
            showsWaveform: showsWaveform,
            waveformColor: waveformColor,
            onOpen: onTap
        )
    }
}

// MARK: - Track Info Sub-View

/// Handles track display (artwork + text + swipe gesture) and
/// the "Nothing Playing" empty state. Owns @ObservedObject so only this slice
/// re-renders on NVM changes — the parent MiniPlayer body (gestures, background,
/// context menu) stays untouched.
struct MiniPlayerTrackInfo: View {
    let playbackProjection: NowPlayingPlaybackProjection
    let artworkProjection: NowPlayingArtworkProjection
    let viewModel: NowPlayingViewModel
    let showsWaveform: Bool
    let waveformColor: Color
    let onOpen: () -> Void
    var showsArtwork = true

    @State private var dragOffset: CGFloat = 0
    @State private var opacity: Double = 1.0

    private let artworkDimension: CGFloat = EnsembleScaffold.MiniPlayer.artworkDimension

    private var artworkCornerRadius: CGFloat {
        ArtworkCornerRadius.square(for: artworkDimension)
    }

    var body: some View {
        VStack(spacing: EnsembleDesign.Spacing.none) {
            if let track = playbackProjection.currentTrack {
                Group {
                    if showsWaveform {
                        largeScreenTrackRow(for: track)
                    } else {
                        compactTrackRow(for: track)
                    }
                }
                .padding(.horizontal, TrackListLayoutMetrics.rowHorizontalPadding)
                .padding(
                    .vertical,
                    showsWaveform
                        ? EnsembleScaffold.MiniPlayer.largeRowVerticalPadding
                        : TrackListLayoutMetrics.rowVerticalPadding
                )
            } else {
                // Nothing Playing state
                HStack(spacing: TrackListLayoutMetrics.rowInterItemSpacing) {
                    openNowPlayingButton { emptyTrackInfoLane }

                    Spacer()

                    MiniPlayerControls(
                        playbackProjection: playbackProjection,
                        viewModel: viewModel,
                        showsPreviousButton: showsWaveform,
                        showsActionsMenu: showsWaveform
                    )
                    .disabled(true)
                    .opacity(EnsembleScaffold.MiniPlayer.unavailableControlOpacity)
                }
                .padding(.horizontal, TrackListLayoutMetrics.rowHorizontalPadding)
                .padding(.vertical, TrackListLayoutMetrics.rowVerticalPadding)
            }
        }
        // Keep layout tightly bound to rendered content height to avoid oversized touch regions.
        .fixedSize(horizontal: false, vertical: true)
        .clipped()
    }

    private var emptyTrackInfoLane: some View {
        HStack(spacing: TrackListLayoutMetrics.rowInterItemSpacing) {
            trackArtwork(image: nil)

            Text("Nothing Playing")
                .font(EnsembleDesign.Typography.miniPlayerTitle)
                .foregroundColor(EnsembleDesign.Color.primaryText)
                .lineLimit(1)
        }
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        .layoutPriority(1)
    }

    private func compactTrackRow(for track: Track) -> some View {
        HStack(spacing: TrackListLayoutMetrics.rowInterItemSpacing) {
            openNowPlayingButton {
                trackInfoLane(for: track)
            }

            Spacer(minLength: EnsembleDesign.Spacing.none)

            MiniPlayerControls(
                playbackProjection: playbackProjection,
                viewModel: viewModel
            )
            .layoutPriority(0.4)
        }
    }

    private func largeScreenTrackRow(for track: Track) -> some View {
        HStack(spacing: TrackListLayoutMetrics.rowInterItemSpacing) {
            openNowPlayingButton {
                trackInfoLane(for: track)
            }
            .frame(maxWidth: EnsembleScaffold.MiniPlayer.trackLaneMaximumWidth, alignment: .leading)
            .layoutPriority(1)

            PlaybackScrubber(
                viewModel: viewModel,
                style: .waveformOnly(color: waveformColor, opacity: EnsembleScaffold.MiniPlayer.waveformOpacity)
            )
            .frame(minWidth: EnsembleScaffold.MiniPlayer.waveformTouchSize, maxWidth: .infinity)

            MiniPlayerControls(
                playbackProjection: playbackProjection,
                viewModel: viewModel,
                showsPreviousButton: true,
                showsActionsMenu: true
            )
        }
    }

    private func openNowPlayingButton<Content: View>(
        @ViewBuilder content: () -> Content
    ) -> some View {
        Button(action: onOpen) {
            content()
                .contentShape(Rectangle())
        }
        .buttonStyle(MiniPlayerOpenButtonStyle())
        .accessibilityElement(children: .combine)
        .accessibilityHint("Show Now Playing")
        .accessibilityIdentifier("miniPlayer.open")
    }

    private func trackArtwork(image: PlatformImage?) -> some View {
        let artwork = ResolvedArtworkImageView(image: image)
            .frame(width: artworkDimension, height: artworkDimension)
            .clipShape(RoundedRectangle(cornerRadius: artworkCornerRadius, style: .continuous))
            .opacity(showsArtwork ? 1 : 0)

        #if os(iOS)
        return artwork.modifier(MiniPlayerArtworkSource())
        #else
        return artwork
        #endif
    }

    private func trackInfoLane(for track: Track) -> some View {
        HStack(spacing: TrackListLayoutMetrics.rowInterItemSpacing) {
            trackArtwork(image: artworkProjection.artworkImage)

            // Track info (swipable)
            VStack(alignment: .leading, spacing: EnsembleDesign.Spacing.cardTextGap) {
                Text(track.title)
                    .font(EnsembleDesign.Typography.miniPlayerTitle)
                    .foregroundColor(EnsembleDesign.Color.primaryText)
                    .lineLimit(1)

                if let artist = track.artistName {
                    Text(artist)
                        .font(EnsembleDesign.Typography.miniPlayerSubtitle)
                        .foregroundColor(EnsembleDesign.Color.secondaryText)
                        .lineLimit(1)
                }
            }
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .layoutPriority(showsWaveform ? 0.65 : 1)
        .offset(x: dragOffset)
        .opacity(opacity)
        .contentShape(Rectangle())
        .modifier(
            MiniPlayerSwipeModifier(
                animation: .spring(response: 0.3),
                onChange: { translation in
                    if abs(translation.width) > abs(translation.height) {
                        dragOffset = translation.width
                        opacity = 1.0 - min(
                            abs(translation.width) / EnsembleScaffold.MiniPlayer.horizontalSwipeFadeDistance,
                            EnsembleScaffold.MiniPlayer.horizontalSwipeMaximumFade
                        )
                    }
                },
                onCommit: { translation in
                    guard abs(translation.width) > abs(translation.height) else { return }
                    let threshold = EnsembleScaffold.MiniPlayer.horizontalSwipeThreshold
                    if translation.width > threshold {
                        viewModel.previous()
                    } else if translation.width < -threshold {
                        viewModel.next()
                    }
                },
                reset: {
                    dragOffset = 0
                    opacity = 1
                }
            )
        )
    }
}

private struct MiniPlayerOpenButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.modifier(MiniPlayerOpenHover())
    }
}

private struct MiniPlayerOpenHover: ViewModifier {
    #if os(macOS)
    @State private var isHovering = false

    func body(content: Content) -> some View {
        content
            .background {
                RoundedRectangle(cornerRadius: EnsembleDesign.Radius.compactControl, style: .continuous)
                    .fill(Color.primary.opacity(isHovering ? 0.08 : 0))
                    .padding(-EnsembleDesign.Spacing.xs)
            }
            .animation(.easeOut(duration: 0.12), value: isHovering)
            .onHover { isHovering = $0 }
            .pointerStyle(.link)
    }
    #else
    func body(content: Content) -> some View {
        content.hoverEffect(.highlight)
    }
    #endif
}

// MARK: - Controls Sub-View

/// Play/pause button and next-track button. Owns @ObservedObject scoped to
/// playbackState/isPlaying/isCurrentTrackPlayable — only these small controls
/// re-render on state changes, not the entire MiniPlayer body.
private struct MiniPlayerControls: View {
    let playbackProjection: NowPlayingPlaybackProjection
    let viewModel: NowPlayingViewModel
    var showsPreviousButton = false
    var showsActionsMenu = false

    var body: some View {
        HStack(spacing: EnsembleScaffold.MiniPlayer.controlSpacing) {
            if showsPreviousButton {
                Button(action: viewModel.previous) {
                    Image(systemName: EnsembleDesign.Icon.previous)
                        .font(EnsembleDesign.Typography.detailSubtitle)
                }
                .accessibilityLabel("Previous")
            }

            Button(action: viewModel.togglePlayPause) {
                ZStack {
                    // Show spinner when loading or buffering
                    if playbackProjection.playbackState == .loading || playbackProjection.playbackState == .buffering {
                        ProgressView()
                            .progressViewStyle(CircularProgressViewStyle(tint: .primary))
                            .scaleEffect(EnsembleScaffold.MiniPlayer.controlLoadingScale)
                    } else {
                        Image(systemName: playbackProjection.isPlaying ? EnsembleDesign.Icon.pause : EnsembleDesign.Icon.play)
                            .font(EnsembleDesign.Typography.sectionTitle)
                    }
                }
                .frame(
                    width: EnsembleScaffold.MiniPlayer.actionButtonDimension,
                    height: EnsembleScaffold.MiniPlayer.actionButtonDimension
                )
            }
            // Disable play when track not yet confirmed playable (e.g. pending health check)
            .disabled(!playbackProjection.isPlaying && !playbackProjection.isCurrentTrackPlayable)
            .opacity(!playbackProjection.isPlaying && !playbackProjection.isCurrentTrackPlayable ? EnsembleScaffold.MiniPlayer.unavailableControlOpacity : 1.0)
            .accessibilityLabel(playbackProjection.isPlaying ? "Pause" : "Play")

            Button(action: viewModel.next) {
                Image(systemName: EnsembleDesign.Icon.next)
                    .font(EnsembleDesign.Typography.detailSubtitle)
            }
            .accessibilityLabel("Next")

            if showsActionsMenu {
                MiniPlayerActionsMenuButton(
                    playbackProjection: playbackProjection,
                    ratingProjection: viewModel.ratingProjection,
                    viewModel: viewModel
                )
            }
        }
        .foregroundColor(EnsembleDesign.Color.primaryText)
        .chromelessMediaControlButton()
        .fixedSize(horizontal: true, vertical: false)
    }
}
#if os(iOS)
extension EnvironmentValues {
    @Entry var miniPlayerArtworkFrameChanged: ((CGRect?) -> Void)? = nil
    @Entry var miniPlayerSurfaceFrameChanged: ((CGRect?, Bool) -> Void)? = nil
}

private struct MiniPlayerArtworkSource: ViewModifier {
    @Environment(\.miniPlayerArtworkFrameChanged) private var frameChanged

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGRect.self) {
                $0.frame(in: .global)
            } action: { frame in
                frameChanged?(frame.isEmpty ? nil : frame)
            }
    }
}
#endif
#endif
