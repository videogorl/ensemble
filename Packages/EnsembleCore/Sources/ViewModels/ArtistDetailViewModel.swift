import Combine
import EnsemblePersistence
import EnsembleSupport
import Foundation
import Observation

public struct ArtistDetailDisplaySnapshot: Equatable, Sendable {
    public let filteredAlbums: [Album]
    public let studioAlbums: [Album]
    public let singlesAndEPs: [Album]
    public let filteredTracks: [Track]
    public let favoritedTracks: [Track]
    public let availableGenres: [String]
    public let trackCount: Int

    public static let empty = ArtistDetailDisplaySnapshot(albums: [], tracks: [], filterOptions: FilterOptions())

    public init(albums: [Album], tracks: [Track], filterOptions: FilterOptions) {
        let sortOption = AlbumSortOption(rawValue: filterOptions.sortBy) ?? .year
        let sortDirection = filterOptions.sortBy == "default" ? SortDirection.descending : filterOptions.sortDirection
        let filteredAlbums = LibraryViewModel.sortAlbums(
            MediaFilterEngine.filterAlbums(albums, with: filterOptions, configuration: .artistDetail),
            by: sortOption,
            direction: sortDirection
        )
        let filteredTracks = MediaFilterEngine.filterTracks(tracks, with: filterOptions, configuration: .artistDetail)

        self.filteredAlbums = filteredAlbums
        self.studioAlbums = filteredAlbums.filter { !$0.isLikelySingleOrEP() }
        self.singlesAndEPs = filteredAlbums.filter { $0.isLikelySingleOrEP() }
        self.filteredTracks = filteredTracks
        self.favoritedTracks = tracks.filter(\.isFavorite)
        self.availableGenres = Self.extractUniqueGenres(from: tracks.flatMap(\.genres))
        self.trackCount = filteredTracks.count
    }

    private static func extractUniqueGenres(from names: [String]) -> [String] {
        let filtered = names.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        return Array(Set(filtered)).sorted()
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.filteredAlbums == rhs.filteredAlbums &&
            sourceScopedIDs(lhs.filteredAlbums) == sourceScopedIDs(rhs.filteredAlbums) &&
            sourceScopedIDs(lhs.studioAlbums) == sourceScopedIDs(rhs.studioAlbums) &&
            sourceScopedIDs(lhs.singlesAndEPs) == sourceScopedIDs(rhs.singlesAndEPs) &&
            lhs.filteredTracks == rhs.filteredTracks &&
            sourceScopedIDs(lhs.filteredTracks) == sourceScopedIDs(rhs.filteredTracks) &&
            lhs.favoritedTracks == rhs.favoritedTracks &&
            sourceScopedIDs(lhs.favoritedTracks) == sourceScopedIDs(rhs.favoritedTracks) &&
            lhs.availableGenres == rhs.availableGenres &&
            lhs.trackCount == rhs.trackCount
    }

    private static func sourceScopedIDs(_ albums: [Album]) -> [String] {
        albums.map(\.sourceScopedID)
    }

    private static func sourceScopedIDs(_ tracks: [Track]) -> [String] {
        tracks.map(\.sourceScopedID)
    }
}

@MainActor
@Observable
public final class ArtistDetailViewModel {
    public private(set) var artist: Artist
    public private(set) var albums: [Album] = [] {
        didSet { rebuildDisplaySnapshot() }
    }
    public private(set) var tracks: [Track] = [] {
        didSet { rebuildDisplaySnapshot() }
    }
    public private(set) var isLoading = false
    public private(set) var error: String?
    public var filterOptions: FilterOptions {
        didSet {
            rebuildDisplaySnapshot()
            FilterPersistence.save(filterOptions, for: "ArtistDetail")
        }
    }
    public private(set) var displaySnapshot: ArtistDetailDisplaySnapshot = .empty

    /// Rich metadata loaded on-demand from the single-item metadata endpoint
    public private(set) var artistDetail: ArtistDetail?
    /// Similar artists resolved to local library Artist objects (for navigation)
    public private(set) var resolvedSimilarArtists: [Artist] = []
    private var unfilteredSimilarArtists: [Artist] = []
    /// Whether detail metadata is still loading
    public private(set) var isLoadingDetail = false

    private let libraryRepository: LibraryRepositoryProtocol
    private let syncCoordinator: SyncCoordinator
    private let accountManager: AccountManager?
    private let visibilityStore: LibraryVisibilityStore?
    private let hiddenMediaStore: HiddenMediaStore
    private let includesHidden: Bool
    private var cancellables = Set<AnyCancellable>()
    @ObservationIgnored private var subscriptions: [StreamSubscription] = []
    @ObservationIgnored private var isStarted = false

