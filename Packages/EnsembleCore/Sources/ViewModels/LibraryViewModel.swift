import AsyncAlgorithms
import Combine
import EnsembleDomain
import EnsemblePersistence
import EnsembleSupport
import Foundation
import Observation

protocol LibraryRepositoryBackingStoreProviding: Sendable {
    var backingCoreDataStack: CoreDataStack { get }
}

extension LibraryRepository: LibraryRepositoryBackingStoreProviding {}

@MainActor
@Observable
public final class LibraryViewModel {
    private struct TrackComputation: Equatable, Sendable {
        let rawCount: Int
        let tracks: [Track]
        let sections: [TrackSection]
        let availableGenres: [String]
    }

    private struct ArtistComputation: Equatable, Sendable {
        let rawCount: Int
        let artists: [Artist]
        let displayArtists: [DisplayArtist]
        let sections: [ArtistSection]
    }

    private struct AlbumComputation: Equatable, Sendable {
        let rawCount: Int
        let albums: [DisplayAlbum]
        let sections: [AlbumSection]
    }

    private struct GenreComputation: Equatable, Sendable {
        let rawCount: Int
        let genres: [DisplayGenre]
    }

    private struct DownloadedBrowseMembership: Equatable, Sendable {
        var artistIDs: Set<String> = []
        var albumIDs: Set<String> = []
    }

    private typealias LibraryContents = (artists: [Artist], albums: [Album], tracks: [Track], genres: [Genre])

    private struct InitialBrowseConfiguration: Equatable, Sendable {
        let trackSort: TrackSortOption
        let artistSort: ArtistSortOption
        let albumSort: AlbumSortOption
        let trackFilter: FilterOptions
        let artistFilter: FilterOptions
        let albumFilter: FilterOptions
        let genreFilter: FilterOptions
        let preferences: EnsembleMergingPreferences
        let sourceConfiguration: SourceConfigurationSnapshot?
        let hiddenSourceKeys: Set<String>
        let hiddenMedia: HiddenMediaSnapshot
        let availabilityGeneration: UInt64
    }

    private var hasPreparedInitialBrowse = false

    /// Reuses committed library values for detail resolution, independent of browse filters.
    public var cachedArtistsForDetailResolution: [Artist]? {
        hasPreparedInitialBrowse ? allArtists : nil
    }

    public private(set) var artists: [Artist] = []
    public private(set) var albums: [Album] = []
    public private(set) var tracks: [Track] = []
    private var trackMutationIndex: MergingProjection.TrackMutationIndex?
    public private(set) var genres: [Genre] = []
    public private(set) var isLoading = false
    public private(set) var error: String?
    public private(set) var isSyncing = false
    public private(set) var hasAnySources = false
    public private(set) var hasEnabledLibraries = false
    public private(set) var isRestoringCloudSources = false
    
    // Sort preferences
    public var trackSortOption: TrackSortOption = .title {
        didSet { tracksFilterOptions.sortBy = trackSortOption.rawValue }
    }
    public var artistSortOption: ArtistSortOption = .name {
        didSet { artistsFilterOptions.sortBy = artistSortOption.rawValue }
    }
    public var albumSortOption: AlbumSortOption = .title {
        didSet { albumsFilterOptions.sortBy = albumSortOption.rawValue }
    }
    public var genreSortOption: GenreSortOption = .title {
        didSet { genresFilterOptions.sortBy = genreSortOption.rawValue }
    }
    public var genreDetailAlbumSortOption: AlbumSortOption = .title {
        didSet { genreDetailAlbumFilterOptions.sortBy = genreDetailAlbumSortOption.rawValue }
    }

    // Filter options
    public var tracksFilterOptions: FilterOptions {
        didSet {
            FilterPersistence.save(tracksFilterOptions, for: "Songs")
            scheduleTracks()
        }
    }
    public var artistsFilterOptions: FilterOptions {
        didSet {
            FilterPersistence.save(artistsFilterOptions, for: "Artists")
            scheduleArtists()
            scheduleDownloadedMembership()
        }
    }
    public var albumsFilterOptions: FilterOptions {
        didSet {
            FilterPersistence.save(albumsFilterOptions, for: "Albums")
            scheduleAlbums()
            scheduleAlbumAvailableGenres()
            scheduleDownloadedMembership()
        }
    }
    public var genresFilterOptions: FilterOptions {
        didSet {
            FilterPersistence.save(genresFilterOptions, for: "Genres")
            scheduleGenres()
        }
    }
    public var genreDetailAlbumFilterOptions: FilterOptions {
        didSet { FilterPersistence.save(genreDetailAlbumFilterOptions, for: "GenreDetailAlbums") }
    }

    // Each browse screen observes only its committed snapshot.
    public let trackBrowse = BrowseSnapshotCache(TrackBrowseSnapshot.empty)
    public let artistBrowse = BrowseSnapshotCache(ArtistBrowseSnapshot.empty)
    public let albumBrowse = BrowseSnapshotCache(AlbumBrowseSnapshot.empty)
    public let genreBrowse = BrowseSnapshotCache(GenreBrowseSnapshot.empty)

    public func hasPlaybackTracks(for albums: [DisplayAlbum]) -> Bool {
        let albumIDs = Set(albums.flatMap { $0.albums.map(\.sourceScopedID) })
        return tracks.contains { track in
            guard let albumID = track.albumRatingKey else { return false }
            return albumIDs.contains(sourceScopedIdentity(ratingKey: albumID, sourceCompositeKey: track.sourceCompositeKey))
        }
    }

    /// Resolve the displayed album order only when playback is requested.
    public func playbackTracks(for albums: [DisplayAlbum]) async -> [Track] {
        let tracks = tracks
        let preferences = settingsManager.mergingPreferences
        let playability = trackAvailabilityResolver?.makePlayabilitySnapshot()
        let work = Task.detached(priority: .userInitiated) {
            Self.albumPlaybackTracks(albums, tracks: tracks, preferences: preferences, playability: playability)
        }
        let result = await withTaskCancellationHandler {
            await work.value
        } onCancel: {
            work.cancel()
        }
        guard !Task.isCancelled,
              tracks == self.tracks,
              preferences == settingsManager.mergingPreferences else { return [] }
        return result
    }

    nonisolated static func albumPlaybackTracks(
        _ albums: [DisplayAlbum],
        tracks: [Track],
        preferences: EnsembleMergingPreferences,
        playability: TrackAvailabilityResolver.PlayabilitySnapshot? = nil
    ) -> [Track] {
        let albumIDs = Set(albums.flatMap { $0.albums.map(\.sourceScopedID) })
        var tracksByAlbum: [String: [Track]] = [:]
        for track in tracks {
            guard let albumID = track.albumRatingKey else { continue }
            let key = sourceScopedIdentity(ratingKey: albumID, sourceCompositeKey: track.sourceCompositeKey)
            guard albumIDs.contains(key) else { continue }
            tracksByAlbum[key, default: []].append(track)
        }
        for key in tracksByAlbum.keys {
            tracksByAlbum[key]?.sort {
                if $0.discNumber != $1.discNumber { return $0.discNumber < $1.discNumber }
                if $0.trackNumber != $1.trackNumber { return $0.trackNumber < $1.trackNumber }
                return $0.title.localizedStandardCompare($1.title) == .orderedAscending
            }
        }
        let canPlay: ((Track) -> Bool)? = playability.map { snapshot in { snapshot.canPlay($0) } }
        return albums.flatMap { album in
            guard !Task.isCancelled else { return [Track]() }
            return MergingProjection.albumTracks(
                album.albums.flatMap { tracksByAlbum[$0.sourceScopedID] ?? [] },
                preferences: preferences,
                canPlay: canPlay
            )
        }
    }

