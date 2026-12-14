import EnsembleDesignTokens
import EnsembleCloud
import EnsembleCore
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Playlist Artwork

/// Artwork from the preferred constituent of a single or merged playlist; a Shared Playlist's mosaic.
public struct PlaylistArtwork: View {
    let playlist: Playlist
    let displayPlaylist: DisplayPlaylist?
    let size: ArtworkSize
    let cornerRadius: CGFloat
    let isResponsive: Bool

    public init(
        displayPlaylist: DisplayPlaylist,
        size: ArtworkSize = .medium,
        cornerRadius: CGFloat? = nil,
        isResponsive: Bool = false
    ) {
        self.playlist = displayPlaylist.artworkPlaylist
        self.displayPlaylist = displayPlaylist
        self.size = size
        self.cornerRadius = cornerRadius ?? ArtworkCornerRadius.square(for: size)
        self.isResponsive = isResponsive
    }

    public init(playlist: Playlist, size: ArtworkSize = .medium, cornerRadius: CGFloat? = nil, isResponsive: Bool = false) {
        self.playlist = playlist
        self.displayPlaylist = nil
        self.size = size
        self.cornerRadius = cornerRadius ?? ArtworkCornerRadius.square(for: size)
        self.isResponsive = isResponsive
    }

    public var body: some View {
        if let id = playlist.cloudPlaylistID {
            SharedPlaylistArtwork(id: id, size: size, cornerRadius: cornerRadius, isResponsive: isResponsive)
        } else if let displayPlaylist {
            ArtworkView(
                displayPlaylist: displayPlaylist, size: size, cornerRadius: cornerRadius, isResponsive: isResponsive)
        } else {
            ArtworkView(playlist: playlist, size: size, cornerRadius: cornerRadius, isResponsive: isResponsive)
        }
    }
}

/// A Shared Playlist's covers, read from the resolver's small cache and read again when the saved copy is reread.
public struct SharedPlaylistArtwork: View {
    let id: CloudPlaylistID
    let size: ArtworkSize
    let cornerRadius: CGFloat
    let isResponsive: Bool
    @Environment(DependencyContainer.self) private var deps
    @State private var covers: [Track]?
    @State private var customCover: (url: URL, image: PlatformImage)?

    public init(id: CloudPlaylistID, size: ArtworkSize = .medium, cornerRadius: CGFloat? = nil, isResponsive: Bool = false) {
        self.id = id
        self.size = size
        self.cornerRadius = cornerRadius ?? ArtworkCornerRadius.square(for: size)
        self.isResponsive = isResponsive
    }

    public var body: some View {
        let coverURL = deps.cloudPlaylistService.playlists.first { $0.id == id }?.coverURL
        PlaylistCoverMosaic(
            covers: covers ?? deps.cloudPlaylistResolverContext.lastCovers[id] ?? [],
            customCover: customCover?.url == coverURL ? customCover?.image : nil,
            size: size, cornerRadius: cornerRadius, isResponsive: isResponsive
        )
        .task(id: coverURL) {
            guard let coverURL else { return customCover = nil }
            let data = await Task.detached { try? Data(contentsOf: coverURL) }.value
            customCover = data.flatMap(PlatformImage.init(data:)).map { (coverURL, $0) }
        }
            .task(id: "\(id.playlistRowID)|\(deps.cloudPlaylistService.revision)") {
                covers = await deps.cloudPlaylistResolverContext.covers(
                    of: id, service: deps.cloudPlaylistService, preferences: deps.settingsManager.mergingPreferences,
                    libraryChanges: deps.libraryChanges
                )
            }
    }
}

/// Four covers in a 2×2 grid, one cover, or the Shared Playlist icon when there are none.
struct PlaylistCoverMosaic: View {
    let covers: [Track]
    var customCover: PlatformImage?
    let size: ArtworkSize
    let cornerRadius: CGFloat
    let isResponsive: Bool

    var body: some View {
        if customCover == nil, covers.count < 4, let cover = covers.first {
            ArtworkView(track: cover, size: size, cornerRadius: cornerRadius, isResponsive: isResponsive)
        } else if isResponsive {
            GeometryReader { proxy in
                let side = max(0, proxy.size.width)
                let width = size.cgSize.width
                tiles.clipShape(RoundedRectangle(
                    cornerRadius: width > 0 ? min(cornerRadius / width * side, side / 2) : 0, style: .continuous
                ))
            }
            .aspectRatio(1, contentMode: .fit)
        } else {
            tiles
                .frame(width: size.cgSize.width, height: size.cgSize.height)
                .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        }
    }

