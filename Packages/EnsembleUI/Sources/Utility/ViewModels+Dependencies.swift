import EnsembleCore

// Convenience initializers for view models that more than one view builds.
// View models stay independent of the container; views supply it.

public extension NowPlayingViewModel {
    /// Builds an unstarted model; the owner calls `start()` once.
    convenience init(dependencies: DependencyContainer, navigationCoordinator: NavigationCoordinator? = nil) {
        self.init(
            playbackService: dependencies.playbackService,
            syncCoordinator: dependencies.syncCoordinator,
            libraryRepository: dependencies.libraryRepository,
            navigationCoordinator: navigationCoordinator ?? dependencies.navigationCoordinator,
            toastCenter: dependencies.toastCenter,
            mutationCoordinator: dependencies.mutationCoordinator,
            trackRatingLocalStore: TrackRatingLocalStore(coreDataStack: dependencies.coreDataStack),
            trackAvailabilityResolver: dependencies.trackAvailabilityResolver,
            lyricsService: dependencies.lyricsService,
            artworkLoader: dependencies.artworkLoader,
            foregroundWorkScheduler: dependencies.foregroundWorkScheduler,
            hiddenMediaStore: dependencies.hiddenMediaStore,
            libraryChanges: dependencies.libraryChanges,
            cloudPlaylistService: dependencies.cloudPlaylistService,
            mergedAssetResolver: dependencies.mergedAssetResolver
        )
    }
}

extension DownloadsViewModel {
    convenience init(dependencies: DependencyContainer) {
        self.init(
            offlineDownloadService: dependencies.offlineDownloadService,
            libraryRepository: dependencies.libraryRepository,
            playlistRepository: dependencies.playlistRepository,
            mutationCoordinator: dependencies.mutationCoordinator,
            accountManager: dependencies.accountManager,
            downloadManager: dependencies.downloadManager
        )
    }
}

public extension PlaylistViewModel {
    convenience init(dependencies: DependencyContainer, observesExternalChanges: Bool = true) {
        self.init(
            playlistRepository: dependencies.playlistRepository,
            syncCoordinator: dependencies.syncCoordinator,
            mutationCoordinator: dependencies.mutationCoordinator,
            toastCenter: dependencies.toastCenter,
            accountManager: dependencies.accountManager,
            visibilityStore: dependencies.libraryVisibilityStore,
            hiddenMediaStore: dependencies.hiddenMediaStore,
            settingsManager: dependencies.settingsManager,
            observesExternalChanges: observesExternalChanges,
            libraryChanges: dependencies.libraryChanges,
            cloudPlaylistService: dependencies.cloudPlaylistService
        )
    }
}

extension AlbumDetailViewModel {
    convenience init(
        displayAlbum: DisplayAlbum,
        dependencies: DependencyContainer,
        initialTracks: [Track]? = nil,
        includesHidden: Bool = false,
        exactSource: Bool = false
    ) {
        self.init(
            displayAlbum: displayAlbum,
            libraryRepository: dependencies.libraryRepository,
            syncCoordinator: dependencies.syncCoordinator,
            initialTracks: initialTracks,
            accountManager: dependencies.accountManager,
            visibilityStore: dependencies.libraryVisibilityStore,
            hiddenMediaStore: dependencies.hiddenMediaStore,
            settingsManager: dependencies.settingsManager,
            trackAvailabilityResolver: dependencies.trackAvailabilityResolver,
            includesHidden: includesHidden,
            exactSource: exactSource,
            libraryChanges: dependencies.libraryChanges
        )
    }
}

extension PlaylistDetailViewModel {
    convenience init(
        playlist: Playlist,
        dependencies: DependencyContainer,
        initialTracks: [Track]? = nil,
        initialItems: [PlaylistItem]? = nil,
        observesExternalChanges: Bool = true,
        includesHidden: Bool = false
    ) {
        self.init(
            playlist: playlist,
            playlistRepository: dependencies.playlistRepository,
            syncCoordinator: dependencies.syncCoordinator,
            mutationCoordinator: dependencies.mutationCoordinator,
            initialTracks: initialTracks,
            initialItems: initialItems,
            observesExternalChanges: observesExternalChanges,
            accountManager: dependencies.accountManager,
            visibilityStore: dependencies.libraryVisibilityStore,
            hiddenMediaStore: dependencies.hiddenMediaStore,
            includesHidden: includesHidden,
            libraryChanges: dependencies.libraryChanges
        )
    }
}

public extension SearchViewModel {
    convenience init(dependencies: DependencyContainer) {
        self.init(
            libraryRepository: dependencies.libraryRepository,
            playlistRepository: dependencies.playlistRepository,
            hubRepository: dependencies.hubRepository,
            moodRepository: dependencies.moodRepository,
            accountManager: dependencies.accountManager,
            visibilityStore: dependencies.libraryVisibilityStore,
            hiddenMediaStore: dependencies.hiddenMediaStore,
            settingsManager: dependencies.settingsManager,
            syncCoordinator: dependencies.syncCoordinator,
            libraryChanges: dependencies.libraryChanges,
            trackAvailabilityResolver: dependencies.trackAvailabilityResolver,
            clock: dependencies.clock
        )
    }
}

extension ArtistDetailResolver {
    @MainActor
    init(dependencies: DependencyContainer, includesHidden: Bool = false, exactSource: Bool = false) {
        let syncCoordinator = dependencies.syncCoordinator
        let visibleCatalogPool = dependencies.visibleCatalogPool
        let settingsManager = dependencies.settingsManager
        self.init(
            libraryRepository: dependencies.libraryRepository,
            remoteArtist: { id, name, sourceKey in
                try await syncCoordinator.getArtist(artistId: id, name: name, sourceKey: sourceKey)
            },
            visibleArtists: { artists in
                visibleCatalogPool.filterArtists(artists, includesHidden: includesHidden)
            },
            mergingPreferences: { settingsManager.mergingPreferences },
            exactSource: exactSource
        )
    }
}
