import AsyncAlgorithms
import Combine
import EnsembleAPI
import EnsembleDomain
import EnsemblePersistence
import EnsembleSupport
import Foundation
import Observation

/// Search section types for intelligent ordering
public enum SearchSection: String, CaseIterable, Hashable, Sendable {
    case artists
    case albums
    case playlists
    case songs
    
    public var displayTitle: String {
        switch self {
        case .artists: return "Artists"
        case .albums: return "Albums"
        case .playlists: return "Playlists"
        case .songs: return "Songs"
        }
    }

    /// Stable tie-break order for sections with equal match counts.
    public var sortPriority: Int {
        switch self {
        case .artists: return 0
        case .albums: return 1
        case .playlists: return 2
        case .songs: return 3
        }
    }
}

public enum SearchScope: String, CaseIterable, Sendable {
    case library = "Library"
    case appleMusic = "Apple Music"
}

@MainActor
@Observable
public final class SearchViewModel {
    // MARK: - Search Results
    
    public var searchQuery = "" {
        didSet {
            guard searchQuery != oldValue else { return }
            prepareForSearchQueryChange(searchQuery)
            scheduleQueryDebounces()
        }
    }
    public var scope: SearchScope = .library {
        didSet {
            prepareForSearchQueryChange(searchQuery)
            performSearch(query: searchQuery, scope: scope)
        }
    }
    /// Whether Apple Music is a source that neither the visibility profile nor a Focus filter hides.
    public var isAppleMusicScopeAvailable: Bool {
        accountManager.isAppleMusicVisible(in: visibilityStore)
    }
    public private(set) var recentSearches: [String] = []
    public private(set) var trackResults: [Track] = []
    public private(set) var artistResults: [Artist] = []
    public private(set) var displayArtistResults: [DisplayArtist] = []
    public private(set) var albumResults: [Album] = []
    public private(set) var displayAlbumResults: [DisplayAlbum] = []
    public private(set) var playlistResults: [Playlist] = []
    public private(set) var displayPlaylistResults: [DisplayPlaylist] = []
    public private(set) var orderedSections: [SearchSection] = []
    public private(set) var isSearching = false
    public private(set) var searchError: String?
    
    // MARK: - Explore Content
    
    public private(set) var recentlyPlayedAlbums: [Album] = []
    public private(set) var recentlyPlayedDisplayAlbums: [DisplayAlbum] = []
    public private(set) var recentlyPlayedArtists: [Artist] = []
    public private(set) var recentlyAddedAlbums: [Album] = []
    public private(set) var recentlyAddedDisplayAlbums: [DisplayAlbum] = []
    public private(set) var recommendedItems: [HubItem] = []
    public private(set) var allMoods: [Mood] = []
    public private(set) var isLoadingExplore = false
    public private(set) var exploreError: String?
    
    public let focusRequested = PassthroughSubject<Void, Never>()

    private let libraryRepository: LibraryRepositoryProtocol
    private let playlistRepository: PlaylistRepositoryProtocol
    private let hubRepository: HubRepositoryProtocol
    private let moodRepository: MoodRepository
    private let accountManager: AccountManager
    private let visibilityStore: LibraryVisibilityStore
    private let hiddenMediaStore: HiddenMediaStore
    private let settingsManager: SettingsManager
    private let syncCoordinator: SyncCoordinator?
    @ObservationIgnored private let trackAvailabilityResolver: TrackAvailabilityResolver?
    private let appleMusicCatalogSearch: AppleMusicCatalogSearchClient
    private var searchTask: Task<Void, Never>?
    private var searchProjectionTask: Task<Void, Never>?
    private var exploreTask: Task<Void, Never>?
    private var searchGeneration: UInt64 = 0
    private var exploreGeneration: UInt64 = 0
    private var cancellables = Set<AnyCancellable>()
    @ObservationIgnored private var isStarted = false
    @ObservationIgnored private var subscriptions: [StreamSubscription] = []
    @ObservationIgnored private let searchDebouncer: Debouncer
    @ObservationIgnored private let historyDebouncer: Debouncer
    private var lastHistoryQuery: String?
    private var lastExploreLoadTime: Date?
    private let exploreDebounceInterval: TimeInterval = 2.0
    private let recentSearchesKey = "ensemble_recent_searches"
    private var hasLoadedExploreContent = false
    private var unfilteredTrackResults: [Track] = []
    private var visibleTrackResults: [Track] = []
    private var unfilteredArtistResults: [Artist] = []
    private var unfilteredAlbumResults: [Album] = []
    private var unfilteredPlaylistResults: [Playlist] = []
    private var mergingPreferences: EnsembleMergingPreferences
    private var unfilteredRecentlyPlayedAlbums: [Album] = []
    private var unfilteredRecentlyPlayedArtists: [Artist] = []
    private var unfilteredRecentlyAddedAlbums: [Album] = []
    private var unfilteredRecommendedItems: [HubItem] = []
    private var unfilteredMoods: [Mood] = []

