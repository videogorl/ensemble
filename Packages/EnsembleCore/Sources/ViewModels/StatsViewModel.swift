import EnsemblePersistence
import Foundation
import Observation

/// The library rows behind ranked entries, keyed by `StatsEntry.id`. An entry whose song was
/// deleted from the library has no row and is shown but cannot play or open.
public struct StatsLibraryItems: Sendable {
    public var tracks: [String: Track] = [:]
    public var artists: [String: Artist] = [:]
    public var albums: [String: Album] = [:]
    /// Entries whose song, album or artist the user hid. Their listening still counts; they are not shown or played.
    public var hidden: Set<String> = []
    /// What these rows were resolved for (see `StatsViewModel.itemsKey`); rows for another key are stale.
    public var key = ""

    public init() {}

    public func visible(_ entries: [StatsEntry]) -> [StatsEntry] {
        entries.filter { !hidden.contains($0.id) }
    }

    /// Marks entries hidden by the app's hidden-media rule, from the library rows already resolved.
    mutating func markHidden(_ entries: [StatsEntry], in snapshot: HiddenMediaSnapshot) {
        for entry in entries {
            let isHidden: Bool = switch entry.kind {
            case .song: tracks[entry.id].map(snapshot.isHidden) ?? false
            case .artist: artists[entry.id].map(snapshot.isHidden) ?? false
            case .album: albums[entry.id].map(snapshot.isHidden) ?? false
            }
            if isHidden { hidden.insert(entry.id) }
        }
    }
}


/// Where a load stands, so a screen can tell loading, a failure and nothing to show apart.
public enum StatsLoadPhase: Equatable, Sendable {
    case loading
    case loaded
    case failed
}

/// What the Stats screen, its list pages and the Home card show: the chosen period, source and
/// ranking, and the snapshot of the log for them.
@MainActor
@Observable
public final class StatsViewModel {
    public private(set) var snapshot: StatsSnapshot?
    /// The last load of the snapshot. A snapshot already on screen stays there while a reload runs or after
    /// one fails; `.failed` with no snapshot means nothing could be read, which is not the same as no listening.
    public private(set) var phase: StatsLoadPhase = .loading
    /// The insight cards' load for the snapshot on screen. The cards from before stay in `insights` while it
    /// runs, so a screen never flashes empty between periods.
    public private(set) var insightsPhase: StatsLoadPhase = .loading
    /// Every insight card with data for the period, in the default order; the screens arrange them.
    public var insights: [InsightCard] { baseInsights + catalogInsights }
    @ObservationIgnored private var baseInsights: [InsightCard] = []
    /// The Apple Music catalog cards (Deep Cuts, Taste vs the Charts); each joins when its lookups finish,
    /// and none shows without a connected Apple Music source.
    private var catalogInsights: [InsightCard] = []
    /// Display names for sources, set by the screen, for the Sources card.
    @ObservationIgnored public var sourceLabels: [String: String] = [:]
    /// Whether the log holds any listen from a connected source; nil until the first load finishes.
    public private(set) var hasListens: Bool?
    public private(set) var period: StatsPeriod
    /// One source chosen on the screen, or nil for every connected source.
    public private(set) var sourceCompositeKey: String?
    /// Identifies the snapshot on screen; library rows resolved for another revision are stale.
    public private(set) var revision = 0
    /// Changes when the insight cards are replaced, which lands after the snapshot's own revision.
    public private(set) var insightsRevision = 0
    /// The entries the overview draws from, ranked by minutes; a few extra so hiding one leaves sections full.
    public private(set) var overviewCandidates: [StatsEntry] = []

    /// The period before the one on screen, ranked, for the movement markers. Loaded on request after the
    /// snapshot, so the lists never wait for it; nil until then, for all time, and for a first period.
    public private(set) var previousRanking: StatsPreviousRanking?
    /// The period split into months, weeks or days for the highlight reel, loaded with the insight cards; nil before
    /// then, for all time, or when the log could not be read for it.
    public private(set) var periodParts: StatsPeriodParts?

    @ObservationIgnored private let service: StatsService
    @ObservationIgnored private let libraryRepository: LibraryRepositoryProtocol
    @ObservationIgnored private let hiddenMediaStore: HiddenMediaStore
    @ObservationIgnored private let playlistRepository: PlaylistRepositoryProtocol?
    @ObservationIgnored private let connectedSources: @MainActor () -> Set<String>
    @ObservationIgnored private var loadsInsights = false
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private let catalogLoader: AppleMusicCatalogInsightsLoader?
    @ObservationIgnored private var catalogTask: Task<Void, Never>?
    @ObservationIgnored private var rankings: [String: [StatsEntry]] = [:]
    @ObservationIgnored private var movementsRevision = -1

