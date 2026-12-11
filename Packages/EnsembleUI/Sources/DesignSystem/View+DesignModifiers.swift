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
    func elevation(
        from: EnsembleDesign.Elevation,
        to: EnsembleDesign.Elevation,
        progress: Double,
        opacity: Double = 1
    ) -> some View {
        modifier(AnimatedElevation(from: from, to: to, progress: progress, opacity: opacity))
    }
}

private struct AnimatedElevation: ViewModifier, Animatable {
    let from: EnsembleDesign.Elevation
    let to: EnsembleDesign.Elevation
    var progress: Double
    let opacity: Double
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
        guard opacity > 0 else {
            return .init(color: .clear, radius: 0, y: 0)
        }
        func blend(_ a: Double, _ b: Double) -> Double { a + (b - a) * progress }
        func clampUnit(_ value: Double) -> Double { min(1, max(0, value)) }
        let start = from.color.resolve(in: environment)
        let end = to.color.resolve(in: environment)
        return .init(
            color: Color(
                .sRGBLinear,
                red: clampUnit(blend(Double(start.linearRed), Double(end.linearRed))),
                green: clampUnit(blend(Double(start.linearGreen), Double(end.linearGreen))),
                blue: clampUnit(blend(Double(start.linearBlue), Double(end.linearBlue))),
                opacity: clampUnit(blend(Double(start.opacity), Double(end.opacity))) * clampUnit(opacity)
            ),
            radius: max(0, blend(from.radius, to.radius)),
            y: blend(from.y, to.y)
        )
    }
}
