import EnsembleDesignTokens
import SwiftUI

public extension View {
    func elevation(_ level: EnsembleDesign.Elevation) -> some View {
        let (ambient, key) = level.shadows
        return elevation(ambient: ambient, key: key)
    }

    fileprivate func elevation(ambient: EnsembleDesign.Elevation.Shadow, key: EnsembleDesign.Elevation.Shadow)
        -> some View
    {
        self
            .shadow(color: ambient.color, radius: ambient.radius, y: ambient.y)
            .shadow(color: key.color, radius: key.radius, y: key.y)
    }
}

extension View {
    func elevation(from: EnsembleDesign.Elevation, to: EnsembleDesign.Elevation, progress: Double) -> some View {
        modifier(AnimatedElevation(from: from, to: to, progress: progress))
    }
}

private struct AnimatedElevation: ViewModifier, Animatable {
    let from: EnsembleDesign.Elevation
    let to: EnsembleDesign.Elevation
    var progress: Double
    @Environment(\.self) private var environment

    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        let start = from.shadows
        let end = to.shadows
        content.elevation(ambient: interpolate(start.ambient, end.ambient), key: interpolate(start.key, end.key))
    }

    private func interpolate(
        _ from: EnsembleDesign.Elevation.Shadow, _ to: EnsembleDesign.Elevation.Shadow
    ) -> EnsembleDesign.Elevation.Shadow {
        if progress <= 0 { return from }
        if progress >= 1 { return to }
        func blend(_ a: Double, _ b: Double) -> Double { a + (b - a) * progress }
        let start = from.color.resolve(in: environment)
        let end = to.color.resolve(in: environment)
        return .init(
            color: Color(
                .sRGBLinear,
                red: blend(Double(start.linearRed), Double(end.linearRed)),
                green: blend(Double(start.linearGreen), Double(end.linearGreen)),
                blue: blend(Double(start.linearBlue), Double(end.linearBlue)),
                opacity: blend(Double(start.opacity), Double(end.opacity))
            ),
            radius: blend(from.radius, to.radius),
            y: blend(from.y, to.y)
        )
    }
}
