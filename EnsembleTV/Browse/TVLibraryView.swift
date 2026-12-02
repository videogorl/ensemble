import EnsembleCore
import EnsembleDesignTokens
import EnsembleUI
import SwiftUI

enum TVLibrarySection: String, CaseIterable, Identifiable {
    case albums = "Albums"
    case artists = "Artists"
    case songs = "Songs"
    case playlists = "Playlists"
    case genres = "Genres"
    case favorites = "Favorites"

    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .albums: "square.stack"
        case .artists: "music.mic"
        case .songs: "music.note"
        case .playlists: "music.note.list"
        case .genres: "guitars"
        case .favorites: "heart"
        }
    }
}

/// A category list on the left and its content on the right. Focus moving through the list switches the
/// content, as in tvOS Settings.
struct TVLibraryView: View {
    let models: TVScreenModels

    private enum Focus: Hashable {
        case category(TVLibrarySection)
        case content
    }

    @Environment(TVShell.self) private var shell
    @State private var section = TVLibrarySection.albums
    @State private var isReturningFromDetail = false
    @FocusState private var focus: Focus?

    var body: some View {
        HStack(alignment: .top, spacing: 48) {
            VStack(alignment: .leading, spacing: 16) {
                ForEach(TVLibrarySection.allCases) { item in
                    Button { section = item } label: {
                        Label(item.rawValue, systemImage: item.symbol)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .focused($focus, equals: .category(item))
                    .foregroundStyle(section == item ? Color.accentColor : .primary)
                    .accessibilityIdentifier("library.section.\(item.rawValue)")
                }
                Spacer()
            }
            .frame(width: TVMetrics.categoryColumn)
            .focusSection()

            content
                .focused($focus, equals: .content)
                .focusSection()
        }
        // Focus moving through the list selects its section.
        .onChange(of: focus) { old, new in
            switch new {
            case .category(let item):
                section = item
            case .content where old == nil:
                // Down from the tab bar lands on the selected category, not on the nearest grid card;
                // coming back from a detail screen keeps the card that opened it.
                if isReturningFromDetail { isReturningFromDetail = false } else { focus = .category(section) }
            default:
                break
            }
        }
        .onChange(of: shell.libraryPath.isEmpty) { _, isEmpty in
            if isEmpty { isReturningFromDetail = true }
        }
        // The catalog loads when this tab opens.
        .task {
            models.library.start()
            await models.library.loadLibraryIfNeeded()
        }
    }

    @ViewBuilder
    private var content: some View {
        switch section {
        case .albums: TVAlbumsGrid(cache: models.library.albumBrowse)
        case .artists: TVArtistsGrid(cache: models.library.artistBrowse)
        case .songs: TVSongsList(cache: models.library.trackBrowse)
        case .playlists: TVPlaylistsGrid(viewModel: models.playlists)
        case .genres: TVGenresGrid(cache: models.library.genreBrowse)
        case .favorites: TVFavoritesList(viewModel: models.favorites)
        }
    }
}

// MARK: - Cards

struct TVAlbumCard: View {
    let album: DisplayAlbum
    var width = TVMetrics.gridCard
    @Environment(TVShell.self) private var shell

    var body: some View {
        NavigationLink(value: TVDestination.albumDetail(album)) {
            TVPosterLabel(
                artwork: ArtworkView(
                    album: album.primaryAlbum, size: .medium,
                    cornerRadius: TVPosterLabel.cornerRadius(width: width), isResponsive: true
                ),
                title: album.title, subtitle: album.artistName, width: width
            )
        }
        .buttonStyle(TVPosterButtonStyle())
        .contextMenu { TVCollectionActions(pin: TVPinTarget(album: album)) { await shell.tracks(of: album) } }
        .accessibilityIdentifier("tv.album.\(album.title)")
    }
}

struct TVArtistCard: View {
    let artist: DisplayArtist
    var width = TVMetrics.gridCard

    var body: some View {
        NavigationLink(value: artist.isMerged ? TVDestination.displayArtist(id: artist.id) : .artistDetail(artist.artists[0])) {
            TVPosterLabel(
                artwork: ArtworkView(
                    artist: artist.artworkArtist, size: .medium,
                    cornerRadius: TVPosterLabel.cornerRadius(width: width, isCircular: true), isResponsive: true
                ),
                title: artist.name, width: width, isCircular: true
            )
        }
        .buttonStyle(TVPosterButtonStyle())
        .contextMenu { TVPinButton(target: TVPinTarget(artist: artist)) }
        .accessibilityIdentifier("tv.artist.\(artist.name)")
    }
}

struct TVPlaylistCard: View {
    let playlist: DisplayPlaylist
    var width = TVMetrics.gridCard
    @Environment(TVShell.self) private var shell

    var body: some View {
        NavigationLink(value: TVDestination.playlist(for: playlist)) {
            TVPosterLabel(
                artwork: ArtworkView(
                    playlist: playlist.primaryPlaylist, size: .medium,
                    cornerRadius: TVPosterLabel.cornerRadius(width: width), isResponsive: true
                ),
                title: playlist.title, subtitle: "\(playlist.trackCount) songs", width: width
            )
            .overlay(alignment: .topTrailing) {
                if playlist.isSmart {
                    badge("gearshape.fill")
                } else if playlist.cloudPlaylistID != nil {
                    badge(EnsembleDesign.Icon.sharedPlaylist).accessibilityLabel("Shared Playlist")
                }
            }
        }
        .buttonStyle(TVPosterButtonStyle())
        // A Shared Playlist has no source copy to pin, and its songs are chosen when it plays.
        .contextMenu { if playlist.cloudPlaylistID == nil { TVCollectionActions(pin: TVPinTarget(playlist: playlist)) { await shell.tracks(of: playlist) } } }
        .accessibilityIdentifier("tv.playlist.\(playlist.title)")
    }

