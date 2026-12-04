import EnsembleCore
import SwiftUI

struct NavigationDestinationFactory {
    @MainActor
    @ViewBuilder
    static func tabContent(
        for tab: TabItem,
        nowPlayingVM: NowPlayingViewModel,
        viewModels: RootScreenModels,
        mediaNavigationNamespace: Namespace.ID? = nil,
        isMoreRoot: Bool = false,
        isSelectedRoot: Bool = true
    ) -> some View {
        NavigationTabContentView(
            tab: tab,
            nowPlayingVM: nowPlayingVM,
            viewModels: viewModels,
            mediaNavigationNamespace: mediaNavigationNamespace,
            isMoreRoot: isMoreRoot,
            isSelectedRoot: isSelectedRoot
        )
    }

    @MainActor
    @ViewBuilder
    static func destinationContent(
        for destination: NavigationCoordinator.Destination,
        nowPlayingVM: NowPlayingViewModel,
        viewModels: RootScreenModels,
        mediaNavigationNamespace: Namespace.ID? = nil
    ) -> some View {
        let libraryVM = viewModels.library
        switch destination {
        case .displayArtist(let id):
            ArtistDetailLoader(request: .display(id: id), libraryVM: libraryVM, nowPlayingVM: nowPlayingVM)
        case .artistNamed(let name, let fallbackID, let sourceKey, let includesHidden):
            ArtistDetailLoader(
                request: .reference(id: fallbackID, name: name, sourceKey: sourceKey),
                libraryVM: libraryVM,
                nowPlayingVM: nowPlayingVM,
                includesHidden: includesHidden
            )
            .hiddenPlaybackScope(nowPlayingVM, isEnabled: includesHidden)
        case .displayGenre(let id):
            if let displayGenre = displayGenre(for: id, libraryVM: libraryVM) {
                GenreDetailContentView(
                    libraryVM: libraryVM,
                    genre: displayGenre,
                    nowPlayingVM: nowPlayingVM,
                    presentationStyle: .navigationPage
                )
            } else {
                EnsembleStateScaffold(kind: .empty, title: "Genre not found")
            }
        case .artistDetail(let artist, let includesHidden):
            let detailView = ArtistDetailLoader(
                request: .artist(artist),
                libraryVM: libraryVM,
                nowPlayingVM: nowPlayingVM,
                includesHidden: includesHidden
            )
            .hiddenPlaybackScope(nowPlayingVM, isEnabled: includesHidden)
            #if os(iOS)
            if #available(iOS 18.0, *), let mediaNavigationNamespace {
                detailView.navigationTransition(
                    .zoom(sourceID: artist.sourceScopedID, in: mediaNavigationNamespace)
                )
            } else {
                detailView
            }
            #else
            detailView
            #endif
        case .artist(let id, let sourceKey):
            ArtistDetailLoader(request: .reference(id: id, name: nil, sourceKey: sourceKey), libraryVM: libraryVM, nowPlayingVM: nowPlayingVM)
        case .album(let id, let sourceKey, let selectedTrackId):
            AlbumDetailLoader(albumId: id, albumSourceKey: sourceKey, selectedTrackId: selectedTrackId, nowPlayingVM: nowPlayingVM)
        case .albumDetail(let displayAlbum, let includesHidden, let selectedTrackId):
            let detailView = AlbumDetailView(
                displayAlbum: displayAlbum,
                nowPlayingVM: nowPlayingVM,
                dependencies: viewModels.dependencies,
                selectedTrackId: selectedTrackId,
                includesHidden: includesHidden
            )
            .hiddenPlaybackScope(nowPlayingVM, isEnabled: includesHidden)
            #if os(iOS)
            if #available(iOS 18.0, *), let mediaNavigationNamespace {
                detailView.navigationTransition(
                    .zoom(sourceID: displayAlbum.id, in: mediaNavigationNamespace)
                )
            } else {
                detailView
            }
            #else
            detailView
            #endif
        case .song(let id, let sourceKey):
            SongPermalinkLoader(songId: id, songSourceKey: sourceKey, nowPlayingVM: nowPlayingVM)
        case .playlist(let id, let sourceKey):
            PlaylistOpenLoader(playlistId: id, playlistSourceKey: sourceKey, nowPlayingVM: nowPlayingVM, playlistsVM: viewModels.playlists)
        case .playlistDetail(let playlist, let includesHidden):
            let detailView = PlaylistDetailView(
                playlist: playlist,
                nowPlayingVM: nowPlayingVM,
                dependencies: viewModels.dependencies,
                includesHidden: includesHidden
            )
            .hiddenPlaybackScope(nowPlayingVM, isEnabled: includesHidden)
            #if os(iOS)
            if #available(iOS 18.0, *), let mediaNavigationNamespace {
                detailView.navigationTransition(
                    .zoom(sourceID: playlist.sourceScopedID, in: mediaNavigationNamespace)
                )
            } else {
                detailView
            }
            #else
            detailView
            #endif
        case .cloudPlaylist(let id):
            CloudPlaylistDetailView(playlistID: id, nowPlayingVM: nowPlayingVM, dependencies: viewModels.dependencies)
        case .mergedPlaylist(let title, let isSmart):
            if let displayPlaylist = viewModels.playlists.displayPlaylists.first(where: {
                $0.cloudPlaylistID == nil
                    && DisplayPlaylist.normalizedTitle($0.title) == DisplayPlaylist.normalizedTitle(title)
                    && $0.isSmart == isSmart
            }) {
                let detailView = MergedPlaylistDetailView(
                    displayPlaylist: displayPlaylist,
                    nowPlayingVM: nowPlayingVM,
                    dependencies: viewModels.dependencies
                )
                #if os(iOS)
                if #available(iOS 18.0, *), let mediaNavigationNamespace {
                    detailView.navigationTransition(
                        .zoom(
                            sourceID: displayPlaylist.primaryPlaylist.sourceScopedID,
                            in: mediaNavigationNamespace
                        )
                    )
                } else {
                    detailView
                }
                #else
                detailView
                #endif
            } else {
                MergedPlaylistDetailLoader(
                    title: title,
                    isSmart: isSmart,
                    nowPlayingVM: nowPlayingVM,
                    playlistsVM: viewModels.playlists
                )
            }
        case .moodTracks(let mood):
            MoodTracksView(mood: mood, nowPlayingVM: nowPlayingVM)
        case .hidden:
            HiddenMediaView(nowPlayingVM: nowPlayingVM, viewModel: viewModels.hidden)
        case .searchResults(let section):
            SearchView(
                nowPlayingVM: nowPlayingVM,
                viewModel: viewModels.search,
                pinnedVM: viewModels.pinned,
                dependencies: viewModels.dependencies,
                resultSection: section
            )
        case .view(let tab):
            NavigationTabContentView(
                tab: tab,
                nowPlayingVM: nowPlayingVM,
                viewModels: viewModels,
                mediaNavigationNamespace: mediaNavigationNamespace,
                isMoreRoot: false,
                isSelectedRoot: true
            )
        case .stats(let page):
            #if os(tvOS)
            EmptyView() // The TV app has no stats.
            #else
            statsPage(page, nowPlayingVM: nowPlayingVM, viewModel: viewModels.stats)
            #endif
        }
    }

    #if !os(tvOS)
    @MainActor
    @ViewBuilder
    private static func statsPage(
        _ page: NavigationCoordinator.StatsPage,
        nowPlayingVM: NowPlayingViewModel,
        viewModel: StatsViewModel
    ) -> some View {
        switch page {
        case .ranking(let kind):
            StatsRankingView(kind: StatsRankingKind(kind), viewModel: viewModel, nowPlayingVM: nowPlayingVM)
        case .insights:
            InsightsView(viewModel: viewModel, nowPlayingVM: nowPlayingVM)
        case .insight(let kind):
            InsightDetailView(kind: kind, viewModel: viewModel, nowPlayingVM: nowPlayingVM)
        case .appleMusicReplay(let replay):
            AppleMusicReplayPage(replay: replay, nowPlayingVM: nowPlayingVM)
        }
    }
    #endif

    // Split-pane roots build from the model the picker already holds, so they
    // skip the loader frame a pushed destination shows while it resolves an id.

    @MainActor
    static func selectionDetail(artist: DisplayArtist, nowPlayingVM: NowPlayingViewModel, viewModels: RootScreenModels) -> some View {
        ArtistDetailView(displayArtist: artist, nowPlayingVM: nowPlayingVM, dependencies: viewModels.dependencies)
            .id(artist.id)
    }

    @MainActor
    static func selectionDetail(genre: DisplayGenre, nowPlayingVM: NowPlayingViewModel, viewModels: RootScreenModels) -> some View {
        GenreDetailContentView(libraryVM: viewModels.library, genre: genre, nowPlayingVM: nowPlayingVM, presentationStyle: .splitPane)
            .id(genre.id)
    }

    @MainActor
    @ViewBuilder
    static func selectionDetail(playlist: DisplayPlaylist, nowPlayingVM: NowPlayingViewModel, viewModels: RootScreenModels) -> some View {
        if let id = playlist.cloudPlaylistID {
            CloudPlaylistDetailView(playlistID: id, nowPlayingVM: nowPlayingVM, dependencies: viewModels.dependencies)
                .id(playlist.id)
        } else if playlist.isMerged {
            MergedPlaylistDetailView(displayPlaylist: playlist, nowPlayingVM: nowPlayingVM, dependencies: viewModels.dependencies)
                .id(playlist.id)
        } else {
            PlaylistDetailView(playlist: playlist.primaryPlaylist, nowPlayingVM: nowPlayingVM, dependencies: viewModels.dependencies)
                .id(playlist.id)
        }
    }

    @MainActor
    private static func displayGenre(for id: String, libraryVM: LibraryViewModel) -> DisplayGenre? {
        libraryVM.genreBrowse.snapshot.displayGenres.first { $0.id == id }
    }
}

