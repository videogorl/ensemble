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
    @Environment(\.nowPlayingPresentationMotion) private var presentationMotion
    static let colorCrossfadeDuration: TimeInterval = 4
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
                    dimOpacity: isAmbient ? Self.ambientDimOpacity : EnsembleScaffold.NowPlaying.visualizerDimOpacity,
                    accentColor: accentColor
                )
            } else {
                styledBackdrop
            }
        }
        .if(extendsIntoSafeArea) { $0.ignoresSafeArea() }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var extendsIntoSafeArea: Bool {
        #if os(tvOS)
        true
        #else
        presentationMotion == nil
        #endif
    }

    private var showsVisualizer: Bool {
        isLive && NowPlayingVisualizer.isShowing(settings: settingsManager, track: playbackProjection.currentTrack)
    }

    private static let ambientDimOpacity = 0.05

    @ViewBuilder
    private var styledBackdrop: some View {
        let layers = ZStack {
            baseBackgroundColor
            selectedBackdrop
            auroraOverlay
        }
        #if os(tvOS)
        layers
        #else
        let wash: Color =
            usesDarkPresentation
            ? .black.opacity(NowPlayingAccentContrast.darkWashOpacity)
            : .white.opacity(NowPlayingAccentContrast.lightWashOpacity)
        layers
            .overlay {
                if settingsManager.nowPlayingBackdropMode != .artist { wash }
            }
        #endif
    }

    @ViewBuilder
    private var selectedBackdrop: some View {
        #if os(tvOS)
        artworkBackdrop
        readabilityOverlay
        #else
        switch settingsManager.nowPlayingBackdropMode {
        case .artwork:
            artworkBackdrop
        case .color:
            if #available(iOS 18, macOS 15, *) {
                NowPlayingColorBackdrop(source: colorSource, animates: animatesBackdrop, reduceMotion: reduceMotion) {
                    artworkBackdrop
                }
            } else {
                artworkBackdrop
            }
        case .artist:
            NowPlayingArtistBackdrop(
                viewModel: viewModel,
                animates: animatesBackdrop,
                reduceMotion: reduceMotion,
                usesDarkPresentation: usesDarkPresentation,
                wash: baseBackgroundColor
            ) {
                artworkBackdrop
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
            shouldIgnoreSafeArea: extendsIntoSafeArea,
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
                accentColor: accentColor,
                isLowPowerMode: powerStateMonitor.isLowPowerMode,
                expandsBeyondBounds: extendsIntoSafeArea,
                activeContentMaxWidth: activeContentMaxWidth
            )
            .allowsHitTesting(false)
        }
    }

    private var accentColor: Color {
        #if os(tvOS)
        settingsManager.accentColor.color
        #else
        .accentColor
        #endif
    }

    private var usesDarkPresentation: Bool {
        forceDarkPresentation || colorScheme == .dark
    }

    private var baseBackgroundColor: Color {
        usesDarkPresentation ? .black : platformBackgroundColor
    }

    #if os(tvOS)
    @ViewBuilder
    private var readabilityOverlay: some View {
        if usesDarkPresentation {
            Color.black.opacity(
                isAmbient ? Self.ambientDimOpacity : EnsembleScaffold.NowPlaying.backgroundDarkOverlayOpacity)
        } else {
            platformBackgroundColor.opacity(EnsembleScaffold.NowPlaying.backgroundLightOverlayOpacity)
        }
    }
    #endif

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
