import EnsembleDesignTokens
import EnsembleCore
import SwiftUI

private enum StageFlowItemChromeMetrics {
    static let artworkBorderOpacity = 0.08
    static let artworkBorderWidth: CGFloat = 1
}

/// Artwork card used by StageFlow surfaces.
struct StageFlowItemView: View {
    let ratingKey: String
    let artworkPath: String?
    let sourceCompositeKey: String?
    let identity: ArtworkRequest.Identity?

    init(
        ratingKey: String,
        artworkPath: String?,
        sourceCompositeKey: String?,
        identity: ArtworkRequest.Identity? = nil
    ) {
        self.ratingKey = ratingKey
        self.artworkPath = artworkPath
        self.sourceCompositeKey = sourceCompositeKey
        self.identity = identity
    }

    var body: some View {
        let artworkCornerRadius = ArtworkCornerRadius.square(for: ArtworkSize.large)

        ArtworkView(
            path: artworkPath,
            sourceKey: sourceCompositeKey,
            ratingKey: ratingKey,
            identity: identity,
            size: .large,
            cornerRadius: EnsembleDesign.Spacing.none,
            isResponsive: true
        )
            .aspectRatio(1, contentMode: .fill)
            .clipShape(RoundedRectangle(cornerRadius: artworkCornerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: artworkCornerRadius, style: .continuous)
                    .strokeBorder(
                        Color.white.opacity(StageFlowItemChromeMetrics.artworkBorderOpacity),
                        lineWidth: StageFlowItemChromeMetrics.artworkBorderWidth
                    )
            )
        .elevation(.raised)
    }
}

extension StageFlowItemView {
    init(album: Album) {
        self.init(
            ratingKey: album.id,
            artworkPath: album.thumbPath,
            sourceCompositeKey: album.sourceCompositeKey,
            identity: ArtworkRequest.Identity(album: album)
        )
    }

    init(displayPlaylist dp: DisplayPlaylist) {
        let artworkPlaylist = dp.artworkPlaylist
        self.init(
            ratingKey: artworkPlaylist.id,
            artworkPath: artworkPlaylist.compositePath,
            sourceCompositeKey: artworkPlaylist.sourceCompositeKey,
            identity: ArtworkRequest.Identity(playlist: artworkPlaylist)
        )
    }

    init(albumItem: SongsStageFlowAlbum) {
        self.init(
            ratingKey: albumItem.albumID,
            artworkPath: albumItem.thumbPath,
            sourceCompositeKey: albumItem.sourceCompositeKey,
            identity: ArtworkRequest.Identity(
                ratingKey: albumItem.albumID,
                kind: .album,
                sourcePath: albumItem.thumbPath
            )
        )
    }
}
