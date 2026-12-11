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
                NowPlayingVisualizerBackdrop(
                    isPlaying: playbackProjection.playbackState == .playing,
                    dimOpacity: isAmbient ? Self.ambientDimOpacity : EnsembleScaffold.NowPlaying.visualizerDimOpacity,
                    accentColor: accentColor
                )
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
        let background = ZStack {
            baseBackgroundColor
            selectedBackdrop
            #if !os(tvOS)
            if settingsManager.nowPlayingBackdropMode != .artist {
                artworkReadabilityWash
            }
            #endif
        }
        ZStack {
            #if os(tvOS)
            background
            auroraOverlay
            #else
            baseBackgroundColor
            background.modifier(
                NowPlayingDrawerBlur(viewModel: viewModel, isActive: !reduceTransparency && artistPhoto != nil)
            )
            auroraOverlay
            #endif
        }
    }

    @ViewBuilder
    private var selectedBackdrop: some View {
        #if os(tvOS)
        artworkBackdrop
        readabilityOverlay
        #else
        switch settingsManager.nowPlayingBackdropMode {
        case .artwork, .visualizer:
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
                animates: animatesBackdrop && playbackProjection.isPlaying && viewModel.drawer == nil
                    && (presentationMotion?.isVisible ?? true),
                reduceMotion: reduceMotion,
                usesDarkPresentation: usesDarkPresentation,
                wash: baseBackgroundColor
            ) {
                artworkBackdrop.overlay { artworkReadabilityWash }
            }
        }
        #endif
    }

    #if !os(tvOS)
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
            AuroraVisualizationView(
                playbackService: dependencies.playbackService,
                consumer: consumer,
                accentColor: accentColor,
                glowColor: auroraGlowColor,
                isLowPowerMode: powerStateMonitor.isLowPowerMode,
                expandsBeyondBounds: extendsIntoSafeArea,
                activeContentMaxWidth: activeContentMaxWidth
            )
            .allowsHitTesting(false)
            #if !os(tvOS)
            .modifier(NowPlayingDrawerOpacity(viewModel: viewModel))
            #endif
        }
    }

    private var auroraGlowColor: Color? {
        #if os(tvOS)
        nil
        #else
        guard settingsManager.nowPlayingBackdropMode != .artist else { return nil }
        return NowPlayingAuroraColor.resolve(artworkProjection.artworkPalette, dark: usesDarkPresentation)
        #endif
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

private struct NowPlayingDrawerBlur: ViewModifier {
    let viewModel: NowPlayingViewModel
    let isActive: Bool

    func body(content: Content) -> some View {
        content.blur(radius: isActive ? 50 * viewModel.drawerProgress : 0, opaque: true)
    }
}

private struct NowPlayingDrawerOpacity: ViewModifier {
    let viewModel: NowPlayingViewModel

    func body(content: Content) -> some View {
        content.opacity(1 - 0.45 * viewModel.drawerProgress)
    }
}

enum NowPlayingAuroraColor {
    static func resolve(_ palette: ArtworkPalette?, dark: Bool) -> Color {
        let dominant = palette?.dominant.map(rgb) ?? SIMD3(repeating: 0.5)
        let vivid = palette?.colors.map(rgb).filter { chroma($0) >= 0.15 } ?? []
        let distant = vivid.max { distance($0, dominant) < distance($1, dominant) }
        let opposite = 1 - dominant
        let fallback = chroma(opposite) >= 0.15 ? opposite : SIMD3(0.12, 0.75, 0.86)
        let swatch = distant.flatMap { distance($0, dominant) >= 0.16 ? $0 : nil } ?? fallback
        let wash = dark ? NowPlayingAccentContrast.darkWashOpacity : NowPlayingAccentContrast.lightWashOpacity
        let backdrop = dark ? dominant * (1 - wash) : dominant * (1 - wash) + wash
        let endpoint = dark ? 0.96 : 0.06
        let target = luma(backdrop) + (dark ? 0.32 : -0.32)
        let level = luma(swatch)
        let blend = dark ? level < target : level > target
        let tint = blend ? swatch + (endpoint - swatch) * ((target - level) / (endpoint - level)) : swatch
        return Color(red: tint.x, green: tint.y, blue: tint.z)
    }

    private static func rgb(_ color: ArtworkPalette.RGB) -> SIMD3<Double> {
        SIMD3(color.red, color.green, color.blue)
    }

    private static func chroma(_ color: SIMD3<Double>) -> Double { color.max() - color.min() }

    private static func distance(_ lhs: SIMD3<Double>, _ rhs: SIMD3<Double>) -> Double {
        let delta = lhs - rhs
        return delta.x * delta.x + delta.y * delta.y + delta.z * delta.z
    }

    private static func luma(_ color: SIMD3<Double>) -> Double {
        0.2126 * color.x + 0.7152 * color.y + 0.0722 * color.z
    }
}

#endif