    public convenience init(
        libraryRepository: LibraryRepositoryProtocol,
        playlistRepository: PlaylistRepositoryProtocol,
        hubRepository: HubRepositoryProtocol,
        moodRepository: MoodRepository,
        accountManager: AccountManager,
        visibilityStore: LibraryVisibilityStore? = nil,
        hiddenMediaStore: HiddenMediaStore? = nil,
        settingsManager: SettingsManager? = nil,
        syncCoordinator: SyncCoordinator? = nil,
        libraryChanges: LibraryChanges? = nil,
        trackAvailabilityResolver: TrackAvailabilityResolver? = nil,
        clock: any Clock<Duration>
    ) {
        self.init(
            libraryRepository: libraryRepository,
            playlistRepository: playlistRepository,
            hubRepository: hubRepository,
            moodRepository: moodRepository,
            accountManager: accountManager,
            visibilityStore: visibilityStore,
            hiddenMediaStore: hiddenMediaStore,
            settingsManager: settingsManager,
            syncCoordinator: syncCoordinator,
            appleMusicCatalogSearch: .live,
            libraryChanges: libraryChanges,
            trackAvailabilityResolver: trackAvailabilityResolver,
            clock: clock
        )
    }

    @ObservationIgnored private let libraryChanges: LibraryChanges?

    init(
        libraryRepository: LibraryRepositoryProtocol,
        playlistRepository: PlaylistRepositoryProtocol,
        hubRepository: HubRepositoryProtocol,
        moodRepository: MoodRepository,
        accountManager: AccountManager,
        visibilityStore: LibraryVisibilityStore? = nil,
        hiddenMediaStore: HiddenMediaStore? = nil,
        settingsManager: SettingsManager? = nil,
        syncCoordinator: SyncCoordinator? = nil,
        appleMusicCatalogSearch: AppleMusicCatalogSearchClient,
        libraryChanges: LibraryChanges? = nil,
        trackAvailabilityResolver: TrackAvailabilityResolver? = nil,
        clock: any Clock<Duration>
    ) {
        self.searchDebouncer = Debouncer(delay: .milliseconds(300), clock: clock)
        self.historyDebouncer = Debouncer(delay: .milliseconds(1500), clock: clock)
        self.libraryChanges = libraryChanges
        self.trackAvailabilityResolver = trackAvailabilityResolver
        self.libraryRepository = libraryRepository
        self.playlistRepository = playlistRepository
        self.hubRepository = hubRepository
        self.moodRepository = moodRepository
        self.accountManager = accountManager
        self.visibilityStore = visibilityStore ?? .shared
        self.hiddenMediaStore = hiddenMediaStore ?? .shared
        let settingsManager = settingsManager ?? SettingsManager()
        self.settingsManager = settingsManager
        self.syncCoordinator = syncCoordinator
        self.appleMusicCatalogSearch = appleMusicCatalogSearch
        self.mergingPreferences = settingsManager.mergingPreferences
        
        // Load recent searches
        self.recentSearches = UserDefaults.standard.stringArray(forKey: recentSearchesKey) ?? []
    }

    /// Starts source, visibility, hidden-media, merging, and metadata
    /// observation, and prepares the current query. Safe to call on every
    /// appearance.
    public func start() {
        guard !isStarted else { return }
        isStarted = true
        prepareForSearchQueryChange(searchQuery)
        performSearch(query: searchQuery)

        // Reload search/explore content when any source configuration changes.
        subscriptions.append(accountManager.sourceConfigurations().dropFirst().observe(self) { model, _ in
            model.leaveUnavailableScope()
            model.invalidateExploreLoad(resetCadence: true)
            Task { await model.reloadAfterExternalLibraryChange(forceExploreReload: false) }
        })

        subscriptions.append(visibilityStore.snapshots().dropFirst().observe(self) { model, _ in
            model.leaveUnavailableScope()
            model.applyVisibilityToSearchResults()
            model.applyVisibilityToExploreContent()
        })

        subscriptions.append(hiddenMediaStore.snapshots().dropFirst().observe(self) { model, _ in
            model.applyVisibilityToSearchResults()
            model.applyVisibilityToExploreContent()
        })

        subscriptions.append(settingsManager.snapshots().map(\.mergingPreferences).removeDuplicates().observe(self) { model, preferences in
            model.applyMergingPreferences(preferences)
        })
        if let trackAvailabilityResolver {
            subscriptions.append(
                trackAvailabilityResolver.availabilityGenerations().dropFirst().observe(self) { model, _ in
                    guard model.mergingPreferences.isEnabled, model.mergingPreferences.mergeTracks else { return }
                    model.applyVisibilityToSearchResults()
                })
        }

        observeMetadataChanges()
        subscriptions += ViewModelChangeObserver.observeLibraryDataCleared(from: libraryChanges, for: self) { model in
            model.invalidateExploreLoad(resetCadence: true)
            try? await model.moodRepository.deleteAllMoods()
            await model.reloadAfterExternalLibraryChange(forceExploreReload: false)
        }
        if let syncCoordinator {
            subscriptions.append(ViewModelChangeObserver.observeSourceCleanupCompleted(from: syncCoordinator, for: self) { model in
                await model.reloadAfterExternalLibraryChange(forceExploreReload: true)
            })
        }
    }

