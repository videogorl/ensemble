import Combine
import EnsemblePersistence
import EnsembleSupport
import Foundation
import Observation

public struct MergedArtistSourceSection: Identifiable, Equatable, Sendable {
    public let id: String
    public let artist: Artist
    public let sourceTitle: String
    public let sourceSubtitle: String
    public let albums: [Album]
    public let tracks: [Track]

    public init(
        artist: Artist,
        sourceTitle: String,
        sourceSubtitle: String,
        albums: [Album],
        tracks: [Track]
    ) {
        self.id = artist.sourceScopedID
        self.artist = artist
        self.sourceTitle = sourceTitle
        self.sourceSubtitle = sourceSubtitle
        self.albums = albums
        self.tracks = tracks
    }
}

@MainActor
@Observable
public final class MergedArtistDetailViewModel {
    public private(set) var displayArtist: DisplayArtist
    public private(set) var sourceSections: [MergedArtistSourceSection] = [] {
        didSet { rebuildDisplaySnapshots() }
    }
    public private(set) var visibleSourceSections: [MergedArtistSourceSection] = []
    public private(set) var isLoading = false
    public private(set) var error: String?
    public var filterOptions: FilterOptions {
        didSet {
            rebuildDisplaySnapshots()
            FilterPersistence.save(filterOptions, for: "MergedArtistDetail-\(displayArtist.id)")
        }
    }
    public private(set) var displaySnapshot: ArtistDetailDisplaySnapshot = .empty

    private let libraryRepository: LibraryRepositoryProtocol
    private let syncCoordinator: SyncCoordinator
    private let accountManager: AccountManager
    private let visibleCatalogPool: VisibleCatalogPool
    private let settingsManager: SettingsManager
    private let includesHidden: Bool
    private var cancellables = Set<AnyCancellable>()
    private var peerRefreshGeneration: UInt64 = 0
    @ObservationIgnored private var peerRefreshTask: Task<Void, Never>?
    @ObservationIgnored private var subscriptions: [StreamSubscription] = []
    @ObservationIgnored private var isStarted = false

    @ObservationIgnored private let libraryChanges: LibraryChanges?

    public init(
        displayArtist: DisplayArtist,
        libraryRepository: LibraryRepositoryProtocol,
        syncCoordinator: SyncCoordinator,
        accountManager: AccountManager,
        visibilityStore: LibraryVisibilityStore? = nil,
        hiddenMediaStore: HiddenMediaStore? = nil,
        settingsManager: SettingsManager? = nil,
        includesHidden: Bool = false,
        libraryChanges: LibraryChanges? = nil
    ) {
        self.libraryChanges = libraryChanges
        let hiddenMediaStore = hiddenMediaStore ?? .shared
        self.displayArtist = displayArtist
        self.libraryRepository = libraryRepository
        self.syncCoordinator = syncCoordinator
        self.accountManager = accountManager
        self.visibleCatalogPool = VisibleCatalogPool(
            libraryRepository: libraryRepository,
            accountManager: accountManager,
            visibilityStore: visibilityStore,
            hiddenMediaStore: hiddenMediaStore
        )
        self.settingsManager = settingsManager ?? SettingsManager()
        self.includesHidden = includesHidden
        self.filterOptions = FilterPersistence.load(for: "MergedArtistDetail-\(displayArtist.id)")
    }

    public func start() {
        guard !isStarted else { return }
        isStarted = true
        subscriptions += visibleCatalogPool.observeChanges(for: self) { model in
            model.rebuildDisplaySnapshots()
            model.scheduleVisiblePeerRefresh()
        }
        subscriptions.append(
            settingsManager.snapshots()
                .map(\.mergingPreferences.preferredSourceKeys)
                .removeDuplicates()
                .dropFirst()
                .observe(self) { model, _ in
                    model.rebuildDisplaySnapshots()
                })
        observeReloadTriggers()
    }

    private func scheduleVisiblePeerRefresh() {
        guard !includesHidden else { return }
        peerRefreshGeneration &+= 1
        let generation = peerRefreshGeneration
        peerRefreshTask?.cancel()
        peerRefreshTask = Task { [weak self] in
            await self?.refreshVisiblePeers(generation: generation)
        }
    }