    public func mutationCandidates(for track: Track) -> [Track] {
        if let trackMutationIndex,
           trackMutationIndex.matches(tracks: tracks, preferences: settingsManager.mergingPreferences) {
            return trackMutationIndex.candidates(for: track)
        }
        return MergingProjection.mutationCandidates(
            for: track,
            in: tracks,
            preferences: settingsManager.mergingPreferences
        )
    }

    private let libraryRepository: LibraryRepositoryProtocol
    private let syncCoordinator: SyncCoordinator
    private let toastCenter: ToastCenter
    private let accountManager: AccountManager
    private let settingsManager: SettingsManager
    private let visibilityStore: LibraryVisibilityStore
    private let hiddenMediaStore: HiddenMediaStore
    private let appReadinessCoordinator: AppReadinessCoordinator?
    @ObservationIgnored private let trackAvailabilityResolver: TrackAvailabilityResolver?
    private var cancellables = Set<AnyCancellable>()
    @ObservationIgnored private var subscriptions: [StreamSubscription] = []
    private var isStarted = false
    // Scheduled browse computations, each debounced, computed off the main
    // actor, and committed only when the result changed.
    private var trackComputationTask: Task<Void, Never>?
    private var trackMutationIndexTask: Task<Void, Never>?
    private var membershipTask: Task<Void, Never>?
    private var artistComputationTask: Task<Void, Never>?
    private var albumComputationTask: Task<Void, Never>?
    private var genreComputationTask: Task<Void, Never>?
    private var albumGenresTask: Task<Void, Never>?
    private var artistGenresTask: Task<Void, Never>?
    private var lastTrackComputation: TrackComputation?
    private var lastArtistComputation: ArtistComputation?
    private var lastAlbumComputation: AlbumComputation?
    private var lastGenreComputation: GenreComputation?
    private var lastAlbumAvailableGenres: [String]?
    private var lastArtistGenres: [String]?
    private var downloadedMembership = DownloadedBrowseMembership()
    private var lastSourcesWithAlbums = Set<String>()
    private var allArtists: [Artist] = []
    private var allAlbums: [Album] = []
    private var allTracks: [Track] = []
    private var allGenres: [Genre] = []
    private var loadGeneration: UInt64 = 0
    private var libraryLoadTask: Task<Void, Never>?
    private var libraryLoadRequestedAgain = false
    private var lastMappedChange: SyncContentChange?

    @ObservationIgnored private let libraryChanges: LibraryChanges?

    public init(
        libraryRepository: LibraryRepositoryProtocol,
        syncCoordinator: SyncCoordinator,
        accountManager: AccountManager,
        settingsManager: SettingsManager? = nil,
        visibilityStore: LibraryVisibilityStore? = nil,
        hiddenMediaStore: HiddenMediaStore? = nil,
        toastCenter: ToastCenter,
        appReadinessCoordinator: AppReadinessCoordinator? = nil,
        libraryChanges: LibraryChanges? = nil,
        trackAvailabilityResolver: TrackAvailabilityResolver? = nil
    ) {
        self.libraryChanges = libraryChanges
        self.trackAvailabilityResolver = trackAvailabilityResolver
        self.libraryRepository = libraryRepository
        self.syncCoordinator = syncCoordinator
        self.accountManager = accountManager
        self.settingsManager = settingsManager ?? SettingsManager()
        self.visibilityStore = visibilityStore ?? .shared
        self.hiddenMediaStore = hiddenMediaStore ?? .shared
        self.toastCenter = toastCenter
        self.appReadinessCoordinator = appReadinessCoordinator
        self.isRestoringCloudSources = accountManager.isAwaitingCloudSources

        // Load saved filter options
        let savedTracks = FilterPersistence.load(for: "Songs")
        let savedArtists = FilterPersistence.load(for: "Artists")
        let savedAlbums = FilterPersistence.load(for: "Albums")
        let savedGenres = FilterPersistence.load(for: "Genres")
        let savedGenreDetailAlbums = FilterPersistence.load(for: "GenreDetailAlbums")
        
        self.tracksFilterOptions = savedTracks
        self.artistsFilterOptions = savedArtists
        self.albumsFilterOptions = savedAlbums
        self.genresFilterOptions = savedGenres
        self.genreDetailAlbumFilterOptions = savedGenreDetailAlbums
        
        // Load sort options from filters
        if let saved = TrackSortOption(rawValue: savedTracks.sortBy) { self.trackSortOption = saved }
        if let saved = ArtistSortOption(rawValue: savedArtists.sortBy) { self.artistSortOption = saved }
        if let saved = AlbumSortOption(rawValue: savedAlbums.sortBy) { self.albumSortOption = saved }
        if let saved = GenreSortOption(rawValue: savedGenres.sortBy) { self.genreSortOption = saved }
        if let saved = AlbumSortOption(rawValue: savedGenreDetailAlbums.sortBy) { self.genreDetailAlbumSortOption = saved }

        let sourceConfiguration = accountManager.sourceConfigurationSnapshot
        self.isSyncing = syncCoordinator.isSyncing
        self.hasAnySources = sourceConfiguration.hasAnySources
        self.hasEnabledLibraries = !sourceConfiguration.enabledSources.isEmpty
    }

    /// Starts sync, source, visibility, merging, and reload observation, and
    /// computes the browse collections. Safe to call on every appearance.
    public func start() {
        guard !isStarted else { return }
        isStarted = true
        // Observe sync state
        subscriptions.append(syncCoordinator.snapshots().map(\.isSyncing).removeDuplicates().dropFirst().observe(self) { model, syncing in
            model.isSyncing = syncing
        })

        // Observe provider-neutral source state.
        subscriptions.append(accountManager.sourceConfigurations().dropFirst().observe(self) { model, configuration in
            model.hasAnySources = configuration.hasAnySources
            model.hasEnabledLibraries = !configuration.enabledSources.isEmpty
            // Reflect account/library enablement changes immediately in cached browse surfaces.
            model.applyVisibilityToPublishedCollections()
            Task { await model.loadLibrary() }
        })

        subscriptions.append(hiddenMediaStore.snapshots().dropFirst().observe(self) { model, _ in
            model.applyVisibilityToPublishedCollections()
        })

        subscriptions.append(accountManager.snapshots().map(\.isAwaitingCloudSources).removeDuplicates().dropFirst().observe(self) { model, awaiting in
            model.isRestoringCloudSources = awaiting
            guard !awaiting else { return }
            Task { await model.loadLibrary() }
        })

        // Auto-reload only when sync reports a material library change.
        // Connection/progress churn stays on sourceStatuses and should not trigger full browse reloads.
        let browseChanges = syncCoordinator.contentChanges().filter(\.affectsLibraryBrowse)
        let syncActivity = syncCoordinator.snapshots().map(\.isSyncing).removeDuplicates()
        subscriptions.append(
            combineLatest(browseChanges, syncActivity)
                .debounce(for: .seconds(1))
                .observe(self) { model, update in
                    let (change, isSyncing) = update
                    let libraryIsEmpty = model.tracks.isEmpty && model.albums.isEmpty
                    guard !isSyncing || libraryIsEmpty else { return }
                    guard change != model.lastMappedChange else { return }
                    await model.loadLibrary()
                })

        // Recompute merge-aware collections when merging preferences change.
        subscriptions.append(settingsManager.snapshots().map(\.mergingPreferences).removeDuplicates().dropFirst().observe(self) { model, _ in
            model.scheduleTracks()
            model.scheduleTrackMutationIndex()
            model.scheduleArtists()
            model.scheduleAlbums()
                model.scheduleGenres()
        })
        if let trackAvailabilityResolver {
            subscriptions.append(
                trackAvailabilityResolver.availabilityGenerations().dropFirst().observe(self) { model, _ in
                    guard model.settingsManager.mergingPreferences.isEnabled,
                        model.settingsManager.mergingPreferences.mergeTracks
                    else { return }
                    model.scheduleTracks()
                })
        }
        setupVisibilityObservation()

        // Re-fetch library when download or metadata state changes so derived rows stay accurate.
        observeReloadTriggers()

        if hasPreparedInitialBrowse {
            scheduleDownloadedMembership()
            scheduleTracks()
            scheduleTrackMutationIndex()
            scheduleAlbumDerivedCollections()
        }
    }

