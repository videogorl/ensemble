import EnsembleDesignTokens
import EnsembleCore
import SwiftUI

/// Shared artwork/aurora backdrop for large Now Playing surfaces.
public struct NowPlayingBackdrop: View {
    @Environment(DependencyContainer.self) private var dependencies
    let viewModel: NowPlayingViewModel
    private let artworkProjection: NowPlayingArtworkProjection
    private let playbackProjection: NowPlayingPlaybackProjection
    let consumer: VisualizationConsumer
    let activeContentMaxWidth: CGFloat?
    let forceDarkPresentation: Bool
    /// False renders only the artwork: no Metal view, no audio capture. For a surface that is shown but not engaged.
    let isLive: Bool
    /// Lifts the readability dim so the visualizer or artwork shows at nearly full brightness.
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
                Color.black
                    .ignoresSafeArea()

                NowPlayingVisualizerView(
                    style: settingsManager.visualizerStyle,
                    isPlaying: playbackProjection.playbackState == .playing,
                    isLowPowerMode: powerStateMonitor.isLowPowerMode,
                    accentColor: settingsManager.accentColor.color
                )

                Color.black.opacity(isAmbient ? Self.ambientDimOpacity : EnsembleScaffold.NowPlaying.visualizerDimOpacity)
                    .allowsHitTesting(false)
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

        readabilityOverlay
            .allowsHitTesting(false)

        if isLive && settingsManager.auroraVisualizationEnabled && playbackProjection.currentTrack?.sourceCapabilities.supportsWaveform != false {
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
            Color.black.opacity(isAmbient ? Self.ambientDimOpacity : EnsembleScaffold.NowPlaying.backgroundDarkOverlayOpacity)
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

/// Dedicated large-screen Now Playing presentation surface used by macOS.
/// This owns the viewport layout while leaving window chrome to the root scene.
struct NowPlayingViewportRoot: View {
    private enum LayoutMode {
        case singlePanel
        case dualPanel
    }

    @Bindable var viewModel: NowPlayingViewModel
    @Environment(DependencyContainer.self) private var dependencies
    private var powerStateMonitor: PowerStateMonitor { dependencies.powerStateMonitor }
    private let queueProjection: NowPlayingQueueProjection

    private let dismissAction: () -> Void
    private var auroraActiveContentMaxWidth: CGFloat? {
        return EnsembleScaffold.NowPlaying.auroraActiveContentMaxWidth
    }

    init(
        viewModel: NowPlayingViewModel,
        dismissAction: @escaping () -> Void
    ) {
        self.viewModel = viewModel
        self.queueProjection = viewModel.queueProjection
        self.dismissAction = dismissAction
    }

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                NowPlayingBackdrop(
                    viewModel: viewModel,
                    consumer: .nowPlayingViewport,
                    activeContentMaxWidth: auroraActiveContentMaxWidth,
                    forceDarkPresentation: false
                )

                let mode = layoutMode(for: geometry)
                if mode == .dualPanel {
                    NowPlayingWidePanelLayout(
                        viewModel: viewModel,
                        currentPage: $viewModel.currentPage,
                        dismissAction: dismissAction,
                        maxContentWidth: contentMaxWidth,
                        maxContentHeight: contentMaxHeight,
                        headerTrailingPadding: EnsembleScaffold.NowPlaying.viewportNarrowTrailingPadding,
                        centersContentInAvailableSpace: true
                    )
                } else {
                    VStack(spacing: EnsembleScaffold.NowPlaying.viewportInnerSpacing) {
                        header
                        singlePanel
                            .frame(width: singlePanelWidth(for: geometry))
                            .frame(maxHeight: .infinity, alignment: .topLeading)
                    }
                    .frame(maxWidth: contentMaxWidth, maxHeight: contentMaxHeight)
                    .padding(.horizontal, EnsembleScaffold.NowPlaying.viewportContentPadding)
                    .padding(.top, max(geometry.safeAreaInsets.top, EnsembleDesign.Spacing.sm))
                    .padding(.bottom, EnsembleScaffold.NowPlaying.viewportContentPadding)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                }
            }
        }
        .modifier(NowPlayingVisualizerColorScheme(playbackProjection: viewModel.playbackProjection))
    }

    private var header: some View {
        HStack(alignment: .center, spacing: EnsembleScaffold.NowPlaying.sectionTopPadding) {
            Spacer()

            NowPlayingPanelSelector(
                selection: panelSelection,
                options: NowPlayingPanelPage.allCases,
                showsHistory: queueProjection.showHistory,
                width: EnsembleScaffold.NowPlaying.viewportSinglePickerWidth
            )

            Button {
                dismissAction()
            } label: {
                Image(systemName: EnsembleDesign.Icon.closeCircle)
                    .font(.system(size: EnsembleDesign.Spacing.xl))
                    .foregroundColor(EnsembleDesign.Color.secondaryText)
            }
            .buttonStyle(.plain)
            #if !os(tvOS)
            .keyboardShortcut(.cancelAction)
            #endif
        }
        .frame(maxWidth: EnsembleScaffold.NowPlaying.viewportHeaderMaxWidth)
        .padding(.trailing, EnsembleScaffold.NowPlaying.viewportNarrowTrailingPadding)
    }

    private var panelSelection: Binding<Int> {
        Binding(
            get: {
                if viewModel.currentPage == 1 { return 1 }
                if viewModel.currentPage == 3 { return 3 }
                if viewModel.currentPage == 2 { return 2 }
                return 0
            },
            set: { newValue in
                viewModel.currentPage = newValue
            }
        )
    }

    @ViewBuilder
    private var singlePanel: some View {
        NowPlayingPanelCard(
            page: NowPlayingPanelPage(rawValue: viewModel.currentPage) ?? .queue,
            viewModel: viewModel,
            currentPage: $viewModel.currentPage,
            isLowPowerMode: powerStateMonitor.isLowPowerMode
        )
    }

    private func singlePanelWidth(for geometry: GeometryProxy) -> CGFloat {
        min(
            max(geometry.size.width - (EnsembleScaffold.NowPlaying.viewportContentPadding * 2), 0),
            EnsembleScaffold.NowPlaying.viewportSinglePanelMaxWidth
        )
    }

    private func layoutMode(for geometry: GeometryProxy) -> LayoutMode {
        let widthAllowsDual = geometry.size.width >= EnsembleScaffold.NowPlaying.viewportDualPanelMinimumWidth
        let heightAllowsDual = geometry.size.height >= EnsembleScaffold.NowPlaying.viewportDualPanelMinimumHeight
        return widthAllowsDual && heightAllowsDual ? .dualPanel : .singlePanel
    }

    private var contentMaxWidth: CGFloat { EnsembleScaffold.NowPlaying.viewportContentMaxWidth }

    private var contentMaxHeight: CGFloat { EnsembleScaffold.NowPlaying.viewportContentMaxHeight }
}
