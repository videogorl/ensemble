import EnsembleCore
import EnsembleUI
import SwiftUI

extension View {
    /// The typed routes every browsing tab can push.
    func tvDestinations(models: TVScreenModels) -> some View {
        navigationDestination(for: TVDestination.self) { TVDestinationView(destination: $0, models: models) }
    }
}

/// Maps the shared routes to the TV's detail screens. Routes that carry only an id load the item first.
private struct TVDestinationView: View {
    let destination: TVDestination
    let models: TVScreenModels
    @Environment(DependencyContainer.self) private var container

    var body: some View {
        switch destination {
        case .albumDetail(let album, _, _):
            TVAlbumDetail(album: album)
        case .album(let id, let sourceKey, _):
            TVLoaded(title: "album") {
                let album = try? await container.libraryRepository.fetchAlbum(ratingKey: id, sourceCompositeKey: sourceKey)
                return album.map { DisplayAlbum.single(Album(from: $0)) }
            } content: { TVAlbumDetail(album: $0) }
        case .playlistDetail(let playlist, _):
            TVPlaylistDetail(playlist: .single(playlist))
        case .mergedPlaylist(let title, let isSmart):
            TVLoaded(title: "playlist") {
                // The list model may not have loaded yet when a pin or search result opens this route.
                await models.playlists.loadPlaylistsIfNeeded()
                return models.playlists.displayPlaylists.first {
                    DisplayPlaylist.normalizedTitle($0.title) == DisplayPlaylist.normalizedTitle(title) && $0.isSmart == isSmart
                }
            } content: { TVPlaylistDetail(playlist: $0) }
        case .playlist(let id, let sourceKey):
            TVLoaded(title: "playlist") {
                let playlist = try? await container.playlistRepository.fetchPlaylistHeader(ratingKey: id, sourceCompositeKey: sourceKey)
                return playlist.map { DisplayPlaylist.single(Playlist(from: $0)) }
            } content: { TVPlaylistDetail(playlist: $0) }
        case .artistDetail(let artist, _):
            TVArtistDetail(artist: .single(artist))
        case .displayArtist(let id):
            TVLoaded(title: "artist") {
                await models.library.loadLibraryIfNeeded()
                return models.library.artistBrowse.snapshot.displayArtists.first { $0.id == id }
            } content: { TVArtistDetail(artist: $0) }
        case .artist(let id, let sourceKey):
            TVLoaded(title: "artist") {
                let artist = try? await container.libraryRepository.fetchArtist(ratingKey: id, sourceCompositeKey: sourceKey)
                return artist.map { DisplayArtist.single(Artist(from: $0)) }
            } content: { TVArtistDetail(artist: $0) }
        case .displayGenre(let id):
            TVLoaded(title: "genre") {
                await models.library.loadLibraryIfNeeded()
                return models.library.genreBrowse.snapshot.displayGenres.first { $0.id == id }
            } content: { TVGenreDetail(genre: $0, library: models.library) }
        case .artistNamed, .song, .hidden, .moodTracks, .searchResults, .view:
            EnsembleStateScaffold(kind: .empty, title: "Not Available", message: "This screen isn't part of the TV app.")
        }
    }
}

/// Loads a value once, then shows it; shows a message while loading or when nothing is found.
private struct TVLoaded<Value, Content: View>: View {
    let title: String
    let load: () async -> Value?
    @ViewBuilder let content: (Value) -> Content
    @State private var value: Value?
    @State private var isLoading = true

    var body: some View {
        Group {
            if let value {
                content(value)
            } else if isLoading {
                EnsembleStateScaffold(kind: .loading, title: "Loading \(title)…")
            } else {
                EnsembleStateScaffold(kind: .empty, title: "Not Found", message: "This \(title) isn't in your library.")
            }
        }
        .task {
            value = await load()
            isLoading = false
        }
    }
}

// MARK: - Album and playlist