    /// Runs `compute` off the main actor 100 ms after the last request, so
    /// filter typing and sync bursts coalesce without delaying tab switches
    /// (heavy SwiftUI re-renders cause audio stutter with AUSoundIsolation).
    private func scheduleComputation<Result: Sendable>(
        _ task: inout Task<Void, Never>?,
        delay: Duration = .milliseconds(100),
        compute: @escaping @Sendable () -> Result,
        commit: @escaping @MainActor (LibraryViewModel, Result) -> Void
    ) {
        guard isStarted else { return }
        task?.cancel()
        task = Task { [weak self] in
            if delay > .zero {
                try? await Task.sleep(for: delay)
            }
            guard !Task.isCancelled else { return }
            let result = await Task.detached(priority: .userInitiated, operation: compute).value
            guard !Task.isCancelled, let self else { return }
            commit(self, result)
        }
    }

    private func scheduleTracks() {
        let tracks = tracks
        let sortOption = trackSortOption
        let filterOptions = tracksFilterOptions
        let preferences = settingsManager.mergingPreferences
        let playability = trackAvailabilityResolver?.makePlayabilitySnapshot()
        scheduleComputation(&trackComputationTask) {
            Self.computeTracks(
                tracks,
                sortOption: sortOption,
                filterOptions: filterOptions,
                preferences: preferences,
                playability: playability
            )
        } commit: { model, result in
            guard model.lastTrackComputation != result else { return }
            model.lastTrackComputation = result
            guard model.tracks.count == result.rawCount else { return }
            model.commitTrackSnapshot(
                tracks: result.tracks,
                sections: result.sections,
                rawTrackCount: result.rawCount,
                availableGenres: result.availableGenres
            )
        }
    }

    private func scheduleTrackMutationIndex() {
        let tracks = tracks
        let preferences = settingsManager.mergingPreferences
        scheduleComputation(&trackMutationIndexTask) {
            MergingProjection.TrackMutationIndex(tracks: tracks, preferences: preferences)
        } commit: { model, index in
            guard index.matches(tracks: model.tracks, preferences: model.settingsManager.mergingPreferences) else { return }
            model.trackMutationIndex = index
        }
    }

    /// Track metadata only affects artists and albums through downloaded
    /// membership, so those recompute only when membership changes.
    private func scheduleDownloadedMembership() {
        let tracks = tracks
        let includeArtists = artistsFilterOptions.showDownloadedOnly
        let includeAlbums = albumsFilterOptions.showDownloadedOnly
        scheduleComputation(&membershipTask, delay: .zero) {
            Self.downloadedBrowseMembership(tracks: tracks, includeArtists: includeArtists, includeAlbums: includeAlbums)
        } commit: { model, membership in
            let previous = model.downloadedMembership
            model.downloadedMembership = membership
            if membership.artistIDs != previous.artistIDs { model.scheduleArtists() }
            if membership.albumIDs != previous.albumIDs {
                model.scheduleAlbums()
                model.scheduleAlbumAvailableGenres()
            }
        }
    }

    private func scheduleArtists() {
        let artists = artists
        let albums = albums
        let sourcesWithAlbums = Set(allAlbums.compactMap(\.sourceCompositeKey))
        let downloadedIDs = downloadedMembership.artistIDs
        let sortOption = artistSortOption
        let filterOptions = artistsFilterOptions
        let preferences = settingsManager.mergingPreferences
        scheduleComputation(&artistComputationTask) {
            Self.computeArtists(
                artists,
                albums: albums,
                sourcesWithAlbums: sourcesWithAlbums,
                downloadedArtistIDs: downloadedIDs,
                sortOption: sortOption,
                filterOptions: filterOptions,
                preferences: preferences
            )
        } commit: { model, result in
            guard model.lastArtistComputation != result else { return }
            model.lastArtistComputation = result
            guard model.artists.count == result.rawCount else { return }
            model.commitArtistSnapshot(
                artists: result.artists,
                displayArtists: result.displayArtists,
                sections: result.sections,
                rawArtistCount: result.rawCount
            )
        }
    }

    private func scheduleAlbums() {
        let albums = albums
        let downloadedIDs = downloadedMembership.albumIDs
        let sortOption = albumSortOption
        let filterOptions = albumsFilterOptions
        let preferences = settingsManager.mergingPreferences
        scheduleComputation(&albumComputationTask) {
            Self.computeAlbums(albums, downloadedAlbumIDs: downloadedIDs, sortOption: sortOption, filterOptions: filterOptions, preferences: preferences)
        } commit: { model, result in
            guard model.lastAlbumComputation != result else { return }
            model.lastAlbumComputation = result
            guard model.albums.count == result.rawCount else { return }
            model.commitAlbumSnapshot(albums: result.albums, sections: result.sections, rawAlbumCount: result.rawCount)
        }
    }

    private func scheduleGenres() {
        let genres = genres
        let albums = albums
        let filterOptions = genresFilterOptions
        let preferences = settingsManager.mergingPreferences
        scheduleComputation(&genreComputationTask) {
            GenreComputation(
                rawCount: genres.count,
                genres: Self.displayGenres(from: genres, albums: albums, with: filterOptions, preferences: preferences)
            )
        } commit: { model, result in
            guard model.lastGenreComputation != result else { return }
            model.lastGenreComputation = result
            guard model.genres.count == result.rawCount else { return }
            model.commitGenreSnapshot(displayGenres: result.genres, rawGenreCount: result.rawCount)
        }
    }

    /// Available genres for chip bar filtering, derived from items that pass
    /// all non-genre filters, so only genres that will produce results show.
    private func scheduleAlbumAvailableGenres() {
        let albums = albums
        let filterOptions = albumsFilterOptions
        let downloadedIDs = downloadedMembership.albumIDs
        scheduleComputation(&albumGenresTask) {
            var nonGenreOptions = filterOptions
            nonGenreOptions.selectedGenres.removeAll()
            nonGenreOptions.excludedGenres.removeAll()
            let preFiltered = Self.filterAlbums(albums, with: nonGenreOptions, downloadedAlbumIDs: downloadedIDs)
            return Self.extractUniqueGenres(from: preFiltered.flatMap(\.genres))
        } commit: { model, genres in
            guard model.lastAlbumAvailableGenres != genres else { return }
            model.lastAlbumAvailableGenres = genres
            model.albumBrowse.update(model.albumBrowse.snapshot.updating(availableGenres: genres))
        }
    }

