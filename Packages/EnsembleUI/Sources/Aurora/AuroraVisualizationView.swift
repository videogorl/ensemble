import EnsembleCore
import SwiftUI
#if os(iOS)
import UIKit
#endif

/// Aurora: a stereo spectrum glow along the bottom of the host, after the Zune desktop
/// software's (`StereoGlowSurface`, `StereoGlowModel`). Every mount point goes through here,
/// which registers the surface as a live-audio consumer while it is on screen.
public struct AuroraVisualizationView: View {
    /// Tile base heights; the tallest tile reaches `StereoGlowModel.maxScale` times this. The
    /// glow sits behind centred controls, so it is taller than Zune's 90 px side-of-window strip.
    private static let phoneBaseHeight: CGFloat = 180
    /// iPad, Mac and external display.
    private static let wideBaseHeight: CGFloat = 136
    private static let tvBaseHeight: CGFloat = 220

    /// Narrower hosts crop the edges of the bar instead of squeezing it.
    private static let minimumActiveWidth: CGFloat = 480

    private let playbackService: PlaybackServiceProtocol
    private let consumer: VisualizationConsumer
    private let accentColor: Color
    /// Whether the aurora should stop (e.g. the Now Playing sheet covers it).
    private let isPaused: Bool
    /// Halves the glow's resample rates to conserve battery.
    private let isLowPowerMode: Bool
    /// Whether the aurora may bleed beyond its host bounds.
    /// Root shells include the bottom safe area; split detail panes stay within their host.
    private let expandsBeyondBounds: Bool
    private let activeContentMaxWidth: CGFloat?
    private let isPhone: Bool

    @State private var playbackState: PlaybackState
    @State private var isMounted = false
    /// This surface's registration, so a surface of the same kind replacing it keeps its own.
    @State private var registrationID = UUID()

    @Environment(\.scenePhase) private var scenePhase

    public init(
        playbackService: PlaybackServiceProtocol,
        consumer: VisualizationConsumer,
        accentColor: Color,
        glowColor: Color? = nil,
        isPaused: Bool = false,
        isLowPowerMode: Bool = false,
        expandsBeyondBounds: Bool = true,
        activeContentMaxWidth: CGFloat? = nil
    ) {
        #if os(iOS)
        self.isPhone = UIDevice.current.userInterfaceIdiom == .phone
        #else
        self.isPhone = false
        #endif
        self.playbackService = playbackService
        self.consumer = consumer
        #if os(macOS)
        self.accentColor = glowColor ?? .accentColor
        #else
        self.accentColor = glowColor ?? accentColor
        #endif
        self.isPaused = isPaused
        self.isLowPowerMode = isLowPowerMode
        self.expandsBeyondBounds = expandsBeyondBounds
        self.activeContentMaxWidth = activeContentMaxWidth
        self._playbackState = State(initialValue: playbackService.playbackState)
    }

    private var baseHeight: CGFloat {
        #if os(tvOS)
        return Self.tvBaseHeight
        #else
        return isPhone && consumer != .externalDisplay ? Self.phoneBaseHeight : Self.wideBaseHeight
        #endif
    }

    private var shouldRegisterConsumer: Bool {
        isMounted && !isPaused
    }

    public var body: some View {
        GeometryReader { geometry in
            glowSurface(hostWidth: geometry.size.width)
                .frame(maxHeight: .infinity, alignment: .bottom)
        }
        .if(expandsBeyondBounds) { view in
            view.ignoresSafeArea()
        }
        .allowsHitTesting(false)
        .task {
            for await state in playbackService.snapshots(\.playbackState) where state != playbackState {
                playbackState = state
            }
        }
        .onAppear {
            isMounted = true
            playbackState = playbackService.playbackState
            updateConsumerRegistration()
        }
        .onDisappear {
            isMounted = false
            updateConsumerRegistration()
        }
        .onChange(of: isPaused) {
            updateConsumerRegistration()
        }
    }

    /// Bar width: the full host on phones, capped elsewhere, and never narrower than
    /// `minimumActiveWidth` (narrower hosts crop the edges).
    private func barWidth(hostWidth: CGFloat) -> CGFloat {
        let maximumWidth = activeContentMaxWidth ?? EnsembleScaffold.NowPlaying.auroraActiveContentMaxWidth
        return max(Self.minimumActiveWidth, isPhone ? hostWidth : min(hostWidth, maximumWidth))
    }

    /// Bottom-aligned, centred bar of glow tiles, tall enough for the tallest tile and clipped to the host's width.
    private func glowSurface(hostWidth: CGFloat) -> some View {
        let barWidth = barWidth(hostWidth: hostWidth)
        let height = baseHeight * StereoGlowModel.maxScale
        let playbackService = playbackService
        return StereoGlowSurface(
            bands: { playbackService.currentStereoSpectrumBands() },
            accentColor: accentColor,
            isActive: shouldRegisterConsumer && playbackState == .playing && scenePhase != .background,
            isLowPowerMode: isLowPowerMode,
            barWidth: barWidth,
            baseHeight: baseHeight
        )
        .frame(width: barWidth, height: height)
        .frame(width: hostWidth, height: height)
        .clipped()
    }

    private func updateConsumerRegistration() {
        playbackService.setVisualizationConsumer(consumer, id: registrationID, isVisible: shouldRegisterConsumer)
    }
}
