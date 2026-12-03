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

    /// The songs to add: `tracks` as items, in order, without any whose hint matches one in `existing` or an earlier song.
    public static func itemsToAdd(from tracks: [Track], existing: [CloudPlaylistItem]) -> [CloudPlaylistItem] {
        var kept = existing
        var added: [CloudPlaylistItem] = []
        for track in tracks {
            let item = CloudPlaylistItem(track: track)
            guard !kept.contains(where: { item.hintsSameCopy(as: $0) }) else { continue }
            kept.append(item)
            added.append(item)
        }
        return added
    }
}
