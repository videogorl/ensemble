#if !os(tvOS)
import EnsembleCore
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif
#if os(macOS)
import AppKit
#endif

struct RootSceneLayerHost<Content: View>: View {
    let nowPlayingVM: NowPlayingViewModel
    let playbackService: PlaybackServiceProtocol
    let isAuroraEnabled: Bool
    let isLowPowerMode: Bool
    @Binding var isNowPlayingPresented: Bool
    let isSoftwareKeyboardVisible: Bool
    let sidebarChromeRegistration: RootSidebarChromeRegistration
    let supportsViewportNowPlayingPresentation: Bool
    let presentNowPlaying: () -> Void
    let dismissNowPlaying: () -> Void
    let onCoverAppear: () -> Void
    let onCoverDismiss: () -> Void
    let content: Content
    @State private var preferenceSidebarChromeRegistration: RootSidebarChromeRegistration = .hidden
    @State private var sidebarChromeRootSize: CGSize = .zero
    @State private var miniPlayerTopAboveBottom: CGFloat?
    #if os(iOS)
    @State private var coverPresented = false
    @State private var isClosingCover = false
    @State private var artworkHandoff = NowPlayingArtworkHandoff()
    #endif

    init(
        nowPlayingVM: NowPlayingViewModel,
        playbackService: PlaybackServiceProtocol,
        isAuroraEnabled: Bool,
        isLowPowerMode: Bool,
        isNowPlayingPresented: Binding<Bool>,
        isSoftwareKeyboardVisible: Bool,
        sidebarChromeRegistration: RootSidebarChromeRegistration = .absent,
        supportsViewportNowPlayingPresentation: Bool,
        presentNowPlaying: @escaping () -> Void,
        dismissNowPlaying: @escaping () -> Void,
        onCoverAppear: @escaping () -> Void,
        onCoverDismiss: @escaping () -> Void,
        @ViewBuilder content: () -> Content
    ) {
        self.nowPlayingVM = nowPlayingVM
        self.playbackService = playbackService
        self.isAuroraEnabled = isAuroraEnabled
        self.isLowPowerMode = isLowPowerMode
        self._isNowPlayingPresented = isNowPlayingPresented
        self.isSoftwareKeyboardVisible = isSoftwareKeyboardVisible
        self.sidebarChromeRegistration = sidebarChromeRegistration
        self.supportsViewportNowPlayingPresentation = supportsViewportNowPlayingPresentation
        self.presentNowPlaying = presentNowPlaying
        self.dismissNowPlaying = dismissNowPlaying
        self.onCoverAppear = onCoverAppear
        self.onCoverDismiss = onCoverDismiss
        self.content = content()
    }

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                content
                    // A NavigationStack updated in an animated transaction keeps drawing its root under a
                    // pushed page (macOS 27.2), so the viewport's open and close animate only their own layers.
                    .transaction(value: isNowPlayingPresented) { transaction in
                        if supportsViewportNowPlayingPresentation { transaction.animation = nil }
                    }
                    .allowsHitTesting(!isViewportNowPlayingActive)
                    .accessibilityHidden(isViewportNowPlayingActive)
                    .environment(\.miniPlayerTop, miniPlayerTopAboveBottom.map { windowBottom(in: proxy) - $0 })
                    .zIndex(1)