    /// Artist genres, derived from album genres.
    private func scheduleArtistGenres() {
        let albums = albums
        scheduleComputation(&artistGenresTask) {
            var allGenres = Set<String>()
            for album in albums where !album.genres.isEmpty {
                album.genres.forEach { allGenres.insert($0) }
            }
            return allGenres.sorted()
        } commit: { model, genres in
            guard model.lastArtistGenres != genres else { return }
            model.lastArtistGenres = genres
            model.artistBrowse.update(model.artistBrowse.snapshot.updating(availableGenres: genres))
        }
    }

    private func scheduleAlbumDerivedCollections() {
        scheduleArtists()
        scheduleAlbums()
        scheduleGenres()
        scheduleAlbumAvailableGenres()
        scheduleArtistGenres()
    }

    private nonisolated static func computeTrackSections(from tracks: [Track]) -> [TrackSection] {
        let grouped = Dictionary(grouping: tracks) { $0.title.indexingLetter }
        return grouped.map { TrackSection(letter: $0.key, tracks: $0.value) }
            .sorted { indexLetterComesBefore($0.letter, $1.letter) }
    }

    private nonisolated static func computeArtistSections(from artists: [DisplayArtist]) -> [ArtistSection] {
        let grouped = Dictionary(grouping: artists) { $0.name.indexingLetter }
        return grouped.map { ArtistSection(letter: $0.key, artists: $0.value) }
            .sorted { indexLetterComesBefore($0.letter, $1.letter) }
    }

    private nonisolated static func computeAlbumSections(from albums: [DisplayAlbum], sortOption: AlbumSortOption) -> [AlbumSection] {
        let groupingKey: (DisplayAlbum) -> String
        switch sortOption {
        case .title:
            groupingKey = { $0.title.indexingLetter }
        case .artist:
            groupingKey = { ($0.artistName ?? "").indexingLetter }
        case .albumArtist:
            groupingKey = { ($0.albumArtist ?? "").indexingLetter }
        default:
            return []
        }

        let grouped = Dictionary(grouping: albums, by: groupingKey)
        return grouped.map { AlbumSection(letter: $0.key, albums: $0.value) }
            .sorted { indexLetterComesBefore($0.letter, $1.letter) }
    }

    nonisolated static func indexLetterComesBefore(_ left: String, _ right: String) -> Bool {
        if left == "#" { return false }
        if right == "#" { return true }
        return left < right
    }

    private func observeReloadTriggers() {
        subscriptions += ViewModelChangeObserver.observeDownloadAndMetadataChanges(from: libraryChanges, for: self) { model in
            await model.loadLibrary()
        }
        subscriptions += ViewModelChangeObserver.observeLibraryDataCleared(from: libraryChanges, for: self) { model in
            model.handleLibraryDataCleared()
        }
        subscriptions.append(ViewModelChangeObserver.observeSourceCleanupCompleted(from: syncCoordinator, for: self) { model in
            await model.loadLibrary()
        })
    }

    private func setupVisibilityObservation() {
        subscriptions.append(visibilityStore.snapshots().dropFirst().observe(self) { model, _ in
            model.applyVisibilityToPublishedCollections()
        })
    }

