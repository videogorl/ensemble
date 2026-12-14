import EnsembleCore
import EnsembleUI
import SwiftUI

typealias TVDestination = NavigationCoordinator.Destination

/// The shell's navigation state: the selected tab, one navigation path per browsing tab, and the one
/// route into playback, so starting playback selects Now Playing in a single place.
@MainActor
@Observable
final class TVShell {
    enum Tab: String, Hashable {
        case home, library, nowPlaying, search, settings
    }

    let nowPlaying: NowPlayingViewModel
    let dependencies: DependencyContainer
    #if DEBUG
    var selectedTab = TVAutomation.openTab.flatMap(Tab.init(rawValue:)) ?? .home
    #else
    var selectedTab = Tab.home
    #endif
    var homePath: [TVDestination] = []
    var libraryPath: [TVDestination] = []
    var searchPath: [TVDestination] = []
    /// The Add to Playlist picker, presented over whatever screen asked for it.
    var playlistRequest: PlaylistActionPresentationRequest?

    init(nowPlaying: NowPlayingViewModel, dependencies: DependencyContainer) {
        self.nowPlaying = nowPlaying
        self.dependencies = dependencies
    }

    /// The songs behind an album card, resolved when playback is asked for, without the ones the user hid.
    func tracks(of album: DisplayAlbum) async -> [Track] {
        let tracks = try? await album.resolvedTracks(
            using: dependencies.libraryRepository,
            preferences: dependencies.settingsManager.mergingPreferences,
            syncCoordinator: dependencies.syncCoordinator
        )
        let sourceConfiguration = dependencies.accountManager.sourceConfigurationSnapshot
        let activeSourceFilter =
            sourceConfiguration.hasAnySources || !sourceConfiguration.isAuthoritative
            ? sourceConfiguration
            : nil
        let hiddenSourceKeys = dependencies.libraryVisibilityStore.effectiveHiddenSourceCompositeKeys(
            enabledSourceCompositeKeys: sourceConfiguration.enabledSourceKeys
        )
        return LibraryVisibilityFiltering.visibleTracks(
            tracks ?? [],
            hiddenSourceCompositeKeys: hiddenSourceKeys,
            sourceConfiguration: activeSourceFilter,
            hiddenMedia: dependencies.hiddenMediaStore.snapshot
        )
    }

    /// Every song in a playlist, including those from libraries that are not synced, which are unavailable.
    func tracks(of playlist: DisplayPlaylist) async -> [Track] {
        if let id = playlist.primaryPlaylist.cloudPlaylistID {
            return await dependencies.cloudPlaylistResolverContext.playableTracks(
                of: id, service: dependencies.cloudPlaylistService,
                preferences: dependencies.settingsManager.mergingPreferences, libraryChanges: dependencies.libraryChanges
            )
        }
        var tracks = ((try? await playlist.resolvedItems(using: dependencies.playlistRepository)) ?? []).map(\.track)
        // An Apple Music playlist that is only in the catalog has no cached body; load it as the iPhone does.
        for member in playlist.playlists where member.sourceType == .appleMusic {
            let cached = (try? await dependencies.playlistRepository.fetchPlaylist(
                ratingKey: member.id, sourceCompositeKey: member.sourceCompositeKey
            )) ?? nil
            if cached == nil,
               let catalog = try? await dependencies.syncCoordinator.getAppleMusicCatalogPlaylistTracks(playlistID: member.id) {
                tracks += catalog
            }
        }
        let sourceConfiguration = dependencies.accountManager.sourceConfigurationSnapshot
        let activeSourceFilter =
            sourceConfiguration.hasAnySources || !sourceConfiguration.isAuthoritative
            ? sourceConfiguration
            : nil
        let hiddenSourceKeys = dependencies.libraryVisibilityStore.effectiveHiddenSourceCompositeKeys(
            enabledSourceCompositeKeys: sourceConfiguration.enabledSourceKeys
        )
        return LibraryVisibilityFiltering.visiblePlaylistTracks(
            tracks,
            hiddenSourceCompositeKeys: hiddenSourceKeys,
            sourceConfiguration: activeSourceFilter,
            hiddenMedia: dependencies.hiddenMediaStore.snapshot
        )
    }

