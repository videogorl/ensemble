import EnsembleDomain
import EnsemblePersistence
import Foundation

/// Picks the copy of a Shared Playlist song that plays on this device. Where the song was added from never
/// decides: every proven copy is ranked by this device's Preferred Libraries, with the merge identity Songs
/// merging uses. Eligibility is passed in, never looked up.
public enum CloudPlaylistResolver {
    public struct Eligibility: Sendable, Equatable {
        /// This device's enabled, unhidden sources, in `enabledSources()` order.
        public let sourceKeys: [String]
        /// Apple Music authorization; without it no Apple copy counts.
        public let isAppleMusicAuthorized: Bool
        /// A current `canPlayCatalogContent`; false when it failed or is unknown.
        public let canPlayAppleMusicCatalog: Bool

        public init(sourceKeys: [String], isAppleMusicAuthorized: Bool, canPlayAppleMusicCatalog: Bool) {
            self.sourceKeys = sourceKeys
            self.isAppleMusicAuthorized = isAppleMusicAuthorized
            self.canPlayAppleMusicCatalog = canPlayAppleMusicCatalog
        }
    }

    public struct Resolution: Sendable, Equatable {
        /// Eligible copies, best first.
        public let copies: [Track]
        /// The first copy that can play now, else the first copy so its reason shows; nil when there is no copy.
        /// Without a catalog subscription it is unproven which Apple Music library copies play, so they are
        /// chosen only when no other copy can play now.
        public let track: Track?
    }

    static let hydrationBatchSize = 200

    /// The library rows that could be each query's copies, read without loading the library. `resolve` makes
    /// the final checks.
    public static func libraryRows(
        for queries: [TrackCopyQuery],
        sourceKeys: Set<String>,
        repository: LibraryRepositoryProtocol
    ) async throws -> [[Track]] {
        guard !queries.isEmpty, !sourceKeys.isEmpty else { return queries.map { _ in [] } }
        var indicesByIdentity: [String: [Int]] = [:]
        var indicesByHintedID: [String: [Int]] = [:]
        for (index, query) in queries.enumerated() {
            if let identity = query.identity { indicesByIdentity[identity, default: []].append(index) }
            for id in Set([query.plexRatingKey, query.appleLibraryID, query.appleCatalogID].compactMap { $0 }) {
                indicesByHintedID[id, default: []].append(index)
            }
        }
        let requests = queries.map { candidateRequest(for: $0, sourceKeys: sourceKeys) }
        let (byIdentity, byHintedID) = (indicesByIdentity, indicesByHintedID)
        let routed = try await repository.mapTrackCandidates(
            for: requests,
            inSources: sourceKeys,
            batchSize: hydrationBatchSize
        ) { row, chunk -> (track: Track, indices: [Int])? in
            let track = Track(from: row)
            var indices = MergingProjection.trackIdentity(track).flatMap { byIdentity[$0] } ?? []
            for id in [track.id, track.appleMusicCatalogID].compactMap({ $0 }) {
                indices += (byHintedID[id] ?? []).filter { isHinted(track, by: queries[$0]) }
            }
            // A row read for another chunk is routed there.
            indices = indices.filter(chunk.contains)
            return indices.isEmpty ? nil : (track, indices)
        }

        var rows = queries.map { _ in [Track]() }
        for match in routed {
            for index in Set(match.indices) { rows[index].append(match.track) }
        }
        EnsembleLogger.debug("[CloudPlaylistResolver] read \(routed.count) candidate rows for \(queries.count) songs")
        return rows
    }

    /// Resolves one song from `rows`, its candidates from `libraryRows`. Ignores the Songs merging switch,
    /// which only controls display; `canPlay` combines `isPlayable` with current availability.
    public static func resolve(
        _ query: TrackCopyQuery,
        rows: [Track],
        eligibility: Eligibility,
        preferences: EnsembleMergingPreferences,
        canPlay: (Track) -> Bool
    ) -> Resolution {
        let copies = rankedCopies(of: query, rows: rows, eligibility: eligibility, preferences: preferences)
        return Resolution(copies: copies, track: preferredCopy(from: copies, eligibility: eligibility, canPlay: canPlay))
    }

    /// Step 4 uses live availability and keeps the best copy for display if none can play.
    static func preferredCopy(from copies: [Track], eligibility: Eligibility, canPlay: (Track) -> Bool) -> Track? {
        let playable = copies.filter(canPlay)
        let choice = eligibility.canPlayAppleMusicCatalog
            ? playable.first
            : playable.first { !$0.isAppleMusic } ?? playable.first
        return choice ?? copies.first
    }