                if supportsViewportNowPlayingPresentation && isNowPlayingPresented {
                    NowPlayingViewportRoot(
                        viewModel: nowPlayingVM,
                        dismissAction: dismissNowPlaying
                    )
                    .transition(.opacity)
                    .zIndex(10)
                }
            }
            .coordinateSpace(name: RootChromeCoordinateSpace.name)
            .onPreferenceChange(RootSidebarChromeRegistrationPreferenceKey.self) { registration in
                updateSidebarChromeRegistration(registration, rootSize: proxy.size)
            }
            .overlayPreferenceValue(RootChromeRegistrationPreferenceKey.self) { registration in
                let layout = rootMiniPlayerLayout(
                    registration: registration,
                    proxy: proxy
                )

                ZStack {
                    if isAuroraEnabled && !isNowPlayingPresented {
                        AppAccented { accentColor in
                            AuroraVisualizationView(
                                playbackService: playbackService,
                                consumer: .rootBackdrop,
                                accentColor: accentColor,
                                isLowPowerMode: isLowPowerMode
                            )
                        }
                        // Give the glow the content area, so it never spills over the sidebar.
                        .frame(width: layout.frame.width)
                        .offset(x: layout.frame.midX + layout.horizontalOffset - proxy.size.width / 2)
                    }

                    rootMiniPlayerLayer(layout: layout, proxy: proxy)
                }
                #if os(iOS)
                .onChange(of: RootMiniPlayerOverlay.width(in: layout) > 0) { _, showsMiniPlayer in
                    if !showsMiniPlayer {
                        artworkHandoff.miniFrame = nil
                        artworkHandoff.miniSurface = nil
                    }
                }
                .fullScreenCover(isPresented: $coverPresented, onDismiss: coverDidDismiss) {
                    NowPlayingCover(
                        viewModel: nowPlayingVM,
                        isRequested: $isNowPlayingPresented,
                        artworkHandoff: artworkHandoff,
                        requestDismissal: dismissNowPlaying,
                        didOpen: onCoverAppear,
                        didClose: closeCover
                    )
                }
                .onChange(of: isNowPlayingPresented, initial: true) {
                    if isNowPlayingPresented {
                        if coverPresented {
                            isClosingCover = false
                        } else if !isClosingCover {
                            setCoverPresented(true)
                        }
                    }
                }
                .background {
                    if isClosingCover && coverPresented && !isNowPlayingPresented {
                        TimelineView(.animation) { frame in
                            Color.clear.onChange(of: frame.date) {
                                guard isClosingCover && !isNowPlayingPresented else { return }
                                setCoverPresented(false)
                            }
                        }
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                    }
                }
                #endif
            }
        }
    }

    private var isViewportNowPlayingActive: Bool {
        supportsViewportNowPlayingPresentation && isNowPlayingPresented
    }

    private func updateSidebarChromeRegistration(
        _ registration: RootSidebarChromeRegistration,
        rootSize: CGSize
    ) {
        let rootSizeChanged = !Self.sizesMatch(rootSize, sidebarChromeRootSize)
        let stabilized = RootSidebarChromeRegistration.stabilized(
            current: preferenceSidebarChromeRegistration,
            next: registration,
            rootSizeChanged: rootSizeChanged
        )

        if stabilized != preferenceSidebarChromeRegistration {
            preferenceSidebarChromeRegistration = stabilized
        }
        if rootSizeChanged {
            sidebarChromeRootSize = rootSize
        }
    }

    private static func sizesMatch(_ lhs: CGSize, _ rhs: CGSize) -> Bool {
        abs(lhs.width - rhs.width) <= 1 && abs(lhs.height - rhs.height) <= 1
    }

    private func rootMiniPlayerLayout(
        registration: RootChromeRegistration,
        proxy: GeometryProxy
    ) -> RootChromeLayout {
        guard !isViewportNowPlayingActive,
              !isSoftwareKeyboardVisible else {
            return .hidden
        }

        let resolved = RootChromeLayoutResolver.resolve(
            from: registration,
            sidebarRegistration: registration.ownsContentFrame
                ? sidebarChromeRegistration
                : effectiveSidebarChromeRegistration,
            in: proxy
        )

        if registration.ownsContentFrame { return resolved }

        if resolved.showsMiniPlayer,
           resolved.hasRenderableFrame {
            return resolved
        }

        guard registration.bounds == nil || registration.showsMiniPlayer else {
            return resolved
        }

        return RootChromeLayoutResolver.rootFallback(in: proxy)
    }

    @ViewBuilder
    private func rootMiniPlayerLayer(layout: RootChromeLayout, proxy: GeometryProxy) -> some View {
        if layout.showsMiniPlayer {
            RootMiniPlayerOverlay(
                nowPlayingVM: nowPlayingVM,
                layout: layout,
                surfaceStyle: miniPlayerSurfaceStyle,
                presentNowPlaying: openFromMiniPlayer,
                topChanged: { miniPlayerTopAboveBottom = windowBottom(in: proxy) - $0 }
            )
            #if os(iOS)
            .environment(\.miniPlayerArtworkFrameChanged) { artworkHandoff.miniFrame = $0 }
            .environment(\.miniPlayerSurfaceFrameChanged) { frame, showsWaveform in
                artworkHandoff.miniSurface = frame
                artworkHandoff.miniShowsWaveform = showsWaveform
            }
            .opacity(artworkHandoff.morphOwnsMiniPlayer ? 0 : 1)
            .allowsHitTesting(!artworkHandoff.morphOwnsMiniPlayer)
            .accessibilityHidden(artworkHandoff.morphOwnsMiniPlayer)
            .animation(nil, value: artworkHandoff.morphOwnsMiniPlayer)
            #endif
            .zIndex(5)
        }
    }

    private func windowBottom(in proxy: GeometryProxy) -> CGFloat {
        proxy.frame(in: .global).maxY + proxy.safeAreaInsets.bottom
    }

    private func openFromMiniPlayer() {
        #if os(iOS)
        if !coverPresented { artworkHandoff.openingFrames = artworkHandoff.miniFrames }
        #endif
        presentNowPlaying()
    }

    #if os(iOS)
    private func closeCover() {
        guard !isNowPlayingPresented else { return }
        isClosingCover = true
        if artworkHandoff.morphOwnsMiniPlayer {
            var transaction = Transaction(animation: nil)
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                artworkHandoff.morphOwnsMiniPlayer = false
            }
        } else {
            setCoverPresented(false)
        }
    }

    private func coverDidDismiss() {
        let reopen = isClosingCover && isNowPlayingPresented
        isClosingCover = false
        artworkHandoff.openingFrames = nil
        if reopen {
            setCoverPresented(true)
        } else {
            isNowPlayingPresented = false
            onCoverDismiss()
        }
    }

    private func setCoverPresented(_ presented: Bool) {
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            if !presented { artworkHandoff.morphOwnsMiniPlayer = false }
            coverPresented = presented
        }
    }
    #endif

    private var miniPlayerSurfaceStyle: MiniPlayer.SurfaceStyle {
        return .automatic
    }

    private var effectiveSidebarChromeRegistration: RootSidebarChromeRegistration {
        if sidebarChromeRegistration.isVisible {
            return sidebarChromeRegistration
        }

        if preferenceSidebarChromeRegistration.isVisible {
            return preferenceSidebarChromeRegistration
        }

        if preferenceSidebarChromeRegistration.isPresent {
            return .hidden
        }

        if sidebarChromeRegistration.isPresent {
            return sidebarChromeRegistration
        }

        return .absent
    }

}

#endif
