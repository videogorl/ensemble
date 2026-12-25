#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif

public enum EnsembleCompanionPlaybackState: String, Codable, Equatable, Sendable {
    case stopped, loading, buffering, playing, paused, failed
    public var isPlaying: Bool { self == .playing }
}

public enum EnsembleCompanionRepeatMode: Int, Codable, Equatable, Sendable {
    case off = 0
    case all = 1
    case one = 2
}

public struct EnsembleCompanionTrackSnapshot: Codable, Equatable, Sendable {
    public let id: String
    public let sourceKey: String?
    public let title: String
    public let artistName: String?
    public let albumTitle: String?
    public let artworkData: Data?
    public var albumID: String?
    public var artistID: String?
    public var trackNumber: Int?
    public var discNumber: Int?
    public var duration: TimeInterval?
    public var isFavorite: Bool?

    public init(id: String, sourceKey: String?, title: String, artistName: String?, albumTitle: String?, artworkData: Data?, albumID: String? = nil, artistID: String? = nil, trackNumber: Int? = nil, discNumber: Int? = nil, duration: TimeInterval? = nil, isFavorite: Bool? = nil) {
        self.id = id
        self.sourceKey = sourceKey
        self.title = title
        self.artistName = artistName
        self.albumTitle = albumTitle
        self.artworkData = artworkData
        self.albumID = albumID
        self.artistID = artistID
        self.trackNumber = trackNumber
        self.discNumber = discNumber
        self.duration = duration
        self.isFavorite = isFavorite
    }
}

public struct EnsembleCompanionPlaylistTargetSnapshot: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let title: String
    public let sourceKey: String
    public let updatedAt: TimeInterval?

    public init(id: String, title: String, sourceKey: String, updatedAt: TimeInterval?) {
        self.id = id
        self.title = title
        self.sourceKey = sourceKey
        self.updatedAt = updatedAt
    }
}

public struct EnsembleCompanionSessionSnapshot: Codable, Equatable, Sendable {
    public let currentTrack: EnsembleCompanionTrackSnapshot?
    public let playbackState: EnsembleCompanionPlaybackState
    public let playbackError: String?
    public let currentTime: TimeInterval
    public let duration: TimeInterval
    public let currentQueueIndex: Int
    public let queueCount: Int
    public let isShuffleEnabled: Bool
    public let repeatMode: EnsembleCompanionRepeatMode
    public let updatedAt: Date
    public var queueRevision: Int?
    public var isAutoplayEnabled: Bool?
    public var enabledSourceKeys: [String]?
    public var isQueueProtected: Bool?
    /// The iPhone resolves `EnsembleCompanionCommand.collection` itself. Older iPhone builds omit it.
    public var supportsCollections: Bool?

    public init(currentTrack: EnsembleCompanionTrackSnapshot?, playbackState: EnsembleCompanionPlaybackState, playbackError: String?, currentTime: TimeInterval, duration: TimeInterval, currentQueueIndex: Int, queueCount: Int, isShuffleEnabled: Bool, repeatMode: EnsembleCompanionRepeatMode, updatedAt: Date, queueRevision: Int? = nil, isAutoplayEnabled: Bool? = nil, enabledSourceKeys: [String]? = nil, isQueueProtected: Bool? = nil, supportsCollections: Bool? = nil) {
        self.currentTrack = currentTrack
        self.playbackState = playbackState
        self.playbackError = playbackError
        self.currentTime = currentTime
        self.duration = duration
        self.currentQueueIndex = currentQueueIndex
        self.queueCount = queueCount
        self.isShuffleEnabled = isShuffleEnabled
        self.repeatMode = repeatMode
        self.updatedAt = updatedAt
        self.queueRevision = queueRevision
        self.isAutoplayEnabled = isAutoplayEnabled
        self.enabledSourceKeys = enabledSourceKeys
        self.isQueueProtected = isQueueProtected
        self.supportsCollections = supportsCollections
    }