    private func refreshVisiblePeers(generation: UInt64) async {
        let normalizedTarget = DisplayArtist.normalizedName(displayArtist.name)
        guard !normalizedTarget.isEmpty else { return }
        guard let visibleArtists = try? await visibleCatalogPool.fetchVisibleArtists(includesHidden: includesHidden)
        else {
            return
        }
        guard !Task.isCancelled, generation == peerRefreshGeneration else { return }
        let matchingPeers = visibleArtists.filter {
            DisplayArtist.normalizedName($0.name) == normalizedTarget
        }
        guard !matchingPeers.isEmpty else { return }

        let loadedIDs = Set(sourceSections.map(\.id))
        let missingPeers = matchingPeers.filter { !loadedIDs.contains($0.sourceScopedID) }
        guard !missingPeers.isEmpty else { return }

        var fetchedSections: [MergedArtistSourceSection] = []
        for peer in missingPeers {
            guard !Task.isCancelled, generation == peerRefreshGeneration else { return }
            let (section, _) = await loadSection(for: peer)
            guard !Task.isCancelled, generation == peerRefreshGeneration else { return }
            fetchedSections.append(section)
        }
        guard !Task.isCancelled, generation == peerRefreshGeneration else { return }
        mergeSections(fetchedSections)
    }

    private func observeReloadTriggers() {
        subscriptions += ViewModelChangeObserver.observeDownloadAndMetadataChanges(from: libraryChanges, for: self) { model in
            await model.load()
        }
    }

    public func load() async {
        isLoading = true
        error = nil
        let startPeerGeneration = peerRefreshGeneration

        var targetArtists = displayArtist.artists
        if !includesHidden,
            let visibleArtists = try? await visibleCatalogPool.fetchVisibleArtists(includesHidden: false)
        {
            let normalizedTarget = DisplayArtist.normalizedName(displayArtist.name)
            var seenIDs = Set(targetArtists.map(\.sourceScopedID))
            for peer in visibleArtists where DisplayArtist.normalizedName(peer.name) == normalizedTarget {
                if seenIDs.insert(peer.sourceScopedID).inserted {
                    targetArtists.append(peer)
                }
            }
        }

        var sections: [MergedArtistSourceSection] = []
        sections.reserveCapacity(targetArtists.count)
        var lastError: Error?

        for artist in targetArtists {
            let (section, sectionError) = await loadSection(for: artist)
            sections.append(section)
            if let sectionError {
                lastError = sectionError
            }
        }

        mergeSections(sections)
        if sourceSections.allSatisfy({ $0.albums.isEmpty && $0.tracks.isEmpty }), let lastError {
            self.error = lastError.localizedDescription
        }

        isLoading = false
        if peerRefreshGeneration != startPeerGeneration {
            scheduleVisiblePeerRefresh()
        }
    }

    private func loadSection(for artist: Artist) async -> (MergedArtistSourceSection, Error?) {
        var loadedAlbums: [Album] = []
        var loadedTracks: [Track] = []
        var sectionError: Error?

        do {
            loadedAlbums = try await albums(for: artist)
        } catch {
            sectionError = error
        }

        do {
            loadedTracks = try await tracks(for: artist)
        } catch {
            if sectionError == nil {
                sectionError = error
            }
        }

        let sourceDisplay = sourceDisplay(for: artist)
        let section = MergedArtistSourceSection(
            artist: artist,
            sourceTitle: sourceDisplay.title,
            sourceSubtitle: sourceDisplay.subtitle,
            albums: loadedAlbums,
            tracks: loadedTracks
        )
        return (section, loadedAlbums.isEmpty && loadedTracks.isEmpty ? sectionError : nil)
    }

    private func mergeSections(_ incoming: [MergedArtistSourceSection]) {
        var merged = sourceSections
        for section in incoming {
            if let existingIndex = merged.firstIndex(where: { $0.id == section.id }) {
                merged[existingIndex] = section
            } else {
                merged.append(section)
            }
        }
        if sourceSections != merged {
            sourceSections = merged
        }
    }

    public var tracks: [Track] {
        visibleSourceSections.flatMap(\.tracks)
    }

    public var albums: [Album] {
        visibleSourceSections.flatMap(\.albums)
    }

    public var filteredAlbums: [Album] {
        displaySnapshot.filteredAlbums
    }

    public var filteredTracks: [Track] {
        displaySnapshot.filteredTracks
    }

