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
    #if !os(tvOS)
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    #endif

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
                baseBackgroundColor
                selectedBackdrop
                auroraOverlay
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var showsVisualizer: Bool {
        isLive && NowPlayingVisualizer.isShowing(settings: settingsManager, track: playbackProjection.currentTrack)
    }

    private static let ambientDimOpacity = 0.05

    @ViewBuilder
    private var selectedBackdrop: some View {
        #if os(tvOS)
        artworkBackdrop
        readabilityOverlay
        #else
        switch settingsManager.nowPlayingBackdropMode {
        case .artwork:
            artworkBackdrop
            readabilityOverlay
        case .color:
            if #available(iOS 18, macOS 15, *) {
                NowPlayingColorBackdrop(source: colorSource, animates: animatesBackdrop, reduceMotion: reduceMotion) {
                    artworkBackdrop
                }
            } else {
                artworkBackdrop
            }
            readabilityOverlay
        case .artist:
            NowPlayingArtistBackdrop(
                viewModel: viewModel,
                animates: animatesBackdrop,
                reduceMotion: reduceMotion,
                usesDarkPresentation: usesDarkPresentation,
                wash: baseBackgroundColor
            ) {
                artworkBackdrop
                readabilityOverlay
            } readability: {
                readabilityOverlay
            }
        }
        #endif
    }

    #if !os(tvOS)
    private var colorSource: NowPlayingColorSource {
        if let palette = artworkProjection.artworkPalette, !palette.colors.isEmpty {
            return .palette(palette)
        }
        return artworkProjection.isPreparingBackdrop ? .loading : .unavailable
    }

    private var animatesBackdrop: Bool {
        isLive && scenePhase == .active && !reduceMotion && !powerStateMonitor.isLowPowerMode
    }
    #endif

    private var artworkBackdrop: some View {
        BlurredArtworkBackground(
            image: artworkProjection.artworkImage,
            preBlurredImage: artworkProjection.blurredArtworkImage,
            topDimming: 0,
            bottomDimming: 0,
            overlayColor: baseBackgroundColor
        )
        .saturation(usesDarkPresentation ? 1.0 : 1.35)
    }

    @ViewBuilder
    private var auroraOverlay: some View {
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