/// The shared detail layout: a header column with Play first in focus, and the tracks on the right.
private struct TVMediaDetail<Header: View>: View {
    let artwork: ArtworkView
    let tracks: [Track]
    let isLoading: Bool
    let showsTrackArtwork: Bool
    @ViewBuilder let header: Header

    @Environment(TVShell.self) private var shell
    @FocusState private var isPlayFocused: Bool

    /// Songs from libraries that are not synced are listed but cannot be played.
    private var playable: [Track] { tracks.filter(\.isLibraryAvailable) }

    var body: some View {
        HStack(alignment: .top, spacing: TVMetrics.gutter) {
            VStack(alignment: .leading, spacing: 24) {
                artwork
                    .frame(width: TVMetrics.detailArtwork, height: TVMetrics.detailArtwork)
                header
                HStack(spacing: 24) {
                    Button { shell.play(playable) } label: { Label("Play", systemImage: "play.fill") }
                        .focused($isPlayFocused)
                        .accessibilityIdentifier("detail.play")
                    Button { shell.shuffle(playable) } label: { Label("Shuffle", systemImage: "shuffle") }
                        .accessibilityIdentifier("detail.shuffle")
                    Menu {
                        Button("Play Next", systemImage: "text.insert") { shell.nowPlaying.playNext(playable) }
                        Button("Play Last", systemImage: "text.append") { shell.nowPlaying.playLast(playable) }
                        Button("Add to Playlist…", systemImage: "text.badge.plus") { shell.addToPlaylist(playable) }
                    } label: {
                        Image(systemName: "ellipsis")
                    }
                    .accessibilityLabel("More")
                    .accessibilityIdentifier("detail.more")
                }
                .disabled(playable.isEmpty)
                .lineLimit(1)
                .fixedSize()
            }
            .frame(width: TVMetrics.detailArtwork + 96, alignment: .leading)
            .focusSection()

            Group {
                if tracks.isEmpty {
                    EnsembleStateScaffold(
                        kind: isLoading ? .loading : .empty,
                        title: isLoading ? "Loading…" : "No Songs",
                        message: isLoading ? nil : "There are no songs to show."
                    )
                } else {
                    ScrollView {
                        LazyVStack(spacing: 4) {
                            ForEach(tracks) { track in
                                TVTrackRow(track: track, showsArtwork: showsTrackArtwork, number: track.trackNumber) {
                                    shell.play(playable, startingAt: playable.firstIndex(of: track) ?? 0)
                                }
                            }
                        }
                        .padding(.vertical, 16)
                    }
                }
            }
            .focusSection()
        }
        .defaultFocus($isPlayFocused, true)
    }
}

struct TVAlbumDetail: View {
    let album: DisplayAlbum
    @Environment(TVShell.self) private var shell
    @State private var tracks: [Track] = []
    @State private var isLoading = true

    var body: some View {
        TVMediaDetail(
            artwork: ArtworkView(
                album: album.primaryAlbum, size: .large,
                cornerRadius: TVPosterLabel.cornerRadius(width: TVMetrics.detailArtwork), isResponsive: true
            ),
            tracks: tracks, isLoading: isLoading, showsTrackArtwork: false
        ) {
            VStack(alignment: .leading, spacing: 6) {
                Text(album.title).font(.title2.weight(.bold)).lineLimit(2)
                if let artist = album.artistName {
                    Text(artist).font(.title3).foregroundStyle(.tint).lineLimit(1)
                }
                Text(summary).font(.caption).foregroundStyle(.secondary)
            }
        }
        .task {
            tracks = await shell.tracks(of: album)
            isLoading = false
        }
    }

    private var summary: String {
        let genre = album.primaryAlbum.genres.first
        let year = album.year.map(String.init)
        let count = "\(tracks.isEmpty ? album.primaryAlbum.trackCount : tracks.count) songs"
        return [genre, year, count].compactMap { $0 }.joined(separator: " · ")
    }
}

struct TVPlaylistDetail: View {
    let playlist: DisplayPlaylist
    @Environment(TVShell.self) private var shell
    @State private var tracks: [Track] = []
    @State private var isLoading = true