    private func badge(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.caption)
            .padding(10)
            .background(.ultraThinMaterial, in: Circle())
            .padding(10)
    }
}

private struct TVGenreCard: View {
    let genre: DisplayGenre
    var width = TVMetrics.gridCard

    var body: some View {
        NavigationLink(value: TVDestination.displayGenre(id: genre.id)) {
            VStack(alignment: .leading, spacing: 12) {
                ZStack {
                    LinearGradient(colors: [color.opacity(0.8), color.opacity(0.4)], startPoint: .topLeading, endPoint: .bottomTrailing)
                    Image(systemName: "guitars").font(.system(size: 64)).foregroundStyle(.white)
                }
                .frame(width: width, height: width)
                .clipShape(RoundedRectangle(cornerRadius: TVPosterLabel.cornerRadius(width: width), style: .continuous))
                Text(genre.title).font(.callout.weight(.medium)).lineLimit(1)
            }
            .frame(width: width)
        }
        .buttonStyle(TVPosterButtonStyle())
        .accessibilityIdentifier("tv.genre.\(genre.title)")
    }

    /// A stable colour per genre name, like the iPhone's genre card.
    private var color: Color {
        let palette: [Color] = [.blue, .purple, .pink, .red, .orange, .yellow, .green, .teal, .indigo]
        let hash = genre.title.utf8.reduce(0) { ($0 &* 31) &+ Int($1) }   // not hashValue: that changes per launch
        return palette[Int(hash.magnitude % UInt(palette.count))]
    }
}

// MARK: - Sections

private struct TVSectionState: View {
    let title: String
    let message: String
    let icon: String

    var body: some View {
        EnsembleStateScaffold(kind: .empty, title: title, message: message, iconSystemName: icon)
    }
}

struct TVAlbumsGrid: View {
    let cache: BrowseSnapshotCache<AlbumBrowseSnapshot>

    var body: some View {
        let snapshot = cache.snapshot
        if snapshot.albums.isEmpty {
            TVSectionState(title: "No Albums", message: "Albums from your library show up here.", icon: "square.stack")
        } else {
            TVPosterGrid(items: snapshot.albums) { TVAlbumCard(album: $0) }
        }
    }
}

struct TVArtistsGrid: View {
    let cache: BrowseSnapshotCache<ArtistBrowseSnapshot>

    var body: some View {
        let snapshot = cache.snapshot
        if snapshot.displayArtists.isEmpty {
            TVSectionState(title: "No Artists", message: "Artists from your library show up here.", icon: "music.mic")
        } else {
            TVPosterGrid(items: snapshot.displayArtists) { TVArtistCard(artist: $0) }
        }
    }
}

struct TVGenresGrid: View {
    let cache: BrowseSnapshotCache<GenreBrowseSnapshot>

    var body: some View {
        let snapshot = cache.snapshot
        if snapshot.displayGenres.isEmpty {
            TVSectionState(title: "No Genres", message: "Genres from your library show up here.", icon: "guitars")
        } else {
            TVPosterGrid(items: snapshot.displayGenres) { TVGenreCard(genre: $0) }
        }
    }
}

struct TVPlaylistsGrid: View {
    @Bindable var viewModel: PlaylistViewModel
    @Environment(DependencyContainer.self) private var container

    var body: some View {
        Group {
            if viewModel.sortedDisplayPlaylists.isEmpty {
                TVSectionState(title: "No Playlists", message: "Playlists from your library show up here.", icon: "music.note.list")
            } else {
                TVPosterGrid(items: viewModel.sortedDisplayPlaylists) { TVPlaylistCard(playlist: $0) }
            }
        }
        .task {
            viewModel.start()
            await viewModel.loadPlaylistsIfNeeded()
            await container.cloudPlaylistService.refresh(.listOpened)
        }
    }
}

/// Play and Shuffle above a list of songs.
struct TVSongList: View {
    let tracks: [Track]
    @Environment(TVShell.self) private var shell

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 4) {
                HStack(spacing: 24) {
                    Button { shell.play(tracks) } label: { Label("Play", systemImage: "play.fill") }
                        .accessibilityIdentifier("tv.songs.play")
                    Button { shell.shuffle(tracks) } label: { Label("Shuffle", systemImage: "shuffle") }
                        .accessibilityIdentifier("tv.songs.shuffle")
                    Spacer()
                }
                .padding(.vertical, 16)
                .focusSection()
                ForEach(tracks) { track in
                    TVTrackRow(track: track) { shell.play(tracks, startingAt: tracks.firstIndex(of: track) ?? 0) }
                }
            }
        }
    }
}

struct TVSongsList: View {
    let cache: BrowseSnapshotCache<TrackBrowseSnapshot>

    var body: some View {
        let tracks = cache.snapshot.tracks
        if tracks.isEmpty {
            TVSectionState(title: "No Songs", message: "Songs from your library show up here.", icon: "music.note")
        } else {
            TVSongList(tracks: tracks)
        }
    }
}

struct TVFavoritesList: View {
    @Bindable var viewModel: FavoritesViewModel

    var body: some View {
        Group {
            if viewModel.filteredTracks.isEmpty {
                TVSectionState(
                    title: "No Favorites Yet", message: "Long-press a song and choose Favorite.", icon: "heart"
                )
            } else {
                TVSongList(tracks: viewModel.filteredTracks)
            }
        }
        .task {
            viewModel.start()
            await viewModel.loadTracks()
        }
    }
}
