import EnsembleCloud
import EnsembleDomain
import Foundation

extension CloudPlaylistItem {
    /// The song's title, identity fields and hints to its own copy, and nothing else: adding makes no lookups.
    /// Unknown numbers are left out, and the hints name only the song's own source.
    public init(track: Track, addedAt: Date = Date()) {
        var plexServerID: String?
        var plexRatingKey: String?
        if track.sourceType == .plex, let scope = EnsembleSourceScope(sourceKey: track.sourceCompositeKey) {
            plexServerID = scope.serverID
            plexRatingKey = track.id
        }
        self.init(
            addedAt: addedAt,
            title: track.title,
            artist: track.artistName ?? track.albumArtistName,
            album: track.albumName,
            trackNumber: track.trackNumber > 0 ? track.trackNumber : nil,
            discNumber: track.discNumber > 0 ? track.discNumber : nil,
            durationMs: track.duration > 0 ? Int64((track.duration * 1000).rounded(.down)) : nil,
            plexServerID: plexServerID,
            plexRatingKey: plexRatingKey,
            appleCatalogID: track.appleMusicCatalogID,
            appleLibraryID: track.appleMusicLibraryID
        )
    }

    /// True when both hint the very same copy. Similar songs (another version, another album) are not the same.
    func hintsSameCopy(as other: CloudPlaylistItem) -> Bool {
        if let server = plexServerID, let key = plexRatingKey,
           server == other.plexServerID, key == other.plexRatingKey { return true }
        if let id = appleCatalogID, id == other.appleCatalogID { return true }
        if let id = appleLibraryID, id == other.appleLibraryID { return true }
        return false
    }

    public static func itemsToAdd(from tracks: [Track], existing: [CloudPlaylistItem]) -> [CloudPlaylistItem] {
        itemsToAdd(tracks.map { CloudPlaylistItem(track: $0) }, existing: existing)
    }

    /// Whether every one of `items` is already among `existing`, by the rule `itemsToAdd` skips with.
    /// Stops at the first song that isn't, so a picker can ask it of every playlist.
    public static func allAlreadyAdded(_ items: [CloudPlaylistItem], to existing: [CloudPlaylistItem]) -> Bool {
        items.allSatisfy { item in existing.contains { item.hintsSameCopy(as: $0) } }
    }

    /// Copies of another Shared Playlist's songs, added now and kept in their order.
    public static func copies(of items: [CloudPlaylistItem], addedAt now: Date = Date()) -> [CloudPlaylistItem] {
        items.enumerated().map { index, item in
            var copy = item
            copy.addedAt = now.addingTimeInterval(Double(index) / 1000)
            copy.position = nil
            return copy
        }
    }

    /// The songs to add: `items`, in order, without any whose hint matches one in `existing` or an earlier song.
    public static func itemsToAdd(_ items: [CloudPlaylistItem], existing: [CloudPlaylistItem]) -> [CloudPlaylistItem] {
        var kept = existing
        var added: [CloudPlaylistItem] = []
        for item in items {
            guard !kept.contains(where: { item.hintsSameCopy(as: $0) }) else { continue }
            kept.append(item)
            added.append(item)
        }
        return added
    }
}
