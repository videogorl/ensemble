import EnsembleDesignTokens
import SwiftUI

extension View {
    public func elevation(_ level: EnsembleDesign.Elevation) -> some View {
        self
            .shadow(
                color: level.ambientColor,
                radius: level.ambientRadius,
                x: 0,
                y: level.ambientY
            )
            .shadow(
                color: level.keyColor,
                radius: level.keyRadius,
                x: 0,
                y: level.keyY
            )
    }
}
