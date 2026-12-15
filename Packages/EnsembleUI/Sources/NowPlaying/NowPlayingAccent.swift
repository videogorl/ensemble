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
    @Environment(\.appAccentColor) private var appAccent
    @Environment(\.self) private var environment
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let artwork = state?.easedAccent
        let fallback = (appAccent ?? .accentColor).resolve(in: environment)
        let duration = artwork == nil ? 0 : state?.duration ?? 0
        content.animation(reduceMotion || duration == 0 ? nil : .easeInOut(duration: duration)) {
            $0.modifier(
                NowPlayingAccentTint(
                    red: artwork?.linearRed ?? Double(fallback.linearRed),
                    green: artwork?.linearGreen ?? Double(fallback.linearGreen),
                    blue: artwork?.linearBlue ?? Double(fallback.linearBlue)
                ))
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

enum NowPlayingAccentContrast {
    static let darkWashOpacity = 0.55
    static let lightWashOpacity = 0.50
    static let defaultContrastRatio = 2.2
    static let increasedContrastRatio = 3.1

    static func resolve(
        _ swatches: [ArtworkPalette.RGB],
        dark: Bool,
        increasedContrast: Bool = false
    ) -> ArtworkPalette.RGB {
        let neutral = dark ? 1.0 : 0.004
        let fallback = ArtworkPalette.RGB(red: neutral, green: neutral, blue: neutral)
        guard let swatch = selectSwatch(from: swatches) else { return fallback }

        let red = linear(swatch.red)
        let green = linear(swatch.green)
        let blue = linear(swatch.blue)
        let lum = luminance(red, green, blue)
        let background = linear(dark ? 1 - darkWashOpacity : lightWashOpacity)
        let ratio = increasedContrast ? increasedContrastRatio : defaultContrastRatio
        let target = dark ? ratio * (background + 0.05) - 0.05 : (background + 0.05) / ratio - 0.05
        guard dark ? lum < target : lum > target else {
            return ArtworkPalette.RGB(red: red, green: green, blue: blue)
        }

        let lab = toOklab(red, green, blue)
        let c = hypot(lab.a, lab.b)
        let h = atan2(lab.b, lab.a)
        let cosH = cos(h)
        let sinH = sin(h)
        var lo = dark ? lab.L : 0.0
        var hi = dark ? 1.0 : lab.L
        for _ in 0..<30 {
            let mid = (lo + hi) * 0.5
            let candidate = oklchAt(L: mid, C: c, cosH: cosH, sinH: sinH)
            if luminance(candidate.0, candidate.1, candidate.2) < target {
                lo = mid
            } else {
                hi = mid
            }
        }
        let adjusted = oklchAt(L: dark ? hi : lo, C: c, cosH: cosH, sinH: sinH)
        return ArtworkPalette.RGB(red: adjusted.0, green: adjusted.1, blue: adjusted.2)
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

    private static func luminance(_ red: Double, _ green: Double, _ blue: Double) -> Double {
        0.2126 * red + 0.7152 * green + 0.0722 * blue
    }

    static func toOklab(_ red: Double, _ green: Double, _ blue: Double) -> (L: Double, a: Double, b: Double) {
        let l = cbrt(0.4122214708 * red + 0.5363325363 * green + 0.0514459929 * blue)
        let m = cbrt(0.2119034982 * red + 0.6806995451 * green + 0.1073969566 * blue)
        let s = cbrt(0.0883024619 * red + 0.2817188376 * green + 0.6299787005 * blue)
        return (
            0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s,
            1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s,
            0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s
        )
    }

    private static func fromOklab(L: Double, a: Double, b: Double) -> (Double, Double, Double) {
        let lRoot = L + 0.3963377774 * a + 0.2158037573 * b
        let mRoot = L - 0.1055613458 * a - 0.0638541728 * b
        let sRoot = L - 0.0894841775 * a - 1.2914855480 * b
        let l = lRoot * lRoot * lRoot
        let m = mRoot * mRoot * mRoot
        let s = sRoot * sRoot * sRoot
        return (
            4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s,
            -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s,
            -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s
        )
    }

    private static func inGamut(_ rgb: (Double, Double, Double)) -> Bool {
        rgb.0 >= -0.0005 && rgb.0 <= 1.0005
            && rgb.1 >= -0.0005 && rgb.1 <= 1.0005
            && rgb.2 >= -0.0005 && rgb.2 <= 1.0005
    }

    private static func clamped(_ rgb: (Double, Double, Double)) -> (Double, Double, Double) {
        (min(1, max(0, rgb.0)), min(1, max(0, rgb.1)), min(1, max(0, rgb.2)))
    }

    private static func oklchAt(L: Double, C: Double, cosH: Double, sinH: Double) -> (Double, Double, Double) {
        let full = fromOklab(L: L, a: C * cosH, b: C * sinH)
        if inGamut(full) { return clamped(full) }
        var lo = 0.0
        var hi = C
        var best = fromOklab(L: L, a: 0, b: 0)
        for _ in 0..<24 {
            let mid = (lo + hi) * 0.5
            let candidate = fromOklab(L: L, a: mid * cosH, b: mid * sinH)
            if inGamut(candidate) {
                lo = mid
                best = candidate
            } else {
                hi = mid
            }
        }
        return clamped(best)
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

extension EnvironmentValues {
    @Entry var nowPlayingAccentColor: Color = .accentColor
}
