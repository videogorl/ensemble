import EnsembleCore
import EnsembleUI
import SwiftUI

/// Home: shelves only, one per hub, in the order `HomeViewModel` settles on.
struct TVHomeView: View {
    @Bindable var viewModel: HomeViewModel
    let pinned: PinnedViewModel
    @Environment(DependencyContainer.self) private var container
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Group {
            if !viewModel.hubs.isEmpty || !pinned.resolvedPins.isEmpty {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 24) {
                        if !pinned.resolvedPins.isEmpty {
                            TVShelf(title: "Pinned", items: pinned.resolvedPins) { TVPinnedCard(pin: $0) }
                        }
                        ForEach(viewModel.hubs) { hub in
                            TVShelf(title: hub.title, items: hub.items) { TVHubCard(item: $0) }
                        }
                    }
                }
                .scrollClipDisabled()
            } else if viewModel.isLoading {
                EnsembleStateScaffold(kind: .loading, title: "Loading…")
            } else if let message = viewModel.error {
                EnsembleStateScaffold(kind: .error, title: "Unable to load content", message: message)
            } else if container.syncCoordinator.isSyncing {
                EnsembleStateScaffold(kind: .loading, title: "Syncing your library…")
            } else {
                EnsembleStateScaffold(
                    kind: .empty,
                    title: "Welcome Home",
                    message: "Sign in to Plex in Settings and your library shows up here.",
                    iconSystemName: "music.note.house"
                )
            }
        }
        .task {
            pinned.start()
            await pinned.loadPinnedItemsIfNeeded()
        }
        .task(id: viewModel.hasEnabledLibraries) { await viewModel.loadHubsIfNeeded() }
        .onAppear { viewModel.handleViewVisibilityChange(isVisible: scenePhase == .active) }
        .onDisappear { viewModel.handleViewVisibilityChange(isVisible: false) }
        .onChange(of: scenePhase) { _, phase in viewModel.handleViewVisibilityChange(isVisible: phase == .active) }
    }
}

/// A hub item as a poster: albums, artists and playlists open their detail; a track plays.
struct TVHubCard: View {
    let item: HubItem
    @Environment(TVShell.self) private var shell

    private var isArtist: Bool { item.type == "artist" }
    private var width: CGFloat { isArtist ? TVMetrics.artistShelfCard : TVMetrics.shelfCard }

    var body: some View {
        Group {
            switch item.type {
            case "track":
                Button { shell.play([track]) } label: { label }
            default:
                if let destination {
                    NavigationLink(value: destination) { label }
                }
            }
        }
        .buttonStyle(TVPosterButtonStyle())
        .contextMenu { menu }
        .accessibilityIdentifier("tv.hub.\(item.title)")
    }

    private var label: some View {
        TVPosterLabel(artwork: artwork, title: item.title, subtitle: item.subtitle, width: width, isCircular: isArtist)
    }

    @ViewBuilder
    private var artwork: some View {
        let radius = TVMetrics.posterCornerRadius(width: width, isCircular: isArtist)
        if let album = item.album {
            ArtworkView(album: album, size: .medium, cornerRadius: radius, isResponsive: true)
        } else if let artist = item.artist {
            ArtworkView(artist: artist, size: .medium, cornerRadius: radius, isResponsive: true)
        } else if let playlist = item.playlist {
            PlaylistArtwork(playlist: playlist, size: .medium, cornerRadius: radius, isResponsive: true)
        } else if let track = item.track {
            ArtworkView(track: track, size: .medium, cornerRadius: radius, isResponsive: true)
        } else {
            ArtworkView(path: item.thumbPath, sourceKey: item.sourceCompositeKey, ratingKey: item.id, size: .medium, cornerRadius: radius, isResponsive: true)
        }
    }

    private var track: Track {
        item.track ?? Track(
            id: item.id, key: item.id, title: item.title, artistName: item.subtitle,
            thumbPath: item.thumbPath, sourceCompositeKey: item.sourceCompositeKey
        )
    }

    private var destination: TVDestination? {
        switch item.type {
        case "album":
            item.album.map { .albumDetail(.single($0)) } ?? .album(id: item.id, sourceKey: item.sourceCompositeKey)
        case "artist":
            item.artist.map { .artistDetail($0) } ?? .artist(id: item.id, sourceKey: item.sourceCompositeKey)
        case "playlist":
            item.playlist.map { .playlistDetail($0) } ?? .playlist(id: item.id, sourceKey: item.sourceCompositeKey)
        default:
            nil
        }
    }

    @ViewBuilder
    private var menu: some View {
        switch item.type {
        case "track":
            TVTrackActions(track: track)
        case "album":
            if let album = item.album {
                TVCollectionActions(pin: TVPinTarget(album: .single(album))) { await shell.tracks(of: .single(album)) }
            }
        case "playlist":
            if let playlist = item.playlist {
                TVCollectionActions(pin: TVPinTarget(playlist: .single(playlist)), copying: .single(playlist)) {
                    await shell.tracks(of: .single(playlist))
                }
            }
        case "artist":
            if let artist = item.artist { TVPinButton(target: TVPinTarget(artist: .single(artist))) }
        default:
            EmptyView()
        }
    }
}

/// A pinned album, artist or playlist as a poster; each opens like its card in Library.
struct TVPinnedCard: View {
    let pin: ResolvedPin

    var body: some View {
        switch pin {
        case .album(let album, _): TVAlbumCard(album: .single(album), width: TVMetrics.shelfCard)
        case .mergedAlbum(let album, _): TVAlbumCard(album: album, width: TVMetrics.shelfCard)
        case .artist(let artist, _): TVArtistCard(artist: .single(artist), width: TVMetrics.artistShelfCard)
        case .mergedArtist(let artist, _): TVArtistCard(artist: artist, width: TVMetrics.artistShelfCard)
        case .playlist(let playlist, _): TVPlaylistCard(playlist: .single(playlist), width: TVMetrics.shelfCard)
        case .mergedPlaylist(let playlist, _): TVPlaylistCard(playlist: playlist, width: TVMetrics.shelfCard)
        }
    }
}
