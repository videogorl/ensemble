import EnsembleCloud
import EnsembleCore
import EnsembleDesignTokens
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
                    $0.cloudPlaylistID == nil
                        && DisplayPlaylist.normalizedTitle($0.title) == DisplayPlaylist.normalizedTitle(title) && $0.isSmart == isSmart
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
        case .cloudPlaylist(let id):
            TVSharedPlaylistDetail(playlistID: id, dependencies: container)
        case .artistNamed, .song, .hidden, .moodTracks, .searchResults, .view, .stats:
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

/// What the shared detail layout's buttons and rows do. An album or playlist queues the songs it shows;
/// a Shared Playlist hands each action to its own page, which chooses the copies at that moment.
struct TVMediaPlayback {
    var canPlay: Bool
    var play: () -> Void
    var shuffle: () -> Void
    var playNext: () -> Void
    var playLast: () -> Void
    /// Nil leaves Add to Playlist out of the menu.
    var addToPlaylist: (() -> Void)?
    /// Starts playback from the row at this index of the rows shown.
    var select: (Int) -> Void

    /// The songs this TV can queue: ones from libraries that are not synced, or that tvOS cannot play, are listed but left out.
    @MainActor
    init(tracks: [Track], shell: TVShell) {
        let playable = shell.playable(tracks)
        canPlay = !playable.isEmpty
        play = { shell.play(playable) }
        shuffle = { shell.shuffle(playable) }
        playNext = { shell.playNext(playable) }
        playLast = { shell.playLast(playable) }
        addToPlaylist = { shell.addToPlaylist(playable) }
        select = { index in
            guard tracks.indices.contains(index) else { return }
            shell.play(playable, startingAt: playable.firstIndex(of: tracks[index]) ?? 0)
        }
    }

    init(
        canPlay: Bool, play: @escaping () -> Void, shuffle: @escaping () -> Void, playNext: @escaping () -> Void,
        playLast: @escaping () -> Void, select: @escaping (Int) -> Void
    ) {
        self.canPlay = canPlay
        self.play = play
        self.shuffle = shuffle
        self.playNext = playNext
        self.playLast = playLast
        addToPlaylist = nil
        self.select = select
    }
}

/// The shared detail layout: a header column with Play first in focus, and the tracks on the right.
private struct TVMediaDetail<Artwork: View, Header: View>: View {
    let artwork: Artwork
    let tracks: [Track]
    let isLoading: Bool
    let showsTrackArtwork: Bool
    let playback: TVMediaPlayback
    /// One ID per row, for lists that can hold a song twice. Rows are identified by their track otherwise.
    var rowIDs: [String]?
    /// The row playing now, when the list decides it rather than the song.
    var playingRowID: String?
    var isSharedPlaylist = false
    @ViewBuilder let header: Header

    @FocusState private var isPlayFocused: Bool

