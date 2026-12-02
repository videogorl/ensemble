import AsyncAlgorithms
import EnsembleCloud
import EnsembleSupport
import Foundation
import Observation

/// A Shared Playlist's page. Rows come from the service's saved copy, in date-added order, and each song plays
/// from the copy `CloudPlaylistResolver` picks for this device. Nothing about the choice is saved: it is made
/// again when the page opens and whenever one of design section 3.3's changes happens.
@MainActor
@Observable
public final class CloudPlaylistDetailViewModel: MediaDetailViewModelProtocol {
    public enum State: Equatable {
        case loading
        case loaded
        /// The playlist isn't saved on this device, or its account is no longer current.
        case failed
    }

    /// Shown for a song none of this device's sources has.
    static let notInLibrariesReason = "Not in your libraries"

    public let playlistID: UUID
    public private(set) var title = ""
    public private(set) var state: State = .loading
    /// The account generation these rows were read under; edits pass it back.
    public private(set) var generation: Int?
    /// The generation `items` were published under. Removing a row passes this, never a newer one.
    public private(set) var itemsGeneration: Int?
    /// One snapshot: a `PlaylistItem` per song, its ID the record name.
    public private(set) var items: [PlaylistItem] = []
    public private(set) var tracks: [Track] = [] {
        didSet { updateDerivedTrackState() }
    }
    public private(set) var filteredTracks: [Track] = []
    /// The record name of each filtered row, in the same order. Rows carry it so an action never looks a song up by position.
    public private(set) var filteredRowIDs: [String] = []
    public private(set) var totalDuration = "0 min"
    public private(set) var isLoading = true
    public private(set) var hasLoadedTracks = false
    public private(set) var error: String?
    public var filterOptions: FilterOptions {
        didSet {
            updateDerivedTrackState()
            FilterPersistence.save(filterOptions, for: "CloudPlaylistDetail")
        }
    }

    public let service: CloudPlaylistService
    /// The row playing now, so a song held twice highlights only the copy that was started.
    public let playingRow = CloudPlaylistPlayingRow()
    private let context: CloudPlaylistResolverContext
    private let zone: String
    private var hasRefreshed = false
    /// This page instance, so another visible Shared Playlist screen can't hide it from the Mac's periodic fetch.
    private let surfaceID = UUID()

    // What the rows were chosen from.
    private var snapshotItems: [CloudPlaylistSnapshot.Item] = []
    private var queries: [TrackCopyQuery] = []
    private var rows: [[Track]] = []
    private var eligibility: CloudPlaylistResolver.Eligibility?

    /// Work waiting for the current pass. Passes run one at a time and loop until nothing is waiting.
    private struct Work: OptionSet {
        let rawValue: Int
        /// Read the saved copy again.
        static let snapshot = Work(rawValue: 1)
        /// Check eligibility again; the candidate rows are read again only if the usable sources changed.
        static let eligibility = Work(rawValue: 2)
        /// The library changed: read the candidate rows again.
        static let rows = Work(rawValue: 4)
        /// Choose again from the rows already read.
        static let choose = Work(rawValue: 8)
    }
    private var pending: Work = []
    private var isWorking = false
    @ObservationIgnored private var subscriptions: [StreamSubscription] = []
    @ObservationIgnored private var isStarted = false

    private let accountManager: AccountManager
    private let visibilityStore: LibraryVisibilityStore
    private let settingsManager: SettingsManager
    private let availabilityResolver: TrackAvailabilityResolver
    private let libraryChanges: LibraryChanges?

    public init(
        playlistID: UUID,
        service: CloudPlaylistService,
        context: CloudPlaylistResolverContext,
        accountManager: AccountManager,
        visibilityStore: LibraryVisibilityStore,
        settingsManager: SettingsManager,
        availabilityResolver: TrackAvailabilityResolver,
        libraryChanges: LibraryChanges?
    ) {
        self.playlistID = playlistID
        self.service = service
        self.context = context
        self.accountManager = accountManager
        self.visibilityStore = visibilityStore
        self.settingsManager = settingsManager
        self.availabilityResolver = availabilityResolver
        self.libraryChanges = libraryChanges
        zone = CloudPlaylistRecord.zoneName(for: playlistID)
        filterOptions = FilterPersistence.load(for: "CloudPlaylistDetail")
    }

    // MARK: - Lifecycle

    /// Starts watching what changes the choice. Safe to call on every appearance.
    public func start() {
        guard !isStarted else { return }
        isStarted = true
        // The first value of each stream is the current state, which `loadTracks` already reads.
        subscriptions.append(accountManager.sourceConfigurations().dropFirst().observe(self) { model, _ in
            await model.run(.eligibility)
        })
        subscriptions.append(visibilityStore.snapshots().dropFirst().observe(self) { model, _ in
            await model.run(.eligibility)
        })
        subscriptions.append(settingsManager.snapshots().map(\.mergingPreferences).removeDuplicates().dropFirst().observe(self) { model, _ in
            await model.run(.choose)
        })
        subscriptions.append(availabilityResolver.availabilityGenerations().dropFirst().observe(self) { model, _ in
            await model.run(.choose)
        })
        subscriptions.append(context.subscriptionChanges().observe(self) { model, _ in
            await model.run(.eligibility)
        })
        if let libraryChanges {
            subscriptions.append(libraryChanges.events([.catalogChanged, .libraryDataCleared]).debounce(for: .milliseconds(300)).observe(self) { model, _ in
                await model.run(.rows)
            })
        }
    }

