import EnsembleCore
import SwiftUI

extension ArtworkPalette.RGB {
    func color(brightness: Double = 1) -> Color {
        Color(red: red * brightness, green: green * brightness, blue: blue * brightness)
    }
}