    /// What the snapshot on screen was built from.
    private struct Loaded {
        let changeGeneration: Int
        let day: Date
        let connected: Set<String>
        let hidden: HiddenMediaSnapshot
        let insights: Bool
    }

    @ObservationIgnored private var loaded: Loaded?

    public init(
        service: StatsService,
        libraryRepository: LibraryRepositoryProtocol,
        hiddenMediaStore: HiddenMediaStore,
        playlistRepository: PlaylistRepositoryProtocol? = nil,
        connectedSources: @escaping @MainActor () -> Set<String>,
        catalogInsights: AppleMusicCatalogInsightsLoader? = nil,
        range: StatsRange = .week
    ) {
        catalogLoader = catalogInsights
        self.service = service
        self.libraryRepository = libraryRepository
        self.hiddenMediaStore = hiddenMediaStore
        self.playlistRepository = playlistRepository
        self.connectedSources = connectedSources
        period = StatsPeriod(range: range)
    }

    /// One source is chosen and it has no listening in the period: the screens say so and offer every source,
    /// rather than drawing "0 minutes" over an empty chart.
    public var chosenSourceIsEmpty: Bool {
        sourceCompositeKey != nil && snapshot?.isEmpty == true
    }

    /// The hidden media the screens filter by; observing it tells them to resolve their entries again.
    public var hiddenSnapshot: HiddenMediaSnapshot { hiddenMediaStore.snapshot }

    public func select(range: StatsRange) async {
        guard range != period.range else { return }
        await show(StatsPeriod(range: range))
    }

    /// Moves to `period`, such as the current week when a Your Stats card on Home opens Stats.
    public func show(_ period: StatsPeriod) async {
        guard period != self.period else { return }
        self.period = period
        await reload()
    }

    public func select(sourceCompositeKey: String?) async {
        guard sourceCompositeKey != self.sourceCompositeKey else { return }
        self.sourceCompositeKey = sourceCompositeKey
        await reload()
    }

    /// Moves to the next earlier (-1) or later (+1) period.
    public func step(_ direction: Int) async {
        guard period.range.isSteppable, canStep(direction) else { return }
        period.offset += direction
        await reload()
    }

    /// Returns to the current period of the chosen range.
    public func showCurrentPeriod() async {
        await show(StatsPeriod(range: period.range))
    }

    public func canStep(_ direction: Int) -> Bool {
        guard period.range.isSteppable else { return false }
        return direction < 0 ? snapshot?.previousInterval != nil : period.offset < 0
    }

    /// The top entries of one kind, ranked and capped; sorted once per snapshot and metric.
    public func ranked(_ kind: StatsEntry.Kind, by metric: StatsMetric) -> [StatsEntry] {
        let key = "\(kind.rawValue)|\(metric.rawValue)"
        if let cached = rankings[key] { return cached }
        let entries: [StatsEntry] = switch kind {
        case .song: snapshot?.topSongs(by: metric) ?? []
        case .artist: snapshot?.topArtists(by: metric) ?? []
        case .album: snapshot?.topAlbums(by: metric) ?? []
        }
        rankings[key] = entries
        return entries
    }

    /// How `entry`, now at `rank`, moved against the previous period; `.same` until that ranking has loaded.
    public func movement(of entry: StatsEntry, rank: Int, by metric: StatsMetric) -> RankMovement {
        previousRanking?.marker(of: entry, rank: rank, by: metric) ?? .same
    }

    /// Loads the previous period's ranking for the snapshot on screen, once per snapshot. Only the Stats
    /// screens ask; the Home card never does.
    public func loadMovements() async {
        guard let snapshot, movementsRevision != revision else { return }
        let revision = revision
        movementsRevision = revision
        let ranking = try? await service.previousRanking(
            for: snapshot, hiddenIDs: { [weak self] entries in await self?.hiddenIDs(of: entries) ?? [] }
        )
        // A newer snapshot replaced this one while the fetch ran.
        if revision == self.revision { previousRanking = ranking }
    }

    /// What made up an insight card's number, for its detail page; nil when the screen's snapshot is gone.
    /// Throws when the log could not be read, so the page can offer to try again instead of waiting.
    public func breakdown(for kind: InsightKind, artistID: String? = nil) async throws -> InsightBreakdown? {
        guard let snapshot else { return nil }
        do {
            return try await service.breakdown(
                for: kind, snapshot: snapshot, sources: snapshot.sources, sourceLabels: sourceLabels, artistID: artistID,
                hiddenIDs: { [weak self] entries in await self?.hiddenIDs(of: entries) ?? [] }
            )
        } catch {
            if !(error is CancellationError) { EnsembleLogger.debug("Stats breakdown could not load: kind=\(kind.rawValue) \(error)") }
            throw error
        }
    }

