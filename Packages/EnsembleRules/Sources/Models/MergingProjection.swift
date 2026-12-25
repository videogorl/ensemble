import EnsembleDomain
#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif

public enum MergingProjection {
    /// Every copy of each song in `tracks`, grouped by `trackIdentity`: the one matcher that Songs merging and
    /// Shared Playlists share. Callers decide whether the Songs merging switch applies.
    struct TrackCopyIndex: Sendable {
        private let tracks: [Track]
        private let indicesByIdentity: [String: [Int]]

        init(tracks: [Track]) {
            self.tracks = tracks
            var groups: [String: [Int]] = [:]
            for (index, track) in tracks.enumerated() {
                guard let identity = MergingProjection.trackIdentity(track) else { continue }
                groups[identity, default: []].append(index)
            }
            indicesByIdentity = groups
        }

        /// The copies sharing `identity`, preferred source first; ties keep their order in `tracks`.
        func copies(ofIdentity identity: String, preferences: EnsembleMergingPreferences) -> [Track] {
            Self.ranked((indicesByIdentity[identity] ?? []).map { tracks[$0] }, preferences: preferences)
        }

        /// The same copies for a one-off lookup: one scan that keeps only the matches, without an index.
        static func copies(
            ofIdentity identity: String,
            in tracks: [Track],
            preferences: EnsembleMergingPreferences
        ) -> [Track] {
            ranked(tracks.filter { MergingProjection.trackIdentity($0) == identity }, preferences: preferences)
        }

        private static func ranked(_ matches: [Track], preferences: EnsembleMergingPreferences) -> [Track] {
            preferences.ordered(matches, sourceKey: \.sourceCompositeKey)
        }
    }

    public struct TrackMutationIndex: Sendable {
        private let tracks: [Track]
        private let preferences: EnsembleMergingPreferences
        private let copyIndex: TrackCopyIndex?

        public init(tracks: [Track], preferences: EnsembleMergingPreferences) {
            self.tracks = tracks
            self.preferences = preferences
            copyIndex = preferences.isEnabled && preferences.mergeTracks ? TrackCopyIndex(tracks: tracks) : nil
        }

        public func matches(tracks currentTracks: [Track], preferences currentPreferences: EnsembleMergingPreferences)
            -> Bool
        {
            guard preferences == currentPreferences, tracks.count == currentTracks.count else { return false }
            guard !tracks.isEmpty else { return true }
            return tracks.withUnsafeBufferPointer { stored in
                currentTracks.withUnsafeBufferPointer { current in
                    stored.baseAddress == current.baseAddress
                }
            }
        }

        public func candidates(for track: Track) -> [Track] {
            guard let copyIndex, let identity = MergingProjection.trackIdentity(track) else { return [track] }
            return copyIndex.copies(ofIdentity: identity, preferences: preferences)
        }
    }

    public static func albums(
        _ albums: [Album],
        preferences: EnsembleMergingPreferences
    ) -> [DisplayAlbum] {
        DisplayAlbum.group(albums, preferences: preferences)
    }

    public static func tracks(
        _ tracks: [Track],
        preferences: EnsembleMergingPreferences,
        canPlay: ((Track) -> Bool)? = nil
    ) -> [Track] {
        guard preferences.isEnabled, preferences.mergeTracks else { return tracks }
        guard let canPlay else {
            return EnsembleMergeIdentity.collapsed(
                tracks,
                preferences: preferences,
                identity: trackIdentity,
                sourceKey: \.sourceCompositeKey
            )
        }
        return EnsembleMergeIdentity.grouped(
            tracks,
            preferences: preferences,
            identity: trackIdentity,
            sourceKey: \.sourceCompositeKey
        ).compactMap { group in
            guard group.count > 1 else { return group.first }
            return group.first(where: canPlay) ?? group.first
        }
    }

    public static func albumTracks(
        _ tracks: [Track],
        preferences: EnsembleMergingPreferences,
        canPlay: ((Track) -> Bool)? = nil
    ) -> [Track] {
        let ordered = EnsembleMergeIdentity.albumOrdered(
            tracks,
            preferences: preferences,
            discNumber: { $0.discNumber },
            trackNumber: { $0.trackNumber },
            sourceKey: \.sourceCompositeKey
        )
        return self.tracks(ordered, preferences: preferences, canPlay: canPlay)
    }

    public static func mutationCandidates(
        for track: Track,
        in tracks: [Track],
        preferences: EnsembleMergingPreferences
    ) -> [Track] {
        guard preferences.isEnabled,
              preferences.mergeTracks,
              let identity = trackIdentity(track) else { return [track] }
        return TrackCopyIndex.copies(ofIdentity: identity, in: tracks, preferences: preferences)
    }

    /// One copy of a song in the library: where it is, and the merge identity it shares with its other copies.
    public struct TrackCopy: Equatable, Sendable {
        public let sourceKey: String
        public let trackId: String
        public let identity: String

        public init(sourceKey: String, trackId: String, identity: String) {
            self.sourceKey = sourceKey
            self.trackId = trackId
            self.identity = identity
        }
    }

    /// Each track's copies on other sources, preferred source first, by the track's `playbackIdentity`.
    /// Empty unless Songs merging is on: a copy is whatever merging would show as the same song.
    public static func trackTwins(
        of tracks: [Track],
        among copies: [TrackCopy],
        preferences: EnsembleMergingPreferences
    ) -> [String: [TrackCopy]] {
        guard preferences.isEnabled, preferences.mergeTracks else { return [:] }
        let copiesByIdentity = Dictionary(grouping: copies, by: \.identity)
        var twins: [String: [TrackCopy]] = [:]
        for track in tracks {
            guard let identity = trackIdentity(track),
                  let others = copiesByIdentity[identity]?.filter({ $0.sourceKey != track.sourceCompositeKey }),
                  !others.isEmpty else { continue }
            twins[track.playbackIdentity] = preferences.ordered(others, sourceKey: \.sourceKey)
        }
        return twins
    }

    public static func trackIdentity(_ track: Track) -> String? {
        EnsembleMergeIdentity.track(
            title: track.title,
            artist: track.artistName ?? track.albumArtistName,
            album: track.albumName,
            trackNumber: track.trackNumber,
            discNumber: track.discNumber,
            duration: track.duration
        )
    }
}