    private func leaveUnavailableScope() {
        if scope == .appleMusic, !isAppleMusicScopeAvailable {
            scope = .library
        }
    }

    // MARK: - Search

    private func prepareForSearchQueryChange(_ query: String) {
        searchProjectionTask?.cancel()
        searchTask?.cancel()
        searchTask = nil
        searchGeneration &+= 1

        let trimmed = trimmedSearchQuery(query)

        guard !trimmed.isEmpty else {
            isSearching = false
            searchError = nil
            clearSearchResults()
            return
        }

        isSearching = true
        searchError = nil
        UserJourneyLogger.log(
            context: "search",
            event: "inputChanged",
            details: ["queryLength": "\(trimmed.count)"]
        )
    }
    
    private func performSearch(query: String, scope requestedScope: SearchScope? = nil) {
        searchTask?.cancel()

        let trimmed = trimmedSearchQuery(query)

        guard !trimmed.isEmpty else {
            isSearching = false
            searchError = nil
            clearSearchResults()
            return
        }

        isSearching = true
        searchError = nil
        let startedAt = Date()
        searchGeneration &+= 1
        let generation = searchGeneration
        let requestedScope = requestedScope ?? scope
        UserJourneyLogger.log(
            context: "search",
            event: "started",
            details: ["queryLength": "\(trimmed.count)"]
        )

        searchTask = Task { [trimmed, startedAt, requestedScope, generation] in
            await search(
                query: trimmed,
                scope: requestedScope,
                startedAt: startedAt,
                generation: generation
            )
        }
    }

    public func search(query: String) async {
        await search(
            query: query,
            scope: scope,
            startedAt: Date(),
            generation: nil
        )
    }

    public func retrySearch() {
        performSearch(query: searchQuery)
    }

    private func search(
        query: String,
        scope requestedScope: SearchScope,
        startedAt: Date,
        generation: UInt64?
    ) async {
        let query = trimmedSearchQuery(query)
        guard !query.isEmpty else {
            isSearching = false
            clearSearchResults()
            return
        }

        isSearching = true
        searchError = nil

        do {
            if requestedScope == .appleMusic {
                let results = try await appleMusicCatalogSearch.search(query)
                guard isCurrentSearch(query, scope: requestedScope, generation: generation) else {
                    UserJourneyLogger.log(
                        context: "search",
                        event: "discardedStale",
                        details: [
                            "queryLength": "\(query.count)",
                            "scope": requestedScope.rawValue
                        ]
                    )
                    return
                }
                unfilteredTrackResults = results.tracks
                unfilteredArtistResults = results.artists
                unfilteredAlbumResults = results.albums
                unfilteredPlaylistResults = results.playlists
                applyVisibilityToSearchResults()
                await searchProjectionTask?.value
                guard isCurrentSearch(query, scope: requestedScope, generation: generation) else { return }
                isSearching = false
                let elapsedMs = Int(Date().timeIntervalSince(startedAt) * 1_000)
                UserJourneyLogger.log(
                    context: "search",
                    event: "finished",
                    details: [
                        "queryLength": "\(query.count)",
                        "scope": requestedScope.rawValue,
                        "elapsedMs": "\(elapsedMs)",
                        "tracks": "\(results.tracks.count)",
                        "artists": "\(results.artists.count)",
                        "albums": "\(results.albums.count)",
                        "playlists": "\(results.playlists.count)"
                    ]
                )
                return
            }

            async let localTracks = libraryRepository.searchTracks(query: query) { $0.map { Track(from: $0) } }
            async let localArtists = libraryRepository.searchArtists(query: query) { $0.map { Artist(from: $0) } }
            async let localAlbums = libraryRepository.searchAlbums(query: query) { $0.map { Album(from: $0) } }
            async let localPlaylists = playlistRepository.searchPlaylists(query: query) { $0.map { Playlist(from: $0) } }
            
            let (tracks, artists, albums, playlists) = try await (localTracks, localArtists, localAlbums, localPlaylists)

            guard isCurrentSearch(query, scope: requestedScope, generation: generation) else {
                UserJourneyLogger.log(
                    context: "search",
                    event: "discardedStale",
                    details: ["queryLength": "\(query.count)"]
                )
                return
            }
            
            unfilteredTrackResults = tracks
            unfilteredArtistResults = artists
            unfilteredAlbumResults = albums
            unfilteredPlaylistResults = playlists
            applyVisibilityToSearchResults()
            await searchProjectionTask?.value
            guard isCurrentSearch(query, scope: requestedScope, generation: generation) else { return }

            let elapsedMs = Int(Date().timeIntervalSince(startedAt) * 1_000)
            UserJourneyLogger.log(
                context: "search",
                event: "finished",
                details: [
                    "queryLength": "\(query.count)",
                    "elapsedMs": "\(elapsedMs)",
                    "tracks": "\(tracks.count)",
                    "artists": "\(artists.count)",
                    "albums": "\(albums.count)",
                    "playlists": "\(playlists.count)"
                ]
            )
        } catch {
            if !Task.isCancelled,
               isCurrentSearch(query, scope: requestedScope, generation: generation) {
                self.searchError = error.localizedDescription
                UserJourneyLogger.log(
                    context: "search",
                    event: "failed",
                    details: [
                        "queryLength": "\(query.count)",
                        "scope": requestedScope.rawValue,
                        "elapsedMs": "\(Int(Date().timeIntervalSince(startedAt) * 1_000))",
                        "error": String(describing: type(of: error))
                    ]
                )
            }
        }

        if isCurrentSearch(query, scope: requestedScope, generation: generation) {
            isSearching = false
        }
    }

