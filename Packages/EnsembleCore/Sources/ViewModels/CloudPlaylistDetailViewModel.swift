import AsyncAlgorithms
import EnsembleCloud
import EnsembleDomain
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

    public let playlistID: CloudPlaylistID
    public var title: String { currentPresentation?.title ?? "" }
    /// The account generation these rows were read under; edits pass it back.
    public var generation: Int? { currentPresentation?.generation }
    /// One snapshot: a `PlaylistItem` per song, its ID the record name.
    public var items: [PlaylistItem] { currentPresentation?.items ?? [] }
    public var tracks: [Track] { currentPresentation?.tracks ?? [] }
    public var filteredTracks: [Track] { currentPresentation == nil ? [] : derivedTracks.filteredTracks }
    /// The record name of each filtered row, in the same order. Rows carry it so an action never looks a song up by position.
    public var filteredRowIDs: [String] { currentPresentation == nil ? [] : derivedRowIDs }
    /// The row playing now, so a song held twice highlights only the copy that was started.
    public let playingRow = CloudPlaylistPlayingRow()
    public var totalDuration: String { currentPresentation == nil ? "0 min" : derivedTracks.totalDuration }
    public var state: State { currentPresentation != nil ? .loaded : didFail ? .failed : .loading }
    public var isLoading: Bool { state == .loading }
    public var hasLoadedTracks: Bool { state != .loading }
    public var error: String? { nil }
    public var filterOptions: FilterOptions {
        didSet {
            updateDerivedTrackState()
            FilterPersistence.save(filterOptions, for: "CloudPlaylistDetail")
        }
    }

    private struct Presentation: Equatable {
        let generation: Int
        let title: String
        let items: [PlaylistItem]
        let tracks: [Track]

        init(generation: Int, title: String, items: [PlaylistItem]) {
            self.generation = generation
            self.title = title
            self.items = items
            tracks = items.map(\.track)
        }
    }

    private var presentation: Presentation?
    private var currentPresentation: Presentation? {
        guard let presentation, presentation.generation == service.generation else { return nil }
        return presentation
    }
    private var derivedTracks = PlaylistDetailTrackDerivation(filteredTracks: [], totalDuration: "0 min")
    private var derivedRowIDs: [String] = []
    private var didFail = false

    public let service: CloudPlaylistService
    private let context: CloudPlaylistResolverContext
    /// The saved Apple Music lookups' key for this playlist: the zone name, plus the owner for a joined one.
    private let scopedZoneName: String
    private var hasRefreshed = false
    /// This page instance, so another visible Shared Playlist screen can't hide it from the Mac's periodic fetch.
    private let surfaceID = UUID()

    private struct CandidateInputs: Equatable {
        let sourceKeys: [String]
        let preferences: EnsembleMergingPreferences
        let libraryRevision: UInt64
    }

    private struct Inputs: Equatable {
        let pageID: UUID?
        let generation: Int?
        let revision: Int
        let candidates: CandidateInputs
        let sources: CloudPlaylistResolverContext.Sources
        let subscriptionRevision: UInt64
    }

    private struct Candidates {
        let generation: Int
        let inputs: CandidateInputs
        let items: [CloudPlaylistSnapshot.Item]
        let rows: [[Track]]

        func matches(_ items: [CloudPlaylistSnapshot.Item], generation: Int, inputs: CandidateInputs) -> Bool {
            self.generation == generation && self.inputs == inputs && self.items == items
        }
    }

    @ObservationIgnored private var candidates: Candidates?
    @ObservationIgnored private var pageID: UUID?
    @ObservationIgnored private var resolutionTask: Task<Void, Never>?
    @ObservationIgnored private var playbackTask: Task<Void, Never>?
    /// Runs the Apple Music lookups, one song at a time, while the page is open.
    @ObservationIgnored private var lookupTask: Task<Void, Never>?
    @ObservationIgnored private var subscriptions: [StreamSubscription] = []
    private var inputs: Inputs {
        let sources = context.sources
        return Inputs(
            pageID: pageID,
            generation: service.generation,
            revision: service.revision,
            candidates: CandidateInputs(
                sourceKeys: sources.keys,
                preferences: settingsManager.mergingPreferences,
                libraryRevision: libraryChanges?.playlistCandidateRevision ?? 0
            ),
            sources: sources,
            subscriptionRevision: context.subscriptionRevision
        )
    }

    private func isCurrent(_ inputs: Inputs) -> Bool {
        !Task.isCancelled && inputs.pageID != nil && inputs == self.inputs
    }

    private let accountManager: AccountManager
    private let visibilityStore: LibraryVisibilityStore
    private let settingsManager: SettingsManager
    private let availabilityResolver: TrackAvailabilityResolver
    private let libraryChanges: LibraryChanges?

    public init(
        playlistID: CloudPlaylistID,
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
        scopedZoneName = playlistID.scopedZoneName
        filterOptions = FilterPersistence.load(for: "CloudPlaylistDetail")
    }

    // MARK: - Lifecycle

    /// Starts watching what changes the choice while the page is visible.
    public func start() {
        guard pageID != nil, subscriptions.isEmpty else { return }
        // The first value of each stream is the current state, which `loadTracks` already reads.
        subscriptions.append(accountManager.sourceConfigurations().dropFirst().observe(self) { model, _ in
            model.requestResolution()
        })
        subscriptions.append(visibilityStore.snapshots().dropFirst().observe(self) { model, _ in
            model.requestResolution()
        })
        subscriptions.append(settingsManager.snapshots().map(\.mergingPreferences).removeDuplicates().dropFirst().observe(self) { model, _ in
            model.requestResolution()
        })
        subscriptions.append(availabilityResolver.availabilityGenerations().dropFirst().observe(self) { model, _ in
            model.requestResolution()
        })
        subscriptions.append(context.subscriptionChanges().observe(self) { model, _ in
            model.requestResolution()
        })
        if let libraryChanges {
            subscriptions.append(libraryChanges.events().filter(\.invalidatesPlaylistCandidates)
                .debounce(for: .milliseconds(300)).observe(self) { model, _ in
                    model.requestResolution()
                })
        }
    }

    /// The page is visible: fetch once and keep the Mac's periodic fetch running.
    public func appeared() async {
        guard pageID == nil, !Task.isCancelled else { return }
        let appearance = UUID()
        pageID = appearance
        start()
        service.setSurface(.detail, visible: true, id: surfaceID)
        await loadTracks()
        guard pageID == appearance, !Task.isCancelled else { return }
        await service.refresh(.playlistOpened)
        guard pageID == appearance, !Task.isCancelled else { return }
        hasRefreshed = true
        await loadTracks()
    }

    public func disappeared() {
        pageID = nil
        subscriptions.removeAll()
        resolutionTask?.cancel()
        resolutionTask = nil
        lookupTask?.cancel()
        lookupTask = nil
        playbackTask?.cancel()
        playbackTask = nil
        candidates = nil
        service.setSurface(.detail, visible: false, id: surfaceID)
    }

    public func loadTracks() async {
        var resolution = requestResolution()
        while let task = resolution {
            await task.value
            guard task.isCancelled, !Task.isCancelled else { return }
            resolution = resolutionTask
        }
    }

    public func savedCopyChanged() {
        requestResolution()
    }

    @discardableResult
    private func requestResolution() -> Task<Void, Never>? {
        guard pageID != nil, !Task.isCancelled else { return nil }
        resolutionTask?.cancel()
        lookupTask?.cancel()
        let task = Task<Void, Never> { [weak self] in
            guard let self, !Task.isCancelled else { return }
            await context.refreshSubscription(for: context.sources)
            guard !Task.isCancelled else { return }
            await publishResolution(inputs)
        }
        resolutionTask = task
        return task
    }

    private func publishResolution(_ inputs: Inputs, startingLookups: Bool = true) async {
        let read = await service.playlist(id: playlistID)
        guard isCurrent(inputs) else { return }
        guard let (snapshot, generation) = read, generation == inputs.generation else {
            if hasRefreshed || presentation != nil {
                candidates = nil
                presentation = nil
                didFail = true
            }
            return
        }
        guard let result = await resolve(
            snapshot, generation: generation, inputs: inputs, cached: candidates, startingLookups: startingLookups
        ),
              isCurrent(inputs) else { return }
        candidates = result.candidates
        let next = Presentation(generation: generation, title: snapshot.summary.title ?? "Shared Playlist", items: result.items)
        if presentation != next {
            presentation = next
            updateDerivedTrackState()
        }
        didFail = false
        if startingLookups { startLookups(result.lookups, inputs: inputs) }
    }

    /// Looks up the songs `resolve` found still missing a copy, one at a time. A match is saved by the lookups and
    /// the page chooses again; leaving the page, or any input change, cancels the rest.
    private func startLookups(_ targets: [CloudPlaylistLookups.Target], inputs: Inputs) {
        lookupTask?.cancel()
        lookupTask = nil
        guard !targets.isEmpty else { return }
        let epoch = Self.lookupEpoch(inputs)
        lookupTask = Task { [weak self] in
            var consecutiveErrors = 0
            for target in targets {
                guard let self, isCurrent(inputs) else { return }
                let outcome = await context.lookups.lookUp(target, zone: scopedZoneName, epoch: epoch) {
                    self.isCurrent(inputs)
                }
                switch outcome {
                case .matched:
                    consecutiveErrors = 0
                    await publishResolution(inputs, startingLookups: false)
                case .missed:
                    consecutiveErrors = 0
                case .failed:
                    consecutiveErrors += 1
                    if consecutiveErrors == 3 { return }
                case .skipped:
                    break
                }
            }
        }
    }

    private static func lookupEpoch(_ inputs: Inputs) -> CloudPlaylistLookups.Epoch {
        CloudPlaylistLookups.Epoch(
            sourceKeys: inputs.sources.keys,
            isAppleMusicEnabled: inputs.sources.isAppleMusicEnabled,
            isAppleMusicAuthorized: inputs.sources.isAppleMusicAuthorized,
            libraryRevision: inputs.candidates.libraryRevision
        )
    }

    /// Reads one snapshot's candidates and chooses from live eligibility and availability.
    private func resolve(
        _ snapshot: CloudPlaylistSnapshot, generation: Int, inputs: Inputs, cached: Candidates?, startingLookups: Bool
    ) async -> (candidates: Candidates?, items: [PlaylistItem], lookups: [CloudPlaylistLookups.Target])? {
        let queries = snapshot.items.map { TrackCopyQuery($0.value) }
        let rows: [[Track]]
        let nextCandidates: Candidates?
        if let cached, cached.matches(snapshot.items, generation: generation, inputs: inputs.candidates) {
            rows = cached.rows
            nextCandidates = cached
        } else {
            do {
                let read = try await context.rows(for: queries, sourceKeys: inputs.sources.keys)
                guard isCurrent(inputs), read.count == queries.count else { return nil }
                rows = read
                nextCandidates = Candidates(generation: generation, inputs: inputs.candidates, items: snapshot.items, rows: rows)
            } catch is CancellationError {
                return nil
            } catch {
                guard isCurrent(inputs) else { return nil }
                EnsembleLogger.error("[CloudPlaylist] reading library rows failed: \(error)")
                rows = queries.map { _ in [] }
                nextCandidates = nil
            }
        }

        let eligibility = context.eligibility(for: inputs.sources)
        let knownZones = Set(service.playlists.map(\.id.scopedZoneName))
        let itemQueries = zip(snapshot.items, queries).map { ($0.recordName, $1) }
        guard isCurrent(inputs) else { return nil }
        // Saved lookup results only: this never starts a lookup, so tap-time playback never waits for one.
        let saved = context.lookups.saved(
            zone: scopedZoneName,
            knownZones: knownZones,
            items: itemQueries,
            epoch: Self.lookupEpoch(inputs)
        )
        let rowsWithLibraryMatches = zip(rows, saved).map { $0 + [$1.libraryCopy].compactMap { $0 } }
        guard let ranked = await CloudPlaylistResolverContext.rankedCopies(
            for: queries, rows: rowsWithLibraryMatches, eligibility: eligibility, preferences: inputs.candidates.preferences
        ), isCurrent(inputs) else { return nil }
        let collectsLookupTargets = startingLookups && nextCandidates != nil
        var targets: [CloudPlaylistLookups.Target] = []
        let items = zip(snapshot.items, queries).enumerated().map { index, pair in
            let (item, query) = pair
            if collectsLookupTargets {
                let needs = CloudPlaylistResolver.lookupNeeds(
                    for: query, copies: ranked[index], eligibility: eligibility, preferences: inputs.candidates.preferences,
                    supportsLibraryLookup: context.lookups.supportsLibraryLookup,
                    supportsCatalogSearch: context.lookups.supportsCatalogSearch
                )
                let target = CloudPlaylistLookups.Target(
                    recordName: item.recordName, query: query,
                    searchesLibrary: needs.library && !saved[index].libraryMissed,
                    searchesCatalog: needs.catalog && saved[index].catalogID == nil && !saved[index].catalogMissed
                )
                if target.searchesLibrary || target.searchesCatalog { targets.append(target) }
            }
            let track = CloudPlaylistResolver.chosenTrack(
                copies: ranked[index], savedCatalogID: saved[index].catalogID, query: query,
                eligibility: eligibility, canPlay: context.canPlay
            ) ?? Self.placeholder(recordName: item.recordName, query: query)
            return PlaylistItem(id: item.recordName, playlistItemID: item.recordName, track: track)
        }
        return (nextCandidates, items, targets)
    }

    /// Captures the intended song and account from the displayed rows. A subsequent choice
    /// may use a different copy of the song, or omit it if it was removed or can't play.
    struct PlaybackRequest {
        let generation: Int
        let pageID: UUID
        let recordName: String?
    }

    /// `rowID` names the tapped row; without it the first row holding `track` stands for the song.
    func playbackRequest(for track: Track?, rowID: String? = nil) -> PlaybackRequest? {
        guard let pageID, let presentation = currentPresentation else { return nil }
        let recordName = rowID.flatMap { id in presentation.items.contains { $0.id == id } ? id : nil } ?? track.flatMap { selected in
            presentation.items.first { $0.track.playbackIdentity == selected.playbackIdentity }?.id
        }
        guard track == nil || recordName != nil else { return nil }
        return PlaybackRequest(generation: presentation.generation, pageID: pageID, recordName: recordName)
    }

    @discardableResult
    func withFreshPlayback(
        _ request: PlaybackRequest,
        onMissing: @escaping @MainActor () -> Void = {},
        onUnavailable: @escaping @MainActor (Track, TrackAvailability) -> Void,
        perform: @escaping @MainActor ([Track], [String], Int) async -> Void
    ) -> Task<Void, Never>? {
        guard pageID == request.pageID, service.generation == request.generation else {
            onMissing()
            return nil
        }
        playbackTask?.cancel()
        let task = Task<Void, Never> { [weak self] in
            guard !Task.isCancelled else { return }
            guard let self else {
                onMissing()
                return
            }
            while !Task.isCancelled, pageID == request.pageID, service.generation == request.generation {
                let inputs = inputs
                let read = await service.playlist(id: playlistID)
                guard isCurrent(inputs) else { continue }
                guard let (snapshot, generation) = read, generation == request.generation else {
                    onMissing()
                    return
                }
                // Bypass the display cache. A source clear can delete rows before its completion event.
                let result = await resolve(snapshot, generation: generation, inputs: inputs, cached: nil, startingLookups: false)
                guard isCurrent(inputs) else { continue }
                guard let result else { return }
                // Rows keep their record names through filtering, so a repeated song starts at the tapped copy.
                let filtered = PlaylistDetailTrackDerivation.filter(result.items.map(\.track), with: filterOptions)
                let playable = zip(filtered, Self.rowIDs(of: result.items, keeping: filtered)).filter { self.context.canPlay($0.0) }
                let tracks = playable.map(\.0)
                let rowIDs = playable.map(\.1)
                let index: Int
                if let recordName = request.recordName {
                    guard let selectedIndex = rowIDs.firstIndex(of: recordName) else {
                        if let item = result.items.first(where: { $0.id == recordName }), !context.canPlay(item.track) {
                            onUnavailable(item.track, availabilityResolver.availability(for: item.track))
                        } else {
                            onMissing()
                        }
                        return
                    }
                    index = selectedIndex
                } else {
                    guard !tracks.isEmpty else {
                        onMissing()
                        return
                    }
                    index = 0
                }
                playbackTask = nil
                await perform(tracks, rowIDs, index)
                return
            }
            if !Task.isCancelled { onMissing() }
        }
        playbackTask = task
        return task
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
        let next = PlaylistDetailTrackDerivation.make(tracks: tracks, filterOptions: filterOptions)
        if derivedTracks != next { derivedTracks = next }
        let ids = Self.rowIDs(of: items, keeping: next.filteredTracks)
        if derivedRowIDs != ids { derivedRowIDs = ids }
    }

    /// The record name of each row that filtering kept. Filtering keeps a subset in order and treats equal songs
    /// alike, so walking both lists together pairs every kept row with its own record, duplicates included.
    static func rowIDs(of items: [PlaylistItem], keeping kept: [Track]) -> [String] {
        var remaining = kept.makeIterator()
        var next = remaining.next()
        return items.compactMap { item in
            guard let wanted = next, wanted == item.track else { return nil }
            next = remaining.next()
            return item.id
        }
    }
}

extension CloudPlaylistService {
    /// The IDs of the playlists the list shows now.
    public var playlistIDs: Set<CloudPlaylistID> { Set(playlists.map(\.id)) }
}

extension CloudPlaylistID {
    /// The key `CloudPlaylistLookups` saves a playlist's results under. Owned playlists keep their
    /// stage 1 key, the zone name, so saved lookups stay valid.
    var scopedZoneName: String { owner.map { "\($0)/\(zoneName)" } ?? zoneName }
}
