import EnsembleCore
import MetalKit
import SwiftUI

/// Whether Now Playing shows the visualizer instead of its artwork backdrop.
@MainActor
enum NowPlayingVisualizer {
    static func isShowing(settings: SettingsManager, track: Track?) -> Bool {
        #if os(tvOS)
        settings.visualizerEnabled && supports(track: track)
        #else
        settings.nowPlayingBackdropMode == .visualizer && supports(track: track)
        #endif
    }

    static func supports(track: Track?) -> Bool {
        track?.sourceCapabilities.supportsWaveform == true && isRendererAvailable
    }

    private static var isRendererAvailable: Bool {
        #if canImport(MetalKit)
        return VisualizerMetalRenderer.isAvailable
        #else
        return false
        #endif
    }
}

/// The visualizer over black, dimmed so text and controls stay legible: Now Playing's and
/// StageFlow's backdrop while the visualizer is on.
struct NowPlayingVisualizerBackdrop: View {
    let isPlaying: Bool
    var dimOpacity = EnsembleScaffold.NowPlaying.visualizerDimOpacity
    var accentColor: Color?
    var onDominantColorChange: ((ArtworkPalette.RGB) -> Void)?

    @Environment(DependencyContainer.self) private var dependencies

    var body: some View {
        ZStack {
            Color.black
                .ignoresSafeArea()

            NowPlayingVisualizerView(
                style: dependencies.settingsManager.visualizerStyle,
                isPlaying: isPlaying,
                isLowPowerMode: dependencies.powerStateMonitor.isLowPowerMode,
                accentColor: accentColor ?? dependencies.settingsManager.accentColor.color,
                onDominantColorChange: onDominantColorChange
            )

            Color.black.opacity(dimOpacity)
                .allowsHitTesting(false)
        }
    }
}

/// Full-screen visualizer driven by the playback engine's live output.
/// Audio capture runs only while this view is on screen in an active scene.
struct NowPlayingVisualizerView: View {
    let style: VisualizerStyle
    let isPlaying: Bool
    let isLowPowerMode: Bool
    let accentColor: Color
    var onDominantColorChange: ((ArtworkPalette.RGB) -> Void)?

    @Environment(\.scenePhase) private var scenePhase
    @State private var readerID = UUID()
    @State private var isMounted = false
    @Environment(DependencyContainer.self) private var dependencies
    private var feed: LiveAudioFeed { dependencies.playbackService.liveAudioFeed }

    var body: some View {
        Surface(
            feed: feed,
            style: style,
            accentColor: accentColor,
            framesPerSecond: isLowPowerMode ? 30 : 60,
            isPaused: !isPlaying || scenePhase != .active,
            onDominantColorChange: onDominantColorChange
        )
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onAppear {
            isMounted = true
            updateReader()
        }
        .onDisappear {
            isMounted = false
            updateReader()
        }
        .onChange(of: scenePhase) { _, _ in
            updateReader()
        }
    }

    private func updateReader() {
        feed.setReader(readerID, isActive: isMounted && scenePhase == .active)
    }
}

#if canImport(UIKit)
private struct Surface: UIViewRepresentable {
    let feed: LiveAudioFeed
    let style: VisualizerStyle
    let accentColor: Color
    let framesPerSecond: Int
    let isPaused: Bool
    let onDominantColorChange: ((ArtworkPalette.RGB) -> Void)?

    func makeCoordinator() -> VisualizerMetalRenderer {
        VisualizerMetalRenderer(feed: feed)
    }

    func makeUIView(context: Context) -> MTKView {
        context.coordinator.makeView()
    }

    func updateUIView(_ view: MTKView, context: Context) {
        context.coordinator.update(
            view: view,
            style: style,
            accentColor: accentColor,
            framesPerSecond: framesPerSecond,
            isPaused: isPaused,
            onDominantColorChange: onDominantColorChange
        )
    }
}
#elseif canImport(AppKit)
private struct Surface: NSViewRepresentable {
    let feed: LiveAudioFeed
    let style: VisualizerStyle
    let accentColor: Color
    let framesPerSecond: Int
    let isPaused: Bool
    let onDominantColorChange: ((ArtworkPalette.RGB) -> Void)?

    func makeCoordinator() -> VisualizerMetalRenderer {
        VisualizerMetalRenderer(feed: feed)
    }

    func makeNSView(context: Context) -> MTKView {
        context.coordinator.makeView()
    }

    func updateNSView(_ view: MTKView, context: Context) {
        context.coordinator.update(
            view: view,
            style: style,
            accentColor: accentColor,
            framesPerSecond: framesPerSecond,
            isPaused: isPaused,
            onDominantColorChange: onDominantColorChange
        )
    }
}
#endif