    var body: some View {
        HStack(alignment: .top, spacing: TVMetrics.gutter) {
            VStack(alignment: .leading, spacing: 24) {
                artwork
                    .frame(width: TVMetrics.detailArtwork, height: TVMetrics.detailArtwork)
                header
                HStack(spacing: 24) {
                    Button(action: playback.play) { Label("Play", systemImage: "play.fill") }
                        .focused($isPlayFocused)
                        .accessibilityIdentifier("detail.play")
                    Button(action: playback.shuffle) { Label("Shuffle", systemImage: "shuffle") }
                        .accessibilityIdentifier("detail.shuffle")
                    Menu {
                        Button("Play Next", systemImage: "text.insert", action: playback.playNext)
                        Button("Play Last", systemImage: "text.append", action: playback.playLast)
                        if let addToPlaylist = playback.addToPlaylist {
                            Button("Add to Playlist…", systemImage: "text.badge.plus", action: addToPlaylist)
                        }
                    } label: {
                        Image(systemName: "ellipsis")
                    }
                    .accessibilityLabel("More")
                    .accessibilityIdentifier("detail.more")
                }
                .disabled(!playback.canPlay)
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
                    let ids = rowIDs ?? tracks.map(\.id)
                    ScrollView {
                        LazyVStack(spacing: 4) {
                            ForEach(Array(zip(ids, tracks).enumerated()), id: \.element.0) { index, row in
                                TVTrackRow(
                                    track: row.1, showsArtwork: showsTrackArtwork, number: row.1.trackNumber,
                                    isInSharedPlaylist: isSharedPlaylist, isPlaying: isSharedPlaylist ? row.0 == playingRowID : nil
                                ) { playback.select(index) }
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

    private var reloadKey: String {
        let deps = shell.dependencies
        return
            "\(album.id)|\(deps.trackAvailabilityResolver.availabilityGeneration)|\(deps.settingsManager.mergingPreferences)"
    }

    var body: some View {
        TVMediaDetail(
            artwork: ArtworkView(
                displayAlbum: album, size: .large,
                cornerRadius: TVMetrics.posterCornerRadius(width: TVMetrics.detailArtwork), isResponsive: true
            ),
            tracks: tracks, isLoading: isLoading, showsTrackArtwork: false, playback: TVMediaPlayback(tracks: tracks, shell: shell)
        ) {
            VStack(alignment: .leading, spacing: 6) {
                Text(album.title).font(.title2.weight(.bold)).lineLimit(2)
                if let artist = album.artistName {
                    Text(artist).font(.title3).foregroundStyle(.tint).lineLimit(1)
                }
                Text(summary).font(.caption).foregroundStyle(.secondary)
            }
        }
        .task(id: reloadKey) {
            let loaded = await shell.tracks(of: album)
            guard !Task.isCancelled else { return }
            tracks = loaded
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
                displayPlaylist: playlist, size: .large,
                cornerRadius: TVMetrics.posterCornerRadius(width: TVMetrics.detailArtwork), isResponsive: true
            ),
            tracks: tracks, isLoading: isLoading, showsTrackArtwork: true, playback: TVMediaPlayback(tracks: tracks, shell: shell)
        ) {
            VStack(alignment: .leading, spacing: 6) {
                Text(playlist.title).font(.title2.weight(.bold)).lineLimit(2)
                Text("\(PlaylistActionService.songCount(playlist.trackCount)) · \(playlist.formattedDuration)")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .task {
            tracks = await shell.tracks(of: playlist)
            isLoading = false
        }
    }
}

/// A Shared Playlist's page, opened by its ID. Rows come from `CloudPlaylistDetailViewModel` in date-added order and
/// every action goes through `NowPlayingViewModel.playSharedPlaylist`, which chooses each song's copy at that moment.
/// A song no library has is dimmed, and selecting it says why instead of playing. Read-only on this TV.
struct TVSharedPlaylistDetail: View {
    @State private var model: CloudPlaylistDetailViewModel
    @State private var unavailable: (title: String, reason: String)?
    @Environment(TVShell.self) private var shell

    init(playlistID: CloudPlaylistID, dependencies: DependencyContainer) {
        _model = State(initialValue: CloudPlaylistDetailViewModel(
            playlistID: playlistID,
            service: dependencies.cloudPlaylistService,
            context: dependencies.cloudPlaylistResolverContext,
            accountManager: dependencies.accountManager,
            visibilityStore: dependencies.libraryVisibilityStore,
            settingsManager: dependencies.settingsManager,
            availabilityResolver: dependencies.trackAvailabilityResolver,
            libraryChanges: dependencies.libraryChanges
        ))
    }

    var body: some View {
        content
            .task { await model.appeared() }
            .onChange(of: model.service.revision) { model.savedCopyChanged() }
            .onDisappear { model.disappeared() }
            .onChange(of: shell.nowPlaying.queueProjection.queue, initial: true) { updatePlayingRow() }
            .onChange(of: shell.nowPlaying.queueProjection.currentQueueIndex) { updatePlayingRow() }
            .alert(
                unavailable?.title ?? "", isPresented: Binding(get: { unavailable != nil }, set: { if !$0 { unavailable = nil } })
            ) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(unavailable?.reason ?? "")
            }
    }

    @ViewBuilder
    private var content: some View {
        if model.state == .failed {
            EnsembleStateScaffold(
                kind: .error, title: "Couldn't Load Playlist", message: "This Shared Playlist isn't available right now."
            )
            .accessibilityIdentifier("cloudPlaylist.detail.failed")
        } else {
            let tracks = model.filteredTracks
            let rowIDs = model.filteredRowIDs
            let resolver = shell.dependencies.trackAvailabilityResolver
            let _ = resolver.availabilityGeneration
            TVMediaDetail(
                artwork: SharedPlaylistArtwork(
                    id: model.playlistID, size: .large,
                    cornerRadius: TVMetrics.posterCornerRadius(width: TVMetrics.detailArtwork), isResponsive: true
                )
                .accessibilityHidden(true),
                tracks: tracks, isLoading: model.isLoading, showsTrackArtwork: true,
                playback: TVMediaPlayback(
                    canPlay: shell.playable(tracks).contains { resolver.availability(for: $0).canPlay },
                    play: { start(.play) },
                    shuffle: { start(.shuffle) },
                    playNext: { shell.nowPlaying.playSharedPlaylist(model, action: .playNext) },
                    playLast: { shell.nowPlaying.playSharedPlaylist(model, action: .playLast) },
                    select: { index in select(index, tracks: tracks, rowIDs: rowIDs) }
                ),
                rowIDs: rowIDs, playingRowID: model.playingRow.rowID, isSharedPlaylist: true
            ) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(model.title).font(.title2.weight(.bold)).lineLimit(2)
                        .accessibilityIdentifier("cloudPlaylist.detail.title")
                    Text("Shared Playlist · \(PlaylistActionService.songCount(model.tracks.count)) · \(model.totalDuration)")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    /// The tapped row names the copy that starts; a song nothing here can play explains itself instead.
    private func select(_ index: Int, tracks: [Track], rowIDs: [String]) {
        guard tracks.indices.contains(index), rowIDs.indices.contains(index) else { return }
        let track = tracks[index]
        let availability = shell.dependencies.trackAvailabilityResolver.availability(for: track)
        guard !shell.playable([track]).isEmpty else {
            showUnavailable(track, availability)
            return
        }
        let rowID = rowIDs[index]
        if availability.canPlay {
            start(.play, track: track, rowID: rowID)
            return
        }
        // A dimmed copy can still have a newly available alternative when tapped.
        guard let resolution = shell.nowPlaying.playSharedPlaylist(
            model, action: .play, track: track, rowID: rowID, onUnavailable: showUnavailable
        ) else { return }
        Task {
            await resolution.value
            updatePlayingRow()
            if unavailable == nil,
               model.playingRow.rowID == rowID || shell.nowPlaying.isQueueReplacementConfirmationPresented {
                shell.selectedTab = .nowPlaying
            }
        }
    }

    private func showUnavailable(_ track: Track, _ availability: TrackAvailability) {
        let reason = track.unavailableReason ?? track.platformUnplayableReason ?? availability.userMessage
        unavailable = (track.title, reason ?? "This song isn't available right now.")
    }

    /// Starts playback and shows Now Playing, as the shell's own Play does.
    private func start(_ action: NowPlayingViewModel.SharedPlaylistPlaybackAction, track: Track? = nil, rowID: String? = nil) {
        shell.nowPlaying.playSharedPlaylist(model, action: action, track: track, rowID: rowID)
        shell.selectedTab = .nowPlaying
    }

    private func updatePlayingRow() {
        let playback = shell.dependencies.playbackService
        model.playingRow.queueChanged(playback.queue, currentIndex: playback.currentQueueIndex)
    }
}

// MARK: - Artist and genre

struct TVArtistDetail: View {
    let artist: DisplayArtist
    @Environment(TVShell.self) private var shell
    @State private var model: MergedArtistDetailViewModel?

    private var preferences: EnsembleMergingPreferences {
        shell.dependencies.settingsManager.mergingPreferences
    }

    private var showsSeparateSourceSections: Bool {
        let sections = model?.visibleSourceSections.filter { !$0.albums.isEmpty } ?? []
        return sections.count > 1 && !(preferences.isEnabled && preferences.mergeArtists)
    }

    private var unifiedAlbums: [DisplayAlbum] {
        guard let model else { return [] }
        return DisplayAlbum.group(model.filteredAlbums, preferences: preferences)
    }

    private var projectedTracks: [Track] {
        guard let model else { return [] }
        _ = shell.dependencies.trackAvailabilityResolver.availabilityGeneration
        let playability = shell.dependencies.trackAvailabilityResolver.makePlayabilitySnapshot()
        return MergingProjection.tracks(
            model.filteredTracks,
            preferences: preferences,
            canPlay: playability.canPlay
        )
    }

    var body: some View {
        let tracks = projectedTracks
        ScrollView {
            VStack(alignment: .leading, spacing: 40) {
                HStack(spacing: 40) {
                    ArtworkView(
                        artist: artist.artworkArtist, size: .large,
                        cornerRadius: TVMetrics.posterCornerRadius(width: 300, isCircular: true), isResponsive: true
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
                if showsSeparateSourceSections, let model {
                    ForEach(model.visibleSourceSections.filter { !$0.albums.isEmpty }) { section in
                        TVShelf(title: section.sourceTitle, items: section.albums.map(DisplayAlbum.single)) {
                            TVAlbumCard(album: $0, width: TVMetrics.shelfCard)
                        }
                    }
                } else if !unifiedAlbums.isEmpty {
                    TVShelf(title: "Albums", items: unifiedAlbums) {
                        TVAlbumCard(album: $0, width: TVMetrics.shelfCard)
                    }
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
        .task(id: artist.id) { await load() }
    }

    /// The same loader as the iPhone's artist screen: the cache first, the catalog for an artist that is not synced.
    private func load() async {
        let dependencies = shell.dependencies
        let nextModel = MergedArtistDetailViewModel(
            displayArtist: artist,
            libraryRepository: dependencies.libraryRepository,
            syncCoordinator: dependencies.syncCoordinator,
            accountManager: dependencies.accountManager,
            visibilityStore: dependencies.libraryVisibilityStore,
            hiddenMediaStore: dependencies.hiddenMediaStore,
            settingsManager: dependencies.settingsManager,
            libraryChanges: dependencies.libraryChanges
        )
        model = nextModel
        nextModel.start()
        await nextModel.load()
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
