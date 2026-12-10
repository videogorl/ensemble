import EnsembleDesignTokens
import SwiftUI

public extension View {
    func elevation(_ level: EnsembleDesign.Elevation) -> some View {
        let (ambient, key) = level.shadows
        return
            self
            .shadow(color: ambient.color, radius: ambient.radius, y: ambient.y)
            .shadow(color: key.color, radius: key.radius, y: key.y)
    }
}
