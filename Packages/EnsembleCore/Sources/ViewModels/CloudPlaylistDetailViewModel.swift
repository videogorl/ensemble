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

    public let playlistID: UUID
    public var title: String { currentPresentation?.title ?? "" }
    /// The account generation these rows were read under; edits pass it back.
    public var generation: Int? { currentPresentation?.generation }
    /// One snapshot: a `PlaylistItem` per song, its ID the record name.
    public var items: [PlaylistItem] { currentPresentation?.items ?? [] }
    public var tracks: [Track] { currentPresentation?.tracks ?? [] }
    public var filteredTracks: [Track] { currentPresentation == nil ? [] : derivedTracks.filteredTracks }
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
    private var didFail = false

    public let service: CloudPlaylistService
    private let context: CloudPlaylistResolverContext
    private let zone: String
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
    @ObservationIgnored private var subscriptions: [StreamSubscription] = []
    @ObservationIgnored private var subscriptionRevision: UInt64 = 0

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
            subscriptionRevision: subscriptionRevision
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
            guard !Task.isCancelled else { return }
            model.subscriptionRevision &+= 1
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
        let inputs = inputs
        let task = Task<Void, Never> { [weak self] in
            await self?.publishResolution(inputs)
        }
        resolutionTask = task
        return task
    }

    private func publishResolution(_ inputs: Inputs) async {
        let read = await service.playlist(zone: zone)
        guard isCurrent(inputs) else { return }
        guard let (snapshot, generation) = read, generation == inputs.generation else {
            if hasRefreshed || presentation != nil {
                candidates = nil
                presentation = nil
                didFail = true
            }
            return
        }
        guard let result = await resolve(snapshot, generation: generation, inputs: inputs, cached: candidates),
              isCurrent(inputs) else { return }
        candidates = result.candidates
        let next = Presentation(generation: generation, title: snapshot.summary.title ?? "Shared Playlist", items: result.items)
        if presentation != next {
            presentation = next
            updateDerivedTrackState()
        }
        didFail = false
    }

    /// Reads one snapshot's candidates and chooses from live eligibility and availability.
    private func resolve(
        _ snapshot: CloudPlaylistSnapshot, generation: Int, inputs: Inputs, cached: Candidates?
    ) async -> (candidates: Candidates?, items: [PlaylistItem])? {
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

        let eligibility = await context.eligibility(for: inputs.sources)
        guard isCurrent(inputs),
              let ranked = await CloudPlaylistResolverContext.rankedCopies(
                for: queries, rows: rows, eligibility: eligibility, preferences: inputs.candidates.preferences
              ),
              isCurrent(inputs) else { return nil }
        let items = zip(snapshot.items, queries).enumerated().map { index, pair in
            let (item, query) = pair
            let track = CloudPlaylistResolver.preferredCopy(
                from: ranked[index], eligibility: eligibility, canPlay: context.canPlay
            ) ?? Self.placeholder(recordName: item.recordName, query: query)
            return PlaylistItem(id: item.recordName, playlistItemID: item.recordName, track: track)
        }
        return (nextCandidates, items)
    }

    /// Captures the intended song and account from the displayed rows. A subsequent choice
    /// may use a different copy of the song, or omit it if it was removed or can't play.
    struct PlaybackRequest {
        let generation: Int
        let pageID: UUID
        let recordName: String?
    }

    func playbackRequest(for track: Track?) -> PlaybackRequest? {
        guard let pageID, let presentation = currentPresentation else { return nil }
        let recordName = track.flatMap { selected in
            presentation.items.first { $0.track.playbackIdentity == selected.playbackIdentity }?.id
        }
        guard track == nil || recordName != nil else { return nil }
        return PlaybackRequest(generation: presentation.generation, pageID: pageID, recordName: recordName)
    }

    @discardableResult
    func withFreshPlayback(
        _ request: PlaybackRequest,
        perform: @escaping @MainActor ([Track], Int) async -> Void
    ) -> Task<Void, Never>? {
        guard pageID == request.pageID, service.generation == request.generation else { return nil }
        playbackTask?.cancel()
        let task = Task<Void, Never> { [weak self] in
            guard let self else { return }
            while !Task.isCancelled, pageID == request.pageID, service.generation == request.generation {
                let inputs = inputs
                let read = await service.playlist(zone: zone)
                guard isCurrent(inputs) else { continue }
                guard let (snapshot, generation) = read, generation == request.generation else { return }
                // Bypass the display cache. A source clear can delete rows before its completion event.
                let result = await resolve(snapshot, generation: generation, inputs: inputs, cached: nil)
                guard isCurrent(inputs) else { continue }
                guard let result else { return }
                let tracks = PlaylistDetailTrackDerivation.filter(result.items.map(\.track), with: filterOptions)
                    .filter(context.canPlay)
                guard !tracks.isEmpty else { return }
                let index: Int
                if let recordName = request.recordName {
                    guard let selected = result.items.first(where: { $0.id == recordName }),
                          let selectedIndex = tracks.firstIndex(where: { $0.playbackIdentity == selected.track.playbackIdentity })
                    else { return }
                    index = selectedIndex
                } else {
                    index = 0
                }
                playbackTask = nil
                await perform(tracks, index)
                return
            }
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
    }
}

extension CloudPlaylistService {
    /// The IDs of the playlists the list shows now.
    public var playlistIDs: Set<UUID> {
        Set(playlists.compactMap { CloudPlaylistRecord.playlistID(ofZone: $0.zoneName) })
    }
}
