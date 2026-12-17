import SwiftUI

#if !os(tvOS)
import EnsembleCore
import EnsembleDesignTokens
#if os(macOS)
import AppKit
#endif

@MainActor
final class NowPlayingVisualizerColorSink {
    var onColor: ((ArtworkPalette.RGB) -> Void)?

    func publish(_ color: ArtworkPalette.RGB) {
        onColor?(color)
    }
}

@MainActor
@Observable
public final class NowPlayingAccentState {
    private(set) var color = ArtworkPalette.RGB(red: 1, green: 1, blue: 1)
    private(set) var hasAccent = false
    private(set) var duration: TimeInterval = 0
    @ObservationIgnored private var isSeeded = false

    public init() {}

    var easedAccent: EasedAccentColor? {
        guard hasAccent else { return nil }
        return EasedAccentColor(linearRed: color.red, linearGreen: color.green, linearBlue: color.blue)
    }

    func seedIfNeeded(color: ArtworkPalette.RGB, hasAccent: Bool, duration: TimeInterval) {
        guard !isSeeded else { return }
        isSeeded = true
        _color = color
        _hasAccent = hasAccent
        _duration = duration
    }

    func update(color: ArtworkPalette.RGB, hasAccent: Bool, duration: TimeInterval) {
        isSeeded = true
        if self.color != color { self.color = color }
        if self.hasAccent != hasAccent { self.hasAccent = hasAccent }
        if self.duration != duration { self.duration = duration }
    }
}

extension EnvironmentValues {
    @Entry var appAccentColor: Color? = nil
    @Entry var nowPlayingUsesBackdropPicker = false
    @Entry var nowPlayingUsesVisualizerBackdrop = false
    @Entry var nowPlayingAccentState: NowPlayingAccentState? = nil
    @Entry var nowPlayingVisualizerColorSink: NowPlayingVisualizerColorSink? = nil
}

extension View {
    func nowPlayingAccentScope() -> some View {
        modifier(NowPlayingAccentScope())
    }
}

struct AppAccented<Content: View>: View {
    @Environment(\.appAccentColor) private var accentColor
    @ViewBuilder let content: (Color) -> Content

    var body: some View {
        content(accentColor ?? .accentColor)
    }
}

struct AppAccent: ViewModifier {
    @Environment(DependencyContainer.self) private var dependencies
    @Environment(NowPlayingAccentState.self) private var sharedAccent: NowPlayingAccentState?
    @Environment(\.nowPlayingAccentState) private var sceneAccent
    #if os(macOS)
    @State private var systemAccent = Self.currentSystemAccent
    #endif

    func body(content: Content) -> some View {
        let settings = dependencies.settingsManager
        let color =
            switch settings.appAccentSource {
            #if os(macOS)
            case .system: systemAccent
            #endif
            case .chosenColor:
                EasedAccentColor(settings.accentColor)
            case .nowPlaying:
                (sceneAccent ?? sharedAccent)?.easedAccent ?? EasedAccentColor(settings.accentColor)
            }

        content.easedAccent(color, publishingTo: \.appAccentColor)
            #if os(macOS)
        .onReceive(NotificationCenter.default.publisher(for: NSColor.systemColorsDidChangeNotification)) { _ in
            systemAccent = Self.currentSystemAccent
        }
            #endif
    }

    #if os(macOS)
    private static var currentSystemAccent: EasedAccentColor {
        let color = NSColor.controlAccentColor.usingColorSpace(.sRGB) ?? .controlAccentColor
        return EasedAccentColor(srgbRed: color.redComponent, green: color.greenComponent, blue: color.blueComponent)
    }
    #endif
}

struct NowPlayingAccent: ViewModifier {
    private struct Target: Equatable {
        let color: ArtworkPalette.RGB
        let hasAccent: Bool
        let duration: TimeInterval
        let visualizerStyle: VisualizerStyle?
        let visualizerTrackID: String?
        let increasedContrast: Bool
    }

    let artwork: NowPlayingArtworkProjection
    var playback: NowPlayingPlaybackProjection?
    var isAppRoot = false
    @Environment(DependencyContainer.self) private var dependencies
    @Environment(NowPlayingAccentState.self) private var sharedAccent: NowPlayingAccentState?
    @Environment(\.nowPlayingAccentState) private var sceneAccent
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @State private var retainedPalette: ArtworkPalette?
    @State private var accentState = NowPlayingAccentState()
    @State private var visualizerColorSink = NowPlayingVisualizerColorSink()
    private static let visualizerAccentDuration: TimeInterval = 1.0