    public var progress: Double {
        guard duration > 0 else { return 0 }
        return max(0, min(1, currentTime / duration))
    }
}

public struct EnsembleCompanionQueueItemSnapshot: Codable, Equatable, Sendable {
    public let id: String
    public let sourceKey: String?
    public let playlistItemID: String?
    public let source: String
    public let title: String
    public let artistName: String?
    public let albumTitle: String?
    public let artworkData: Data?

    public init(id: String, sourceKey: String?, playlistItemID: String?, source: String, title: String, artistName: String?, albumTitle: String?, artworkData: Data?) {
        self.id = id
        self.sourceKey = sourceKey
        self.playlistItemID = playlistItemID
        self.source = source
        self.title = title
        self.artistName = artistName
        self.albumTitle = albumTitle
        self.artworkData = artworkData
    }
}

public struct EnsembleCompanionQueueSnapshot: Codable, Equatable, Sendable {
    public let items: [EnsembleCompanionQueueItemSnapshot]
    public let currentQueueIndex: Int
    public let revision: Int
    public let totalUpcomingCount: Int?

    public init(items: [EnsembleCompanionQueueItemSnapshot], currentQueueIndex: Int, revision: Int, totalUpcomingCount: Int?) {
        self.items = items
        self.currentQueueIndex = currentQueueIndex
        self.revision = revision
        self.totalUpcomingCount = totalUpcomingCount
    }
}

public struct EnsembleCompanionTrackPayload: Codable, Equatable, Sendable {
    public let id: String
    public let playlistItemID: String?
    public let title: String
    public let artistName: String?
    public let albumID: String?
    public let artistID: String?
    public let albumTitle: String?
    public let trackNumber: Int?
    public let discNumber: Int?
    public let duration: TimeInterval
    public let artworkPath: String?
    public let streamKey: String?
    public let sourceKey: String

    public init(id: String, playlistItemID: String?, title: String, artistName: String?, albumID: String?, artistID: String?, albumTitle: String?, trackNumber: Int?, discNumber: Int?, duration: TimeInterval, artworkPath: String?, streamKey: String?, sourceKey: String) {
        self.id = id
        self.playlistItemID = playlistItemID
        self.title = title
        self.artistName = artistName
        self.albumID = albumID
        self.artistID = artistID
        self.albumTitle = albumTitle
        self.trackNumber = trackNumber
        self.discNumber = discNumber
        self.duration = duration
        self.artworkPath = artworkPath
        self.streamKey = streamKey
        self.sourceKey = sourceKey
    }
}

/// A list the Watch shows, named so the iPhone can read the whole list from its own library instead of
/// receiving every track: a merged album, artist or playlist is all of its members.
public struct EnsembleCompanionCollection: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Equatable, Sendable {
        case album, artist, playlist
        /// Every song in `members`' libraries (no member means every library), as the Songs list shows them.
        case songs
        case favorites
    }

    public enum Order: String, Codable, Equatable, Sendable {
        /// The collection's own order (album order, playlist order).
        case collection
        case title, artist
        /// Songs and Favorites: grouped by index letter, then by title.
        case indexedTitleAscending, indexedTitleDescending
    }

    public struct Member: Codable, Equatable, Sendable {
        public let id: String
        public let sourceKey: String

        public init(id: String, sourceKey: String) {
            self.id = id
            self.sourceKey = sourceKey
        }
    }

    public let kind: Kind
    public let members: [Member]
    public let order: Order
    public let favoritesOnly: Bool

    public init(kind: Kind, members: [Member], order: Order = .collection, favoritesOnly: Bool = false) {
        self.kind = kind
        self.members = members
        self.order = order
        self.favoritesOnly = favoritesOnly
    }
}

