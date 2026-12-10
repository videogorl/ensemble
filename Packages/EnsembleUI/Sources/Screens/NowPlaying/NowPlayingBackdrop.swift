import EnsembleCore
import EnsembleDesignTokens
import SwiftUI

public struct NowPlayingBackdrop: View {
    @Environment(DependencyContainer.self) private var dependencies
    let viewModel: NowPlayingViewModel
    private let artworkProjection: NowPlayingArtworkProjection
    private let playbackProjection: NowPlayingPlaybackProjection
    let consumer: VisualizationConsumer
    let activeContentMaxWidth: CGFloat?
    let forceDarkPresentation: Bool
    let isLive: Bool
    let isAmbient: Bool

    private var settingsManager: SettingsManager { dependencies.settingsManager }
    private var powerStateMonitor: PowerStateMonitor { dependencies.powerStateMonitor }
    @Environment(\.colorScheme) private var colorScheme

    public init(
        viewModel: NowPlayingViewModel,
        consumer: VisualizationConsumer,
        activeContentMaxWidth: CGFloat?,
        forceDarkPresentation: Bool,
        isLive: Bool = true,
        isAmbient: Bool = false
    ) {
        self.viewModel = viewModel
        self.artworkProjection = viewModel.artworkProjection
        self.playbackProjection = viewModel.playbackProjection
        self.consumer = consumer
        self.activeContentMaxWidth = activeContentMaxWidth
        self.forceDarkPresentation = forceDarkPresentation
        self.isLive = isLive
        self.isAmbient = isAmbient
    }

    public var body: some View {
        ZStack {
            if showsVisualizer {
                NowPlayingVisualizerBackdrop(
                    isPlaying: playbackProjection.playbackState == .playing,
                    dimOpacity: isAmbient ? Self.ambientDimOpacity : EnsembleScaffold.NowPlaying.visualizerDimOpacity
                )
            } else {
                artworkBackdrop
            }
        }
        .ignoresSafeArea()
    }

    private var showsVisualizer: Bool {
        isLive && NowPlayingVisualizer.isShowing(settings: settingsManager, track: playbackProjection.currentTrack)
    }

    private static let ambientDimOpacity = 0.05

    @ViewBuilder
    private var artworkBackdrop: some View {
        baseBackgroundColor
            .ignoresSafeArea()

        BlurredArtworkBackground(
            image: artworkProjection.artworkImage,
            preBlurredImage: artworkProjection.blurredArtworkImage,
            overlayColor: overlayColor
        )
        .saturation(usesDarkPresentation ? 1.0 : 1.35)

        readabilityOverlay
            .allowsHitTesting(false)

        if isLive && settingsManager.auroraVisualizationEnabled
            && playbackProjection.currentTrack?.sourceCapabilities.supportsWaveform != false
        {
            AuroraVisualizationView(
                playbackService: dependencies.playbackService,
                consumer: consumer,
                accentColor: settingsManager.accentColor.color,
                isLowPowerMode: powerStateMonitor.isLowPowerMode,
                activeContentMaxWidth: activeContentMaxWidth
            )
            .allowsHitTesting(false)
        }
    }

    private var usesDarkPresentation: Bool {
        forceDarkPresentation || colorScheme == .dark
    }

    private var baseBackgroundColor: Color {
        usesDarkPresentation ? .black : platformBackgroundColor
    }

    private var overlayColor: Color {
        usesDarkPresentation ? .black : platformBackgroundColor
    }

    @ViewBuilder
    private var readabilityOverlay: some View {
        if usesDarkPresentation {
            Color.black.opacity(
                isAmbient ? Self.ambientDimOpacity : EnsembleScaffold.NowPlaying.backgroundDarkOverlayOpacity)
        } else {
            platformBackgroundColor.opacity(EnsembleScaffold.NowPlaying.backgroundLightOverlayOpacity)
        }
    }

    private var platformBackgroundColor: Color {
        #if os(iOS)
        return Color(uiColor: .systemBackground)
        #elseif os(macOS)
        return Color(nsColor: .windowBackgroundColor)
        #else
        return .white
        #endif
    }
}
