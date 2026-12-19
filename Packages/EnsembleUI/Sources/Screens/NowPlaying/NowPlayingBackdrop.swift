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
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.nowPlayingPresentationMotion) private var presentationMotion
    @Environment(\.nowPlayingUsesBackdropPicker) private var usesBackdropPicker
    @Environment(\.nowPlayingUsesVisualizerBackdrop) private var usesVisualizerBackdrop
    @Environment(\.nowPlayingVisualizerColorSink) private var visualizerColorSink
    @Environment(\.nowPlayingArtistPhoto) private var artistPhoto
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
                #if os(tvOS)
                NowPlayingVisualizerBackdrop(
                    isPlaying: playbackProjection.playbackState == .playing,
                    dimOpacity: isAmbient ? Self.ambientDimOpacity : EnsembleScaffold.NowPlaying.visualizerDimOpacity,
                    accentColor: settingsManager.accentColor.color
                )
                #else
                NowPlayingAccented { accentColor in
                    NowPlayingVisualizerBackdrop(
                        isPlaying: playbackProjection.playbackState == .playing,
                        dimOpacity: isAmbient
                            ? Self.ambientDimOpacity : EnsembleScaffold.NowPlaying.visualizerDimOpacity,
                        accentColor: accentColor
                    )
                }
                #endif
            } else {
                #if os(tvOS)
                styledBackdrop
                #else
                if usesVisualizerBackdrop { visualizerBackdrop } else { styledBackdrop }
                NowPlayingDrawerBackdropOverlay(
                    viewModel: viewModel,
                    baseBackgroundColor: baseBackgroundColor,
                    showsMaterial: usesVisualizerBackdrop || artistPhoto == nil
                )
                #endif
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
        #if !os(tvOS)
        guard !usesBackdropPicker else { return false }
        #endif
        return isLive
            && NowPlayingVisualizer.isShowing(settings: settingsManager, track: playbackProjection.currentTrack)
    }

    private static let ambientDimOpacity = 0.05

    @ViewBuilder
    private var styledBackdrop: some View {
        ZStack {
            baseBackgroundColor
            selectedBackdrop
            #if !os(tvOS)
            if settingsManager.nowPlayingBackdropMode != .artist {
                artworkReadabilityWash
            }
            #endif
            auroraOverlay
        }
    }

    @ViewBuilder
    private var selectedBackdrop: some View {
        #if os(tvOS)
        artworkBackdrop
        readabilityOverlay
        #else
        switch settingsManager.nowPlayingBackdropMode {
        case .color, .visualizer:
            colorBackdrop(animates: animatesBackdrop)
        case .artist:
            NowPlayingArtistBackdrop(
                viewModel: viewModel,
                animates: animatesBackdrop && playbackProjection.isPlaying && viewModel.drawer == nil
                    && (presentationMotion?.isVisible ?? true),
                reduceMotion: reduceMotion,
                wash: baseBackgroundColor
            ) {
                colorBackdrop(animates: animatesBackdrop && artistPhoto == nil)
                    .overlay { artworkReadabilityWash }
            }
        }
        #endif
    }

    #if !os(tvOS)
    @ViewBuilder
    private func colorBackdrop(animates: Bool) -> some View {
        if #available(iOS 18, macOS 15, *) {
            NowPlayingColorBackdrop(source: colorSource, animates: animates, reduceMotion: reduceMotion) {
                artworkBackdrop
            }
        } else {
            artworkBackdrop
        }
    }
    private var visualizerBackdrop: some View {
        let usesFade = reduceTransparency || powerStateMonitor.isLowPowerMode
        return ZStack {
            NowPlayingVisualizerBackdrop(
                isPlaying: isLive && playbackProjection.isPlaying,
                onDominantColorChange: visualizerColorSink.map { sink in { sink.publish($0) } }
            )
            ZStack {
                if !usesFade { Rectangle().fill(.ultraThinMaterial) }
                Color.black.opacity(usesFade ? 0.76 : 0.12)
            }
            .mask { NowPlayingLowerBackdropMask() }
        }
    }

    private var artworkReadabilityWash: Color {
        usesDarkPresentation
            ? Color.black.opacity(NowPlayingAccentContrast.darkWashOpacity)
            : Color.white.opacity(NowPlayingAccentContrast.lightWashOpacity)
    }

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
            #if os(tvOS)
            AuroraVisualizationView(
                playbackService: dependencies.playbackService,
                consumer: consumer,
                accentColor: settingsManager.accentColor.color,
                isLowPowerMode: powerStateMonitor.isLowPowerMode,
                expandsBeyondBounds: extendsIntoSafeArea,
                activeContentMaxWidth: activeContentMaxWidth
            )
            .allowsHitTesting(false)
            #else
            NowPlayingAccented { accentColor in
                AuroraVisualizationView(
                    playbackService: dependencies.playbackService,
                    consumer: consumer,
                    accentColor: accentColor,
                    isLowPowerMode: powerStateMonitor.isLowPowerMode,
                    expandsBeyondBounds: extendsIntoSafeArea,
                    activeContentMaxWidth: activeContentMaxWidth
                )
            }
            .allowsHitTesting(false)
            .modifier(NowPlayingDrawerOpacity(viewModel: viewModel))
            #endif
        }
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

#if !os(tvOS)
private struct NowPlayingDrawerBackdropOverlay: View {
    let viewModel: NowPlayingViewModel
    let baseBackgroundColor: Color
    let showsMaterial: Bool
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        let progress = viewModel.drawerProgress
        if progress > 0 {
            ZStack {
                if showsMaterial && !reduceTransparency {
                    Rectangle().fill(.regularMaterial).opacity(0.85 * progress)
                }
                baseBackgroundColor.opacity((reduceTransparency ? 0.42 : 0.20) * progress)
            }
        }
    }
}

private struct NowPlayingAccented<Content: View>: View {
    @Environment(\.nowPlayingAccentColor) private var accentColor
    @ViewBuilder let content: (Color) -> Content

    var body: some View {
        content(accentColor)
    }
}

private struct NowPlayingDrawerOpacity: ViewModifier {
    let viewModel: NowPlayingViewModel

    func body(content: Content) -> some View {
        content.opacity(1 - 0.45 * viewModel.drawerProgress)
    }
}

#endif
