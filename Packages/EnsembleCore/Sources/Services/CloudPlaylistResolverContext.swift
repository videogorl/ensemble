import AsyncAlgorithms
import EnsembleCloud
import EnsembleDomain
import EnsemblePersistence
import EnsembleSupport
import Foundation
#if os(iOS) || os(tvOS)
import MusicKit
#endif

extension TrackCopyQuery {
    /// A Shared Playlist item as design section 3.1 describes it: the stored artist, and numbers that stay nil
    /// when unknown (the stand-in turns those into 0, so they never match).
    public init(_ item: CloudPlaylistItem) {
        self.init(
            title: item.title,
            artist: item.artist,
            album: item.album,
            trackNumber: item.trackNumber,
            discNumber: item.discNumber,
            durationMs: item.durationMs.map { Int(clamping: $0) },
            plexServerID: item.plexServerID,
            plexRatingKey: item.plexRatingKey,
            appleCatalogID: item.appleCatalogID,
            appleLibraryID: item.appleLibraryID
        )
    }
}

/// What `CloudPlaylistResolver` needs from this device: live eligibility, the library, Preferred Libraries and
/// current availability. Built once in `DependencyContainer`; a Shared Playlist page asks it each time it chooses.
@MainActor
public final class CloudPlaylistResolverContext {
    private let accountManager: AccountManager
    private let visibilityStore: LibraryVisibilityStore
    private let libraryRepository: LibraryRepositoryProtocol
    private let availabilityResolver: TrackAvailabilityResolver
    /// Apple Music library and catalog lookups, and what they have saved.
    let lookups: CloudPlaylistLookups
    private var canPlayAppleMusicCatalog = false
    /// Shared Playlist artwork, at most `coverCacheLimit` playlists, each kept until `CoverKey` changes.
    private var coverCache: [CloudPlaylistID: (key: CoverKey, covers: Task<[Track], Never>)] = [:]
    /// Each playlist's last finished covers, so a row scrolled back into view draws them at once.
    public private(set) var lastCovers: [CloudPlaylistID: [Track]] = [:]
    private(set) var subscriptionRevision: UInt64 = 0
    #if os(iOS) || os(tvOS)
    private var sourceChanges: StreamSubscription?
    #endif

    init(
        accountManager: AccountManager,
        visibilityStore: LibraryVisibilityStore,
        libraryRepository: LibraryRepositoryProtocol,
        availabilityResolver: TrackAvailabilityResolver,
        lookups: CloudPlaylistLookups? = nil
    ) {
        self.lookups = lookups ?? CloudPlaylistLookups()
        self.accountManager = accountManager
        self.visibilityStore = visibilityStore
        self.libraryRepository = libraryRepository
        self.availabilityResolver = availabilityResolver
        #if os(iOS) || os(tvOS)
        sourceChanges = accountManager.snapshots().map(\.isAppleMusicEnabled).removeDuplicates()
            .filter { !$0 }.observe(self) { context, _ in
                context.lookups.clearCatalogMatches()
                context.updateSubscription(canPlayCatalog: false)
            }
        #endif
    }

    struct Sources: Equatable {
        let keys: [String]
        /// Apple Music is turned on, even if Focus hides it. Turning it off drops saved catalog matches.
        let isAppleMusicEnabled: Bool
        let isAppleMusicAuthorized: Bool
    }

    /// Synchronous inputs that can be checked again after a suspended lookup.
    var sources: Sources {
        let appleKey = MusicSourceIdentifier.appleMusic.compositeKey
        let isAppleVisible = accountManager.isAppleMusicVisible(in: visibilityStore)
        let enabled = accountManager.enabledSources().map(\.compositeKey)
        let hidden = visibilityStore.effectiveHiddenSourceCompositeKeys(enabledSourceCompositeKeys: Set(enabled))
        let sourceKeys = enabled.filter { $0 == appleKey ? isAppleVisible : !hidden.contains($0) }
        var isAuthorized = false
        #if os(iOS) || os(tvOS)
        isAuthorized = sourceKeys.contains(appleKey) && MusicAuthorization.currentStatus == .authorized
        #endif
        return Sources(keys: sourceKeys, isAppleMusicEnabled: enabled.contains(appleKey), isAppleMusicAuthorized: isAuthorized)
    }

