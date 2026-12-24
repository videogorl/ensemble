import EnsembleDomain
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

    public static func rankedCopies(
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

        // 2. Eligible copies in source order, then ranked.
        return order(proven.filter { isEligible($0, eligibility) }, eligibility: eligibility, preferences: preferences)
    }

    /// Source order, library rows before catalog tracks, then ID; then ranked by Preferred Libraries.
    private static func order(
        _ eligible: [Track], eligibility: Eligibility, preferences: EnsembleMergingPreferences
    ) -> [Track] {
        let sourceOrder = Dictionary(
            eligibility.sourceKeys.enumerated().map { ($1, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let sorted = eligible.sorted { lhs, rhs in
            let lhsSource = lhs.sourceCompositeKey.flatMap { sourceOrder[$0] } ?? Int.max
            let rhsSource = rhs.sourceCompositeKey.flatMap { sourceOrder[$0] } ?? Int.max
            if lhsSource != rhsSource { return lhsSource < rhsSource }
            if lhs.isCatalogOnly != rhs.isCatalogOnly { return !lhs.isCatalogOnly }
            return lhs.id < rhs.id
        }
        return preferences.ordered(sorted, sourceKey: \.sourceCompositeKey)
    }

    // MARK: - Lookups (design 3.2 steps 3 and 5)

    /// Which extra lookups a song still needs, given its ranked copies. The library lookup needs Apple Music
    /// eligible, outranking the best copy and with no copy of its own. The catalog is searched only when the
    /// song has no copy at all, and needs a current subscription. A lookup the platform can't make, or that
    /// already missed, is not needed; a query without a merge key can't be accepted, so needs neither.
    public static func lookupNeeds(
        for query: TrackCopyQuery,
        copies: [Track],
        eligibility: Eligibility,
        preferences: EnsembleMergingPreferences,
        supportsLibraryLookup: Bool,
        supportsCatalogSearch: Bool
    ) -> (library: Bool, catalog: Bool) {
        let appleKey = MusicSourceIdentifier.appleMusic.compositeKey
        guard query.identity != nil, eligibility.isAppleMusicAuthorized, eligibility.sourceKeys.contains(appleKey) else {
            return (false, false)
        }
        let library = supportsLibraryLookup && !copies.contains(where: \.isAppleMusic) && appleOutranks(copies, eligibility, preferences)
        let catalog = supportsCatalogSearch && eligibility.canPlayAppleMusicCatalog && copies.isEmpty
        return (library, catalog)
    }

    private static func appleOutranks(
        _ copies: [Track], _ eligibility: Eligibility, _ preferences: EnsembleMergingPreferences
    ) -> Bool {
        guard let best = copies.first else { return true }
        let probe = Track(
            id: "", key: "apple-library:", title: "", sourceCompositeKey: MusicSourceIdentifier.appleMusic.compositeKey
        )
        return order([best, probe], eligibility: eligibility, preferences: preferences).first?.isAppleMusic == true
    }

    /// The first song whose merge key equals the query's. Raw numbers are checked, so a missing disc or track
    /// number never matches.
    public static func exactMatch(in songs: [AppleMusicLookupSong], for query: TrackCopyQuery) -> AppleMusicLookupSong?
    {
        guard let identity = query.identity else { return nil }
        return songs.first { song in
            let standIn = Track(
                id: song.id, key: "", title: song.title, artistName: song.artist, albumName: song.album,
                trackNumber: song.trackNumber ?? 0, discNumber: song.discNumber ?? 0, duration: song.duration ?? 0
            )
            return MergingProjection.trackIdentity(standIn) == identity
        }
    }

    /// An Apple Music library row for a song found by the library lookup. Nothing is written to the database.
    public static func libraryTrack(for song: AppleMusicLookupSong) -> Track {
        Track(
            id: song.id,
            key: "apple-library:\(song.id)",
            title: song.title,
            artistName: song.artist,
            albumName: song.album,
            trackNumber: song.trackNumber ?? 0,
            discNumber: song.discNumber ?? 0,
            duration: song.duration ?? 0,
            sourceCompositeKey: MusicSourceIdentifier.appleMusic.compositeKey
        )
    }

    /// Step 4, then a saved catalog match only when the song has no copy at all, so a saved match never beats
    /// another copy. Nil means the placeholder.
    public static func chosenTrack(
        copies: [Track],
        savedCatalogID: String?,
        query: TrackCopyQuery,
        eligibility: Eligibility,
        canPlay: (Track) -> Bool
    ) -> Track? {
        if let track = preferredCopy(from: copies, eligibility: eligibility, canPlay: canPlay) { return track }
        guard let track = catalogTrack(for: query, catalogID: savedCatalogID), isEligible(track, eligibility) else { return nil }
        return track
    }

    // MARK: - Rules

    private static func isEligible(_ track: Track, _ eligibility: Eligibility) -> Bool {
        guard let sourceKey = track.sourceCompositeKey, eligibility.sourceKeys.contains(sourceKey) else { return false }
        guard track.isAppleMusic else { return true }
        return eligibility.isAppleMusicAuthorized && (!track.isCatalogOnly || eligibility.canPlayAppleMusicCatalog)
    }

    /// Whether a hint stored with the song names this exact row.
    public static func isHinted(_ track: Track, by query: TrackCopyQuery) -> Bool {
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
    private static func catalogTrack(for query: TrackCopyQuery, catalogID: String? = nil) -> Track? {
        guard let catalogID = catalogID ?? query.appleCatalogID else { return nil }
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