    @ObservationIgnored private let libraryChanges: LibraryChanges?

    public init(
        artist: Artist,
        libraryRepository: LibraryRepositoryProtocol,
        syncCoordinator: SyncCoordinator,
        accountManager: AccountManager? = nil,
        visibilityStore: LibraryVisibilityStore? = nil,
        hiddenMediaStore: HiddenMediaStore? = nil,
        includesHidden: Bool = false,
        libraryChanges: LibraryChanges? = nil
    ) {
        self.libraryChanges = libraryChanges
        let hiddenMediaStore = hiddenMediaStore ?? .shared
        self.artist = artist
        self.libraryRepository = libraryRepository
        self.syncCoordinator = syncCoordinator
        self.accountManager = accountManager
        self.visibilityStore = visibilityStore
        self.hiddenMediaStore = hiddenMediaStore
        self.includesHidden = includesHidden
        self.filterOptions = FilterPersistence.load(for: "ArtistDetail")
    }

    /// Starts reloading on hidden-media, download, and metadata changes. Safe
    /// to call on every appearance.
    public func start() {
        guard !isStarted else { return }
        isStarted = true
        subscriptions.append(hiddenMediaStore.snapshots().dropFirst().observe(self) { model, _ in
            model.rebuildDisplaySnapshot()
                model.applySimilarArtistsVisibility()
        })
        if let visibilityStore {
            subscriptions.append(
                visibilityStore.snapshots().dropFirst().observe(self) { model, _ in
                    model.applySimilarArtistsVisibility()
                })
        }
        if let accountManager {
            subscriptions.append(
                accountManager.sourceConfigurations().dropFirst().observe(self) { model, _ in
                    model.applySimilarArtistsVisibility()
                })
        }

        // Re-fetch tracks when download state changes so offline dimming is accurate
        observeDownloadChanges()
        observeMetadataChanges()
    }

    public func loadAlbums() async {
        isLoading = true
        error = nil

        guard let sourceKey = artist.sourceCompositeKey,
              MediaSourceIdentity.parse(sourceKey) != nil else {
            if !albums.isEmpty { albums = [] }
            isLoading = false
            return
        }

        do {
            let cachedAlbums = try await libraryRepository.fetchAlbums(
                forArtist: artist.id,
                sourceCompositeKey: sourceKey
            )
            if !cachedAlbums.isEmpty {
                let nextAlbums = ArtistDetailAlbumCollections.sorted(cachedAlbums.map { Album(from: $0) })
                if albums != nextAlbums { albums = nextAlbums }
            }

            if !syncCoordinator.isOffline {
                EnsembleLogger.debug("ArtistDetailViewModel: Refreshing artist albums from API for source: \(sourceKey)")
                do {
                    let apiAlbums = try await syncCoordinator.getArtistAlbums(artistId: artist.id, sourceKey: sourceKey)
                    let mergedAlbums = ArtistDetailAlbumCollections.merged(local: albums, remote: apiAlbums)
                    if mergedAlbums != albums {
                        albums = mergedAlbums
                    }
                } catch {
                    if albums.isEmpty {
                        throw error
                    }
                    EnsembleLogger.debug("ArtistDetailViewModel: Artist album supplement failed for \(artist.sourceScopedID): \(error.localizedDescription)")
                }
            }
        } catch {
            EnsembleLogger.debug("ArtistDetailViewModel.loadAlbums error: \(error.localizedDescription)")
            self.error = error.localizedDescription
        }

        isLoading = false
    }

    public func loadTracks() async {
        guard let sourceKey = artist.sourceCompositeKey,
              MediaSourceIdentity.parse(sourceKey) != nil else {
            if !tracks.isEmpty { tracks = [] }
            return
        }

        do {
            let cachedTracks = try await libraryRepository.fetchTracks(
                forArtist: artist.id,
                sourceCompositeKey: sourceKey
            )
            if !cachedTracks.isEmpty {
                let nextTracks = cachedTracks.map { Track(from: $0) }
                if tracks != nextTracks { tracks = nextTracks }
            } else {
                EnsembleLogger.debug("ArtistDetailViewModel: Tracks not found locally, fetching from API for source: \(sourceKey)")
                let apiTracks = try await syncCoordinator.getArtistTracks(artistId: artist.id, sourceKey: sourceKey)
                if tracks != apiTracks { tracks = apiTracks }
            }
        } catch {
            EnsembleLogger.debug("ArtistDetailViewModel.loadTracks error: \(error.localizedDescription)")
            self.error = error.localizedDescription
        }
    }

