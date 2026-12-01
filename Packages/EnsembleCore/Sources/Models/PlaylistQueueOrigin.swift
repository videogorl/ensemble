import Foundation

/// The playlist a queued song came from, kept per queue item so the queue can offer to remove the song
/// from it. It names the playlist, not an entry: removal looks the entry up again when it runs.
public struct PlaylistQueueOrigin: Codable, Equatable, Hashable, Sendable {
    /// The exact (constituent) playlist, never a merged group.
    public let playlistID: String
    public let sourceCompositeKey: String
    /// The name the user saw, which for a merged playlist is the merged name.
    public let title: String

    public init(playlistID: String, sourceCompositeKey: String, title: String) {
        self.playlistID = playlistID
        self.sourceCompositeKey = sourceCompositeKey
        self.title = title
    }

    /// Whether both name the same stored playlist, whatever title each was queued under.
    public func isSamePlaylist(as other: PlaylistQueueOrigin) -> Bool {
        playlistID == other.playlistID && sourceCompositeKey == other.sourceCompositeKey
    }
}

/// The one playlist each song of a playback action came from, for songs that have exactly one entry in it.
/// A song with several entries, or in several playlists of the action, has none, so nothing here depends
/// on order, filtering or shuffling.
public struct PlaylistQueueOrigins: Equatable, Sendable {
    private var originsBySong: [String: PlaylistQueueOrigin] = [:]

    public init() {}

    /// The position of each song's only entry in `playlist`'s COMPLETE stored list, by the server's track id.
    /// Every row of that id counts, whatever its source says, so an unlinked or unowned copy makes the song
    /// ambiguous. A list shorter than the playlist's count, or with a missing, blank or repeated entry
    /// identifier, proves nothing and gives no song.
    static func soleEntries(of playlist: Playlist, items: [PlaylistItem]) -> [String: Int] {
        let ids = items.compactMap(\.playlistItemID)
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard let scope = MediaSourceIdentity.playlistScopeKey(from: playlist.sourceCompositeKey),
              items.count >= playlist.trackCount,
              ids.count == items.count, Set(ids).count == ids.count else { return [:] }
        return Dictionary(grouping: items.indices, by: { items[$0].track.id }).compactMapValues { rows in
            guard rows.count == 1,
                  MediaSourceIdentity.playlistScopeKey(from: items[rows[0]].track.sourceCompositeKey) == scope
            else { return nil }
            return rows[0]
        }
    }

    /// Origins for the songs of the given playlists, named `title`, from each playlist's complete stored list.
    /// A playlist offers its sole entries only when it is editable and its source removes by entry identifier
    /// (one that rewrites the whole body could restore a song a lagging read still shows). A merged song
    /// belongs to the constituent on its own server; when several constituents share a server none offers it,
    /// so pass every constituent of one action together.
    public init(title: String, playlists: [(playlist: Playlist, items: [PlaylistItem])]) {
        func scope(_ playlist: Playlist) -> String? { MediaSourceIdentity.playlistScopeKey(from: playlist.sourceCompositeKey) }
        let scopeCounts = Dictionary(grouping: playlists, by: { scope($0.playlist) }).mapValues(\.count)
        for (playlist, items) in playlists {
            guard let sourceKey = playlist.sourceCompositeKey,
                  scopeCounts[scope(playlist)] == 1,
                  playlist.supportsPlaylistEditing,
                  playlist.sourceType?.capabilities.playlistEditsRequireItemIdentifiers == true else { continue }
            let origin = PlaylistQueueOrigin(playlistID: playlist.id, sourceCompositeKey: sourceKey, title: title)
            for index in Self.soleEntries(of: playlist, items: items).values {
                originsBySong[items[index].track.sourceScopedID] = origin
            }
        }
    }

    public func origin(for track: Track) -> PlaylistQueueOrigin? {
        originsBySong[track.sourceScopedID]
    }
}
