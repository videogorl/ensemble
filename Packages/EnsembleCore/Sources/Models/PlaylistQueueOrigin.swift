import Foundation

/// The playlist entry a queued song came from, kept per queue item so the queue can offer to remove
/// that entry from its playlist.
public struct PlaylistQueueOrigin: Codable, Equatable, Hashable, Sendable {
    /// The exact (constituent) playlist, never a merged group.
    public let playlistID: String
    public let sourceCompositeKey: String
    /// The name the user saw, which for a merged playlist is the merged name.
    public let title: String
    /// The server's identifier for this entry, so one copy of a repeated song is removed, not another.
    public let playlistItemID: String

    public init(playlistID: String, sourceCompositeKey: String, title: String, playlistItemID: String) {
        self.playlistID = playlistID
        self.sourceCompositeKey = sourceCompositeKey
        self.title = title
        self.playlistItemID = playlistItemID
    }

    /// Whether both name the same playlist entry, whatever title each was queued under.
    public func isSameEntry(as other: PlaylistQueueOrigin) -> Bool {
        playlistID == other.playlistID
            && sourceCompositeKey == other.sourceCompositeKey
            && playlistItemID == other.playlistItemID
    }
}

/// The removable playlist entries behind one playback action, by song, in playlist order.
///
/// Queue items are made after hidden-song and offline filtering, which act on every copy of a song alike.
/// So the nth copy of a song in the queue takes the nth entry, and the value is consumed before shuffling.
public struct PlaylistQueueOrigins: Equatable, Sendable {
    private var entriesBySong: [String: [PlaylistQueueOrigin]] = [:]

    public init() {}

    /// Entries of the given playlists, named `title`. A playlist offers none unless Ensemble can remove one
    /// entry by its own identifier: it must be editable, its source must edit by item identifier (a source
    /// that rewrites the whole body could restore a song a lagging read still shows), and every entry
    /// must have one. A merged song belongs to the constituent on its own server; when several share a
    /// server the owner is ambiguous and none of them offers it.
    public init(title: String, playlists: [(playlist: Playlist, items: [PlaylistItem])]) {
        func scope(_ sourceKey: String?) -> String? { MediaSourceIdentity.playlistScopeKey(from: sourceKey) }
        let scopeCounts = Dictionary(grouping: playlists, by: { scope($0.playlist.sourceCompositeKey) }).mapValues(\.count)
        for (playlist, items) in playlists {
            guard let sourceKey = playlist.sourceCompositeKey,
                  let playlistScope = scope(sourceKey),
                  scopeCounts[playlistScope] == 1,
                  playlist.supportsPlaylistEditing,
                  playlist.sourceType?.capabilities.playlistEditsRequireItemIdentifiers == true,
                  items.allSatisfy({ $0.playlistItemID != nil }) else { continue }
            for item in items where scope(item.track.sourceCompositeKey) == playlistScope {
                guard let itemID = item.playlistItemID else { continue }
                entriesBySong[item.track.sourceScopedID, default: []].append(PlaylistQueueOrigin(
                    playlistID: playlist.id,
                    sourceCompositeKey: sourceKey,
                    title: title,
                    playlistItemID: itemID
                ))
            }
        }
    }

    public var isEmpty: Bool { entriesBySong.isEmpty }

    /// The entry for each track, taking each song's entries in order; nil where the song has none left.
    public func origins(for tracks: [Track]) -> [PlaylistQueueOrigin?] {
        var used: [String: Int] = [:]
        return tracks.map { track in
            let identity = track.sourceScopedID
            let index = used[identity, default: 0]
            used[identity] = index + 1
            guard let entries = entriesBySong[identity], entries.indices.contains(index) else { return nil }
            return entries[index]
        }
    }
}