    /// Loads rich artist metadata (genres, country, similar artists, styles) from the API
    public func loadArtistDetail() async {
        guard let sourceKey = artist.sourceCompositeKey else { return }
        isLoadingDetail = true

        do {
            let detail = try await syncCoordinator.getArtistDetail(artistId: artist.id, sourceKey: sourceKey)
            artistDetail = detail

            // Resolve similar artist names to local library Artist objects
            if let similarNames = detail?.similarArtists, !similarNames.isEmpty {
                await resolveSimilarArtists(names: similarNames)
            }
        } catch {
            EnsembleLogger.debug("ArtistDetailViewModel.loadArtistDetail error: \(error.localizedDescription)")
        }

        isLoadingDetail = false
    }

    // MARK: - Download Change Observation

    private func observeDownloadChanges() {
        subscriptions += ViewModelChangeObserver.observeDownloadChanges(from: libraryChanges, for: self) { model in
            await model.loadTracks()
        }
    }

    private func observeMetadataChanges() {
        subscriptions += ViewModelChangeObserver.observeMetadataChanges(from: libraryChanges, for: self) { model in
            await model.loadAlbums()
            await model.loadTracks()
        }
    }

    // MARK: - Similar Artist Resolution

    /// Looks up similar artist names against the local CoreData library
    /// so we can show artwork and enable navigation for artists the user has
    private func resolveSimilarArtists(names: [String]) async {
        var resolved: [Artist] = []
        for name in names {
            do {
                let results = try await libraryRepository.findArtistsByName(name, sourceCompositeKeys: nil)
                let exactMatches =
                    results
                    .map(Artist.init(from:))
                    .filter { $0.name.caseInsensitiveCompare(name) == .orderedSame }
                resolved.append(contentsOf: exactMatches)
            } catch {
                EnsembleLogger.debug("ArtistDetailViewModel: Failed to resolve similar artist '\(name)': \(error.localizedDescription)")
            }
        }
        unfilteredSimilarArtists = resolved
        applySimilarArtistsVisibility()
    }

    private func applySimilarArtistsVisibility() {
        let sourceConfiguration = accountManager?.sourceConfigurationSnapshot
        let activeSourceFilter = sourceConfiguration.flatMap {
            $0.hasAnySources || !$0.isAuthoritative ? $0 : nil
        }
        let enabledKeys =
            sourceConfiguration?.enabledSourceKeys
            ?? Set(unfilteredSimilarArtists.compactMap(\.sourceCompositeKey))
        let hiddenSourceKeys =
            visibilityStore?.effectiveHiddenSourceCompositeKeys(
                enabledSourceCompositeKeys: enabledKeys
            ) ?? []
        let hiddenMedia = includesHidden ? .empty : hiddenMediaStore.snapshot
        let visible = LibraryVisibilityFiltering.visibleArtists(
            unfilteredSimilarArtists,
            hiddenSourceCompositeKeys: hiddenSourceKeys,
            sourceConfiguration: activeSourceFilter,
            hiddenMedia: hiddenMedia
        )
        var seenNames = Set<String>()
        let deduplicated = visible.filter { seenNames.insert(DisplayArtist.normalizedName($0.name)).inserted }
        if resolvedSimilarArtists != deduplicated {
            resolvedSimilarArtists = deduplicated
        }
    }

    // MARK: - Filtered Collections

    /// Filtered albums based on current filter options
    public var filteredAlbums: [Album] {
        displaySnapshot.filteredAlbums
    }

    /// Filtered tracks based on current filter options
    public var filteredTracks: [Track] {
        displaySnapshot.filteredTracks
    }

    public var trackCount: Int {
        displaySnapshot.trackCount
    }

    /// Tracks favorited through their source provider.
    public var favoritedTracks: [Track] {
        displaySnapshot.favoritedTracks
    }

    private func rebuildDisplaySnapshot() {
        let visibleAlbums = includesHidden ? albums : albums.filter { !hiddenMediaStore.snapshot.isHidden($0) }
        let visibleTracks = includesHidden ? tracks : hiddenMediaStore.snapshot.visibleTracks(tracks)
        let next = ArtistDetailDisplaySnapshot(albums: visibleAlbums, tracks: visibleTracks, filterOptions: filterOptions)
        if displaySnapshot != next {
            displaySnapshot = next
        }
    }
}