    /// Loads again only when something the numbers depend on changed: a listen was stored, the day
    /// rolled over, a source was connected or removed, or media was hidden or unhidden.
    public func reloadIfNeeded(includingInsights: Bool? = nil) async {
        let wantsInsights = includingInsights ?? loadsInsights
        guard let loaded, loaded.insights || !wantsInsights,
              loaded.changeGeneration == service.changeGeneration,
              loaded.day == Calendar.current.startOfDay(for: Date()),
              loaded.connected == connectedSources(),
              loaded.hidden == hiddenMediaStore.snapshot else {
            await reload(includingInsights: includingInsights)
            return
        }
        if let includingInsights { loadsInsights = includingInsights }
    }

    /// Loads the snapshot, and the insight cards once a screen that shows them has asked. A load
    /// still running for an earlier choice is cancelled.
    public func reload(includingInsights: Bool? = nil) async {
        if let includingInsights { loadsInsights = includingInsights }
        loadTask?.cancel()
        let task = Task { await performLoad() }
        loadTask = task
        await task.value
    }

    private func performLoad() async {
        let connected = connectedSources()
        // A source that is no longer connected cannot stay selected.
        if let selected = sourceCompositeKey, !connected.contains(selected) { sourceCompositeKey = nil }
        let scope = sourceCompositeKey.map { [$0] } ?? connected
        let generation = service.changeGeneration
        let hidden = hiddenMediaStore.snapshot
        let day = Calendar.current.startOfDay(for: Date())
        let withInsights = loadsInsights
        var snapshotLanded = false
        phase = .loading
        catalogTask?.cancel()
        do {
            let hasListens = try await service.hasListens(sources: connected)
            let snapshot = hasListens ? try await service.snapshot(for: period, sources: scope) : nil
            try Task.checkCancellation()
            // The snapshot goes on screen as soon as it is ready; the insight cards, the slow part, follow. The
            // cards from before stay until then, unless there is no snapshot for new ones to describe.
            self.hasListens = hasListens
            self.snapshot = snapshot
            phase = .loaded
            snapshotLanded = true
            insightsPhase = snapshot == nil ? .loaded : .loading
            if snapshot == nil { replaceInsights(with: []) }
            rankings = [:]
            previousRanking = nil
            movementsRevision = -1
            overviewCandidates = snapshot.map {
                $0.topSongs(by: .minutes, limit: 20) + $0.topArtists(by: .minutes, limit: 40) + $0.topAlbums(by: .minutes, limit: 40)
            } ?? []
            periodParts = nil
            revision += 1
            if withInsights, let snapshot { periodParts = try await reelParts(for: snapshot) }
            let insights = if withInsights, let snapshot {
                try await service.insights(
                    for: snapshot,
                    sources: scope,
                    sourceLabels: sourceLabels,
                    playlists: { [weak self] ids in await self?.playlists(withIDs: ids) ?? [:] },
                    hiddenIDs: { [weak self] entries in await self?.hiddenIDs(of: entries) ?? [] }
                )
            } else {
                [InsightCard]()
            }
            try Task.checkCancellation()
            replaceInsights(with: insights)
            if withInsights { insightsPhase = .loaded }
            loaded = Loaded(changeGeneration: generation, day: day, connected: connected, hidden: hidden, insights: withInsights)
            if withInsights, let snapshot, connected.contains(MusicSourceIdentifier.appleMusic.compositeKey) {
                loadCatalogInsights(for: snapshot)
            }
            EnsembleLogger.debug("Stats loaded: range=\(period.range) insightsAsked=\(withInsights) insightCards=\(insights.count)")
        } catch is CancellationError {
            // Replaced by a newer request.
        } catch {
            guard !Task.isCancelled else { return }
            EnsembleLogger.debug("Stats could not load: snapshotLoaded=\(snapshotLanded) \(error)")
            // A failure is never read as "no listening": the last good numbers stay, and the screens offer a retry.
            if !snapshotLanded { phase = .failed }
            insightsPhase = .failed
        }
    }

    /// The reel's parts; a failure leaves the reel without its by-part pages rather than failing the load.
    private func reelParts(for snapshot: StatsSnapshot) async throws -> StatsPeriodParts? {
        do {
            return try await service.periodParts(for: snapshot)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            EnsembleLogger.debug("Stats reel parts could not load: \(error)")
            return nil
        }
    }

    /// Puts a new set of insight cards on screen; the Apple Music catalog cards for the old set leave with it.
    private func replaceInsights(with cards: [InsightCard]) {
        baseInsights = cards
        catalogInsights = []
        insightsRevision += 1
    }

