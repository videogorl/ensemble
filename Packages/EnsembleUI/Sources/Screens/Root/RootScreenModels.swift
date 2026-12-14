import Combine
import EnsembleCore

/// Root-screen models whose identity must match the SwiftUI scene lifetime.
/// It publishes nothing; it stays an ObservableObject so `@StateObject` gives
/// it lazy, once-per-scene ownership, which `@State` cannot on iOS 17.
@MainActor
final class RootScreenModels: ObservableObject {
    let nowPlaying: NowPlayingViewModel
    let library: LibraryViewModel
    let home: HomeViewModel
    let search: SearchViewModel
    let pinned: PinnedViewModel
    let playlists: PlaylistViewModel
    let dependencies: DependencyContainer
    lazy var favorites = FavoritesViewModel(
        libraryRepository: dependencies.libraryRepository,
        accountManager: dependencies.accountManager,
        visibilityStore: dependencies.libraryVisibilityStore,
        hiddenMediaStore: dependencies.hiddenMediaStore,
        settingsManager: dependencies.settingsManager,
        libraryChanges: dependencies.libraryChanges,
        trackAvailabilityResolver: dependencies.trackAvailabilityResolver
    )
    lazy var hidden = HiddenMediaViewModel(
        store: dependencies.hiddenMediaStore,
        libraryRepository: dependencies.libraryRepository,
        playlistRepository: dependencies.playlistRepository,
        accountManager: dependencies.accountManager,
        cloudPlaylistService: dependencies.cloudPlaylistService
    )
    lazy var downloads = DownloadsViewModel(dependencies: dependencies)
    lazy var stats = StatsViewModel(service: dependencies.statsService, libraryRepository: dependencies.libraryRepository, hiddenMediaStore: dependencies.hiddenMediaStore,
        playlistRepository: dependencies.playlistRepository,
        connectedSources: { [dependencies] in dependencies.statsSourceKeys() },
        catalogInsights: dependencies.appleMusicCatalogInsights
    )

    init(dependencies: DependencyContainer, navigationCoordinator: NavigationCoordinator) {
        self.dependencies = dependencies
        nowPlaying = NowPlayingViewModel(dependencies: dependencies, navigationCoordinator: navigationCoordinator)
        // Started here, not in `.task`, so the first frame shows the restored track.
        nowPlaying.start()
        library = LibraryViewModel(
            libraryRepository: dependencies.libraryRepository,
            syncCoordinator: dependencies.syncCoordinator,
            accountManager: dependencies.accountManager,
            settingsManager: dependencies.settingsManager,
            visibilityStore: dependencies.libraryVisibilityStore,
            hiddenMediaStore: dependencies.hiddenMediaStore,
            toastCenter: dependencies.toastCenter,
            appReadinessCoordinator: dependencies.appReadinessCoordinator,
            libraryChanges: dependencies.libraryChanges,
            trackAvailabilityResolver: dependencies.trackAvailabilityResolver
        )
        home = HomeViewModel(
            accountManager: dependencies.accountManager,
            syncCoordinator: dependencies.syncCoordinator,
            hubLoader: dependencies.homeHubLoader,
            libraryRepository: dependencies.libraryRepository,
            playlistRepository: dependencies.playlistRepository,
            hubOrderManager: dependencies.hubOrderManager,
            visibilityStore: dependencies.libraryVisibilityStore,
            hiddenMediaStore: dependencies.hiddenMediaStore,
            appReadinessCoordinator: dependencies.appReadinessCoordinator,
            libraryChanges: dependencies.libraryChanges,
            sharedWithYou: dependencies.sharedWithYouStore
        )
        search = SearchViewModel(dependencies: dependencies)
        pinned = PinnedViewModel(
            pinManager: dependencies.pinManager,
            libraryRepository: dependencies.libraryRepository,
            playlistRepository: dependencies.playlistRepository,
            accountManager: dependencies.accountManager,
            visibilityStore: dependencies.libraryVisibilityStore,
            hiddenMediaStore: dependencies.hiddenMediaStore,
            settingsManager: dependencies.settingsManager,
            cloudPlaylistService: dependencies.cloudPlaylistService
        )
        playlists = PlaylistViewModel(dependencies: dependencies)
    }
}
