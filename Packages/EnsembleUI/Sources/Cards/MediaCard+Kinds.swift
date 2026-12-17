import EnsembleCore
import EnsembleDesignTokens
import SwiftUI

extension MediaCard where Artwork == ArtworkView {
    public init(album: Album) {
        self.init(album: .single(album))
    }

    public init(album: DisplayAlbum) {
        self.init(
            title: album.primaryAlbum.title,
            subtitle: album.primaryAlbum.artistName ?? "",
            metadata: album.year.map(String.init) ?? "",
            transitionID: album.id
        ) { size in
            ArtworkView(displayAlbum: album, size: size, isResponsive: true)
        }
    }

    public init(artist: Artist) {
        self.init(title: artist.name, shape: .circle) { size in
            ArtworkView(artist: artist, size: size, isResponsive: true)
        }
    }

    public init(artist: DisplayArtist) {
        self.init(title: artist.name, shape: .circle) { size in
            ArtworkView(artist: artist.artworkArtist, size: size, isResponsive: true)
        }
    }

    init(hubItem displayItem: DisplayHubItem) {
        let item = displayItem.primaryItem
        let artworkItem = displayItem.artworkItem
        let fallback = displayItem.artworkCandidates.dropFirst().first
        let isAlbum = item.type == "album"
        self.init(
            title: item.title,
            subtitle: isAlbum ? item.subtitle ?? "" : item.subtitle,
            metadata: isAlbum ? item.year.map(String.init) ?? "" : nil,
            shape: item.type == "artist" ? .circle : .square,
            transitionID: displayItem.id
        ) { size in
            ArtworkView(
                path: artworkItem.thumbPath,
                sourceKey: artworkItem.sourceCompositeKey,
                ratingKey: artworkItem.id,
                fallbackPath: fallback?.thumbPath,
                fallbackRatingKey: fallback?.id,
                fallbackSourceKey: fallback?.sourceCompositeKey,
                identity: artworkItem.artworkIdentity,
                fallbackIdentity: fallback?.artworkIdentity,
                size: size,
                isResponsive: true
            )
        }
    }
}

extension MediaCard where Artwork == PlaylistArtwork {
    public init(playlist: Playlist, status: String? = nil) {
        self.init(
            title: playlist.title,
            subtitle: status ?? PlaylistActionService.songCount(playlist.trackCount)
        ) { size in
            PlaylistArtwork(playlist: playlist, size: size, isResponsive: true)
        }
    }

    public init(playlist: DisplayPlaylist) {
        self.init(
            title: playlist.title,
            subtitle: PlaylistActionService.songCount(playlist.trackCount),
            transitionID: playlist.primaryPlaylist.sourceScopedID
        ) { size in
            PlaylistArtwork(displayPlaylist: playlist, size: size, isResponsive: true)
        }
    }
}

extension MediaCard where Artwork == GenreArtwork {
    public init(genre: Genre) {
        self.init(title: genre.title) { _ in
            GenreArtwork(name: genre.title)
        }
    }
}

public struct GenreArtwork: View {
    let name: String

    public var body: some View {
        let color = EnsembleScaffold.MediaCard.genreColor(for: name)
        ZStack {
            LinearGradient(
                colors: [
                    color.opacity(EnsembleScaffold.MediaCard.genreGradientTopOpacity),
                    color.opacity(EnsembleScaffold.MediaCard.genreGradientBottomOpacity),
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            Image(systemName: EnsembleDesign.Icon.genre)
                .font(EnsembleDesign.Typography.mediaPlaceholderIcon)
                .foregroundStyle(EnsembleDesign.Color.onArtwork)
        }
    }
}

extension HubItem {
    fileprivate var artworkIdentity: ArtworkRequest.Identity? {
        switch type {
        case "album":
            album.map(ArtworkRequest.Identity.init(album:))
                ?? ArtworkRequest.Identity(
                    ratingKey: id, kind: .album, sourcePath: thumbPath, sourceCompositeKey: sourceCompositeKey)
        case "artist":
            artist.map(ArtworkRequest.Identity.init(artist:))
                ?? ArtworkRequest.Identity(
                    ratingKey: id, kind: .artist, sourcePath: thumbPath, sourceCompositeKey: sourceCompositeKey)
        case "playlist":
            playlist.map(ArtworkRequest.Identity.init(playlist:))
                ?? ArtworkRequest.Identity(
                    ratingKey: id, kind: .playlist, sourcePath: thumbPath, sourceCompositeKey: sourceCompositeKey)
        default:
            nil
        }
    }
}
