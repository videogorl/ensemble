import EnsembleDesignTokens
import EnsembleCore
import SwiftUI

public struct ArtistCard: View {
    let artist: Artist
    let displayName: String
    let onTap: (() -> Void)?

    public init(artist: Artist, onTap: (() -> Void)? = nil) {
        self.artist = artist
        self.displayName = artist.name
        self.onTap = onTap
    }

    public init(displayArtist: DisplayArtist, onTap: (() -> Void)? = nil) {
        self.artist = displayArtist.artworkArtist
        self.displayName = displayArtist.name
        self.onTap = onTap
    }

    public var body: some View {
        VStack(spacing: EnsembleScaffold.MediaCard.contentSpacing) {
            ArtworkView(
                artist: artist,
                size: .thumbnail,
                cornerRadius: ArtworkCornerRadius.circle(for: ArtworkSize.thumbnail.cgSize.width),
                isResponsive: true
            )

            Text(displayName)
                .font(EnsembleDesign.Typography.cardTitle)
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .foregroundColor(EnsembleDesign.Color.primaryText)
        }
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
        .if(onTap != nil) { view in
            view.onTapGesture {
                onTap?()
            }
        }
    }
}
