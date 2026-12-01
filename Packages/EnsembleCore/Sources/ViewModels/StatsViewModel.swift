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

/// What the Stats screen, its list pages and the Home card show: the chosen period, source and
/// ranking, and the snapshot of the log for them.
@MainActor
@Observable
public final class StatsViewModel {
    public private(set) var snapshot: StatsSnapshot?
    /// Every insight card with data for the period, in the default order; the screens arrange them.
    public private(set) var insights: [InsightCard] = []
    /// Display names for sources, set by the screen, for the Sources card.
    @ObservationIgnored public var sourceLabels: [String: String] = [:]
    /// Whether the log holds any listen at all; nil until the first load finishes.
    public private(set) var hasListens: Bool?
    public private(set) var period: StatsPeriod
    public private(set) var sourceCompositeKey: String?

    @ObservationIgnored private let service: StatsService
    @ObservationIgnored private let libraryRepository: LibraryRepositoryProtocol
    @ObservationIgnored private let hiddenMediaStore: HiddenMediaStore
    @ObservationIgnored private var loadGeneration = 0
    @ObservationIgnored private var loadsInsights = false

    public init(
        service: StatsService,
        libraryRepository: LibraryRepositoryProtocol,
        hiddenMediaStore: HiddenMediaStore,
        range: StatsRange = .week
    ) {
        self.service = service
        self.libraryRepository = libraryRepository
        self.hiddenMediaStore = hiddenMediaStore
        period = StatsPeriod(range: range)
    }

    /// Changes when something is hidden or unhidden, so the screens resolve their entries again.
    public var hiddenRevision: Int { hiddenMediaStore.snapshot.identities.count }

    public func select(range: StatsRange) async {
        guard range != period.range else { return }
        period = StatsPeriod(range: range)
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

    public func canStep(_ direction: Int) -> Bool {
        guard period.range.isSteppable else { return false }
        return direction < 0 ? snapshot?.previousSeconds != nil : period.offset < 0
    }

    /// Loads the snapshot, and the insight cards once a screen that shows them has asked.
    public func reload(includingInsights: Bool? = nil) async {
        if let includingInsights { loadsInsights = includingInsights }
        loadGeneration += 1
        let generation = loadGeneration
        do {
            let hasListens = try await service.hasListens()
            let snapshot = hasListens
                ? try await service.snapshot(for: period, sourceCompositeKey: sourceCompositeKey)
                : nil
            let insights = if loadsInsights, let snapshot {
                try await service.insights(
                    for: snapshot,
                    sourceCompositeKey: sourceCompositeKey,
                    sourceLabels: sourceLabels,
                    hiddenIDs: { [weak self] entries in await self?.hiddenIDs(of: entries) ?? [] }
                )
            } else {
                [InsightCard]()
            }
            // A newer request replaced this one while it ran.
            guard generation == loadGeneration else { return }
            self.hasListens = hasListens
            self.snapshot = snapshot
            self.insights = insights
        } catch {
            EnsembleLogger.debug("Stats could not load: \(error)")
            guard generation == loadGeneration else { return }
            hasListens = hasListens ?? false
        }
    }

    /// The entries the user hid, by id.
    func hiddenIDs(of entries: [StatsEntry]) async -> Set<String> {
        await libraryItems(for: entries).hidden
    }

    /// The library rows for ranked entries: the track each was heard as, and its artist and album.
    public func libraryItems(for entries: [StatsEntry]) async -> StatsLibraryItems {
        var items = StatsLibraryItems()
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
        for (id, reference) in albumReferences {
            if let row = albums[reference.lookupKey] { items.albums[id] = Album(from: row) }
        }
        items.markHidden(entries, in: hiddenMediaStore.snapshot)
        return items
    }
}
