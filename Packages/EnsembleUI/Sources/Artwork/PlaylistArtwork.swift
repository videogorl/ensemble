import EnsembleDesignTokens
import EnsembleCloud
import EnsembleCore
import SwiftUI

// MARK: - Playlist Artwork

/// Artwork from the preferred constituent of a single or merged playlist; a Shared Playlist's mosaic.
public struct PlaylistArtwork: View {
    let playlist: Playlist
    let size: ArtworkSize
    let cornerRadius: CGFloat
    let isResponsive: Bool

    init(
        displayPlaylist: DisplayPlaylist,
        size: ArtworkSize = .medium,
        cornerRadius: CGFloat? = nil,
        isResponsive: Bool = false
    ) {
        self.init(playlist: displayPlaylist.primaryPlaylist, size: size, cornerRadius: cornerRadius, isResponsive: isResponsive)
    }

    public init(playlist: Playlist, size: ArtworkSize = .medium, cornerRadius: CGFloat? = nil, isResponsive: Bool = false) {
        self.playlist = playlist
        self.size = size
        self.cornerRadius = cornerRadius ?? ArtworkCornerRadius.square(for: size)
        self.isResponsive = isResponsive
    }

    public var body: some View {
        if let id = playlist.cloudPlaylistID {
            SharedPlaylistArtwork(id: id, size: size, cornerRadius: cornerRadius, isResponsive: isResponsive)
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

    public init(id: CloudPlaylistID, size: ArtworkSize = .medium, cornerRadius: CGFloat? = nil, isResponsive: Bool = false) {
        self.id = id
        self.size = size
        self.cornerRadius = cornerRadius ?? ArtworkCornerRadius.square(for: size)
        self.isResponsive = isResponsive
    }

    public var body: some View {
        PlaylistCoverMosaic(
            covers: covers ?? deps.cloudPlaylistResolverContext.lastCovers[id] ?? [],
            size: size, cornerRadius: cornerRadius, isResponsive: isResponsive
        )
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
    let size: ArtworkSize
    let cornerRadius: CGFloat
    let isResponsive: Bool

    var body: some View {
        if covers.count < 4, let cover = covers.first {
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
        if covers.count >= 4 {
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
