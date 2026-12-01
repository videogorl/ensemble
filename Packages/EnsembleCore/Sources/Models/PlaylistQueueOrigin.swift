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

    /// Names a song within its playlist's source scope. A stored row whose track is not in the library has
    /// no library in its source key, so this scope is what lets it match the linked rows of the same song.
    public static func songIdentity(_ track: Track) -> String {
        "\(MediaSourceIdentity.playlistScopeKey(from: track.sourceCompositeKey) ?? "")||\(track.id)"
    }

    /// Origins for the songs of the given playlists, named `title`, from each playlist's COMPLETE item list
    /// (unavailable and unlinked rows count). A playlist offers a song only when it is editable, its source
    /// removes by entry identifier (one that rewrites the whole body could restore a song a lagging read
    /// still shows), every entry has one, and the song has exactly one entry. A merged song belongs to the
    /// constituent on its own server; when several constituents share a server none of them offers it.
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
            let entries = Dictionary(items.map { (Self.songIdentity($0.track), 1) }, uniquingKeysWith: +)
            for item in items where scope(item.track.sourceCompositeKey) == playlistScope
                && entries[Self.songIdentity(item.track)] == 1 {
                originsBySong[item.track.sourceScopedID] = PlaylistQueueOrigin(
                    playlistID: playlist.id,
                    sourceCompositeKey: sourceKey,
                    title: title
                )
            }
        }
    }

    /// The origins of several reads of one list; a song that more than one of them offers has none.
    public init(combining parts: [PlaylistQueueOrigins]) {
        originsBySong = Dictionary(grouping: parts.flatMap(\.originsBySong), by: \.key)
            .compactMapValues { $0.count == 1 ? $0[0].value : nil }
    }

    public func origin(for track: Track) -> PlaylistQueueOrigin? {
        originsBySong[track.sourceScopedID]
    }
}