private extension View {
    func hiddenPlaybackScope(_ nowPlayingVM: NowPlayingViewModel, isEnabled: Bool = true) -> some View {
        onAppear {
            if isEnabled { nowPlayingVM.beginHiddenPlaybackScope() }
        }
        .onDisappear {
            if isEnabled { nowPlayingVM.endHiddenPlaybackScope() }
        }
    }
}

private struct NavigationTabContentView: View {
    let tab: TabItem
    let nowPlayingVM: NowPlayingViewModel
    let viewModels: RootScreenModels
    let mediaNavigationNamespace: Namespace.ID?
    let isMoreRoot: Bool
    let isSelectedRoot: Bool

    var body: some View {
        #if os(tvOS)
        tabBody
        #else
        if isMoreRoot {
            MoreView()
        } else {
            tabBody
        }
        #endif
    }

    @ViewBuilder
    private var tabBody: some View {
        switch tab {
        case .home:
            HomeView(nowPlayingVM: nowPlayingVM, viewModel: viewModels.home, stats: viewModels.stats, isSelectedRoot: isSelectedRoot)
        case .songs:
            SongsView(libraryVM: viewModels.library, nowPlayingVM: nowPlayingVM)
        case .artists:
            ArtistsView(libraryVM: viewModels.library, nowPlayingVM: nowPlayingVM)
        case .albums:
            AlbumsView(libraryVM: viewModels.library, nowPlayingVM: nowPlayingVM)
        case .genres:
            GenresView(libraryVM: viewModels.library, nowPlayingVM: nowPlayingVM)
        case .playlists:
            PlaylistsView(nowPlayingVM: nowPlayingVM, viewModel: viewModels.playlists)
        case .favorites:
            FavoritesView(nowPlayingVM: nowPlayingVM, viewModel: viewModels.favorites)
        case .search:
            SearchView(nowPlayingVM: nowPlayingVM, viewModel: viewModels.search, pinnedVM: viewModels.pinned, dependencies: viewModels.dependencies)
        case .downloads:
            #if os(tvOS)
            EmptyView() // The TV app has no downloads.
            #else
            DownloadsView(nowPlayingVM: nowPlayingVM, viewModel: viewModels.downloads)
            #endif
        case .stats:
            #if os(tvOS)
            EmptyView() // The TV app has no stats.
            #else
            StatsView(nowPlayingVM: nowPlayingVM, viewModel: viewModels.stats)
            #endif
        case .settings:
            ProfileView()
        }
    }
}