    /// Songs this TV can queue: not from a disconnected source, and not ones tvOS cannot play.
    func playable(_ tracks: [Track]) -> [Track] {
        tracks.filter { $0.isPlayable && (dependencies.accountManager.isAppleMusicEnabled || !$0.isAppleMusic) }
    }

    /// Drops every pushed screen, so none outlives the source whose library it shows.
    func resetNavigation() {
        homePath = []
        libraryPath = []
        searchPath = []
    }

    /// Closes open Shared Playlist pages, which belong to the iCloud account that was just left.
    func closeSharedPlaylists() {
        let isNotShared: (TVDestination) -> Bool = { if case .cloudPlaylist = $0 { false } else { true } }
        homePath = homePath.filter(isNotShared)
        libraryPath = libraryPath.filter(isNotShared)
        searchPath = searchPath.filter(isNotShared)
    }

    /// Play, Shuffle and a track row switch to Now Playing. Play Next and Play Last do not.
    func play(_ tracks: [Track], startingAt index: Int = 0) {
        let playable = playable(tracks)
        guard !playable.isEmpty else { return }
        let start = tracks.indices.contains(index) ? (playable.firstIndex(of: tracks[index]) ?? 0) : 0
        nowPlaying.play(tracks: playable, startingAt: start)
        selectedTab = .nowPlaying
    }

    func shuffle(_ tracks: [Track]) {
        let playable = playable(tracks)
        guard !playable.isEmpty else { return }
        nowPlaying.shufflePlay(tracks: playable)
        selectedTab = .nowPlaying
    }

    func playNext(_ tracks: [Track]) { nowPlaying.playNext(playable(tracks)) }

    func playLast(_ tracks: [Track]) { nowPlaying.playLast(playable(tracks)) }

    func addToPlaylist(_ tracks: [Track]) {
        playlistRequest = PlaylistActionPresentationHost.request(for: playable(tracks))
    }

    /// The whole playlist, never offered as its own target; a Shared Playlist's saved songs go to Shared Playlists as is.
    func addToPlaylist(copying playlist: DisplayPlaylist) async {
        if playlist.primaryPlaylist.cloudPlaylistID != nil {
            playlistRequest = await PlaylistActionPresentationHost.request(copyingShared: playlist.primaryPlaylist, deps: dependencies)
        } else {
            playlistRequest = PlaylistActionPresentationHost.request(
                copying: playlist.playlists, tracks: playable(await tracks(of: playlist)),
                preferences: dependencies.settingsManager.mergingPreferences
            )
        }
    }

    /// Pushes onto the current browsing tab; from Now Playing or Settings it opens in Library.
    func open(_ destination: TVDestination) {
        switch selectedTab {
        case .home: homePath.append(destination)
        case .search: searchPath.append(destination)
        case .library, .nowPlaying, .settings:
            libraryPath.append(destination)
            selectedTab = .library
        }
    }
}

/// The view models the browse screens share, built once for the scene.
@MainActor
final class TVScreenModels {
    let library: LibraryViewModel
    let home: HomeViewModel
    let search: SearchViewModel
    let playlists: PlaylistViewModel
    let favorites: FavoritesViewModel
    let pinned: PinnedViewModel

    init(dependencies: DependencyContainer) {
        library = LibraryViewModel(
            libraryRepository: dependencies.libraryRepository,
            syncCoordinator: dependencies.syncCoordinator,
            accountManager: dependencies.accountManager,
            settingsManager: dependencies.settingsManager,
            visibilityStore: dependencies.libraryVisibilityStore,
            hiddenMediaStore: dependencies.hiddenMediaStore,
            toastCenter: dependencies.toastCenter,
            appReadinessCoordinator: dependencies.appReadinessCoordinator,
            libraryChanges: dependencies.libraryChanges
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
            libraryChanges: dependencies.libraryChanges
        )
        search = SearchViewModel(dependencies: dependencies)
        playlists = PlaylistViewModel(dependencies: dependencies)
        favorites = FavoritesViewModel(
            libraryRepository: dependencies.libraryRepository,
            accountManager: dependencies.accountManager,
            visibilityStore: dependencies.libraryVisibilityStore,
            hiddenMediaStore: dependencies.hiddenMediaStore,
            settingsManager: dependencies.settingsManager,
            libraryChanges: dependencies.libraryChanges
        )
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
    }
}

