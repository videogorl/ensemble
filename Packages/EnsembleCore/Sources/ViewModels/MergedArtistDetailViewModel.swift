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
    private enum Supplement {
        case albums(sectionID: String, [Album])
        case tracks(sectionID: String, [Track])
        case failed(Error)
    }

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
    private var loadGeneration: UInt64 = 0
    @ObservationIgnored private var remoteContent: [String: (albums: [Album], tracks: [Track])] = [:]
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
        let startLoadGeneration = loadGeneration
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

        await loadSections(for: missingPeers) {
            generation == self.peerRefreshGeneration && startLoadGeneration == self.loadGeneration
        }
    }

    private func observeReloadTriggers() {
        subscriptions += ViewModelChangeObserver.observeDownloadAndMetadataChanges(from: libraryChanges, for: self) { model in
            await model.load()
        }
    }

    public func load() async {
        loadGeneration &+= 1
        let generation = loadGeneration
        isLoading = !hasContent
        error = nil
        defer {
            if generation == loadGeneration { isLoading = false }
        }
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

        await loadSections(for: targetArtists, reportsErrors: true) {
            generation == self.loadGeneration
        }
        guard !Task.isCancelled, generation == loadGeneration else { return }
        if peerRefreshGeneration != startPeerGeneration {
            scheduleVisiblePeerRefresh()
        }
    }

    private var hasContent: Bool {
        sourceSections.contains { !$0.albums.isEmpty || !$0.tracks.isEmpty }
    }

    private func loadSections(
        for artists: [Artist],
        reportsErrors: Bool = false,
        isCurrent: () -> Bool
    ) async {
        var localSections: [MergedArtistSourceSection] = []
        var lastError: Error?
        for artist in artists {
            guard !Task.isCancelled, isCurrent() else { return }
            let (section, sectionError) = await loadLocalSection(for: artist)
            if let sectionError { lastError = sectionError }
            localSections.append(section)
        }
        guard !Task.isCancelled, isCurrent() else { return }
        mergeSections(localSections.map(withRemoteContent))
        if hasContent { isLoading = false }

        await withTaskGroup(of: Supplement.self) { group in
            for section in localSections {
                let artist = section.artist
                guard !syncCoordinator.isOffline, let sourceKey = artist.sourceCompositeKey,
                    let sourceType = MediaSourceIdentity.sourceType(from: sourceKey)
                else { continue }
                if section.albums.isEmpty || sourceType.capabilities.supportsRemoteArtistAlbumSupplement {
                    group.addTask { [syncCoordinator] in
                        do {
                            return .albums(
                                sectionID: section.id,
                                try await syncCoordinator.getArtistAlbums(
                                    artistId: artist.id, sourceKey: sourceKey
                                ))
                        } catch {
                            return .failed(error)
                        }
                    }
                }
                if section.tracks.isEmpty {
                    group.addTask { [syncCoordinator] in
                        do {
                            return .tracks(
                                sectionID: section.id,
                                try await syncCoordinator.getArtistTracks(
                                    artistId: artist.id, sourceKey: sourceKey
                                ))
                        } catch {
                            return .failed(error)
                        }
                    }
                }
            }
            let sections = Dictionary(localSections.map { ($0.id, $0) }, uniquingKeysWith: { _, newest in newest })
            for await supplement in group {
                guard !Task.isCancelled, isCurrent() else {
                    group.cancelAll()
                    return
                }
                switch supplement {
                case .albums(let sectionID, let albums):
                    remoteContent[sectionID, default: ([], [])].albums = albums
                    if let section = sections[sectionID] { mergeSections([withRemoteContent(section)]) }
                case .tracks(let sectionID, let tracks):
                    remoteContent[sectionID, default: ([], [])].tracks = tracks
                    if let section = sections[sectionID] { mergeSections([withRemoteContent(section)]) }
                case .failed(let failure):
                    lastError = failure
                    EnsembleLogger.debug(
                        "MergedArtistDetailViewModel: Artist supplement failed: \(failure.localizedDescription)")
                }
                if hasContent { isLoading = false }
            }
        }
        if reportsErrors, !Task.isCancelled, isCurrent(), !hasContent {
            error = lastError?.localizedDescription
        }
    }

    private func loadLocalSection(for artist: Artist) async -> (MergedArtistSourceSection, Error?) {
        var loadedAlbums: [Album] = []
        var loadedTracks: [Track] = []
        var sectionError: Error?

        if let sourceKey = artist.sourceCompositeKey, MediaSourceIdentity.parse(sourceKey) != nil {
            do {
                let cached = try await libraryRepository.fetchAlbums(
                    forArtist: artist.id, sourceCompositeKey: sourceKey)
                loadedAlbums = ArtistDetailAlbumCollections.sorted(cached.map { Album(from: $0) })
            } catch {
                sectionError = error
            }
            do {
                let cached = try await libraryRepository.fetchTracks(
                    forArtist: artist.id, sourceCompositeKey: sourceKey)
                loadedTracks = cached.map { Track(from: $0) }
            } catch {
                sectionError = sectionError ?? error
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

    private func withRemoteContent(_ section: MergedArtistSourceSection) -> MergedArtistSourceSection {
        guard let remote = remoteContent[section.id] else { return section }
        return MergedArtistSourceSection(
            artist: section.artist, sourceTitle: section.sourceTitle, sourceSubtitle: section.sourceSubtitle,
            albums: ArtistDetailAlbumCollections.merged(local: section.albums, remote: remote.albums),
            tracks: section.tracks.isEmpty ? remote.tracks : section.tracks
        )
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
