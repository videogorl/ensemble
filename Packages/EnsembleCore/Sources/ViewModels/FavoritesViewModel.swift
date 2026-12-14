import AsyncAlgorithms
import Combine
import EnsembleDomain
import EnsemblePersistence
import EnsembleSupport
import Foundation
import Observation

/// ViewModel for Favorites view - displays tracks rated 4/5 or 5/5 stars
/// This is an offline-first hub that pulls data directly from CoreData without server requests
/// Spans visible configured servers and libraries
@MainActor
@Observable
public final class FavoritesViewModel: MediaDetailViewModelProtocol {
    private static var lastGoodTracksSnapshot: [Track] = []
    private static var latestLoadRevision = 0
    @ObservationIgnored private var loadRevision = 0

    static func resetLastGoodSnapshotForTesting() {
        lastGoodTracksSnapshot = []
    }

    public private(set) var tracks: [Track] = []
    public var filterOptions: FilterOptions {
        didSet {
            FilterPersistence.save(filterOptions, for: "Favorites")
            scheduleFilteredTracks()
        }
    }
    public var favoritesSortOption: FavoritesSortOption = .dateFavorited {
        didSet {
            filterOptions.sortBy = favoritesSortOption.rawValue
        }
    }
    public private(set) var isLoading: Bool = true
    public private(set) var hasLoadedTracks: Bool = false
    public private(set) var error: String?
    // Pre-computed filtered+sorted tracks (avoids O(n log n) sort per body evaluation)
    public private(set) var filteredTracks: [Track] = []
    // Pre-computed total duration derived from filteredTracks
    public private(set) var totalDuration: String = "0 min"

    private let libraryRepository: LibraryRepositoryProtocol
    private let accountManager: AccountManager
    private let visibilityStore: LibraryVisibilityStore
    private let hiddenMediaStore: HiddenMediaStore
    private let settingsManager: SettingsManager
    private var cancellables = Set<AnyCancellable>()
    @ObservationIgnored private var subscriptions: [StreamSubscription] = []
    private var allTracks: [Track] = []
    private var isStarted = false
    private var filterTask: Task<Void, Never>?

    @ObservationIgnored private let libraryChanges: LibraryChanges?
    @ObservationIgnored private let trackAvailabilityResolver: TrackAvailabilityResolver?

    public init(
        libraryRepository: LibraryRepositoryProtocol,
        accountManager: AccountManager,
        visibilityStore: LibraryVisibilityStore? = nil,
        hiddenMediaStore: HiddenMediaStore? = nil,
        settingsManager: SettingsManager? = nil,
        libraryChanges: LibraryChanges? = nil,
        trackAvailabilityResolver: TrackAvailabilityResolver? = nil
    ) {
        self.libraryChanges = libraryChanges
        self.trackAvailabilityResolver = trackAvailabilityResolver
        self.libraryRepository = libraryRepository
        self.accountManager = accountManager
        self.visibilityStore = visibilityStore ?? .shared
        self.hiddenMediaStore = hiddenMediaStore ?? .shared
        self.settingsManager = settingsManager ?? SettingsManager()

        let savedFilters = FilterPersistence.load(for: "Favorites")
        self.filterOptions = savedFilters

        // Restore sort option from persisted filters
        if let savedSort = FavoritesSortOption(rawValue: savedFilters.sortBy) {
            self.favoritesSortOption = savedSort
        }

        seedFromLastGoodSnapshotIfAvailable()
    }

    /// Starts filtering, change observation, and the initial load. Safe to
    /// call on every appearance.
    public func start() {
        guard !isStarted else { return }
        isStarted = true
        observeReloadTriggers()
        setupVisibilityObservation()
        subscriptions.append(settingsManager.snapshots().map(\.mergingPreferences).removeDuplicates().dropFirst().observe(self) { model, _ in
            model.scheduleFilteredTracks()
        })
        if let trackAvailabilityResolver {
            subscriptions.append(
                trackAvailabilityResolver.availabilityGenerations().dropFirst().observe(self) { model, _ in
                    guard model.settingsManager.mergingPreferences.isEnabled,
                        model.settingsManager.mergingPreferences.mergeTracks
                    else { return }
                    model.scheduleFilteredTracks()
                })
        }
        let revisionAtStart = loadRevision
        Task {
            guard loadRevision == revisionAtStart else { return }
            await loadTracks()
        }
    }

