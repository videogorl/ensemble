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
    let accentColor: Color
    let isAuroraEnabled: Bool
    let isLowPowerMode: Bool
    @Binding var isNowPlayingPresented: Bool
    let isSoftwareKeyboardVisible: Bool
    let sidebarChromeRegistration: RootSidebarChromeRegistration
    let supportsViewportNowPlayingPresentation: Bool
    let namespace: Namespace.ID
    let animationID: String
    let presentNowPlaying: () -> Void
    let dismissNowPlaying: () -> Void
    let onCoverAppear: () -> Void
    let onCoverDismiss: () -> Void
    let content: Content
    @State private var preferenceSidebarChromeRegistration: RootSidebarChromeRegistration = .hidden
    @State private var sidebarChromeRootSize: CGSize = .zero
    #if os(iOS)
    @State private var coverPresented = false
    @State private var artworkHandoff = NowPlayingArtworkHandoff()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    #endif

    init(
        nowPlayingVM: NowPlayingViewModel,
        playbackService: PlaybackServiceProtocol,
        accentColor: Color,
        isAuroraEnabled: Bool,
        isLowPowerMode: Bool,
        isNowPlayingPresented: Binding<Bool>,
        isSoftwareKeyboardVisible: Bool,
        sidebarChromeRegistration: RootSidebarChromeRegistration = .absent,
        supportsViewportNowPlayingPresentation: Bool,
        namespace: Namespace.ID,
        animationID: String,
        presentNowPlaying: @escaping () -> Void,
        dismissNowPlaying: @escaping () -> Void,
        onCoverAppear: @escaping () -> Void,
        onCoverDismiss: @escaping () -> Void,
        @ViewBuilder content: () -> Content
    ) {
        self.nowPlayingVM = nowPlayingVM
        self.playbackService = playbackService
        self.accentColor = accentColor
        self.isAuroraEnabled = isAuroraEnabled
        self.isLowPowerMode = isLowPowerMode
        self._isNowPlayingPresented = isNowPlayingPresented
        self.isSoftwareKeyboardVisible = isSoftwareKeyboardVisible
        self.sidebarChromeRegistration = sidebarChromeRegistration
        self.supportsViewportNowPlayingPresentation = supportsViewportNowPlayingPresentation
        self.namespace = namespace
        self.animationID = animationID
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
                    .zIndex(1)

                if supportsViewportNowPlayingPresentation && isNowPlayingPresented {
                    NowPlayingViewportRoot(
                        viewModel: nowPlayingVM,
                        dismissAction: dismissNowPlaying
                    )
                    .accentColor(accentColor)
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
                        AuroraVisualizationView(
                            playbackService: playbackService,
                            consumer: .rootBackdrop,
                            accentColor: accentColor,
                            isLowPowerMode: isLowPowerMode
                        )
                        // Give the glow the content area, so it never spills over the sidebar.
                        .frame(width: layout.frame.width)
                        .offset(x: layout.frame.midX + layout.horizontalOffset - proxy.size.width / 2)
                    }

                    rootMiniPlayerLayer(layout: layout)
                }
                #if os(iOS)
                .fullScreenCover(isPresented: $coverPresented, onDismiss: onCoverDismiss) {
                    NowPlayingCover(
                        viewModel: nowPlayingVM,
                        isRequested: $isNowPlayingPresented,
                        artworkHandoff: artworkHandoff,
                        requestDismissal: dismissNowPlaying,
                        didOpen: onCoverAppear,
                        didClose: { setCoverPresented(false) }
                    )
                    .accentColor(accentColor)
                    .environment(\.dismissViewportNowPlaying, dismissNowPlaying)
                }
                .onChange(of: isNowPlayingPresented, initial: true) {
                    if isNowPlayingPresented { setCoverPresented(true) }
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
    private func rootMiniPlayerLayer(layout: RootChromeLayout) -> some View {
        if layout.showsMiniPlayer {
            RootMiniPlayerOverlay(
                nowPlayingVM: nowPlayingVM,
                layout: layout,
                accentColor: accentColor,
                namespace: namespace,
                animationID: animationID,
                surfaceStyle: miniPlayerSurfaceStyle,
                presentNowPlaying: openFromMiniPlayer
            )
            #if os(iOS)
            .environment(
                \.miniPlayerArtworkHidden,
                artworkHandoff.isAttached && artworkHandoff.sourceFrame != nil && !reduceMotion
            )
            .environment(\.miniPlayerArtworkFrameChanged) { artworkHandoff.miniFrame = $0 }
            #endif
            .zIndex(5)
        }
    }

    private func openFromMiniPlayer() {
        #if os(iOS)
        artworkHandoff.sourceFrame = artworkHandoff.miniFrame
        #endif
        presentNowPlaying()
    }

    #if os(iOS)
    private func setCoverPresented(_ presented: Bool) {
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            coverPresented = presented
            if !presented {
                artworkHandoff.isAttached = false
                artworkHandoff.sourceFrame = nil
            }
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