    /// Refresh for display only. A subscription update observed during the read takes precedence.
    func refreshSubscription(for sources: Sources) async {
        #if os(iOS) || os(tvOS)
        guard sources.isAppleMusicAuthorized else { return }
        let revision = subscriptionRevision
        let canPlayCatalog = (try? await MusicSubscription.current.canPlayCatalogContent) ?? false
        guard !Task.isCancelled, revision == subscriptionRevision, self.sources == sources else { return }
        updateSubscription(canPlayCatalog: canPlayCatalog)
        #endif
    }

    /// Playback can choose immediately using the last known subscription answer.
    func eligibility(for sources: Sources) -> CloudPlaylistResolver.Eligibility {
        .init(
            sourceKeys: sources.keys,
            isAppleMusicAuthorized: sources.isAppleMusicAuthorized,
            canPlayAppleMusicCatalog: sources.isAppleMusicAuthorized && canPlayAppleMusicCatalog
        )
    }

    private func updateSubscription(canPlayCatalog: Bool) {
        guard canPlayAppleMusicCatalog != canPlayCatalog else { return }
        canPlayAppleMusicCatalog = canPlayCatalog
        subscriptionRevision &+= 1
    }

    /// Candidate library rows for each query, without loading the library.
    public func rows(for queries: [TrackCopyQuery], sourceKeys: [String]) async throws -> [[Track]] {
        try await CloudPlaylistResolver.libraryRows(for: queries, sourceKeys: Set(sourceKeys), repository: libraryRepository)
    }

    @concurrent nonisolated static func rankedCopies(
        for queries: [TrackCopyQuery], rows: [[Track]], eligibility: CloudPlaylistResolver.Eligibility,
        preferences: EnsembleMergingPreferences
    ) async -> [[Track]]? {
        var ranked: [[Track]] = []
        ranked.reserveCapacity(queries.count)
        for (query, copies) in zip(queries, rows) {
            guard !Task.isCancelled else { return nil }
            ranked.append(CloudPlaylistResolver.rankedCopies(
                of: query, rows: copies, eligibility: eligibility, preferences: preferences
            ))
        }
        return ranked
    }

    func canPlay(_ track: Track) -> Bool {
        track.isPlayable && availabilityResolver.availability(for: track).canPlay
    }

    func lookupEpoch(_ sources: Sources, libraryRevision: UInt64) -> CloudPlaylistLookups.Epoch {
        CloudPlaylistLookups.Epoch(
            sourceKeys: sources.keys,
            isAppleMusicEnabled: sources.isAppleMusicEnabled,
            isAppleMusicAuthorized: sources.isAppleMusicAuthorized,
            libraryRevision: libraryRevision
        )
    }

