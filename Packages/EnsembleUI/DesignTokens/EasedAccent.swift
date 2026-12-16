import EnsembleDomain
import SwiftUI

extension EnsembleDesign {
    public enum Motion {
        public static let accentEase: TimeInterval = 0.35
    }
}

public struct EasedAccentColor: Equatable, Sendable {
    public var linearRed: Double
    public var linearGreen: Double
    public var linearBlue: Double

    public init(linearRed: Double, linearGreen: Double, linearBlue: Double) {
        self.linearRed = linearRed
        self.linearGreen = linearGreen
        self.linearBlue = linearBlue
    }

    public init(srgbRed: Double, green: Double, blue: Double) {
        self.init(
            linearRed: Self.linearize(srgbRed),
            linearGreen: Self.linearize(green),
            linearBlue: Self.linearize(blue)
        )
    }

    public init(_ accent: AppAccentColor) {
        let rgb = accent.rgb
        self.init(srgbRed: rgb.red, green: rgb.green, blue: rgb.blue)
    }

    private static func linearize(_ value: Double) -> Double {
        value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
    }
}

extension View {
    public func easedAccent(
        _ accent: EasedAccentColor,
        duration: TimeInterval = EnsembleDesign.Motion.accentEase,
        publishingTo environmentKey: WritableKeyPath<EnvironmentValues, Color?>? = nil
    ) -> some View {
        modifier(EasedAccentScope(accent: accent, duration: duration, environmentKey: environmentKey))
    }
}

private struct EasedAccentScope: ViewModifier {
    let accent: EasedAccentColor
    let duration: TimeInterval
    let environmentKey: WritableKeyPath<EnvironmentValues, Color?>?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.animation(reduceMotion ? nil : .easeInOut(duration: duration)) {
            $0.modifier(
                EasedAccentTint(
                    red: accent.linearRed,
                    green: accent.linearGreen,
                    blue: accent.linearBlue,
                    environmentKey: environmentKey
                )
            )
        }
    }
}

@Animatable
private struct EasedAccentTint: ViewModifier {
    var red: Double
    var green: Double
    var blue: Double
    @AnimatableIgnored var environmentKey: WritableKeyPath<EnvironmentValues, Color?>?

    @ViewBuilder
    func body(content: Content) -> some View {
        let color = Color(.sRGBLinear, red: red, green: green, blue: blue)
        let tinted =
            content
            .accentColor(color)
            #if !os(iOS)
        .tint(color)
            #endif
        if let environmentKey {
            tinted.environment(environmentKey, color)
        } else {
            tinted
        }
    }
}