    func body(content: Content) -> some View {
        let settings = dependencies.settingsManager
        let mode = settings.nowPlayingBackdropMode
        let track = playback?.currentTrack
        let visualizerStyle =
            mode == .visualizer && NowPlayingVisualizer.supports(track: track) ? settings.visualizerStyle : nil
        let presentedContent =
            content
            .environment(\.nowPlayingUsesBackdropPicker, !isAppRoot && playback != nil)
            .environment(\.nowPlayingUsesVisualizerBackdrop, !isAppRoot && visualizerStyle != nil)
            .environment(\.colorScheme, !isAppRoot && visualizerStyle != nil ? .dark : colorScheme)

        if sceneAccent != nil {
            presentedContent
        } else {
            provideAccent(
                to: presentedContent,
                mode: mode,
                visualizerStyle: visualizerStyle,
                visualizerTrackID: visualizerStyle == nil ? nil : track?.sourceScopedID
            )
        }
    }

    private func provideAccent(
        to content: some View,
        mode: NowPlayingBackdropMode,
        visualizerStyle: VisualizerStyle?,
        visualizerTrackID: String?
    ) -> some View {
        let state = (isAppRoot ? sharedAccent : nil) ?? accentState
        let palette = artwork.artworkPalette ?? (artwork.isPreparingBackdrop ? retainedPalette : nil)
        let dark = visualizerStyle != nil || colorScheme == .dark
        let swatches: [ArtworkPalette.RGB] =
            if let visualizerStyle {
                [
                    VisualizerMetalRenderer.dominantColor(
                        style: visualizerStyle,
                        accent: dependencies.settingsManager.accentColor.color
                    )
                ]
            } else {
                palette?.colors ?? []
            }
        let increasedContrast = colorSchemeContrast == .increased
        let fallback = NowPlayingAccentContrast.resolve([], dark: dark, increasedContrast: increasedContrast)
        let accent = NowPlayingAccentContrast.resolve(swatches, dark: dark, increasedContrast: increasedContrast)
        let hasAccent = accent != fallback
        let duration: TimeInterval =
            visualizerStyle != nil
            ? Self.visualizerAccentDuration
            : (mode == .artist
                ? BlurredArtworkBackground.imageChangeDuration : NowPlayingBackdrop.colorCrossfadeDuration)
        let target = Target(
            color: accent,
            hasAccent: hasAccent,
            duration: duration,
            visualizerStyle: visualizerStyle,
            visualizerTrackID: visualizerTrackID,
            increasedContrast: increasedContrast
        )

        state.seedIfNeeded(color: target.color, hasAccent: target.hasAccent, duration: target.duration)

        return
            content
            .environment(\.nowPlayingAccentState, state)
            .environment(\.nowPlayingVisualizerColorSink, visualizerStyle != nil ? visualizerColorSink : nil)
            .onChange(of: target, initial: true) { _, next in
                state.update(color: next.color, hasAccent: next.hasAccent, duration: next.duration)
                if next.visualizerStyle != nil {
                    let sinkFallback = NowPlayingAccentContrast.resolve(
                        [], dark: true, increasedContrast: next.increasedContrast
                    )
                    visualizerColorSink.onColor = { color in
                        let resolved = NowPlayingAccentContrast.resolve(
                            [color], dark: true, increasedContrast: next.increasedContrast
                        )
                        state.update(
                            color: resolved,
                            hasAccent: resolved != sinkFallback,
                            duration: Self.visualizerAccentDuration
                        )
                    }
                } else {
                    visualizerColorSink.onColor = nil
                }
            }
            .onChange(of: palette, initial: true) { _, palette in
                retainedPalette = palette
            }
    }
}

private struct NowPlayingAccentScope: ViewModifier {
    @Environment(\.nowPlayingAccentState) private var state
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        if let state {
            let color = state.color
            let duration = state.duration
            content.animation(reduceMotion || duration == 0 ? nil : .easeInOut(duration: duration)) {
                $0.modifier(NowPlayingAccentTint(red: color.red, green: color.green, blue: color.blue))
            }
        } else {
            content
        }
    }
}

@Animatable
private struct NowPlayingAccentTint: ViewModifier {
    var red: Double
    var green: Double
    var blue: Double

    func body(content: Content) -> some View {
        content.environment(\.nowPlayingAccentColor, Color(.sRGBLinear, red: red, green: green, blue: blue))
    }
}
#endif

extension EnvironmentValues {
    @Entry var nowPlayingAccentColor: Color = .accentColor
}
