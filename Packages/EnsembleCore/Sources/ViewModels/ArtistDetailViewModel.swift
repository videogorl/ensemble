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
    public private(set) var resolvedSummary: String?
    public private(set) var pooledArtworkCandidates: [Artist]
    /// Similar artists resolved to local library Artist objects (for navigation)
    public private(set) var resolvedSimilarArtists: [Artist] = []
    private var unfilteredSimilarArtists: [Artist] = []
    /// Whether detail metadata is still loading
    public private(set) var isLoadingDetail = false

    private let constituentArtists: [Artist]
    private let libraryRepository: LibraryRepositoryProtocol
    private let syncCoordinator: SyncCoordinator
    private let accountManager: AccountManager?
    private let visibilityStore: LibraryVisibilityStore?
    private let hiddenMediaStore: HiddenMediaStore
    private let mergedAssetResolver: MergedAssetResolver?
    private let includesHidden: Bool
    private var cancellables = Set<AnyCancellable>()
    private var detailLoadGeneration: UInt64 = 0
    private var hasRequestedDetail = false
    @ObservationIgnored private var detailRefreshTask: Task<Void, Never>?
    @ObservationIgnored private var subscriptions: [StreamSubscription] = []
    @ObservationIgnored private var isStarted = false

    @ObservationIgnored private let libraryChanges: LibraryChanges?

    public init(
        artist: Artist,
        constituentArtists: [Artist]? = nil,
        libraryRepository: LibraryRepositoryProtocol,
        syncCoordinator: SyncCoordinator,
        accountManager: AccountManager? = nil,
        visibilityStore: LibraryVisibilityStore? = nil,
        hiddenMediaStore: HiddenMediaStore? = nil,
        mergedAssetResolver: MergedAssetResolver? = nil,
        includesHidden: Bool = false,
        libraryChanges: LibraryChanges? = nil
    ) {
        self.libraryChanges = libraryChanges
        let hiddenMediaStore = hiddenMediaStore ?? .shared
        let resolvedConstituents =
            constituentArtists.flatMap { $0.isEmpty ? nil : $0 } ?? [artist]
        self.artist = artist
        self.constituentArtists = resolvedConstituents
        self.libraryRepository = libraryRepository
        self.syncCoordinator = syncCoordinator
        self.accountManager = accountManager
        self.visibilityStore = visibilityStore
        self.hiddenMediaStore = hiddenMediaStore
        self.mergedAssetResolver = mergedAssetResolver
        self.includesHidden = includesHidden
        self.filterOptions = FilterPersistence.load(for: "ArtistDetail")
        self.resolvedSummary = Self.firstSummary(in: resolvedConstituents)
        self.pooledArtworkCandidates =
            DisplayArtist(
                id: artist.sourceScopedID,
                name: artist.name,
                artists: resolvedConstituents
            ).artworkCandidates
    }

    /// Starts reloading on hidden-media, download, and metadata changes. Safe
    /// to call on every appearance.
    public func start() {
        guard !isStarted else { return }
        isStarted = true
        subscriptions.append(hiddenMediaStore.snapshots().dropFirst().observe(self) { model, _ in
            model.rebuildDisplaySnapshot()
                model.handleVisibilityOrPoolChange()
        })
        if let mergedAssetResolver {
            subscriptions += mergedAssetResolver.observePoolChanges(for: self) { model in
                model.handleVisibilityOrPoolChange()
            }
        } else {
            if let visibilityStore {
                subscriptions.append(
                    visibilityStore.snapshots().dropFirst().observe(self) { model, _ in
                        model.handleVisibilityOrPoolChange()
                    })
            }
            if let accountManager {
                subscriptions.append(
                    accountManager.sourceConfigurations().dropFirst().observe(self) { model, _ in
                        model.handleVisibilityOrPoolChange()
                    })
            }
        }

        // Re-fetch tracks when download state changes so offline dimming is accurate
        observeDownloadChanges()
        observeMetadataChanges()
    }

    private func handleVisibilityOrPoolChange() {
        applySimilarArtistsVisibility()
        guard !includesHidden else { return }

        detailLoadGeneration &+= 1
        detailRefreshTask?.cancel()
        artistDetail = nil

        let visibleConstituents = filterVisibleArtists(constituentArtists)
        let orderedConstituents =
            mergedAssetResolver?.orderedArtists(
                visibleConstituents,
                preferredFallbackSourceKey: artist.sourceCompositeKey
            ) ?? visibleConstituents
        resolvedSummary = Self.firstSummary(in: orderedConstituents)
        pooledArtworkCandidates =
            orderedConstituents.isEmpty
            ? []
            : DisplayArtist(
                id: artist.sourceScopedID,
                name: artist.name,
                artists: orderedConstituents
            ).artworkCandidates

        if hasRequestedDetail {
            detailRefreshTask = Task { [weak self] in
                await self?.loadArtistDetail()
            }
        }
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

    public func loadArtistDetail() async {
        hasRequestedDetail = true
        let generation = detailLoadGeneration
        isLoadingDetail = true
        defer { isLoadingDetail = false }

        var combined: [Artist] = includesHidden ? constituentArtists : filterVisibleArtists(constituentArtists)
        if !includesHidden,
            let mergedAssetResolver,
            let sourceKey = artist.sourceCompositeKey
        {
            let visiblePeers = await mergedAssetResolver.resolveVisibleMatchingArtists(
                artistID: artist.id,
                artistName: artist.name,
                sourceKey: sourceKey
            )
            guard !Task.isCancelled, generation == detailLoadGeneration else { return }
            var seenIDs = Set(combined.map(\.sourceScopedID))
            for peer in visiblePeers where seenIDs.insert(peer.sourceScopedID).inserted {
                combined.append(peer)
            }
        }

        let candidates: [Artist]
        if let mergedAssetResolver, !includesHidden {
            candidates = mergedAssetResolver.orderedArtists(
                combined,
                preferredFallbackSourceKey: artist.sourceCompositeKey
            )
        } else {
            candidates = combined
        }

        guard !Task.isCancelled, generation == detailLoadGeneration else { return }
        let nextSummary = Self.firstSummary(in: candidates)
        if resolvedSummary != nextSummary {
            resolvedSummary = nextSummary
        }
        let nextArtworkCandidates =
            candidates.isEmpty
            ? []
            : DisplayArtist(
                id: artist.sourceScopedID,
                name: artist.name,
                artists: candidates
            ).artworkCandidates
        if pooledArtworkCandidates != nextArtworkCandidates {
            pooledArtworkCandidates = nextArtworkCandidates
        }

        guard !candidates.isEmpty else {
            artistDetail = nil
            unfilteredSimilarArtists = []
            resolvedSimilarArtists = []
            return
        }

        var mergedCountry: String?
        var mergedGenres: [String] = []
        var seenGenres = Set<String>()
        var mergedStyles: [String] = []
        var seenStyles = Set<String>()
        var mergedSimilar: [String] = []
        var seenSimilar = Set<String>()
        var foundAnyDetail = false

        for candidate in candidates {
            guard !Task.isCancelled, generation == detailLoadGeneration else { return }
            guard let sourceKey = candidate.sourceCompositeKey else { continue }
            do {
                guard
                    let detail = try await syncCoordinator.getArtistDetail(
                        artistId: candidate.id,
                        sourceKey: sourceKey
                    )
                else {
                    continue
                }
                guard !Task.isCancelled, generation == detailLoadGeneration else { return }
                foundAnyDetail = true
                if mergedCountry == nil,
                    let country = detail.country?.trimmingCharacters(in: .whitespacesAndNewlines),
                    !country.isEmpty
                {
                    mergedCountry = country
                }
                for genre in detail.genres {
                    let key = genre.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    if !key.isEmpty, seenGenres.insert(key).inserted {
                        mergedGenres.append(genre)
                    }
                }
                for style in detail.styles {
                    let key = style.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    if !key.isEmpty, seenStyles.insert(key).inserted {
                        mergedStyles.append(style)
                    }
                }
                for similar in detail.similarArtists {
                    let key = DisplayArtist.normalizedName(similar)
                    if !key.isEmpty, seenSimilar.insert(key).inserted {
                        mergedSimilar.append(similar)
                    }
                }
                if mergedCountry != nil, !mergedGenres.isEmpty, !mergedSimilar.isEmpty {
                    break
                }
            } catch {
                EnsembleLogger.debug(
                    "ArtistDetailViewModel.loadArtistDetail error for \(candidate.sourceScopedID): \(error.localizedDescription)"
                )
            }
        }

        guard !Task.isCancelled, generation == detailLoadGeneration else { return }
        if foundAnyDetail {
            artistDetail = ArtistDetail(
                genres: mergedGenres,
                country: mergedCountry,
                similarArtists: mergedSimilar,
                styles: mergedStyles,
                artistName: artist.name
            )
            if !mergedSimilar.isEmpty {
                await resolveSimilarArtists(names: mergedSimilar, generation: generation)
            } else {
                unfilteredSimilarArtists = []
                resolvedSimilarArtists = []
            }
        } else {
            artistDetail = nil
            unfilteredSimilarArtists = []
            resolvedSimilarArtists = []
        }
    }

    private static func firstSummary(in artists: [Artist]) -> String? {
        artists.lazy
            .compactMap { $0.summary?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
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
    private func resolveSimilarArtists(names: [String], generation: UInt64) async {
        var resolved: [Artist] = []
        for name in names {
            guard !Task.isCancelled, generation == detailLoadGeneration else { return }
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
        guard !Task.isCancelled, generation == detailLoadGeneration else { return }
        unfilteredSimilarArtists = resolved
        applySimilarArtistsVisibility()
    }

    private func applySimilarArtistsVisibility() {
        let visible = filterVisibleArtists(unfilteredSimilarArtists)
        var seenNames = Set<String>()
        let deduplicated = visible.filter { seenNames.insert(DisplayArtist.normalizedName($0.name)).inserted }
        if resolvedSimilarArtists != deduplicated {
            resolvedSimilarArtists = deduplicated
        }
    }

    private func filterVisibleArtists(_ artists: [Artist]) -> [Artist] {
        let sourceConfiguration = accountManager?.sourceConfigurationSnapshot
        let activeSourceFilter = sourceConfiguration.flatMap {
            $0.hasAnySources || !$0.isAuthoritative ? $0 : nil
        }
        let enabledKeys =
            sourceConfiguration?.enabledSourceKeys
            ?? Set(artists.compactMap(\.sourceCompositeKey))
        let hiddenSourceKeys =
            visibilityStore?.effectiveHiddenSourceCompositeKeys(
                enabledSourceCompositeKeys: enabledKeys
            ) ?? []
        let hiddenMedia = includesHidden ? .empty : hiddenMediaStore.snapshot
        return LibraryVisibilityFiltering.visibleArtists(
            artists,
            hiddenSourceCompositeKeys: hiddenSourceKeys,
            sourceConfiguration: activeSourceFilter,
            hiddenMedia: hiddenMedia
        )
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