public enum EnsembleCompanionCommandKind: String, Codable, Equatable, Sendable {
    case togglePlayPause, next, previous, seek
    case play, shuffle, radio, playNext, playLast
    case toggleShuffle, cycleRepeatMode
    case requestQueue, requestQueueArtwork, playQueueItem, toggleAutoplay
    case requestPlaylistTargets, setItemFavorite, addItemsToPlaylist, createPlaylist, deleteCurrentItem

    public var isMutating: Bool {
        switch self {
        case .requestQueue, .requestQueueArtwork, .requestPlaylistTargets: false
        default: true
        }
    }
}

public struct EnsembleCompanionCommand: Codable, Sendable {
    public let id: UUID
    public let kind: EnsembleCompanionCommandKind
    public let time: TimeInterval?
    public let itemID: String?
    public let itemSourceKey: String?
    public let itemPlaylistItemID: String?
    public let queueRevision: Int?
    public let tracks: [EnsembleCompanionTrackPayload]?
    /// Index in `tracks` where `.play` starts. Older Watch builds omit it and send one track.
    public let startIndex: Int?
    /// The list to act on, read by the iPhone in place of `tracks`; `.play` starts at the `item…` track.
    public let collection: EnsembleCompanionCollection?
    public let booleanValue: Bool?
    public let repeatMode: EnsembleCompanionRepeatMode?
    public let targetID: String?
    public let targetSourceKey: String?
    public let targetTitle: String?

    public init(id: UUID = UUID(), kind: EnsembleCompanionCommandKind, time: TimeInterval? = nil, itemID: String? = nil, itemSourceKey: String? = nil, itemPlaylistItemID: String? = nil, queueRevision: Int? = nil, tracks: [EnsembleCompanionTrackPayload]? = nil, startIndex: Int? = nil, collection: EnsembleCompanionCollection? = nil, booleanValue: Bool? = nil, repeatMode: EnsembleCompanionRepeatMode? = nil, targetID: String? = nil, targetSourceKey: String? = nil, targetTitle: String? = nil) {
        self.id = id
        self.kind = kind
        self.time = time
        self.itemID = itemID
        self.itemSourceKey = itemSourceKey
        self.itemPlaylistItemID = itemPlaylistItemID
        self.queueRevision = queueRevision
        self.tracks = tracks
        self.startIndex = startIndex
        self.collection = collection
        self.booleanValue = booleanValue
        self.repeatMode = repeatMode
        self.targetID = targetID
        self.targetSourceKey = targetSourceKey
        self.targetTitle = targetTitle
    }
}

public struct EnsembleCompanionCommandResponse: Codable, Sendable {
    public let commandID: UUID?
    public let accepted: Bool
    public let errorMessage: String?
    public let snapshot: EnsembleCompanionSessionSnapshot?
    public let queue: EnsembleCompanionQueueSnapshot?
    public let playlistTargets: [EnsembleCompanionPlaylistTargetSnapshot]?
    /// The iPhone could not read the command's collection; send the tracks instead.
    public let needsTracks: Bool?

    public init(commandID: UUID? = nil, accepted: Bool, errorMessage: String? = nil, snapshot: EnsembleCompanionSessionSnapshot? = nil, queue: EnsembleCompanionQueueSnapshot? = nil, playlistTargets: [EnsembleCompanionPlaylistTargetSnapshot]? = nil, needsTracks: Bool? = nil) {
        self.commandID = commandID
        self.accepted = accepted
        self.errorMessage = errorMessage
        self.snapshot = snapshot
        self.queue = queue
        self.playlistTargets = playlistTargets
        self.needsTracks = needsTracks
    }
}

public enum EnsembleCompanionPayloadKey {
    public static let command = "command"
    public static let response = "response"
    public static let snapshot = "snapshot"
}

public enum EnsembleCompanionQueuePolicy {
    public static func acceptsReplacement(commandRevision: Int?, currentRevision: Int, isProtected: Bool, isConfirmed: Bool) -> Bool {
        commandRevision == currentRevision && (!isProtected || isConfirmed)
    }