    /// Reactive pipeline: recompute filteredTracks whenever inputs change.
    /// Runs filter+sort on a background queue with debouncing.
    /// Recomputes the filtered, sorted, merged tracks off the main actor,
    /// coalescing changes that arrive within 100 ms.
    private func scheduleFilteredTracks() {
        guard isStarted else { return }
        filterTask?.cancel()
        let tracks = tracks
        let sortOption = favoritesSortOption
        let filterOptions = filterOptions
        let preferences = settingsManager.mergingPreferences
        let playability = trackAvailabilityResolver?.makePlayabilitySnapshot()
        filterTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(100))
            guard !Task.isCancelled else { return }
            let filtered = await Task.detached(priority: .userInitiated) {
                MergingProjection.tracks(
                    FavoritesViewModel.filterAndSort(tracks, sortOption: sortOption, filterOptions: filterOptions),
                    preferences: preferences,
                    canPlay: playability.map { snapshot in { snapshot.canPlay($0) } }
                )
            }.value
            guard !Task.isCancelled, let self else { return }
            self.filteredTracks = filtered
            self.totalDuration = MediaFormatters.trackCollectionDuration(filtered)
        }
    }

    /// Loads favorite tracks directly from CoreData (offline-first)
    /// Fetches all provider-normalized favorite tracks across all sources.
    public func loadTracks() async {
        Self.latestLoadRevision += 1
        let revision = Self.latestLoadRevision
        loadRevision = revision
        if tracks.isEmpty {
            isLoading = true
        }
        error = nil

        do {
            let nextTracks: [Track]
            if let repository = libraryRepository as? LibraryRepository {
                nextTracks = try await repository.mapFavoriteTracks { rows in
                    rows.map(TrackBatchMapper().track)
                }
            } else {
                await libraryRepository.refreshContext()
                nextTracks = try await libraryRepository.fetchFavoriteTracks().map(Track.init(from:))
            }
            guard revision == loadRevision else { return }
            publishTracksIfChanged(nextTracks)
            if revision == Self.latestLoadRevision {
                Self.lastGoodTracksSnapshot = nextTracks
            }
        } catch {
            guard revision == loadRevision else { return }
            self.error = error.localizedDescription
            if allTracks.isEmpty {
                publishTracksIfChanged([])
            }
        }

        hasLoadedTracks = true
        isLoading = false
    }

    public func mutationCandidates(for track: Track) -> [Track] {
        MergingProjection.mutationCandidates(
            for: track,
            in: tracks,
            preferences: settingsManager.mergingPreferences
        )
    }

    // MARK: - Change Observation

    private func observeReloadTriggers() {
        subscriptions += ViewModelChangeObserver.observeDownloadAndMetadataChanges(from: libraryChanges, for: self) { model in
            await model.loadTracks()
        }
    }

    private func setupVisibilityObservation() {
        subscriptions.append(visibilityStore.snapshots().dropFirst().observe(self) { model, _ in
            model.applyVisibilityToPublishedTracks()
        })
        subscriptions.append(hiddenMediaStore.snapshots().dropFirst().observe(self) { model, _ in
            model.applyVisibilityToPublishedTracks()
        })
        subscriptions.append(accountManager.sourceConfigurations().dropFirst().observe(self) { model, _ in
            model.applyVisibilityToPublishedTracks()
        })
    }

    // MARK: - Filter + Sort (static for background pipeline)

    nonisolated private static func filterAndSort(_ tracks: [Track], sortOption: FavoritesSortOption, filterOptions: FilterOptions) -> [Track] {
        let filtered = MediaFilterEngine.filterTracks(tracks, with: filterOptions, configuration: .favorites)
        return sortTracks(filtered, by: sortOption, direction: filterOptions.sortDirection)
    }

    nonisolated private static func sortTracks(_ tracks: [Track], by sortOption: FavoritesSortOption, direction: SortDirection) -> [Track] {
        let ascending = direction == .ascending
        switch sortOption {
        case .title:
            return tracks.sortedByCachedStringKey({ $0.title.sortingKey }, ascending: ascending)
        case .artist:
            return tracks.sortedByCachedStringKey({ ($0.artistName ?? "").sortingKey }, ascending: ascending)
        case .album:
            return tracks.sortedByCachedStringKey({ ($0.albumName ?? "").sortingKey }, ascending: ascending)
        case .dateFavorited:
            return tracks.sorted { a, b in
                compareOptionalDates(a.lastRatedAt ?? a.dateAdded, b.lastRatedAt ?? b.dateAdded, ascending: ascending)
            }
        case .duration:
            return tracks.sortedByComparableKey(\.duration, ascending: ascending)
        case .lastPlayed:
            return tracks.sorted { a, b in
                compareOptionalDates(a.lastPlayed, b.lastPlayed, ascending: ascending)
            }
        case .rating:
            return tracks.sortedByComparableKey(\.rating, ascending: ascending)
        case .playCount:
            return tracks.sortedByComparableKey(\.playCount, ascending: ascending)
        }
    }

    /// Compares optional dates with nils sorting last regardless of direction
    nonisolated private static func compareOptionalDates(_ a: Date?, _ b: Date?, ascending: Bool) -> Bool {
        switch (a, b) {
        case (.some(let aDate), .some(let bDate)):
            return ascending ? aDate < bDate : aDate > bDate
        case (.some, .none):
            return true  // Non-nil before nil
        case (.none, .some):
            return false
        case (.none, .none):
            return false
        }
    }

    private func seedFromLastGoodSnapshotIfAvailable() {
        let snapshot = Self.lastGoodTracksSnapshot
        guard !snapshot.isEmpty else { return }
        publishTracksIfChanged(snapshot)
        hasLoadedTracks = true
    }

    private func publishTracksIfChanged(_ nextTracks: [Track]) {
        if allTracks != nextTracks {
            allTracks = nextTracks
        }
        applyVisibilityToPublishedTracks()
    }

    private func applyVisibilityToPublishedTracks() {
        let sourceConfiguration = accountManager.sourceConfigurationSnapshot
        let hiddenSourceCompositeKeys = visibilityStore.effectiveHiddenSourceCompositeKeys(
            enabledSourceCompositeKeys: sourceConfiguration.enabledSourceKeys
        )
        let cachedSourceFilter = sourceConfiguration.hasAnySources || !sourceConfiguration.isAuthoritative
            ? sourceConfiguration
            : nil
        let visibleTracks = LibraryVisibilityFiltering.visibleItems(
            allTracks,
            hiddenSourceCompositeKeys: hiddenSourceCompositeKeys,
            sourceConfiguration: cachedSourceFilter,
            hiddenMedia: hiddenMediaStore.snapshot
        )
        if tracks != visibleTracks {
            tracks = visibleTracks
        }
        filterTask?.cancel()
        applyFilteredTracks(visibleTracks)
    }

    private func applyFilteredTracks(_ nextTracks: [Track]) {
        let playability = trackAvailabilityResolver?.makePlayabilitySnapshot()
        let filtered = MergingProjection.tracks(
            Self.filterAndSort(nextTracks, sortOption: favoritesSortOption, filterOptions: filterOptions),
            preferences: settingsManager.mergingPreferences,
            canPlay: playability.map { snapshot in { snapshot.canPlay($0) } }
        )
        if filteredTracks != filtered {
            filteredTracks = filtered
        }
        let duration = MediaFormatters.trackCollectionDuration(filtered)
        if totalDuration != duration {
            totalDuration = duration
        }
    }
}