    private func clearSearchResults() {
        searchProjectionTask?.cancel()
        searchProjectionTask = nil
        visibleTrackResults = []
        unfilteredTrackResults = []
        unfilteredArtistResults = []
        unfilteredAlbumResults = []
        unfilteredPlaylistResults = []
        trackResults = []
        artistResults = []
        displayArtistResults = []
        albumResults = []
        displayAlbumResults = []
        playlistResults = []
        displayPlaylistResults = []
        orderedSections = []
    }

    private func trimmedSearchQuery(_ query: String) -> String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func isCurrentSearch(
        _ query: String,
        scope requestedScope: SearchScope,
        generation: UInt64?
    ) -> Bool {
        guard !Task.isCancelled else { return false }
        guard let generation else { return true }
        return Self.isCurrentSearchRequest(
            query: query,
            scope: requestedScope,
            generation: generation,
            currentQuery: trimmedSearchQuery(searchQuery),
            currentScope: scope,
            currentGeneration: searchGeneration
        )
    }

    internal nonisolated static func isCurrentSearchRequest(
        query: String,
        scope: SearchScope,
        generation: UInt64,
        currentQuery: String,
        currentScope: SearchScope,
        currentGeneration: UInt64
    ) -> Bool {
        query == currentQuery && scope == currentScope && generation == currentGeneration
    }

    public func commitCurrentSearch() {
        commitSearchToHistory(query: searchQuery)
    }

    private func observeMetadataChanges() {
        subscriptions += ViewModelChangeObserver.observeDownloadAndMetadataChanges(from: libraryChanges, for: self) {
            model in
            await model.reloadAfterExternalLibraryChange(forceExploreReload: false)
        }
    }

    private func reloadAfterExternalLibraryChange(forceExploreReload: Bool) async {
        searchTask?.cancel()
        searchTask = nil
        searchGeneration &+= 1
        if forceExploreReload {
            invalidateExploreLoad(resetCadence: true)
        }
        applyVisibilityToSearchResults()
        applyVisibilityToExploreContent()

        let query = trimmedSearchQuery(searchQuery)
        if !query.isEmpty {
            performSearch(query: query)
        } else if hasLoadedExploreContent {
            await loadExploreContent()
        }
    }

    /// Runs the search 300 ms after typing pauses, and records the query in
    /// recent searches after 1.5 s, once per distinct query.
    private func scheduleQueryDebounces() {
        let query = searchQuery
        searchDebouncer.schedule { [weak self] in
            self?.performSearch(query: query)
        }
        historyDebouncer.schedule { [weak self] in
            guard let self, self.lastHistoryQuery != query else { return }
            self.lastHistoryQuery = query
            self.commitSearchToHistory(query: query)
        }
    }

    private func commitSearchToHistory(query: String) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        
        // Only save if there were actual results in the last search
        guard !trackResults.isEmpty || !artistResults.isEmpty || !albumResults.isEmpty || !displayPlaylistResults.isEmpty else {
            return
        }
        