    var body: some View {
        TVMediaDetail(
            artwork: ArtworkView(
                playlist: playlist.primaryPlaylist, size: .large,
                cornerRadius: TVPosterLabel.cornerRadius(width: TVMetrics.detailArtwork), isResponsive: true
            ),
            tracks: tracks, isLoading: isLoading, showsTrackArtwork: true
        ) {
            VStack(alignment: .leading, spacing: 6) {
                Text(playlist.title).font(.title2.weight(.bold)).lineLimit(2)
                Text("\(playlist.trackCount) songs · \(playlist.formattedDuration)")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .task {
            tracks = await shell.tracks(of: playlist)
            isLoading = false
        }
    }
}

// MARK: - Artist and genre

struct TVArtistDetail: View {
    let artist: DisplayArtist
    @Environment(TVShell.self) private var shell
    @State private var albums: [DisplayAlbum] = []
    @State private var tracks: [Track] = []

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 40) {
                HStack(spacing: 40) {
                    ArtworkView(
                        artist: artist.artworkArtist, size: .large,
                        cornerRadius: TVPosterLabel.cornerRadius(width: 300, isCircular: true), isResponsive: true
                    )
                    .frame(width: 300, height: 300)
                    VStack(alignment: .leading, spacing: 24) {
                        Text(artist.name).font(.title.weight(.bold)).lineLimit(2)
                        HStack(spacing: 24) {
                            Button { shell.play(tracks) } label: { Label("Play", systemImage: "play.fill") }
                                .accessibilityIdentifier("detail.play")
                            Button { shell.shuffle(tracks) } label: { Label("Shuffle", systemImage: "shuffle") }
                                .accessibilityIdentifier("detail.shuffle")
                        }
                        .disabled(tracks.isEmpty)
                    }
                }
                .focusSection()
                if !albums.isEmpty {
                    TVShelf(title: "Albums", items: albums) { TVAlbumCard(album: $0, width: TVMetrics.shelfCard) }
                }
                if !tracks.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Songs").font(.title3.weight(.bold))
                        ForEach(tracks.prefix(10)) { track in
                            TVTrackRow(track: track) { shell.play(tracks, startingAt: tracks.firstIndex(of: track) ?? 0) }
                        }
                    }
                    .focusSection()
                }
            }
        }
        .task { await load() }
    }

    private func load() async {
        let repository = shell.dependencies.libraryRepository
        var loadedAlbums: [Album] = []
        var loadedTracks: [Track] = []
        for source in artist.artists {
            guard let sourceKey = source.sourceCompositeKey else { continue }
            loadedAlbums += ((try? await repository.fetchAlbums(forArtist: source.id, sourceCompositeKey: sourceKey)) ?? [])
                .map { Album(from: $0) }
            loadedTracks += ((try? await repository.fetchTracks(forArtist: source.id, sourceCompositeKey: sourceKey)) ?? [])
                .map { Track(from: $0) }
        }
        let hidden = shell.dependencies.hiddenMediaStore.snapshot
        albums = DisplayAlbum.group(
            loadedAlbums.filter { !hidden.isHidden($0) },
            preferences: shell.dependencies.settingsManager.mergingPreferences
        )
        tracks = hidden.visibleTracks(loadedTracks)
    }
}

struct TVGenreDetail: View {
    let genre: DisplayGenre
    let library: LibraryViewModel

    var body: some View {
        let albums = library.albumBrowse.snapshot.albums.filter { display in
            display.albums.contains { $0.genres.contains { $0.localizedCaseInsensitiveCompare(genre.title) == .orderedSame } }
        }
        VStack(alignment: .leading, spacing: 16) {
            Text(genre.title).font(.title.weight(.bold))
            if albums.isEmpty {
                EnsembleStateScaffold(kind: .empty, title: "No Albums", message: "No albums in this genre.")
            } else {
                TVPosterGrid(items: albums) { TVAlbumCard(album: $0) }
            }
        }
    }
}
