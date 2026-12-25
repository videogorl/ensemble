import EnsembleDesignTokens
import CoreGraphics
import EnsembleCore

/// Shared corner-radius rules for square media artwork (album/track/playlist).
/// Uses a proportional radius with sensible clamps so tiny thumbnails still read
/// rounded while large hero artwork doesn't become overly pill-shaped.
public enum ArtworkCornerRadius {
    public static func square(for dimension: CGFloat) -> CGFloat {
        EnsembleDesign.Radius.artworkSquare(for: dimension)
    }

    public static func square(for size: ArtworkSize) -> CGFloat {
        square(for: size.cgSize.width)
    }

    public static func circle(for dimension: CGFloat) -> CGFloat {
        EnsembleDesign.Radius.artworkCircle(for: dimension)
    }
}