    static func rankedCopies(
        of query: TrackCopyQuery,
        rows: [Track],
        eligibility: Eligibility,
        preferences: EnsembleMergingPreferences
    ) -> [Track] {
        // 1. Every proven copy, library rows before the catalog track, one per playback identity.
        let keyed = query.identity.map {
            MergingProjection.TrackCopyIndex.copies(ofIdentity: $0, in: rows, preferences: preferences)
        } ?? []
        let hinted = rows.filter { isHinted($0, by: query) && passesHintCheck($0, query) }
        var seen = Set<String>()
        let proven = (keyed + hinted + [catalogTrack(for: query)].compactMap { $0 }).filter {
            seen.insert($0.playbackIdentity).inserted
        }

        // 2. Eligible copies in source order, library rows before catalog tracks, then by ID; then ranked.
        let sourceOrder = Dictionary(
            eligibility.sourceKeys.enumerated().map { ($1, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let eligible = proven.filter { isEligible($0, eligibility) }.sorted { lhs, rhs in
            let lhsSource = lhs.sourceCompositeKey.flatMap { sourceOrder[$0] } ?? Int.max
            let rhsSource = rhs.sourceCompositeKey.flatMap { sourceOrder[$0] } ?? Int.max
            if lhsSource != rhsSource { return lhsSource < rhsSource }
            if lhs.isCatalogOnly != rhs.isCatalogOnly { return !lhs.isCatalogOnly }
            return lhs.id < rhs.id
        }
        return preferences.ordered(eligible, sourceKey: \.sourceCompositeKey)
    }

    // MARK: - Rules

    private static func isEligible(_ track: Track, _ eligibility: Eligibility) -> Bool {
        guard let sourceKey = track.sourceCompositeKey, eligibility.sourceKeys.contains(sourceKey) else { return false }
        guard track.isAppleMusic else { return true }
        return eligibility.isAppleMusicAuthorized && (!track.isCatalogOnly || eligibility.canPlayAppleMusicCatalog)
    }

    /// Whether a hint stored with the song names this exact row.
    static func isHinted(_ track: Track, by query: TrackCopyQuery) -> Bool {
        switch track.sourceType {
        case .plex:
            guard let serverID = query.plexServerID, let ratingKey = query.plexRatingKey else { return false }
            return track.id == ratingKey && EnsembleSourceScope(sourceKey: track.sourceCompositeKey)?.serverID == serverID
        case .appleMusic:
            if let libraryID = query.appleLibraryID, track.appleMusicLibraryID == libraryID { return true }
            if let catalogID = query.appleCatalogID, track.appleMusicCatalogID == catalogID { return true }
            return false
        case nil:
            return false
        }
    }

    /// Rating keys are reused and library IDs belong to one library, so a hinted row must also be the same song:
    /// equal merge keys when both have one, otherwise equal title and artist, with album, disc, track and
    /// rounded duration agreeing wherever both have them.
    static func passesHintCheck(_ track: Track, _ query: TrackCopyQuery) -> Bool {
        if let queryIdentity = query.identity, let trackIdentity = MergingProjection.trackIdentity(track) {
            return queryIdentity == trackIdentity
        }
        guard let title = EnsembleMergeIdentity.normalized(query.title),
              title == EnsembleMergeIdentity.normalized(track.title),
              let artist = EnsembleMergeIdentity.normalized(query.artist),
              artist == EnsembleMergeIdentity.normalized(track.artistName ?? track.albumArtistName) else { return false }
        let standIn = query.standIn
        return agrees(EnsembleMergeIdentity.normalized(standIn.albumName), EnsembleMergeIdentity.normalized(track.albumName))
            && agrees(positive(standIn.discNumber), positive(track.discNumber))
            && agrees(positive(standIn.trackNumber), positive(track.trackNumber))
            && agrees(roundedSeconds(standIn.duration), roundedSeconds(track.duration))
    }

    /// The catalog song a stored catalog ID names, needing no lookup. It has no artwork.
    private static func catalogTrack(for query: TrackCopyQuery) -> Track? {
        guard let catalogID = query.appleCatalogID else { return nil }
        let standIn = query.standIn
        return Track(
            id: catalogID,
            key: "apple-catalog",
            title: standIn.title,
            artistName: standIn.artistName,
            albumName: standIn.albumName,
            trackNumber: standIn.trackNumber,
            discNumber: standIn.discNumber,
            duration: standIn.duration,
            sourceCompositeKey: MusicSourceIdentifier.appleMusic.compositeKey
        )
    }

    private static func candidateRequest(for query: TrackCopyQuery, sourceKeys: Set<String>) -> TrackCandidateRequest {
        var hints: [TrackCandidateRequest.Hint] = []
        if let serverID = query.plexServerID, let ratingKey = query.plexRatingKey {
            let servers = sourceKeys.filter {
                MusicSourceIdentifier(compositeKey: $0)?.type == .plex && EnsembleSourceScope(sourceKey: $0)?.serverID == serverID
            }
            hints.append(.init(sourceCompositeKeys: servers, ratingKey: ratingKey))
        }
        let appleKeys = sourceKeys.filter { MusicSourceIdentifier(compositeKey: $0)?.type == .appleMusic }
        if let libraryID = query.appleLibraryID {
            hints.append(.init(sourceCompositeKeys: appleKeys, ratingKey: libraryID))
        }
        if let catalogID = query.appleCatalogID {
            hints.append(.init(sourceCompositeKeys: appleKeys, key: "apple-library-catalog:\(catalogID)"))
        }
        // The key rounds to the nearest second; the range is slightly wide and the key decides. `TrackCopyQuery`
        // bounds `durationMs`, so this can't overflow.
        let durationRange = query.identity == nil ? nil : query.durationMs.map { ms -> ClosedRange<Int64> in
            let second = Int64((Double(ms) / 1000).rounded())
            return (second * 1000 - 500) ... (second * 1000 + 500)
        }
        return TrackCandidateRequest(
            trackNumber: query.trackNumber,
            discNumber: query.discNumber,
            durationRange: durationRange,
            hints: hints
        )
    }

    private static func agrees<Value: Equatable>(_ lhs: Value?, _ rhs: Value?) -> Bool {
        guard let lhs, let rhs else { return true }
        return lhs == rhs
    }

    private static func positive(_ value: Int) -> Int? { value > 0 ? value : nil }

    private static func roundedSeconds(_ duration: TimeInterval) -> Int? {
        duration > 0 ? Int(duration.rounded()) : nil
    }
}

private extension Track {
    /// A catalog song not in the user's library.
    var isCatalogOnly: Bool { key == "apple-catalog" }
}