        addToRecentSearches(trimmed)
    }
    
    private func addToRecentSearches(_ query: String) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        
        var current = recentSearches
        
        // Combine similar searches: if existing search is a prefix or contains the new search, 
        // or if new search is a prefix of an existing one, consolidate.
        // User specifically asked: "if I search for tricia, and then tricia brock, just save tricia"
        if let existingIndex = current.firstIndex(where: { existing in
            let e = existing.lowercased()
            let q = trimmed.lowercased()
            return e.contains(q) || q.contains(e)
        }) {
            // Found a similar search.
            // Keep the longer (more specific) one.
            let existing = current[existingIndex]
            if trimmed.count > existing.count {
                // New search is longer/more specific, replace existing
                current.remove(at: existingIndex)
                current.insert(trimmed, at: 0)
            } else {
                // Existing one is longer or equal, keep it but move to top
                let item = current.remove(at: existingIndex)
                current.insert(item, at: 0)
            }
        } else {
            // Brand new search
            current.insert(trimmed, at: 0)
        }
        
        // Keep top 5 and remove duplicates just in case
        var unique: [String] = []
        for item in current {
            if !unique.contains(where: { $0.lowercased() == item.lowercased() }) {
                unique.append(item)
            }
            if unique.count >= 5 { break }
        }
        
        recentSearches = unique
        
        // Persist
        UserDefaults.standard.set(recentSearches, forKey: recentSearchesKey)
    }
    
    public func removeRecentSearch(_ query: String) {
        recentSearches.removeAll { $0 == query }
        UserDefaults.standard.set(recentSearches, forKey: recentSearchesKey)
    }
    
    public func clearRecentSearches() {
        recentSearches = []
        UserDefaults.standard.removeObject(forKey: recentSearchesKey)
    }
    
    /// Keeps search result categories in a stable, predictable order.
    private func determineSearchSectionOrder() {
        let sectionCounts: [SearchSection: Int] = [
            .artists: displayArtistResults.count,
            .albums: displayAlbumResults.count,
            .playlists: displayPlaylistResults.count,
            .songs: trackResults.count
        ]
        orderedSections = SearchSection.allCases
            .filter { sectionCounts[$0, default: 0] > 0 }
            .sorted { $0.sortPriority < $1.sortPriority }
    }

    private func applyVisibilityToSearchResults() {
        let sourceConfiguration = accountManager.sourceConfigurationSnapshot
        let hiddenSourceCompositeKeys = visibilityStore.effectiveHiddenSourceCompositeKeys(
            enabledSourceCompositeKeys: sourceConfiguration.enabledSourceKeys
        )
        let cachedSourceFilter = scope == .appleMusic
            ? sourceConfiguration
            : sourceConfigurationForCachedFiltering(sourceConfiguration)
        let hiddenMedia = scope == .library ? hiddenMediaStore.snapshot : .empty
        searchProjectionTask?.cancel()
        let tracks = unfilteredTrackResults
        let artists = unfilteredArtistResults
        let albums = unfilteredAlbumResults
        let playlists = unfilteredPlaylistResults
        let preferences = mergingPreferences
        let playability = trackAvailabilityResolver?.makePlayabilitySnapshot()
        let scope = scope
        let work = Task.detached(priority: .userInitiated) {
            let visibleTracks = LibraryVisibilityFiltering.visibleItems(
                tracks, hiddenSourceCompositeKeys: hiddenSourceCompositeKeys,
                sourceConfiguration: cachedSourceFilter, hiddenMedia: hiddenMedia
            )
            let visibleArtists = LibraryVisibilityFiltering.visibleItems(
                artists, hiddenSourceCompositeKeys: hiddenSourceCompositeKeys,
                sourceConfiguration: cachedSourceFilter, hiddenMedia: hiddenMedia
            )
            let visibleAlbums = LibraryVisibilityFiltering.visibleItems(
                albums, hiddenSourceCompositeKeys: hiddenSourceCompositeKeys,
                sourceConfiguration: cachedSourceFilter, hiddenMedia: hiddenMedia
            )
            let visiblePlaylists = LibraryVisibilityFiltering.visibleItems(
                playlists, hiddenSourceCompositeKeys: hiddenSourceCompositeKeys,
                sourceConfiguration: cachedSourceFilter, hiddenMedia: hiddenMedia
            )
            return (
                visibleTracks: visibleTracks,
                tracks: MergingProjection.tracks(
                    visibleTracks,
                    preferences: preferences,
                    canPlay: playability.map { snapshot in { snapshot.canPlay($0) } }
                ),
                artists: visibleArtists,
                displayArtists: DisplayArtist.group(visibleArtists, preferences: preferences),
                albums: visibleAlbums,
                displayAlbums: MergingProjection.albums(visibleAlbums, preferences: preferences),
                playlists: visiblePlaylists,
                displayPlaylists: Self.displayPlaylists(visiblePlaylists, scope: scope, preferences: preferences)
            )
        }
        searchProjectionTask = Task { [weak self] in
            let result = await withTaskCancellationHandler {
                await work.value
            } onCancel: {
                work.cancel()
            }
            guard !Task.isCancelled, let self else { return }
            self.visibleTrackResults = result.visibleTracks
            self.trackResults = result.tracks
            self.artistResults = result.artists
            self.displayArtistResults = result.displayArtists
            self.albumResults = result.albums
            self.displayAlbumResults = result.displayAlbums
            self.playlistResults = result.playlists
            if self.displayPlaylistResults != result.displayPlaylists {
                self.displayPlaylistResults = result.displayPlaylists
            }
            self.determineSearchSectionOrder()
        }
    }

    public func mutationCandidates(for track: Track) -> [Track] {
        MergingProjection.mutationCandidates(
            for: track,
            in: visibleTrackResults,
            preferences: mergingPreferences
        )
    }

    private func applyMergingPreferences(_ nextValue: EnsembleMergingPreferences) {
        guard nextValue != mergingPreferences else { return }
        mergingPreferences = nextValue
        applyVisibilityToSearchResults()
        applyVisibilityToExploreContent()
    }

    internal nonisolated static func displayPlaylists(
        _ playlists: [Playlist],
        scope: SearchScope,
        preferences: EnsembleMergingPreferences
    ) -> [DisplayPlaylist] {
        DisplayPlaylist.group(
            playlists,
            merge: scope == .library && preferences.isEnabled && preferences.mergePlaylists,
            preferences: preferences
        )
    }

    private func applyVisibilityToExploreContent() {
        let currentSourceConfiguration = accountManager.sourceConfigurationSnapshot
        let hiddenSourceCompositeKeys = visibilityStore.effectiveHiddenSourceCompositeKeys(
            enabledSourceCompositeKeys: currentSourceConfiguration.enabledSourceKeys
        )
        let sourceConfiguration = sourceConfigurationForCachedFiltering(currentSourceConfiguration)
        recentlyPlayedAlbums = LibraryVisibilityFiltering.visibleItems(
            unfilteredRecentlyPlayedAlbums,
            hiddenSourceCompositeKeys: hiddenSourceCompositeKeys,
            sourceConfiguration: sourceConfiguration,
            hiddenMedia: hiddenMediaStore.snapshot
        )
        recentlyPlayedDisplayAlbums = Array(
            MergingProjection.albums(recentlyPlayedAlbums, preferences: mergingPreferences).prefix(6)
        )
        recentlyPlayedArtists = Array(LibraryVisibilityFiltering.visibleItems(
            unfilteredRecentlyPlayedArtists,
            hiddenSourceCompositeKeys: hiddenSourceCompositeKeys,
            sourceConfiguration: sourceConfiguration,
            hiddenMedia: hiddenMediaStore.snapshot
        ).prefix(6))
        recentlyAddedAlbums = LibraryVisibilityFiltering.visibleItems(
            unfilteredRecentlyAddedAlbums,
            hiddenSourceCompositeKeys: hiddenSourceCompositeKeys,
            sourceConfiguration: sourceConfiguration,
            hiddenMedia: hiddenMediaStore.snapshot
        )
        recentlyAddedDisplayAlbums = Array(
            MergingProjection.albums(recentlyAddedAlbums, preferences: mergingPreferences).prefix(6)
        )
        recommendedItems = Array(Self.filterHubItemsForVisibility(
            unfilteredRecommendedItems,
            hiddenSourceCompositeKeys: hiddenSourceCompositeKeys,
            sourceConfiguration: sourceConfiguration,
            hiddenMedia: hiddenMediaStore.snapshot
        ).prefix(6))
        allMoods = Self.filterMoodsForVisibility(
            unfilteredMoods,
            hiddenSourceCompositeKeys: hiddenSourceCompositeKeys,
            sourceConfiguration: sourceConfiguration
        )
    }

    private func sourceConfigurationForCachedFiltering(
        _ configuration: SourceConfigurationSnapshot
    ) -> SourceConfigurationSnapshot? {
        configuration.hasAnySources || !configuration.isAuthoritative ? configuration : nil
    }

    internal static func filterHubItemsForVisibility(
        _ items: [HubItem],
        hiddenSourceCompositeKeys: Set<String>,
        sourceConfiguration: SourceConfigurationSnapshot? = nil,
        hiddenMedia: HiddenMediaSnapshot = .empty
    ) -> [HubItem] {
        items.filter { item in
            MediaSourceIdentity.parse(item.sourceCompositeKey) != nil &&
                (sourceConfiguration?.shouldPreserveSourceKey(item.sourceCompositeKey) ?? true) &&
                !LibraryVisibilityFiltering.isHiddenSourceKey(
                    item.sourceCompositeKey,
                    hiddenSourceCompositeKeys: hiddenSourceCompositeKeys,
                    sourceConfiguration: sourceConfiguration
                ) &&
                item.album.map { !hiddenMedia.isHidden($0) } ?? true &&
                item.track.map { !hiddenMedia.isHidden($0) } ?? true &&
                item.artist.map { !hiddenMedia.isHidden($0) } ?? true &&
                item.playlist.map { !hiddenMedia.isHidden($0) } ?? true
        }
    }

    internal static func filterMoodsForVisibility(
        _ moods: [Mood],
        hiddenSourceCompositeKeys: Set<String>,
        sourceConfiguration: SourceConfigurationSnapshot? = nil
    ) -> [Mood] {
        moods.compactMap { mood in
            let references = moodSourceReferences(from: mood.sourceCompositeKey)
            guard !references.isEmpty else { return nil }
            let visibleReferences = references.filter { reference in
                MediaSourceIdentity.parse(reference.sourceCompositeKey) != nil &&
                    (sourceConfiguration?.shouldPreserveSourceKey(reference.sourceCompositeKey) ?? true) &&
                    !hiddenSourceCompositeKeys.contains(reference.sourceCompositeKey)
            }
            guard !visibleReferences.isEmpty else { return nil }
            guard visibleReferences.count != references.count else { return mood }
            return Mood(
                id: mood.id,
                key: mood.key,
                title: mood.title,
                sourceCompositeKey: visibleReferences.map {
                    Mood.sourceReference(
                        sourceCompositeKey: $0.sourceCompositeKey,
                        moodKey: $0.moodKey
                    )
                }.joined(separator: "|")
            )
        }
    }

    public func requestFocus() {
        focusRequested.send()
    }
    
    // MARK: - Explore Content
    
    /// Load explore content only if data is empty (avoids reloading on each navigation)
    public func loadExploreContentIfNeeded() async {
        // Don't reload if we already have data
        guard recentlyPlayedAlbums.isEmpty &&
              recentlyPlayedArtists.isEmpty &&
              recentlyAddedAlbums.isEmpty &&
              recommendedItems.isEmpty &&
              allMoods.isEmpty else {
            return
        }
        
        await loadExploreContent()
    }
    
    /// Load explore content with offline-first approach: load cached data, then fetch fresh
    public func loadExploreContent() async {
        hasLoadedExploreContent = true

        // Check if we should debounce
        if let lastLoad = lastExploreLoadTime,
           Date().timeIntervalSince(lastLoad) < exploreDebounceInterval {
            return
        }
        
        // Cancel any existing load task
        exploreTask?.cancel()
        exploreGeneration &+= 1
        let generation = exploreGeneration
        
        // Record load time for debouncing
        lastExploreLoadTime = Date()

        exploreTask = Task { [weak self, generation] in
            guard let self else { return }
            await self.loadExploreContentInternal(generation: generation)
        }

        await exploreTask?.value
    }

    private func invalidateExploreLoad(resetCadence: Bool) {
        exploreTask?.cancel()
        exploreTask = nil
        exploreGeneration &+= 1
        if resetCadence {
            lastExploreLoadTime = nil
        }
    }

    private func loadExploreContentInternal(generation: UInt64) async {
        isLoadingExplore = false  // Show cached data immediately, don't block on loading state
        exploreError = nil

        // Load cached hubs first for fast offline-first rendering.
        do {
            let cachedHubs = try await hubRepository.fetchHubs()
            guard isCurrentExploreLoad(generation) else { return }
            let results = Self.extractContentFromHubs(cachedHubs)
            unfilteredRecentlyPlayedAlbums = results.albums
            unfilteredRecentlyPlayedArtists = results.artists
            unfilteredRecentlyAddedAlbums = results.addedAlbums
            unfilteredRecommendedItems = results.recommendedItems
            applyVisibilityToExploreContent()
        } catch {
            EnsembleLogger.debug("ℹ️ No cached explore content available")
        }

        // Load cached moods immediately while fresh network fetch runs.
        if let cachedMoods = try? await moodRepository.fetchMoods() {
            guard isCurrentExploreLoad(generation) else { return }
            unfilteredMoods = Self.mergeMoodsForDisplay(cachedMoods)
            applyVisibilityToExploreContent()
        }

        guard isCurrentExploreLoad(generation) else { return }

        let fetchTasks = buildExploreFetchTasks()
        guard !fetchTasks.isEmpty else { return }

        // Cache source-local keys; merge titles only after preserving failed sources.
        var refreshedMoods: [Mood] = []
        var refreshedSources = Set<String>()
        for task in fetchTasks {
            guard isCurrentExploreLoad(generation) else { return }
            do {
                let plexMoods = try await task.client.getMoods(sectionKey: task.sectionKey)
                for plexMood in plexMoods {
                    let titleKey = Self.normalizedMoodTitleKey(plexMood.title)
                    refreshedMoods.append(Mood(
                        id: "mood:\(titleKey)", key: plexMood.key, title: plexMood.title,
                        sourceCompositeKey: Mood.sourceReference(sourceCompositeKey: task.sourceKey, moodKey: plexMood.key)
                    ))
                }
                refreshedSources.insert(task.sourceKey)
            } catch {
                EnsembleLogger.debug("⚠️ Failed to fetch moods: \(error)")
            }
        }

        guard isCurrentExploreLoad(generation), !refreshedSources.isEmpty else { return }
        do {
            try await moodRepository.saveMoods(refreshedMoods, replacingSources: refreshedSources)
            let cachedMoods = try await moodRepository.fetchMoods()
            guard isCurrentExploreLoad(generation) else { return }
            unfilteredMoods = Self.mergeMoodsForDisplay(cachedMoods)
            applyVisibilityToExploreContent()
        } catch is CancellationError {
            return
        } catch {
            EnsembleLogger.debug("⚠️ Failed to cache moods: \(error)")
        }
    }

    private func isCurrentExploreLoad(_ generation: UInt64) -> Bool {
        !Task.isCancelled && generation == exploreGeneration
    }

    internal nonisolated static func normalizedMoodTitleKey(_ title: String) -> String {
        Mood.normalizedTitleKey(title)
    }

    internal nonisolated static func mergedMoodSourceCompositeKey(from sourceMoodKeys: [String: String]) -> String? {
        let references = sourceMoodKeys
            .sorted { $0.key < $1.key }
            .map { Mood.sourceReference(sourceCompositeKey: $0.key, moodKey: $0.value) }
        guard !references.isEmpty else { return nil }
        return references.joined(separator: "|")
    }

    internal nonisolated static func moodSourceCompositeKeys(from sourceCompositeKey: String?) -> Set<String> {
        Mood.sourceCompositeKeys(from: sourceCompositeKey)
    }

    internal nonisolated static func moodSourceReferences(from sourceCompositeKey: String?) -> [Mood.SourceReference] {
        Mood.sourceReferences(from: sourceCompositeKey)
    }

    internal nonisolated static func mergeMoodsForDisplay(_ moods: [Mood]) -> [Mood] {
        var moodsByTitle: [String: Mood] = [:]
        var moodSourceReferencesByTitle: [String: [String: String?]] = [:]

        for mood in moods {
            let titleKey = normalizedMoodTitleKey(mood.title)
            guard !titleKey.isEmpty else { continue }

            let sourceReferences = moodSourceReferences(from: mood.sourceCompositeKey)
            if sourceReferences.isEmpty {
                moodSourceReferencesByTitle[titleKey, default: [:]][""] = nil
            } else {
                for reference in sourceReferences {
                    moodSourceReferencesByTitle[titleKey, default: [:]][reference.sourceCompositeKey] = reference.moodKey
                }
            }

            if moodsByTitle[titleKey] == nil {
                moodsByTitle[titleKey] = Mood(
                    id: "mood:\(titleKey)",
                    key: mood.key,
                    title: mood.title,
                    sourceCompositeKey: mood.sourceCompositeKey
                )
            }
        }

        return moodsByTitle.map { titleKey, mood in
            let sourceReferences = moodSourceReferencesByTitle[titleKey] ?? [:]
            let mergedReferences = sourceReferences
                .filter { !$0.key.isEmpty }
                .sorted { $0.key < $1.key }
                .map { Mood.sourceReference(sourceCompositeKey: $0.key, moodKey: $0.value) }
            return Mood(
                id: mood.id,
                key: mood.key,
                title: mood.title,
                sourceCompositeKey: mergedReferences.isEmpty ? nil : mergedReferences.joined(separator: "|")
            )
        }
        .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
    }

    private func buildExploreFetchTasks() -> [(sourceKey: String, client: PlexAPIClient, sectionKey: String)] {
        var tasks: [(sourceKey: String, client: PlexAPIClient, sectionKey: String)] = []

        for account in accountManager.plexAccounts {
            for server in account.servers {
                guard let client = accountManager.makeAPIClient(accountId: account.id, serverId: server.id) else {
                    continue
                }

                for library in server.libraries where library.isEnabled {
                    let sourceKey = "plex:\(account.id):\(server.id):\(library.key)"
                    tasks.append((sourceKey, client, library.key))
                }
            }
        }

        return tasks
    }
    
    /// Extract albums, artists, and items from Hub array
    nonisolated static func extractContentFromHubs(_ hubs: [Hub]) -> (albums: [Album], artists: [Artist], addedAlbums: [Album], recommendedItems: [HubItem]) {
        var recentAlbums: [Album] = []
        var recentArtists: [Artist] = []
        var addedAlbums: [Album] = []
        var recommendedItems: [HubItem] = []
        
        for hub in hubs {
            let title = hub.title.lowercased()
            
            if hub.semanticKind == .recentlyPlayed {
                for item in hub.items {
                    if let album = item.album {
                        recentAlbums.append(album)
                    }
                    if let artist = item.artist {
                        recentArtists.append(artist)
                    }
                }
            } else if hub.semanticKind == .recentlyAdded {
                for item in hub.items {
                    if let album = item.album {
                        addedAlbums.append(album)
                    }
                }
            } else if title.contains("recommend") || title.contains("for you") || title.contains("similar") {
                for item in hub.items {
                    recommendedItems.append(item)
                }
            }
        }
        
        return (recentAlbums, recentArtists, addedAlbums, recommendedItems)
    }
}
