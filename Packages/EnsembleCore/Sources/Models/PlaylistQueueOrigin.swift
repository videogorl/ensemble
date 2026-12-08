import EnsembleCloud
import Foundation

/// The playlist a queued song came from, kept per queue item so the queue can offer to remove the song
public struct PlaylistQueueOrigin: Codable, Equatable, Hashable, Sendable {
    public enum Target: Equatable, Hashable, Sendable {
        case source(playlistID: String, sourceCompositeKey: String)
        case shared(CloudPlaylistID, itemRecordName: String)
    }

    public let target: Target
    /// The name the user saw, which for a merged playlist is the merged name.
    public let title: String

    public init(_ target: Target, title: String) {
        self.target = target
        self.title = title
    }

    public init(playlistID: String, sourceCompositeKey: String, title: String) {
        self.init(.source(playlistID: playlistID, sourceCompositeKey: sourceCompositeKey), title: title)
    }

    public var playlistID: String {
        switch target {
        case .source(let playlistID, _): playlistID
        case .shared(let id, _): id.playlistRowID
        }
    }

    /// Whether both name the same stored playlist, whatever title each was queued under.
    public func isSamePlaylist(as other: PlaylistQueueOrigin) -> Bool {
        target == other.target
    }

    private enum CodingKeys: String, CodingKey {
        case playlistID, sourceCompositeKey, title, sharedItemRecordName
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let playlistID = try container.decode(String.self, forKey: .playlistID)
        title = try container.decode(String.self, forKey: .title)
        if let recordName = try container.decodeIfPresent(String.self, forKey: .sharedItemRecordName) {
            guard let id = CloudPlaylistID(playlistRowID: playlistID) else {
                throw DecodingError.dataCorruptedError(
                    forKey: .playlistID, in: container, debugDescription: "Not a Shared Playlist row ID")
            }
            target = .shared(id, itemRecordName: recordName)
        } else {
            target = .source(
                playlistID: playlistID,
                sourceCompositeKey: try container.decode(String.self, forKey: .sourceCompositeKey))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(playlistID, forKey: .playlistID)
        try container.encode(title, forKey: .title)
        switch target {
        case .source(_, let sourceCompositeKey):
            try container.encode(sourceCompositeKey, forKey: .sourceCompositeKey)
        case .shared(_, let itemRecordName):
            try container.encode(Playlist.cloudPlaylistKey, forKey: .sourceCompositeKey)
            try container.encode(itemRecordName, forKey: .sharedItemRecordName)
        }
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

    public init(shared id: CloudPlaylistID, title: String, rows: [(track: Track, recordName: String)]) {
        let rowsBySong = Dictionary(grouping: rows, by: \.track.sourceScopedID)
        for (song, songRows) in rowsBySong where songRows.count == 1 {
            originsBySong[song] = PlaylistQueueOrigin(.shared(id, itemRecordName: songRows[0].recordName), title: title)
        }
    }

    public func origin(for track: Track) -> PlaylistQueueOrigin? {
        originsBySong[track.sourceScopedID]
    }
}