    /// Starts the Apple Music catalog cards for the snapshot on screen, apart from the load: they join
    /// `insights` as they finish, and a newer load cancels them.
    private func loadCatalogInsights(for snapshot: StatsSnapshot) {
        guard let loader = catalogLoader, !StatsInsightMinimums.isThin(snapshot) else { return }
        let revision = revision
        let hidden: @Sendable ([StatsEntry]) async -> Set<String> = { [weak self] entries in await self?.hiddenIDs(of: entries) ?? [] }
        catalogTask = Task { [weak self] in
            await withTaskGroup(of: InsightCard?.self) { group in
                group.addTask { await loader.charts(for: snapshot, hiddenIDs: hidden) }
                group.addTask { await loader.deepCuts(for: snapshot, hiddenIDs: hidden) }
                for await card in group {
                    guard let card, !Task.isCancelled, let self, self.revision == revision else { continue }
                    self.catalogInsights.append(card)
                }
            }
        }
    }

    /// The library playlists the listening log names by id; a playlist that is gone has no entry.
    /// Listen rows keep a playlist's id but not its source, so copies of one id on two sources
    /// resolve to the first found.
    func playlists(withIDs ids: Set<String>) async -> [String: StatsPlaylist] {
        guard !ids.isEmpty, let rows = try? await playlistRepository?.fetchPlaylists() else { return [:] }
        let snapshot = hiddenMediaStore.snapshot
        var found: [String: StatsPlaylist] = [:]
        for row in rows where ids.contains(row.ratingKey) && found[row.ratingKey] == nil {
            guard let sourceKey = row.sourceCompositeKey else { continue }
            let playlist = Playlist(from: row)
            found[row.ratingKey] = StatsPlaylist(
                id: playlist.id, title: playlist.title, sourceCompositeKey: sourceKey, isHidden: snapshot.isHidden(playlist)
            )
        }
        return found
    }

    /// The entries the user hid, by id.
    func hiddenIDs(of entries: [StatsEntry]) async -> Set<String> {
        await libraryItems(for: entries, key: "").hidden
    }

    /// The library rows for ranked entries: the track each was heard as, and its artist and album.
    /// `key` says what they were resolved for, so a screen can ignore rows that came back late.
    public func libraryItems(for entries: [StatsEntry], key: String) async -> StatsLibraryItems {
        var items = StatsLibraryItems()
        items.key = key
        let references = entries.map {
            OfflineTrackReference(trackRatingKey: $0.trackKey, trackSourceCompositeKey: $0.sourceCompositeKey)
        }
        let rows = (try? await libraryRepository.fetchTracksBatch(forReferences: references)) ?? [:]
        var artistReferences: [String: SourceScopedArtworkReference] = [:]
        var albumReferences: [String: SourceScopedArtworkReference] = [:]
        for (entry, reference) in zip(entries, references) {
            guard let row = rows[reference.membershipID] else { continue }
            let track = Track(from: row)
            items.tracks[entry.id] = track
            if let artistKey = track.artistRatingKey, let source = track.sourceCompositeKey {
                artistReferences[entry.id] = SourceScopedArtworkReference(ratingKey: artistKey, sourceCompositeKey: source)
            }
            if let albumKey = track.albumRatingKey, let source = track.sourceCompositeKey {
                albumReferences[entry.id] = SourceScopedArtworkReference(ratingKey: albumKey, sourceCompositeKey: source)
            }
        }
        let artists = (try? await libraryRepository.fetchArtists(forReferences: Array(artistReferences.values))) ?? [:]
        let albums = (try? await libraryRepository.fetchAlbums(forReferences: Array(albumReferences.values))) ?? [:]
        for (id, reference) in artistReferences {
            if let row = artists[reference.lookupKey] { items.artists[id] = Artist(from: row) }
        }
        // An artist's copy is the song heard longest, which can be one the library no longer has (or one only the
        // log knows), so an artist it misses is found by name in a counted source, its own source first.
        let sources = connectedSources()
        for entry in entries where entry.kind == .artist && items.artists[entry.id] == nil {
            let key = StatsArtistKey.key(entry.title)
            guard !key.isEmpty, let rows = try? await libraryRepository.findArtistsByName(
                entry.title, sourceCompositeKeys: sources, limit: 4, normalizedWords: [],
                isEligible: { StatsArtistKey.key($0.name) == key }
            ) else { continue }
            if let row = rows.first(where: { $0.sourceCompositeKey == entry.sourceCompositeKey }) ?? rows.first {
                items.artists[entry.id] = Artist(from: row)
            }
        }
        for (id, reference) in albumReferences {
            if let row = albums[reference.lookupKey] { items.albums[id] = Album(from: row) }
        }
        items.markHidden(entries, in: hiddenMediaStore.snapshot)
        return items
    }
}