    public func loadLibrary() async {
        if let libraryLoadTask {
            libraryLoadRequestedAgain = true
            await libraryLoadTask.value
            return
        }

        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            repeat {
                self.libraryLoadRequestedAgain = false
                await self.performLibraryLoad()
            } while self.libraryLoadRequestedAgain
            self.libraryLoadTask = nil
        }
        libraryLoadTask = task
        await task.value
    }

    public func loadLibraryIfNeeded() async {
        guard loadGeneration == 0, libraryLoadTask == nil else { return }
        await loadLibrary()
    }

    private func performLibraryLoad() async {
        loadGeneration += 1
        let generation = loadGeneration
        setBrowsePhase(hasAnyVisibleBrowseSnapshot ? .refreshing : .loading)
        isLoading = true
        error = nil
        defer {
            if generation == loadGeneration {
                isLoading = false
                let finalPhase: LibraryBrowseRefreshPhase = hasAnyVisibleBrowseSnapshot || canCommitAuthoritativeEmptyBrowseSnapshot
                    ? .idle
                    : .refreshing
                setBrowsePhase(finalPhase)
            }
        }

        do {
            let sourceConfiguration = accountManager.sourceConfigurationSnapshot
            guard let browseSourceKeys = try await reconcileCachedSourcesBeforeLoad(
                sourceConfiguration: sourceConfiguration,
                generation: generation
            ) else {
                return
            }

            guard sourceConfiguration == accountManager.sourceConfigurationSnapshot else {
                libraryLoadRequestedAgain = true
                return
            }

            // Fetch and map on a background context to keep the main thread free.
            // Domain model structs (Artist, Album, Track, Genre) are value types
            // and safe to pass across threads.
            let contentChange = syncCoordinator.lastContentChange
            let mappingStartedAt = ProcessInfo.processInfo.systemUptime
            let result = try await Self.fetchAndMapInBackground(
                coreDataStack: Self.coreDataStack(for: libraryRepository),
                sourceCompositeKeys: browseSourceKeys
            )
            EnsembleLogger.debug(
                "[Performance] libraryMap generation=\(generation) artists=\(result.artists.count) albums=\(result.albums.count) tracks=\(result.tracks.count) genres=\(result.genres.count) elapsedMs=\(Int((ProcessInfo.processInfo.systemUptime - mappingStartedAt) * 1_000))"
            )
            guard generation == loadGeneration else { return }

            let initial = !hasPreparedInitialBrowse
            if initial {
                guard await prepareInitialBrowseSnapshots(result, generation: generation) else { return }
            }

            lastMappedChange = contentChange
            allArtists = result.artists
            allAlbums = result.albums
            allTracks = result.tracks
            allGenres = result.genres
            if !initial { applyVisibilityToPublishedCollections() }
        } catch {
            if generation == loadGeneration {
                self.error = error.localizedDescription
            }
        }
    }

    private var initialBrowseConfiguration: InitialBrowseConfiguration {
        let source = accountManager.sourceConfigurationSnapshot
        return InitialBrowseConfiguration(
            trackSort: trackSortOption, artistSort: artistSortOption, albumSort: albumSortOption,
            trackFilter: tracksFilterOptions, artistFilter: artistsFilterOptions,
            albumFilter: albumsFilterOptions, genreFilter: genresFilterOptions,
            preferences: settingsManager.mergingPreferences,
            sourceConfiguration: source.hasAnySources || !source.isAuthoritative ? source : nil,
            hiddenSourceKeys: visibilityStore.effectiveHiddenSourceCompositeKeys(enabledSourceCompositeKeys: source.enabledSourceKeys),
            hiddenMedia: hiddenMediaStore.snapshot,
            availabilityGeneration: trackAvailabilityResolver?.availabilityGeneration ?? 0
        )
    }

    /// Prepare the first committed snapshots before exposing raw cache rows to views.
    private func prepareInitialBrowseSnapshots(_ contents: LibraryContents, generation: UInt64) async -> Bool {
        while !Task.isCancelled && generation == loadGeneration {
            let configuration = initialBrowseConfiguration
            let playability = trackAvailabilityResolver?.makePlayabilitySnapshot()
            let work = Task.detached(priority: .userInitiated) {
                func visible<Item: LibraryVisibilitySourceIdentifiable>(_ items: [Item]) -> [Item] {
                    LibraryVisibilityFiltering.visibleItems(
                        items, hiddenSourceCompositeKeys: configuration.hiddenSourceKeys,
                        sourceConfiguration: configuration.sourceConfiguration, hiddenMedia: configuration.hiddenMedia
                    )
                }
                let tracks = visible(contents.tracks)
                let artists = visible(contents.artists)
                let albums = visible(contents.albums)
                let genres = LibraryVisibilityFiltering.visibleItems(
                    contents.genres, hiddenSourceCompositeKeys: configuration.hiddenSourceKeys,
                    sourceConfiguration: configuration.sourceConfiguration
                )
                let downloadedMembership = Self.downloadedBrowseMembership(
                    tracks: tracks,
                    includeArtists: configuration.artistFilter.showDownloadedOnly,
                    includeAlbums: configuration.albumFilter.showDownloadedOnly
                )
                let sourcesWithAlbums = Set(contents.albums.compactMap(\.sourceCompositeKey))
                return (
                    visible: (artists: artists, albums: albums, tracks: tracks, genres: genres),
                    membership: downloadedMembership,
                    tracks: Self.computeTracks(
                        tracks,
                        sortOption: configuration.trackSort,
                        filterOptions: configuration.trackFilter,
                        preferences: configuration.preferences,
                        playability: playability
                    ),
                    artists: Self.computeArtists(
                        artists,
                        albums: albums,
                        sourcesWithAlbums: sourcesWithAlbums,
                        downloadedArtistIDs: downloadedMembership.artistIDs,
                        sortOption: configuration.artistSort,
                        filterOptions: configuration.artistFilter,
                        preferences: configuration.preferences
                    ),
                    albums: Self.computeAlbums(albums, downloadedAlbumIDs: downloadedMembership.albumIDs, sortOption: configuration.albumSort, filterOptions: configuration.albumFilter, preferences: configuration.preferences),
                    genres: Self.displayGenres(
                        from: genres,
                        albums: albums,
                        with: configuration.genreFilter,
                        preferences: configuration.preferences
                    ),
                    rawGenreCount: genres.count
                )
            }
            let prepared = await withTaskCancellationHandler {
                await work.value
            } onCancel: {
                work.cancel()
            }
            guard !Task.isCancelled, generation == loadGeneration else { return false }
            // Settings/source visibility may change while computation is off the main actor.
            guard configuration == initialBrowseConfiguration else { continue }
            trackComputationTask?.cancel()
            artistComputationTask?.cancel()
            albumComputationTask?.cancel()
            genreComputationTask?.cancel()
            membershipTask?.cancel()
            downloadedMembership = prepared.membership
            lastSourcesWithAlbums = Set(contents.albums.compactMap(\.sourceCompositeKey))
            lastTrackComputation = prepared.tracks
            lastArtistComputation = prepared.artists
            lastAlbumComputation = prepared.albums
            lastGenreComputation = GenreComputation(rawCount: prepared.rawGenreCount, genres: prepared.genres)
            artists = prepared.visible.artists
            albums = prepared.visible.albums
            tracks = prepared.visible.tracks
            genres = prepared.visible.genres
            scheduleTrackMutationIndex()
            scheduleAlbumAvailableGenres()
            scheduleArtistGenres()
            updateLibraryReadiness()
            commitTrackSnapshot(tracks: prepared.tracks.tracks, sections: prepared.tracks.sections, rawTrackCount: prepared.tracks.rawCount, availableGenres: prepared.tracks.availableGenres)
            commitArtistSnapshot(artists: prepared.artists.artists, displayArtists: prepared.artists.displayArtists, sections: prepared.artists.sections, rawArtistCount: prepared.artists.rawCount)
            commitAlbumSnapshot(albums: prepared.albums.albums, sections: prepared.albums.sections, rawAlbumCount: prepared.albums.rawCount)
            commitGenreSnapshot(displayGenres: prepared.genres, rawGenreCount: prepared.rawGenreCount)
            hasPreparedInitialBrowse = true
            return true
        }
        return false
    }

    /// Resolves the source keys that may be published without treating transient credentials as deletion intent.
    private func reconcileCachedSourcesBeforeLoad(
        sourceConfiguration: SourceConfigurationSnapshot,
        generation: UInt64
    ) async throws -> Set<String>? {
        let cachedSourceKeys = Set(try await libraryRepository.fetchMusicSources().map(\.compositeKey))
        guard generation == loadGeneration else { return nil }
        let enabledSourceKeys = Set(sourceConfiguration.enabledSources.map(\.compositeKey))

        guard sourceConfiguration.isAuthoritative else {
            let provisionalSourceKeys = cachedSourceKeys.filter(
                sourceConfiguration.shouldPreserveSourceKey
            )
            guard !provisionalSourceKeys.isEmpty else {
                clearInMemoryLibrary()
                EnsembleLogger.info("LibraryViewModel: no provider-authoritative cached sources remain visible")
                return nil
            }
            EnsembleLogger.info("LibraryViewModel: using provider-authoritative cached source keys while credentials are unresolved")
            return provisionalSourceKeys
        }

        guard !enabledSourceKeys.isEmpty else {
            if !sourceConfiguration.hasAnySources, !cachedSourceKeys.isEmpty {
                EnsembleLogger.info("LibraryViewModel: using last-good cached sources without saved credentials")
                return cachedSourceKeys
            }

            clearInMemoryLibrary()
            if !cachedSourceKeys.isEmpty {
                EnsembleLogger.info("LibraryViewModel: preserving cached library data with no enabled sources")
            }
            return nil
        }

        return enabledSourceKeys
    }

    private func clearInMemoryLibrary() {
        hasPreparedInitialBrowse = false
        allArtists = []
        allAlbums = []
        allTracks = []
        allGenres = []

        publishVisibleCollections(artists: [], albums: [], tracks: [], genres: [])
        commitEmptyBrowseSnapshots()
    }

    private func handleLibraryDataCleared() {
        loadGeneration += 1
        isLoading = false
        error = nil
        clearInMemoryLibrary()
        appReadinessCoordinator?.updateCachedLibraryReadiness(hasContent: false)
    }

    /// Fetches all library entities on a background CoreData context and maps
    /// them to domain model arrays. Runs entirely off the main thread.
    private nonisolated static func coreDataStack(for repository: LibraryRepositoryProtocol) -> CoreDataStack {
        (repository as? LibraryRepositoryBackingStoreProviding)?.backingCoreDataStack ?? .shared
    }

    private nonisolated static func fetchAndMapInBackground(
        coreDataStack: CoreDataStack,
        sourceCompositeKeys: Set<String>
    ) async throws -> (
        artists: [Artist], albums: [Album], tracks: [Track], genres: [Genre]
    ) {
        let context = coreDataStack.newBackgroundContext()

        return try await context.perform {
            let sourcePredicate = NSPredicate(format: "sourceCompositeKey IN %@", Array(sourceCompositeKeys))
            // Fetch artists with prefetched albums
            let artistRequest = CDArtist.fetchRequest()
            artistRequest.predicate = sourcePredicate
            artistRequest.sortDescriptors = [
                NSSortDescriptor(key: "name", ascending: true, selector: #selector(NSString.localizedCaseInsensitiveCompare(_:)))
            ]
            artistRequest.relationshipKeyPathsForPrefetching = ["albums"]
            artistRequest.fetchBatchSize = 100
            let cdArtists = try context.fetch(artistRequest)
            let artists = cdArtists.map { Artist(from: $0) }

            // Fetch albums with prefetched artist
            let albumRequest = CDAlbum.fetchRequest()
            albumRequest.predicate = sourcePredicate
            albumRequest.sortDescriptors = [
                NSSortDescriptor(key: "artistName", ascending: true, selector: #selector(NSString.localizedCaseInsensitiveCompare(_:))),
                NSSortDescriptor(key: "year", ascending: false)
            ]
            albumRequest.relationshipKeyPathsForPrefetching = ["artist"]
            albumRequest.fetchBatchSize = 100
            let cdAlbums = try context.fetch(albumRequest)

            // Fetch tracks with prefetched album and artist
            let trackRequest = CDTrack.fetchRequest()
            trackRequest.predicate = sourcePredicate
            trackRequest.relationshipKeyPathsForPrefetching = ["album", "album.artist", "download"]
            trackRequest.fetchBatchSize = 512
            trackRequest.returnsObjectsAsFaults = false
            let mapper = TrackBatchMapper()
            var trackCountsByAlbumID: [NSManagedObjectID: Int] = [:]
            trackCountsByAlbumID.reserveCapacity(cdAlbums.count)
            let tracks = try context.fetch(trackRequest).map { track in
                if let albumID = track.album?.objectID {
                    trackCountsByAlbumID[albumID, default: 0] += 1
                }
                return mapper.track(track)
            }
            let albums = cdAlbums.map {
                Album(
                    from: $0,
                    trackCount: trackCountsByAlbumID[$0.objectID] ?? Int($0.trackCount)
                )
            }

            // Fetch genres
            let genreRequest = CDGenre.fetchRequest()
            genreRequest.predicate = sourcePredicate
            genreRequest.sortDescriptors = [NSSortDescriptor(key: "title", ascending: true)]
            genreRequest.fetchBatchSize = 100
            let cdGenres = try context.fetch(genreRequest)
            let genres = cdGenres.map { Genre(from: $0) }

            return (artists, albums, tracks, genres)
        }
    }

    public func syncLibrary() async {
        error = nil
        await syncCoordinator.syncAll()
        await loadLibrary()
    }

    public func refresh() async {
        // Always load from CoreData cache
        await loadLibrary()
    }
    
    /// Refresh from server (incremental sync) if online, otherwise load from cache
    public func refreshFromServer() async {
        EnsembleLogger.debug("🔄 LibraryViewModel.refreshFromServer() called")

        // Check if offline
        if syncCoordinator.isOffline {
            EnsembleLogger.debug("📴 Offline - loading from cache only")
            await loadLibrary()
            return
        }

        // Check if sync is already in progress
        if syncCoordinator.isSyncing {
            EnsembleLogger.debug("⏳ Sync already in progress - waiting for it to complete")
            toastCenter.show(
                ToastPayload(
                    style: .info,
                    iconSystemName: "arrow.triangle.2.circlepath",
                    title: "Sync in progress",
                    message: "A background sync is already running.",
                    dedupeKey: "sync-already-in-progress"
                )
            )
            await loadLibrary()
            return
        }

        error = nil

        // Run sync in a detached task to avoid SwiftUI's .refreshable cancellation
        // SwiftUI can cancel the refreshable task when the view updates, but we want
        // the sync to complete regardless
        EnsembleLogger.debug("🔄 Starting incremental sync (detached)...")
        await Task.detached { [syncCoordinator] in
            await syncCoordinator.syncAllIncremental()
        }.value
        EnsembleLogger.debug("✅ Incremental sync complete")

        // Reload from updated cache
        await loadLibrary()
    }
    
    // MARK: - Sorted Collections (instance accessors for callers that need them)

    public var sortedGenres: [Genre] {
        genres.sortedByCachedStringKey({ $0.title.sortingKey }, ascending: true)
    }

    /// Applies visibility filtering and assigns to properties.
    /// Guards each assignment to avoid notifying observers when content hasn't changed,
    /// which would cause spurious body re-evaluations in all subscribing views.
    private func applyVisibilityToPublishedCollections() {
        let sourceConfiguration = accountManager.sourceConfigurationSnapshot
        let hiddenSourceCompositeKeys = visibilityStore.effectiveHiddenSourceCompositeKeys(
            enabledSourceCompositeKeys: sourceConfiguration.enabledSourceKeys
        )
        let cachedSourceFilter = sourceConfiguration.hasAnySources || !sourceConfiguration.isAuthoritative
            ? sourceConfiguration
            : nil
        let newArtists = LibraryVisibilityFiltering.visibleItems(
            allArtists,
            hiddenSourceCompositeKeys: hiddenSourceCompositeKeys,
            sourceConfiguration: cachedSourceFilter,
            hiddenMedia: hiddenMediaStore.snapshot
        )
        let newAlbums = LibraryVisibilityFiltering.visibleItems(
            allAlbums,
            hiddenSourceCompositeKeys: hiddenSourceCompositeKeys,
            sourceConfiguration: cachedSourceFilter,
            hiddenMedia: hiddenMediaStore.snapshot
        )
        let newTracks = LibraryVisibilityFiltering.visibleItems(
            allTracks,
            hiddenSourceCompositeKeys: hiddenSourceCompositeKeys,
            sourceConfiguration: cachedSourceFilter,
            hiddenMedia: hiddenMediaStore.snapshot
        )
        let newGenres = LibraryVisibilityFiltering.visibleItems(
            allGenres,
            hiddenSourceCompositeKeys: hiddenSourceCompositeKeys,
            sourceConfiguration: cachedSourceFilter
        )

        publishVisibleCollections(artists: newArtists, albums: newAlbums, tracks: newTracks, genres: newGenres)
        updateLibraryReadiness()
    }

    private func publishVisibleCollections(artists: [Artist], albums: [Album], tracks: [Track], genres: [Genre]) {
        let artistsChanged = self.artists != artists
        let genresChanged = self.genres != genres
        let currentSourcesWithAlbums = Set(allAlbums.compactMap(\.sourceCompositeKey))
        let sourcesWithAlbumsChanged = currentSourcesWithAlbums != lastSourcesWithAlbums
        if sourcesWithAlbumsChanged { lastSourcesWithAlbums = currentSourcesWithAlbums }
        if artistsChanged { self.artists = artists }
        if genresChanged { self.genres = genres }
        if self.tracks != tracks {
            self.tracks = tracks
            trackMutationIndex = nil
            scheduleTracks()
            scheduleTrackMutationIndex()
            scheduleDownloadedMembership()
        }
        if self.albums != albums {
            self.albums = albums
            scheduleAlbumDerivedCollections()
        } else {
            if artistsChanged || sourcesWithAlbumsChanged { scheduleArtists() }
            if genresChanged { scheduleGenres() }
        }
    }

    private func updateLibraryReadiness() {
        appReadinessCoordinator?.updateCachedLibraryReadiness(
            hasContent: !artists.isEmpty || !albums.isEmpty || !tracks.isEmpty || !genres.isEmpty
        )
    }

    private var hasAnyVisibleBrowseSnapshot: Bool {
        trackBrowse.snapshot.hasVisibleContent ||
            artistBrowse.snapshot.hasVisibleContent ||
            albumBrowse.snapshot.hasVisibleContent ||
            genreBrowse.snapshot.hasVisibleContent
    }

    private var canCommitAuthoritativeEmptyBrowseSnapshot: Bool {
        guard !accountManager.isAwaitingCloudSources else { return false }
        guard let readinessSnapshot = appReadinessCoordinator?.snapshot else { return true }
        guard readinessSnapshot.isBootstrapSettled else { return false }
        guard accountManager.hasAnySources else { return readinessSnapshot.canShowAddSources }
        guard !accountManager.enabledSources().isEmpty else { return !readinessSnapshot.hasEnabledLibraries }
        return true
    }

    private func setBrowsePhase(_ phase: LibraryBrowseRefreshPhase) {
        trackBrowse.update(trackBrowse.snapshot.updating(phase: phase))
        artistBrowse.update(artistBrowse.snapshot.updating(phase: phase))
        albumBrowse.update(albumBrowse.snapshot.updating(phase: phase))
        genreBrowse.update(genreBrowse.snapshot.updating(phase: phase))
    }

    private func commitTrackSnapshot(
        tracks: [Track],
        sections: [TrackSection],
        rawTrackCount: Int,
        availableGenres: [String]
    ) {
        guard rawTrackCount > 0 || !trackBrowse.snapshot.hasVisibleContent || canCommitAuthoritativeEmptyBrowseSnapshot else {
            trackBrowse.update(trackBrowse.snapshot.updating(isShowingStaleSnapshot: true))
            return
        }

        trackBrowse.update(
            TrackBrowseSnapshot(
                tracks: tracks,
                sections: sections,
                availableGenres: availableGenres,
                phase: trackBrowse.snapshot.phase,
                isShowingStaleSnapshot: false
            )
        )
    }

    private func commitArtistSnapshot(
        artists: [Artist],
        displayArtists: [DisplayArtist],
        sections: [ArtistSection],
        rawArtistCount: Int
    ) {
        guard rawArtistCount > 0 || !artistBrowse.snapshot.hasVisibleContent || canCommitAuthoritativeEmptyBrowseSnapshot else {
            artistBrowse.update(artistBrowse.snapshot.updating(isShowingStaleSnapshot: true))
            return
        }

        artistBrowse.update(
            ArtistBrowseSnapshot(
                artists: artists,
                displayArtists: displayArtists,
                sections: sections,
                availableGenres: artistBrowse.snapshot.availableGenres,
                phase: artistBrowse.snapshot.phase,
                isShowingStaleSnapshot: false
            )
        )
    }

    private func commitAlbumSnapshot(
        albums: [DisplayAlbum],
        sections: [AlbumSection],
        rawAlbumCount: Int
    ) {
        guard rawAlbumCount > 0 || !albumBrowse.snapshot.hasVisibleContent || canCommitAuthoritativeEmptyBrowseSnapshot else {
            albumBrowse.update(albumBrowse.snapshot.updating(isShowingStaleSnapshot: true))
            return
        }

        albumBrowse.update(
            AlbumBrowseSnapshot(
                albums: albums,
                sections: sections,
                availableGenres: albumBrowse.snapshot.availableGenres,
                phase: albumBrowse.snapshot.phase,
                isShowingStaleSnapshot: false
            )
        )
    }

    private func commitGenreSnapshot(displayGenres: [DisplayGenre], rawGenreCount: Int) {
        guard rawGenreCount > 0 || !genreBrowse.snapshot.hasVisibleContent || canCommitAuthoritativeEmptyBrowseSnapshot else {
            genreBrowse.update(genreBrowse.snapshot.updating(isShowingStaleSnapshot: true))
            return
        }

        genreBrowse.update(
            GenreBrowseSnapshot(
                displayGenres: displayGenres,
                phase: genreBrowse.snapshot.phase,
                isShowingStaleSnapshot: false
            )
        )
    }

    private func commitEmptyBrowseSnapshots() {
        guard canCommitAuthoritativeEmptyBrowseSnapshot else {
            setBrowsePhase(.refreshing)
            return
        }

        trackBrowse.update(.empty.updating(phase: trackBrowse.snapshot.phase))
        artistBrowse.update(.empty.updating(phase: artistBrowse.snapshot.phase))
        albumBrowse.update(.empty.updating(phase: albumBrowse.snapshot.phase))
        genreBrowse.update(.empty.updating(phase: genreBrowse.snapshot.phase))
    }

    private nonisolated static func computeTracks(
        _ tracks: [Track],
        sortOption: TrackSortOption,
        filterOptions: FilterOptions,
        preferences: EnsembleMergingPreferences,
        playability: TrackAvailabilityResolver.PlayabilitySnapshot? = nil
    ) -> TrackComputation {
        let base = MediaFilterEngine.filterTracksWithoutGenres(tracks, with: filterOptions)
        let availableGenres = Self.extractUniqueGenres(from: base.flatMap(\.genres))
        let filtered = MediaFilterEngine.filterTrackGenres(base, with: filterOptions)
        let sorted = LibraryViewModel.sortTracks(filtered, by: sortOption, direction: filterOptions.sortDirection)
        let projected = MergingProjection.tracks(
            sorted,
            preferences: preferences,
            canPlay: playability.map { snapshot in { snapshot.canPlay($0) } }
        )
        let sections = LibraryViewModel.computeTrackSections(from: projected)
        return TrackComputation(rawCount: tracks.count, tracks: projected, sections: sections, availableGenres: availableGenres)
    }

    private nonisolated static func computeArtists(
        _ artists: [Artist],
        albums: [Album],
        sourcesWithAlbums: Set<String>,
        downloadedArtistIDs: Set<String>,
        sortOption: ArtistSortOption,
        filterOptions: FilterOptions,
        preferences: EnsembleMergingPreferences
    ) -> ArtistComputation {
        let albumBacked = albumBackedArtists(artists, visibleAlbums: albums, sourcesWithAlbums: sourcesWithAlbums)
        let filtered = MediaFilterEngine.filterArtists(
            albumBacked, with: filterOptions, albums: albums, downloadedArtistIDs: downloadedArtistIDs)
        let sorted = LibraryViewModel.sortArtists(filtered, by: sortOption, direction: filterOptions.sortDirection)
        let display = LibraryViewModel.sortDisplayArtists(
            DisplayArtist.group(filtered, preferences: preferences),
            by: sortOption,
            direction: filterOptions.sortDirection
        )
        let sections = sortOption == .name ? LibraryViewModel.computeArtistSections(from: display) : []
        return ArtistComputation(rawCount: artists.count, artists: sorted, displayArtists: display, sections: sections)
    }

    private nonisolated static func albumBackedArtists(
        _ artists: [Artist],
        visibleAlbums: [Album],
        sourcesWithAlbums: Set<String>
    ) -> [Artist] {
        guard !sourcesWithAlbums.isEmpty else { return artists }
        let visibleAlbumArtistIDs = Set(
            visibleAlbums.compactMap { album -> String? in
                guard let artistID = album.artistRatingKey else { return nil }
                return sourceScopedIdentity(ratingKey: artistID, sourceCompositeKey: album.sourceCompositeKey)
            })
        return artists.filter { artist in
            guard let sourceKey = artist.sourceCompositeKey, sourcesWithAlbums.contains(sourceKey) else {
                return true
            }
            return visibleAlbumArtistIDs.contains(artist.sourceScopedID)
        }
    }

    private nonisolated static func computeAlbums(_ albums: [Album], downloadedAlbumIDs: Set<String>, sortOption: AlbumSortOption, filterOptions: FilterOptions, preferences: EnsembleMergingPreferences) -> AlbumComputation {
        let filtered = LibraryViewModel.filterAlbums(albums, with: filterOptions, downloadedAlbumIDs: downloadedAlbumIDs)
        let sorted = LibraryViewModel.sortAlbums(filtered, by: sortOption, direction: filterOptions.sortDirection)
        let projected = MergingProjection.albums(sorted, preferences: preferences)
        let sections = LibraryViewModel.computeAlbumSections(from: projected, sortOption: sortOption)
        return AlbumComputation(rawCount: albums.count, albums: projected, sections: sections)
    }

    // MARK: - Sort Implementations (static so Combine pipelines can call them without actor capture)

    nonisolated static func sortTracks(_ tracks: [Track], by option: TrackSortOption, direction: SortDirection) -> [Track] {
        let asc = direction == .ascending
        switch option {
        case .title:
            return tracks.sortedByCachedStringKey({ $0.title.sortingKey }, ascending: asc)
        case .artist:
            return tracks.sortedByCachedStringKey({ ($0.artistName ?? "").sortingKey }, ascending: asc)
        case .album:
            return tracks.sortedByCachedStringKey({ ($0.albumName ?? "").sortingKey }, ascending: asc)
        case .duration:
            return tracks.sortedByComparableKey(\.duration, ascending: asc)
        case .dateAdded:
            return tracks.sortedByOptionalComparableKey(\.dateAdded, stableID: \.sourceScopedID, ascending: asc)
        case .dateModified:
            return tracks.sortedByOptionalComparableKey(\.dateModified, stableID: \.sourceScopedID, ascending: asc)
        case .lastPlayed:
            return tracks.sortedByOptionalComparableKey(\.lastPlayed, stableID: \.sourceScopedID, ascending: asc)
        case .rating:
            return tracks.sortedByComparableKey(\.rating, ascending: asc)
        case .playCount:
            return tracks.sortedByComparableKey(\.playCount, ascending: asc)
        }
    }

    nonisolated static func sortArtists(_ artists: [Artist], by option: ArtistSortOption, direction: SortDirection) -> [Artist] {
        let asc = direction == .ascending
        switch option {
        case .name:
            return artists.sortedByCachedStringKey({ $0.name.sortingKey }, ascending: asc)
        case .dateAdded:
            return artists.sortedByOptionalComparableKey(\.dateAdded, stableID: \.sourceScopedID, ascending: asc)
        case .dateModified:
            return artists.sortedByOptionalComparableKey(\.dateModified, stableID: \.sourceScopedID, ascending: asc)
        }
    }

    nonisolated static func sortDisplayArtists(_ artists: [DisplayArtist], by option: ArtistSortOption, direction: SortDirection) -> [DisplayArtist] {
        let asc = direction == .ascending
        switch option {
        case .name:
            return artists.sortedByCachedStringKey({ $0.name.sortingKey }, ascending: asc)
        case .dateAdded:
            return artists.sortedByOptionalComparableKey(\.dateAdded, stableID: \.id, ascending: asc)
        case .dateModified:
            return artists.sortedByOptionalComparableKey(\.dateModified, stableID: \.id, ascending: asc)
        }
    }

    nonisolated static func sortAlbums(_ albums: [Album], by option: AlbumSortOption, direction: SortDirection) -> [Album] {
        let asc = direction == .ascending
        switch option {
        case .title:
            return albums.sortedByCachedStringKey({ $0.title.sortingKey }, ascending: asc)
        case .artist:
            return albums.sortedByCachedStringKey({ ($0.artistName ?? "").sortingKey }, ascending: asc)
        case .albumArtist:
            return albums.sortedByCachedStringKey({ ($0.albumArtist ?? "").sortingKey }, ascending: asc)
        case .year:
            return albums.sortedByComparableKey({ $0.year ?? 0 }, ascending: asc)
        case .dateAdded:
            return albums.sortedByOptionalComparableKey(\.dateAdded, stableID: \.sourceScopedID, ascending: asc)
        case .dateModified:
            return albums.sortedByOptionalComparableKey(\.dateModified, stableID: \.sourceScopedID, ascending: asc)
        case .rating:
            return albums.sortedByComparableKey(\.rating, ascending: asc)
        }
    }

    // MARK: - Sections

    public struct TrackSection: Identifiable, Equatable, Sendable {
        public let letter: String
        public let tracks: [Track]
        public var id: String { letter }
    }

    public struct ArtistSection: Identifiable, Equatable, Sendable {
        public let letter: String
        public let artists: [DisplayArtist]
        public var id: String { letter }
    }

    public struct AlbumSection: Identifiable, Equatable, Sendable {
        public let letter: String
        public let albums: [DisplayAlbum]
        public var id: String { letter }

        public init(letter: String, albums: [DisplayAlbum]) {
            self.letter = letter
            self.albums = albums
        }
    }

    // MARK: - Filter Implementations (static so Combine pipelines can call them without actor capture)

    /// Extract unique sorted genre names from a flat list
    nonisolated static func extractUniqueGenres(from names: [String]) -> [String] {
        let filtered = names.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        return Array(Set(filtered)).sorted()
    }

    private nonisolated static func downloadedBrowseMembership(
        tracks: [Track], includeArtists: Bool, includeAlbums: Bool
    ) -> DownloadedBrowseMembership {
        var membership = DownloadedBrowseMembership()
        guard includeArtists || includeAlbums else { return membership }
        for track in tracks where track.isDownloaded {
            if includeArtists, let artistID = track.artistRatingKey {
                membership.artistIDs.insert(sourceScopedIdentity(ratingKey: artistID, sourceCompositeKey: track.sourceCompositeKey))
            }
            if includeAlbums, let albumID = track.albumRatingKey {
                membership.albumIDs.insert(sourceScopedIdentity(ratingKey: albumID, sourceCompositeKey: track.sourceCompositeKey))
            }
        }
        return membership
    }

    private nonisolated static func filterAlbums(_ albums: [Album], with options: FilterOptions, downloadedAlbumIDs: Set<String>) -> [Album] {
        return MediaFilterEngine.filterAlbums(
            albums,
            with: options,
            configuration: .library,
            downloadedAlbumIDs: downloadedAlbumIDs
        )
    }

    private nonisolated static func filterGenres(_ genres: [Genre], with options: FilterOptions) -> [Genre] {
        MediaFilterEngine.filterGenres(genres, with: options)
    }

    nonisolated static func displayGenres(
        from genres: [Genre],
        albums: [Album],
        with options: FilterOptions,
        preferences: EnsembleMergingPreferences = .default
    ) -> [DisplayGenre] {
        let albumGenreTitles = Set(albums.flatMap(\.genres).map(DisplayGenre.normalizedTitle))
        let sorted = genres.sortedByCachedStringKey({ $0.title.sortingKey }, ascending: true)
        let albumBacked = sorted.filter { albumGenreTitles.contains(DisplayGenre.normalizedTitle($0.title)) }
        let filtered = Self.filterGenres(albumBacked, with: options)
        return DisplayGenre.group(filtered, preferences: preferences)
    }
}