    /// Chooses each saved song's copy for this device from its candidate `rows`, or a placeholder when no source has
    /// it, and returns every eligible copy, preferred first. Reads saved lookup results only, so it never waits for a
    /// lookup; with `collectsLookups` it also returns the lookups still worth running. Nil once `isCurrent` turns false.
    func choose(
        _ items: [CloudPlaylistSnapshot.Item], queries: [TrackCopyQuery], rows: [[Track]], zone: String,
        sources: Sources, preferences: EnsembleMergingPreferences, libraryRevision: UInt64,
        knownZones: Set<String>, collectsLookups: Bool, isCurrent: () -> Bool
    ) async -> (items: [PlaylistItem], lookups: [CloudPlaylistLookups.Target], copies: [[Track]])? {
        let eligibility = eligibility(for: sources)
        guard isCurrent() else { return nil }
        let saved = lookups.saved(
            zone: zone,
            knownZones: knownZones,
            items: zip(items, queries).map { ($0.recordName, $1) },
            epoch: lookupEpoch(sources, libraryRevision: libraryRevision)
        )
        let rowsWithLibraryMatches = zip(rows, saved).map { $0 + [$1.libraryCopy].compactMap { $0 } }
        guard let ranked = await Self.rankedCopies(
            for: queries, rows: rowsWithLibraryMatches, eligibility: eligibility, preferences: preferences
        ), isCurrent() else { return nil }
        var targets: [CloudPlaylistLookups.Target] = []
        let chosen = zip(items, queries).enumerated().map { index, pair in
            let (item, query) = pair
            if collectsLookups {
                let needs = CloudPlaylistResolver.lookupNeeds(
                    for: query, copies: ranked[index], eligibility: eligibility, preferences: preferences,
                    supportsLibraryLookup: lookups.supportsLibraryLookup,
                    supportsCatalogSearch: lookups.supportsCatalogSearch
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
                eligibility: eligibility, canPlay: canPlay
            ) ?? CloudPlaylistDetailViewModel.placeholder(recordName: item.recordName, query: query)
            return PlaylistItem(id: item.recordName, playlistItemID: item.recordName, track: track)
        }
        return (chosen, targets, ranked)
    }

    /// The rows a page plays, in order: those its filter keeps that can play here, each with its record name.
    func playable(_ items: [PlaylistItem], filter: FilterOptions) -> [(track: Track, rowID: String)] {
        let filtered = PlaylistDetailTrackDerivation.filter(items.map(\.track), with: filter)
        return zip(filtered, CloudPlaylistDetailViewModel.rowIDs(of: items, keeping: filtered))
            .filter { canPlay($0.0) }
            .map { (track: $0.0, rowID: $0.1) }
    }

    /// The songs a Shared Playlist's page would play now, in its order and with its saved filter, chosen afresh for
    /// menus and pins that have no page. Empty when the playlist isn't saved here or the account changes meanwhile.
    public func playableTracks(
        of id: CloudPlaylistID, service: CloudPlaylistService, preferences: EnsembleMergingPreferences,
        libraryChanges: LibraryChanges?
    ) async -> [Track] {
        await playableRows(of: id, service: service, preferences: preferences, libraryChanges: libraryChanges)
            .map(\.track)
    }

    public func playableRows(
        of id: CloudPlaylistID, service: CloudPlaylistService, preferences: EnsembleMergingPreferences,
        libraryChanges: LibraryChanges?
    ) async -> [(track: Track, rowID: String)] {
        guard let (_, choice) = await currentChoice(
            of: id, service: service, preferences: preferences, libraryChanges: libraryChanges
        ) else { return [] }
        // The saved filter carries the last search typed on any Shared Playlist's page; a menu has no search field.
        var filter = FilterPersistence.load(for: CloudPlaylistDetailViewModel.filterKey)
        filter.searchText = ""
        return playable(choice.items, filter: filter)
    }

    func downloadContents(
        of id: CloudPlaylistID, service: CloudPlaylistService, preferences: EnsembleMergingPreferences,
        libraryChanges: LibraryChanges?
    ) async -> DownloadTargetReconciler.SharedPlaylistContents {
        guard let generation = service.generation else { return .unavailable }
        guard
            let (snapshot, choice) = await currentChoice(
            of: id, service: service, preferences: preferences, libraryChanges: libraryChanges,
            requiresLibraryRows: true
            )
        else {
            return await removal(of: id, service: service, generation: generation)
        }
        guard service.generation == generation, let account = service.account(generation: generation) else {
            return .unavailable
        }
        let readable = zip(choice.items, choice.copies).map { item, copies in
            DownloadTargetReconciler.SharedPlaylistItem(recordName: item.id, copies: [item.track] + copies)
        }
        let unreadable = snapshot.unreadableItems.map {
            DownloadTargetReconciler.SharedPlaylistItem(recordName: $0, copies: [])
        }
        return .items(readable + unreadable, isComplete: snapshot.isComplete, account: account)
    }

    func committedContents(
        of id: CloudPlaylistID, service: CloudPlaylistService
    ) async -> DownloadTargetReconciler.SharedPlaylistContents {
        guard let generation = service.generation else { return .unavailable }
        guard let (snapshot, readGeneration) = await service.playlist(id: id), readGeneration == generation else {
            return await removal(of: id, service: service, generation: generation)
        }
        guard let account = service.account(generation: generation) else { return .unavailable }
        let names = snapshot.items.map(\.recordName) + snapshot.unreadableItems
        return .items(
            names.map { .init(recordName: $0, copies: []) }, isComplete: snapshot.isComplete, account: account)
    }

    private func removal(
        of id: CloudPlaylistID, service: CloudPlaylistService, generation: Int
    ) async -> DownloadTargetReconciler.SharedPlaylistContents {
        guard await service.isRemoved(id), service.generation == generation,
            let account = service.account(generation: generation)
        else { return .unavailable }
        return .removed(account: account)
    }

    /// What Add to Playlist copies: the saved items, for another Shared Playlist, and for source playlists one copy of
    /// each song per playlist scope (a Plex server, Apple Music), preferred first, so each target takes its own copy.
    public func songsForAdding(
        of id: CloudPlaylistID, service: CloudPlaylistService, preferences: EnsembleMergingPreferences,
        libraryChanges: LibraryChanges?
    ) async -> (items: [CloudPlaylistItem], tracks: [Track]) {
        guard let (snapshot, choice) = await currentChoice(
            of: id, service: service, preferences: preferences, libraryChanges: libraryChanges
        ) else { return ([], []) }
        let tracks = zip(choice.items, choice.copies).flatMap { item, copies in
            var scopes = Set<String>()
            return ([item.track] + copies).filter { copy in
                guard let scope = MediaSourceIdentity.playlistScopeKey(from: copy.sourceCompositeKey) else { return false }
                return scopes.insert(scope).inserted
            }
        }
        return (snapshot.items.map(\.value), tracks)
    }

    /// The saved playlist with each song's copy chosen now, or nil when it isn't saved here or the account changes.
    private func currentChoice(
        of id: CloudPlaylistID, service: CloudPlaylistService, preferences: EnsembleMergingPreferences,
        libraryChanges: LibraryChanges?, requiresLibraryRows: Bool = false
    ) async -> (CloudPlaylistSnapshot, (items: [PlaylistItem], lookups: [CloudPlaylistLookups.Target], copies: [[Track]]))? {
        guard let generation = service.generation,
              let (snapshot, readGeneration) = await service.playlist(id: id), readGeneration == generation else { return nil }
        let isCurrent = { service.generation == generation }
        let sources = sources
        let queries = snapshot.items.map { TrackCopyQuery($0.value) }
        let rows: [[Track]]
        do {
            rows = try await self.rows(for: queries, sourceKeys: sources.keys)
        } catch {
            // As the page does: songs without rows can still play a saved lookup's copy.
            EnsembleLogger.error("[CloudPlaylist] reading library rows failed: \(error)")
            guard !requiresLibraryRows else { return nil }
            rows = queries.map { _ in [] }
        }
        guard rows.count == queries.count, isCurrent(), let choice = await choose(
            snapshot.items, queries: queries, rows: rows, zone: id.scopedZoneName, sources: sources,
            preferences: preferences, libraryRevision: libraryChanges?.playlistCandidateRevision ?? 0,
            knownZones: Set(service.playlists.map(\.id.scopedZoneName)), collectsLookups: false, isCurrent: isCurrent
        ) else { return nil }
        return (snapshot, choice)
    }

    private struct CoverKey: Equatable {
        let summary: CloudPlaylistSummary
        let generation: Int
        let sources: Sources
        let preferences: EnsembleMergingPreferences
        let libraryRevision: UInt64
    }

    private static let coverCacheLimit = 64
    private static let coverChunk = 16
    /// Bounds a long playlist of one album: covers come from no more than this many songs.
    private static let coverItemLimit = 96

    /// A Shared Playlist's artwork: four covers for a 2×2 mosaic, one cover, or none. Resolves only as many songs as
    /// it takes to find four albums, from library rows alone, so it never starts an Apple Music lookup. Cached until
    /// the saved playlist, its account, the sources, the merging preferences or the library change.
    public func covers(
        of id: CloudPlaylistID, service: CloudPlaylistService, preferences: EnsembleMergingPreferences,
        libraryChanges: LibraryChanges?
    ) async -> [Track] {
        guard let generation = service.generation,
              let summary = service.playlists.first(where: { $0.id == id }) else { return [] }
        let sources = sources
        let key = CoverKey(
            summary: summary, generation: generation, sources: sources, preferences: preferences,
            libraryRevision: libraryChanges?.playlistCandidateRevision ?? 0
        )
        if let cached = coverCache[id], cached.key == key { return await cached.covers.value }
        // Full: make room for this one. Clearing everything would reread every visible row of a long list.
        if coverCache[id] == nil, coverCache.count >= Self.coverCacheLimit,
           let evicted = coverCache.keys.first(where: { $0 != id }) {
            coverCache[evicted] = nil
            lastCovers[evicted] = nil
        }
        let covers = Task {
            let covers = await resolveCovers(of: id, service: service, sources: sources, preferences: preferences)
            if coverCache[id]?.key == key { lastCovers[id] = covers }
            return covers
        }
        coverCache[id] = (key, covers)
        return await covers.value
    }

    private func resolveCovers(
        of id: CloudPlaylistID, service: CloudPlaylistService, sources: Sources, preferences: EnsembleMergingPreferences
    ) async -> [Track] {
        guard let items = await service.playlist(id: id)?.snapshot.items else { return [] }
        let eligibility = eligibility(for: sources)
        var candidates: [Track] = []
        for start in stride(from: 0, to: min(items.count, Self.coverItemLimit), by: Self.coverChunk) {
            let queries = items[start..<min(start + Self.coverChunk, items.count)].map { TrackCopyQuery($0.value) }
            let rows: [[Track]]
            do {
                rows = try await self.rows(for: queries, sourceKeys: sources.keys)
            } catch {
                EnsembleLogger.error("[CloudPlaylist] reading library rows for artwork failed: \(error)")
                break
            }
            guard let ranked = await Self.rankedCopies(
                for: queries, rows: rows, eligibility: eligibility, preferences: preferences
            ) else { break }
            candidates += ranked.compactMap { $0.first(where: Self.hasArtwork) }
            if Self.mosaicCovers(candidates).count == 4 { break }
        }
        return Self.mosaicCovers(candidates)
    }

    /// The covers a Shared Playlist shows: the first song with artwork from each of the first four distinct albums,
    /// in playlist order, or only the first of them when there are fewer than four albums.
    public nonisolated static func mosaicCovers(_ tracks: [Track]) -> [Track] {
        var albums = Set<String>()
        var covers: [Track] = []
        for track in tracks where hasArtwork(track) {
            let album = track.albumName.flatMap { $0.isEmpty ? nil : "\(track.albumArtistName ?? track.artistName ?? "")|\($0)" }
            guard albums.insert(album?.lowercased() ?? track.thumbPath ?? track.fallbackThumbPath ?? "").inserted else { continue }
            covers.append(track)
            if covers.count == 4 { return covers }
        }
        return Array(covers.prefix(1))
    }

    private nonisolated static func hasArtwork(_ track: Track) -> Bool {
        track.thumbPath?.isEmpty == false || track.fallbackThumbPath?.isEmpty == false
    }

    /// Fires when the Apple Music subscription changes. Never fires where Apple Music has no copies.
    public func subscriptionChanges() -> AsyncStream<Void> {
        AsyncStream { continuation in
            #if os(iOS) || os(tvOS)
            let task = Task { [weak self] in
                for await subscription in MusicSubscription.subscriptionUpdates {
                    guard let self, !Task.isCancelled else { break }
                    updateSubscription(canPlayCatalog: subscription.canPlayCatalogContent)
                    continuation.yield()
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
            #else
            continuation.finish()
            #endif
        }
    }
}
