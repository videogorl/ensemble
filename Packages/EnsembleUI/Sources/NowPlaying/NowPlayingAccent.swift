#if !os(tvOS)
import EnsembleCore
import SwiftUI

@MainActor
final class NowPlayingVisualizerColorSink {
    var onColor: ((ArtworkPalette.RGB) -> Void)?

    func publish(_ color: ArtworkPalette.RGB) {
        onColor?(color)
    }
}

extension EnvironmentValues {
    @Entry var nowPlayingUsesBackdropPicker = false
    @Entry var nowPlayingUsesVisualizerBackdrop = false
    @Entry var nowPlayingHasAccent = false
    @Entry var nowPlayingAccentColor: Color? = nil
    @Entry var nowPlayingVisualizerColorSink: NowPlayingVisualizerColorSink? = nil
}

struct NowPlayingAccent: ViewModifier {
    let artwork: NowPlayingArtworkProjection
    var playback: NowPlayingPlaybackProjection?
    @Environment(DependencyContainer.self) private var dependencies
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var retainedPalette: ArtworkPalette?
    @State private var visualizerColor: ArtworkPalette.RGB?
    @State private var visualizerColorSink = NowPlayingVisualizerColorSink()
    private static let visualizerAccentDuration: TimeInterval = 1.0

    func body(content: Content) -> some View {
        let palette = artwork.artworkPalette ?? (artwork.isPreparingBackdrop ? retainedPalette : nil)
        let settings = dependencies.settingsManager
        let mode = settings.nowPlayingBackdropMode
        let usesVisualizer = mode == .visualizer && NowPlayingVisualizer.supports(track: playback?.currentTrack)
        let dark = usesVisualizer || colorScheme == .dark
        let swatches: [ArtworkPalette.RGB] =
            if usesVisualizer {
                [
                    visualizerColor
                        ?? VisualizerMetalRenderer.dominantColor(
                            style: settings.visualizerStyle,
                            accent: settings.accentColor.color
                        )
                ]
            } else {
                palette?.colors ?? []
            }
        let fallback = NowPlayingAccentContrast.resolve([], dark: dark)
        let accent = NowPlayingAccentContrast.resolve(swatches, dark: dark)
        let hasAccent = accent != fallback
        let duration: TimeInterval =
            usesVisualizer
            ? Self.visualizerAccentDuration
            : (mode == .artist
                ? BlurredArtworkBackground.imageChangeDuration : NowPlayingBackdrop.colorCrossfadeDuration)

        content
            .animation(reduceMotion ? nil : .easeInOut(duration: duration)) {
                $0.modifier(NowPlayingAccentColor(red: accent.red, green: accent.green, blue: accent.blue))
            }
            .environment(\.nowPlayingUsesBackdropPicker, playback != nil)
            .environment(\.nowPlayingUsesVisualizerBackdrop, usesVisualizer)
            .environment(\.nowPlayingHasAccent, hasAccent)
            .environment(\.nowPlayingVisualizerColorSink, usesVisualizer ? visualizerColorSink : nil)
            .environment(\.colorScheme, usesVisualizer ? .dark : colorScheme)
            .onChange(of: usesVisualizer, initial: true) { _, isActive in
                visualizerColorSink.onColor = { color in
                    if visualizerColor != color { visualizerColor = color }
                }
                if !isActive { visualizerColor = nil }
            }
            .onChange(of: settings.visualizerStyle) {
                visualizerColor = nil
            }
            .onChange(of: palette, initial: true) { _, palette in
                retainedPalette = palette
            }
    }
}

@Animatable
private struct NowPlayingAccentColor: ViewModifier {
    var red: Double
    var green: Double
    var blue: Double

    func body(content: Content) -> some View {
        let color = Color(.sRGBLinear, red: red, green: green, blue: blue)
        content
            .accentColor(color)
            .environment(\.nowPlayingAccentColor, color)
    }
}

enum NowPlayingAccentContrast {
    static let darkWashOpacity = 0.55
    static let lightWashOpacity = 0.50

    static func resolve(_ swatches: [ArtworkPalette.RGB], dark: Bool) -> ArtworkPalette.RGB {
        let neutral = dark ? 1.0 : 0.004
        let fallback = ArtworkPalette.RGB(red: neutral, green: neutral, blue: neutral)
        guard let swatch = selectSwatch(from: swatches) else { return fallback }

        let red = linear(swatch.red)
        let green = linear(swatch.green)
        let blue = linear(swatch.blue)
        let luminance = 0.2126 * red + 0.7152 * green + 0.0722 * blue
        let background = linear(dark ? 1 - darkWashOpacity : lightWashOpacity)
        let contrast = 3.1
        let target = dark ? contrast * (background + 0.05) - 0.05 : (background + 0.05) / contrast - 0.05
        guard dark ? luminance < target : luminance > target else {
            return ArtworkPalette.RGB(red: red, green: green, blue: blue)
        }
        let mix = (target - luminance) / (neutral - luminance)
        return ArtworkPalette.RGB(
            red: red + (neutral - red) * mix,
            green: green + (neutral - green) * mix,
            blue: blue + (neutral - blue) * mix
        )
    }

    private static func selectSwatch(from swatches: [ArtworkPalette.RGB]) -> ArtworkPalette.RGB? {
        guard let dominant = swatches.first else { return nil }
        guard let mostVivid = swatches.max(by: { vividness($0) < vividness($1) }), vividness(mostVivid) >= 0.12
        else { return nil }
        guard swatches.count > 1 else { return mostVivid }

        let vivid = swatches.filter { chroma($0) >= 0.15 }
        let distant = vivid.max { distanceSquared($0, dominant) < distanceSquared($1, dominant) }
        if let distant, distanceSquared(distant, dominant) >= 0.16 {
            return distant
        }
        let opposite = ArtworkPalette.RGB(
            red: 1 - dominant.red, green: 1 - dominant.green, blue: 1 - dominant.blue
        )
        return chroma(opposite) >= 0.15
            ? opposite
            : ArtworkPalette.RGB(red: 0.12, green: 0.75, blue: 0.86)
    }

    private static func vividness(_ swatch: ArtworkPalette.RGB) -> Double {
        let peak = max(swatch.red, swatch.green, swatch.blue)
        return peak >= 0.20 ? peak - min(swatch.red, swatch.green, swatch.blue) : 0
    }

    private static func chroma(_ swatch: ArtworkPalette.RGB) -> Double {
        max(swatch.red, swatch.green, swatch.blue) - min(swatch.red, swatch.green, swatch.blue)
    }

    private static func distanceSquared(_ lhs: ArtworkPalette.RGB, _ rhs: ArtworkPalette.RGB) -> Double {
        let dr = lhs.red - rhs.red
        let dg = lhs.green - rhs.green
        let db = lhs.blue - rhs.blue
        return dr * dr + dg * dg + db * db
    }

    static func linear(_ channel: Double) -> Double {
        channel <= 0.04045 ? channel / 12.92 : pow((channel + 0.055) / 1.055, 2.4)
    }
}
#endif