    /// The slice of a list to send so the iPhone queues the tracks around the tapped one when the whole list does
    /// not fit in one Watch Connectivity message, and where the tapped track sits in that slice. A quarter of the
    /// window precedes it, for Previous.
    public static func playWindow(count: Int, startIndex: Int, limit: Int) -> (range: Range<Int>, startIndex: Int) {
        guard count > 0, limit > 0 else { return (0..<0, 0) }
        let index = min(max(0, startIndex), count - 1)
        let lower = max(0, min(index - limit / 4, count - limit))
        return (lower..<min(count, lower + limit), index - lower)
    }

    /// Where a received `.play` starts; a missing or out-of-range index starts at the first track.
    public static func startIndex(_ requested: Int?, trackCount: Int) -> Int {
        guard let requested, (0..<trackCount).contains(requested) else { return 0 }
        return requested
    }

    public static func matchingIndex(itemID: String, sourceKey: String?, stableItemID: String?, in items: [EnsembleCompanionQueueIdentity]) -> Int? {
        items.firstIndex {
            $0.id == itemID && (sourceKey == nil || $0.sourceKey == sourceKey)
        } ?? items.firstIndex {
            stableItemID != nil && $0.playlistItemID == stableItemID && $0.sourceKey == sourceKey
        }
    }
}

public struct EnsembleCompanionQueueIdentity: Equatable, Sendable {
    public let id: String
    public let sourceKey: String?
    public let playlistItemID: String?

    public init(id: String, sourceKey: String?, playlistItemID: String?) {
        self.id = id
        self.sourceKey = sourceKey
        self.playlistItemID = playlistItemID
    }
}

public extension EnsembleCompanionCollection {
    /// Filters and orders a list as the Watch shows it. The Watch and the iPhone both call this, so the iPhone
    /// queues the same tracks after the tapped one. Ties fall back to artist, title, then `id`, so both devices
    /// order them alike although they read the tracks in different orders.
    static func arranged<Value>(
        _ tracks: [Value],
        order: Order,
        favoritesOnly: Bool,
        id: (Value) -> String,
        title: (Value) -> String,
        artist: (Value) -> String?,
        isFavorite: (Value) -> Bool
    ) -> [Value] {
        let tracks = favoritesOnly ? tracks.filter(isFavorite) : tracks
        guard order != .collection else { return tracks }
        let descending = order == .indexedTitleDescending
        return tracks
            .map { track -> (key: (letter: String, first: String, second: String, id: String), track: Value) in
                switch order {
                case .artist:
                    return (("", artist(track) ?? "", title(track), id(track)), track)
                case .indexedTitleAscending, .indexedTitleDescending:
                    return ((title(track).ensembleIndexingLetter, title(track), artist(track) ?? "", id(track)), track)
                case .title, .collection:
                    return (("", title(track), artist(track) ?? "", id(track)), track)
                }
            }
            .sorted { lhs, rhs in
                let ascending: Bool
                if lhs.key.letter != rhs.key.letter {
                    ascending = lhs.key.letter < rhs.key.letter
                } else if case let first = displayCompare(lhs.key.first, rhs.key.first), first != .orderedSame {
                    ascending = first == .orderedAscending
                } else if case let second = displayCompare(lhs.key.second, rhs.key.second), second != .orderedSame {
                    ascending = second == .orderedAscending
                } else if lhs.key.id != rhs.key.id {
                    ascending = lhs.key.id < rhs.key.id
                } else {
                    return false
                }
                return ascending != descending
            }
            .map(\.track)
    }

    private static func displayCompare(_ lhs: String, _ rhs: String) -> ComparisonResult {
        #if canImport(Darwin)
        lhs.localizedStandardCompare(rhs)
        #else
        if lhs < rhs { return .orderedAscending }
        return lhs == rhs ? .orderedSame : .orderedDescending
        #endif
    }
}