    /// The page is visible: fetch once and keep the Mac's periodic fetch running.
    public func appeared() async {
        service.setSurface(.detail, visible: true, id: surfaceID)
        await loadTracks()
        await service.refresh(.playlistOpened)
        hasRefreshed = true
        await loadTracks()
    }

    public func disappeared() {
        service.setSurface(.detail, visible: false, id: surfaceID)
    }

    /// Reads the saved copy and checks eligibility, which authorization changes while the app is away.
    public func loadTracks() async {
        await run([.snapshot, .eligibility])
    }

    /// The service reread its saved copy. Copies are chosen again only if the songs changed.
    public func savedCopyChanged() async {
        await run(.snapshot)
    }

    // MARK: - Passes

    private func run(_ work: Work) async {
        pending.formUnion(work)
        guard !isWorking else { return }
        isWorking = true
        defer { isWorking = false }
        while !pending.isEmpty {
            let current = pending
            pending = []
            await perform(current)
        }
    }

    private func perform(_ work: Work) async {
        var work = work
        if work.contains(.snapshot) {
            guard let changed = await readSnapshot() else { return }
            // The songs are the same: the choice stands, and nothing is read or chosen again.
            if !changed && work == .snapshot { return }
        }
        guard let generation else { return }

        if work.contains(.snapshot) && rows.count != queries.count { work.insert(.rows) }
        if work.isDisjoint(with: [.snapshot, .eligibility, .rows]), eligibility != nil {
            publishChoice()
            return
        }
        let next = await context.eligibility()
        guard service.generation == generation else { return }
        if work.contains(.rows) || next.sourceKeys != eligibility?.sourceKeys {
            do {
                let read = try await context.rows(for: queries, sourceKeys: next.sourceKeys)
                guard service.generation == generation, read.count == queries.count else { return }
                rows = read
            } catch is CancellationError {
                return
            } catch {
                EnsembleLogger.error("[CloudPlaylist] reading library rows failed: \(error)")
                rows = queries.map { _ in [] }
            }
        }
        eligibility = next
        publishChoice()
    }

    /// Reads the saved copy. Returns nil when there is nothing to publish: the copy is missing or the account
    /// moved on while reading. Otherwise whether the songs (or the account) changed; only then do the queries
    /// rebuild and the rows reset.
    private func readSnapshot() async -> Bool? {
        guard let (snapshot, readGeneration) = await service.playlist(zone: zone),
              service.generation == readGeneration else {
            // The account may have changed, or the copy isn't here (yet): never keep showing old rows.
            if hasRefreshed || state == .loaded { markFailed() }
            return nil
        }
        title = snapshot.summary.title ?? "Shared Playlist"
        let changed = readGeneration != generation || snapshot.items != snapshotItems
        generation = readGeneration
        if changed {
            snapshotItems = snapshot.items
            queries = snapshot.items.map { TrackCopyQuery($0.value) }
            rows = []
        }
        state = .loaded
        return changed
    }

    private func markFailed() {
        title = ""
        generation = nil
        snapshotItems = []
        queries = []
        rows = []
        itemsGeneration = nil
        items = []
        tracks = []
        state = .failed
        isLoading = false
        hasLoadedTracks = true
    }

    /// Steps 1, 2 and 4 of design 3.2 for every song. A song with no copy gets the step 5 placeholder.
    private func publishChoice() {
        guard let eligibility, rows.count == queries.count else { return }
        let chosen = zip(snapshotItems, queries).enumerated().map { index, pair -> PlaylistItem in
            let (item, query) = pair
            let track = context.resolve(query, rows: rows[index], eligibility: eligibility).track
                ?? Self.placeholder(recordName: item.recordName, query: query)
            return PlaylistItem(id: item.recordName, playlistItemID: item.recordName, track: track)
        }
        if items != chosen || itemsGeneration != generation {
            itemsGeneration = generation
            items = chosen
            tracks = chosen.map(\.track)
        }
        isLoading = false
        hasLoadedTracks = true
    }

    /// The row for a song no source has: the record name as its ID and no source key.
    static func placeholder(recordName: String, query: TrackCopyQuery) -> Track {
        Track(
            id: recordName,
            key: recordName,
            title: query.title,
            artistName: query.artist,
            albumName: query.album,
            trackNumber: query.trackNumber ?? 0,
            discNumber: query.discNumber ?? 1,
            duration: query.durationMs.map { TimeInterval($0) / 1000 } ?? 0,
            unavailableReason: notInLibrariesReason
        )
    }

    private func updateDerivedTrackState() {
        let derived = PlaylistDetailTrackDerivation.make(tracks: tracks, filterOptions: filterOptions)
        derived.publishChanges(filteredTracks: &filteredTracks, totalDuration: &totalDuration)
        // Filtering keeps a subset in order and treats equal songs alike, so walking both lists together
        // pairs every kept row with its own record, duplicates included.
        var kept = derived.filteredTracks.makeIterator()
        var next = kept.next()
        let ids = items.compactMap { item -> String? in
            guard let wanted = next, wanted == item.track else { return nil }
            next = kept.next()
            return item.id
        }
        if filteredRowIDs != ids { filteredRowIDs = ids }
    }
}

extension CloudPlaylistService {
    /// The IDs of the playlists the list shows now.
    public var playlistIDs: Set<UUID> {
        Set(playlists.compactMap { CloudPlaylistRecord.playlistID(ofZone: $0.zoneName) })
    }
}