    @ViewBuilder
    private var tiles: some View {
        if let customCover {
            ResolvedArtworkImageView(image: customCover)
        } else if covers.count >= 4 {
            VStack(spacing: 0) {
                ForEach(0..<2, id: \.self) { row in
                    HStack(spacing: 0) {
                        ForEach(0..<2, id: \.self) { column in
                            ArtworkView(track: covers[row * 2 + column], size: size, cornerRadius: 0, isResponsive: true)
                        }
                    }
                }
            }
        } else {
            ResolvedArtworkImageView(image: nil, placeholderSystemName: EnsembleDesign.Icon.sharedPlaylist)
        }
    }
}

enum PlaylistCoverImage {
    nonisolated static func squareJPEG(from data: Data, side: Int) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let width = properties[kCGImagePropertyPixelWidth] as? Int,
            let height = properties[kCGImagePropertyPixelHeight] as? Int,
            min(width, height) > 0
        else { return nil }
        let options =
            [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: side * max(width, height) / min(width, height)
            ] as CFDictionary
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options) else { return nil }
        let length = min(image.width, image.height)
        let square = CGRect(
            x: (image.width - length) / 2, y: (image.height - length) / 2, width: length, height: length)
        return image.cropping(to: square).flatMap(jpeg)
    }

    nonisolated static func jpeg(_ image: CGImage) -> Data? {
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(
            destination, image, [kCGImageDestinationLossyCompressionQuality: 0.7] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? output as Data : nil
    }

    @MainActor
    static func shareThumbnail(of id: CloudPlaylistID, deps: DependencyContainer) async -> CloudPlaylistShareThumbnail {
        let side = 300
        if let url = deps.cloudPlaylistService.playlists.first(where: { $0.id == id })?.coverURL {
            let data = await Task.detached {
                (try? Data(contentsOf: url)).flatMap { squareJPEG(from: $0, side: side) }
            }
                .value
            return data.map { .set($0) } ?? .keep
        }
        let covers = await deps.cloudPlaylistResolverContext.covers(
            of: id, service: deps.cloudPlaylistService, preferences: deps.settingsManager.mergingPreferences,
            libraryChanges: deps.libraryChanges
        )
        guard !covers.isEmpty else { return .keep }
        var images: [PlatformImage] = []
        for track in covers.prefix(covers.count >= 4 ? 4 : 1) {
            let request = ArtworkRequest(track: track, tier: .standard, priority: .high)
            if let image = await deps.artworkLoader.resolvedImage(for: request)?.image { images.append(image) }
        }
        let tiles = images.count == 4 ? images : Array(images.prefix(1))
        guard !tiles.isEmpty else { return .keep }
        let columns = tiles.count == 4 ? 2 : 1
        let tile = CGFloat(side) / CGFloat(columns)
        let renderer = ImageRenderer(
            content: VStack(spacing: 0) {
                ForEach(0..<columns, id: \.self) { row in
                    HStack(spacing: 0) {
                        ForEach(0..<columns, id: \.self) { column in
                            Image(platformImage: tiles[row * columns + column])
                                .resizable()
                                .scaledToFill()
                                .frame(width: tile, height: tile)
                                .clipped()
                        }
                    }
                }
            })
        renderer.scale = 1
        return renderer.cgImage.flatMap(jpeg).map { .set($0) } ?? .keep
    }
}

// MARK: - Display Playlist Card

/// Grid card for a DisplayPlaylist with aggregated track count from all constituents.
public struct DisplayPlaylistCard: View {
    let displayPlaylist: DisplayPlaylist

    public init(displayPlaylist: DisplayPlaylist) {
        self.displayPlaylist = displayPlaylist
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: EnsembleScaffold.MediaCard.contentSpacing) {
            PlaylistArtwork(displayPlaylist: displayPlaylist, size: .thumbnail, isResponsive: true)
                .mediaNavigationTransitionSource(id: displayPlaylist.primaryPlaylist.sourceScopedID)

            VStack(alignment: .leading, spacing: EnsembleScaffold.MediaCard.textSpacing) {
                Text(displayPlaylist.title)
                    .font(EnsembleDesign.Typography.cardTitle)
                    .lineLimit(2)
                    .foregroundColor(EnsembleDesign.Color.primaryText)

                Text(PlaylistActionService.songCount(displayPlaylist.trackCount))
                    .font(EnsembleDesign.Typography.cardSubtitle)
                    .foregroundColor(EnsembleDesign.Color.secondaryText)
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .contentShape(Rectangle())
    }
}