    public var trackCount: Int {
        displaySnapshot.trackCount
    }

    public var favoritedTracks: [Track] {
        displaySnapshot.favoritedTracks
    }

    public var availableGenres: [String] {
        displaySnapshot.availableGenres
    }

    private func rebuildDisplaySnapshots() {
        var filteredEntries: [(section: MergedArtistSourceSection, rawAlbums: [Album], rawTracks: [Track])] = []
        for section in sourceSections {
            if !includesHidden,
                visibleCatalogPool.filterArtists([section.artist], includesHidden: false).isEmpty
            {
                continue
            }
            let sectionAlbums = visibleCatalogPool.filterAlbums(section.albums, includesHidden: includesHidden)
            let sectionTracks = visibleCatalogPool.filterTracks(section.tracks, includesHidden: includesHidden)
            let snapshot = ArtistDetailDisplaySnapshot(
                albums: sectionAlbums,
                tracks: sectionTracks,
                filterOptions: filterOptions
            )
            let visibleSection = MergedArtistSourceSection(
                artist: section.artist,
                sourceTitle: section.sourceTitle,
                sourceSubtitle: section.sourceSubtitle,
                albums: snapshot.filteredAlbums,
                tracks: snapshot.filteredTracks
            )
            filteredEntries.append((visibleSection, sectionAlbums, sectionTracks))
        }
        let orderedEntries = settingsManager.mergingPreferences.ordered(
            filteredEntries,
            sourceKey: \.section.artist.sourceCompositeKey
        )
        let orderedSections = orderedEntries.map(\.section)
        if visibleSourceSections != orderedSections {
            visibleSourceSections = orderedSections
        }

        let allAlbums = orderedEntries.flatMap(\.rawAlbums)
        let allTracks = orderedEntries.flatMap(\.rawTracks)
        let nextDisplay = ArtistDetailDisplaySnapshot(
            albums: allAlbums,
            tracks: allTracks,
            filterOptions: filterOptions
        )
        if displaySnapshot != nextDisplay {
            displaySnapshot = nextDisplay
        }
    }

    private func albums(for artist: Artist) async throws -> [Album] {
        guard let sourceKey = artist.sourceCompositeKey,
              MediaSourceIdentity.parse(sourceKey) != nil else { return [] }
        let cached = try await libraryRepository.fetchAlbums(forArtist: artist.id, sourceCompositeKey: sourceKey)
        let localAlbums = ArtistDetailAlbumCollections.sorted(cached.map { Album(from: $0) })
        if !cached.isEmpty {
            if MediaSourceIdentity.sourceType(from: sourceKey)?.capabilities.supportsRemoteArtistAlbumSupplement
                == false
            {
                return localAlbums
            }
            if syncCoordinator.isOffline {
                return localAlbums
            }

            do {
                let remoteAlbums = try await syncCoordinator.getArtistAlbums(artistId: artist.id, sourceKey: sourceKey)
                return ArtistDetailAlbumCollections.merged(local: localAlbums, remote: remoteAlbums)
            } catch {
                EnsembleLogger.debug("MergedArtistDetailViewModel: Artist album supplement failed for \(artist.sourceScopedID): \(error.localizedDescription)")
                return localAlbums
            }
        }
        return ArtistDetailAlbumCollections.sorted(try await syncCoordinator.getArtistAlbums(artistId: artist.id, sourceKey: sourceKey))
    }

    private func tracks(for artist: Artist) async throws -> [Track] {
        guard let sourceKey = artist.sourceCompositeKey,
              MediaSourceIdentity.parse(sourceKey) != nil else { return [] }
        let cached = try await libraryRepository.fetchTracks(forArtist: artist.id, sourceCompositeKey: sourceKey)
        if !cached.isEmpty {
            return cached.map { Track(from: $0) }
        }
        return try await syncCoordinator.getArtistTracks(artistId: artist.id, sourceKey: sourceKey)
    }

    private func sourceDisplay(for artist: Artist) -> (title: String, subtitle: String) {
        guard let presentation = accountManager.sourcePresentation(for: artist.sourceCompositeKey) else {
            return ("Unknown Library", "Unknown Source")
        }
        return (
            presentation.libraryName,
            "\(presentation.serverName) · \(presentation.accountName)"
        )
    }
}