/// The tvOS root: a top tab bar with a navigation stack per browsing tab. Now Playing is a plain tab.
struct TVRootView: View {
    let container: DependencyContainer
    let models: TVScreenModels
    @State private var shell: TVShell
    @State private var topShelf: TVTopShelfPublisher
    @Environment(NavigationCoordinator.self) private var coordinator
    @Environment(\.scenePhase) private var scenePhase

    init(container: DependencyContainer, models: TVScreenModels, nowPlaying: NowPlayingViewModel) {
        self.container = container
        self.models = models
        _shell = State(initialValue: TVShell(nowPlaying: nowPlaying, dependencies: container))
        _topShelf = State(initialValue: TVTopShelfPublisher(container: container, pinned: models.pinned))
    }

    var body: some View {
        TabView(selection: $shell.selectedTab) {
            Tab("Home", systemImage: "house", value: TVShell.Tab.home) {
                NavigationStack(path: $shell.homePath) {
                    TVHomeView(viewModel: models.home, pinned: models.pinned).tvDestinations(models: models)
                }
            }
            Tab("Library", systemImage: "music.note.house", value: TVShell.Tab.library) {
                NavigationStack(path: $shell.libraryPath) {
                    TVLibraryView(models: models).tvDestinations(models: models)
                }
            }
            Tab("Now Playing", systemImage: "waveform", value: TVShell.Tab.nowPlaying) {
                TVNowPlayingView(viewModel: shell.nowPlaying) { shell.selectedTab = .library }
            }
            Tab("Search", systemImage: "magnifyingglass", value: TVShell.Tab.search, role: .search) {
                NavigationStack(path: $shell.searchPath) {
                    TVSearchView(viewModel: models.search).tvDestinations(models: models)
                }
            }
            Tab("Settings", systemImage: "gear", value: TVShell.Tab.settings) {
                NavigationStack {
                    TVSettingsView(container: container)
                }
            }
        }
        .tint(container.settingsManager.accentColor.color)
        .environment(shell)
        .overlay(alignment: .bottom) {
            if container.toastCenter.currentToast?.dedupeKey == ToastPayload.sharedPlaylistPlaybackUnavailableKey {
                ToastHostView(toastCenter: container.toastCenter)
                    .allowsHitTesting(false)
            }
        }
        .playlistActionPresentation(request: $shell.playlistRequest, nowPlayingVM: shell.nowPlaying)
        // "Go to Album" and "Go to Artist" in the Now Playing menu ask the coordinator to navigate.
        .onChange(of: coordinator.pendingNavigation?.destination) { _, destination in
            guard let destination else { return }
            coordinator.pendingNavigation = nil
            shell.open(destination)
        }
        // Replacing a queue the user built asks first, as on iOS.
        .alert("Replace Queue?", isPresented: Binding(
            get: { shell.nowPlaying.isQueueReplacementConfirmationPresented },
            set: { if !$0 { shell.nowPlaying.cancelQueueReplacement() } }
        )) {
            Button("Cancel", role: .cancel) { shell.nowPlaying.cancelQueueReplacement() }
            Button("Clear Queue and Play", role: .destructive) { shell.nowPlaying.confirmQueueReplacement() }
                .accessibilityIdentifier("tv.queue.replace")
        } message: {
            Text("This will replace the songs you added to the current queue.")
        }
        // The library loads when the Library tab opens, not at launch.
        .onChange(of: container.accountManager.enabledSources().map(\.compositeKey)) { shell.resetNavigation() }
        // A different iCloud account has different Shared Playlists; the grid already shows only the current one.
        .onChange(of: container.cloudPlaylistService.generation) { shell.closeSharedPlaylists() }
        // Coming back to the app fetches again; there is no periodic fetch on this platform.
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await container.cloudPlaylistService.refresh(.foreground) } }
        }
        .task { models.home.start() }
        .task { topShelf.start() }
        .onOpenURL { url in Task { await shell.handle(url) } }
        #if DEBUG
        .task {
            await TVRoot.startUpTask?.value
            await TVAutomation.run(container: container)
            if TVAutomation.seedsLibrary { await models.library.refresh() }   // the first load may predate the seeded rows
        }
        #endif
    }
}
