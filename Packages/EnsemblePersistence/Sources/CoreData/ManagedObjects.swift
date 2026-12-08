import CoreData
import Foundation

// MARK: - CDMusicSource

@objc(CDMusicSource)
public class CDMusicSource: NSManagedObject {
    @NSManaged public var compositeKey: String
    @NSManaged public var type: String
    @NSManaged public var accountId: String
    @NSManaged public var serverId: String
    @NSManaged public var libraryId: String
    @NSManaged public var displayName: String?
    @NSManaged public var accountName: String?
    @NSManaged public var lastSyncedAt: Date?
    @NSManaged public var artists: NSSet?
    @NSManaged public var albums: NSSet?
    @NSManaged public var tracks: NSSet?
    @NSManaged public var genres: NSSet?
    @NSManaged public var playlists: NSSet?
}

extension CDMusicSource {
    @nonobjc public class func fetchRequest() -> NSFetchRequest<CDMusicSource> {
        return NSFetchRequest<CDMusicSource>(entityName: "CDMusicSource")
    }
}

// MARK: - CDServer

@objc(CDServer)
public class CDServer: NSManagedObject {
    @NSManaged public var clientIdentifier: String
    @NSManaged public var name: String
    @NSManaged public var url: String
    @NSManaged public var accessToken: String?
    @NSManaged public var platform: String?
    @NSManaged public var artists: NSSet?
}

extension CDServer {
    @nonobjc public class func fetchRequest() -> NSFetchRequest<CDServer> {
        return NSFetchRequest<CDServer>(entityName: "CDServer")
    }
}

// MARK: - CDSyncCursor

@objc(CDSyncCursor)
public class CDSyncCursor: NSManagedObject {
    @NSManaged public var scopeKey: String
    @NSManaged public var scopeType: String
    /// A value a scope keeps beside its dates, such as the account a history cursor belongs to.
    @NSManaged public var scopeValue: String?
    @NSManaged public var lastIncrementalSyncAt: Date?
    @NSManaged public var lastInventorySyncAt: Date?
    @NSManaged public var lastFullSyncAt: Date?
    @NSManaged public var lastSuccessfulSyncAt: Date?
    @NSManaged public var updatedAt: Date?
}

extension CDSyncCursor {
    @nonobjc public class func fetchRequest() -> NSFetchRequest<CDSyncCursor> {
        return NSFetchRequest<CDSyncCursor>(entityName: "CDSyncCursor")
    }
}

// MARK: - CDListen

/// One listen: a track the user played, with a snapshot of its metadata so
/// the entry still counts after the song leaves the library.
@objc(CDListen)
public class CDListen: NSManagedObject {
    @NSManaged public var id: String
    @NSManaged public var sourceCompositeKey: String
    @NSManaged public var trackKey: String
    @NSManaged public var title: String
    @NSManaged public var artistName: String?
    @NSManaged public var albumName: String?
    @NSManaged public var genreNames: String?
    @NSManaged public var year: Int32
    /// Track length in seconds; 0 when unknown.
    @NSManaged public var duration: Double
    @NSManaged public var startedAt: Date
    /// Seconds actually heard; 0 for imported rows, which only know a play happened.
    @NSManaged public var secondsListened: Double
    @NSManaged public var completed: Bool
    @NSManaged public var skipped: Bool
    @NSManaged public var contextKind: String?
    @NSManaged public var contextID: String?
    @NSManaged public var deviceName: String?
    @NSManaged public var devicePlatform: String?
    @NSManaged public var origin: String
}

extension CDListen {
    @nonobjc public class func fetchRequest() -> NSFetchRequest<CDListen> {
        return NSFetchRequest<CDListen>(entityName: "CDListen")
    }
}

// MARK: - CDArtist

@objc(CDArtist)
public class CDArtist: NSManagedObject {
    @NSManaged public var actionCapabilitiesData: Data?
    @NSManaged public var ratingKey: String
    @NSManaged public var key: String
    @NSManaged public var name: String
    @NSManaged public var summary: String?
    @NSManaged public var thumbPath: String?
    @NSManaged public var artPath: String?
    @NSManaged public var dateAdded: Date?
    @NSManaged public var dateModified: Date?
    @NSManaged public var updatedAt: Date?
    @NSManaged public var sourceCompositeKey: String?
    @NSManaged public var server: CDServer?
    @NSManaged public var source: CDMusicSource?
    @NSManaged public var albums: NSSet?
}

extension CDArtist {
    @nonobjc public class func fetchRequest() -> NSFetchRequest<CDArtist> {
        return NSFetchRequest<CDArtist>(entityName: "CDArtist")
    }

    /// O(n) lookup for the newest album by year (avoids sorting the full set)
    public var newestAlbum: CDAlbum? {
        (albums as? Set<CDAlbum>)?.max(by: { $0.year < $1.year })
    }
}

// MARK: - CDAlbum

@objc(CDAlbum)
public class CDAlbum: NSManagedObject {
    @NSManaged public var actionCapabilitiesData: Data?
    @NSManaged public var ratingKey: String
    @NSManaged public var key: String
    @NSManaged public var title: String
    @NSManaged public var artistName: String?
    @NSManaged public var albumArtist: String?
    @NSManaged public var summary: String?
    @NSManaged public var thumbPath: String?
    @NSManaged public var artPath: String?
    @NSManaged public var year: Int32
    @NSManaged public var trackCount: Int32
    @NSManaged public var dateAdded: Date?
    @NSManaged public var dateModified: Date?
    @NSManaged public var lastRatedAt: Date?
    @NSManaged public var rating: Int16
    @NSManaged public var updatedAt: Date?
    @NSManaged public var genreNames: String?
    @NSManaged public var releaseFormat: String?
    @NSManaged public var sourceCompositeKey: String?
    @NSManaged public var artist: CDArtist?
    @NSManaged public var source: CDMusicSource?
    @NSManaged public var tracks: NSSet?
}

extension CDAlbum {
    @nonobjc public class func fetchRequest() -> NSFetchRequest<CDAlbum> {
        return NSFetchRequest<CDAlbum>(entityName: "CDAlbum")
    }

    public var tracksArray: [CDTrack] {
        let set = tracks as? Set<CDTrack> ?? []
        return set.sorted {
            if $0.discNumber != $1.discNumber {
                return $0.discNumber < $1.discNumber
            }
            return $0.trackNumber < $1.trackNumber
        }
    }

}

// MARK: - CDTrack

@objc(CDTrack)
public class CDTrack: NSManagedObject {
    @NSManaged public var actionCapabilitiesData: Data?
    @NSManaged public var ratingKey: String
    @NSManaged public var key: String
    @NSManaged public var title: String
    @NSManaged public var artistName: String?
    @NSManaged public var albumName: String?
    @NSManaged public var trackNumber: Int32
    @NSManaged public var discNumber: Int32
    @NSManaged public var duration: Int64  // Milliseconds
    @NSManaged public var thumbPath: String?
    @NSManaged public var streamKey: String?
    @NSManaged public var localFilePath: String?
    @NSManaged public var dateAdded: Date?
    @NSManaged public var dateModified: Date?
    @NSManaged public var lastPlayed: Date?
    @NSManaged public var lastRatedAt: Date?
    @NSManaged public var rating: Int16
    @NSManaged public var isFavorite: NSNumber?
    @NSManaged public var playCount: Int32
    @NSManaged public var updatedAt: Date?
    @NSManaged public var genreNames: String?
    @NSManaged public var sourceCompositeKey: String?
    @NSManaged public var streamId: Int32
    @NSManaged public var album: CDAlbum?
    @NSManaged public var source: CDMusicSource?
    @NSManaged public var download: CDDownload?
    @NSManaged public var offlineMemberships: NSSet?
    @NSManaged public var playlistTracks: NSSet?
}

extension CDTrack {
    @nonobjc public class func fetchRequest() -> NSFetchRequest<CDTrack> {
        return NSFetchRequest<CDTrack>(entityName: "CDTrack")
    }

    public var durationSeconds: TimeInterval {
        TimeInterval(duration) / 1000.0
    }

    public var isDownloaded: Bool {
        localFilePath != nil
    }
}

// MARK: - CDPlaylist

@objc(CDPlaylist)
public class CDPlaylist: NSManagedObject {
    @NSManaged public var ratingKey: String
    @NSManaged public var key: String
    @NSManaged public var title: String
    @NSManaged public var summary: String?
    @NSManaged public var compositePath: String?
    @NSManaged public var fallbackArtworkPath: String?
    @NSManaged public var fallbackArtworkRatingKey: String?
    @NSManaged public var fallbackArtworkSourceCompositeKey: String?
    @NSManaged public var canAddItems: NSNumber?
    @NSManaged public var canRename: NSNumber?
    @NSManaged public var canReorder: NSNumber?
    @NSManaged public var canDelete: NSNumber?
    @NSManaged public var actionUnavailableReason: String?
    @NSManaged public var isSmart: Bool
    @NSManaged public var duration: Int64
    @NSManaged public var trackCount: Int32
    @NSManaged public var dateAdded: Date?
    @NSManaged public var dateModified: Date?
    @NSManaged public var lastPlayed: Date?
    @NSManaged public var lastRatedAt: Date?
    @NSManaged public var rating: Int16
    @NSManaged public var updatedAt: Date?
    @NSManaged public var sourceCompositeKey: String?
    @NSManaged public var source: CDMusicSource?
    @NSManaged public var playlistTracks: NSSet?
}

extension CDPlaylist {
    @nonobjc public class func fetchRequest() -> NSFetchRequest<CDPlaylist> {
        return NSFetchRequest<CDPlaylist>(entityName: "CDPlaylist")
    }

    public var tracksArray: [CDTrack] {
        let memberships = playlistItemsArray
        let result = memberships.compactMap { $0.track }
        if result.count != memberships.count {
            let nilIndices = memberships.enumerated().filter { $0.element.track == nil }.map { $0.offset }
            EnsembleLogger.debug("⚠️ CDPlaylist.tracksArray '\(title)': \(memberships.count) CDPlaylistTrack entries but only \(result.count) have non-nil track. Nil at indices: \(nilIndices)")
        }
        return result
    }

    /// Rows in position order. A store that has not finished its membership backfill can
    /// still hold exact duplicates of one item at one position; show each once.
    public var playlistItemsArray: [CDPlaylistTrack] {
        var seen = Set<PlaylistMembershipPosition>()
        return (playlistTracks as? Set<CDPlaylistTrack> ?? []).sorted { $0.order < $1.order }.filter {
            seen.insert(PlaylistMembershipPosition(
                order: $0.order,
                item: PlaylistMembershipItem(
                    itemID: $0.playlistItemID,
                    trackRatingKey: $0.trackRatingKey,
                    linkedTrackRatingKey: $0.track?.ratingKey,
                    objectID: $0.objectID
                )
            )).inserted
        }
    }

    public var hasUnavailableTracks: Bool {
        let memberships = playlistTracks as? Set<CDPlaylistTrack> ?? []
        return memberships.count < Int(trackCount) || memberships.contains { $0.track == nil }
    }

    public var persistedActionCapabilities: PlaylistActionCapabilities? {
        guard let canAddItems, let canRename, let canReorder, let canDelete else {
            return nil
        }
        return PlaylistActionCapabilities(
            canAddItems: canAddItems.boolValue,
            canRename: canRename.boolValue,
            canReorder: canReorder.boolValue,
            canDelete: canDelete.boolValue,
            unavailableReason: actionUnavailableReason
        )
    }
}

// MARK: - CDPlaylistTrack

/// What a membership row says about its item. The fields are different namespaces (an item
/// ID "42" is not track rating key "42"), so they are compared field by field. Two rows at
/// one position are the same item only when every field is equal, which is what the old
/// concurrent writer produced; rows that might describe one item through different fields
/// are not treated as duplicates. A row with no item information is unique.
struct PlaylistMembershipItem: Hashable {
    let itemID: String?
    let trackRatingKey: String?
    let linkedTrackRatingKey: String?
    let objectID: NSManagedObjectID?

    init(itemID: String?, trackRatingKey: String?, linkedTrackRatingKey: String?, objectID: NSManagedObjectID) {
        self.itemID = itemID
        self.trackRatingKey = trackRatingKey
        self.linkedTrackRatingKey = linkedTrackRatingKey
        self.objectID = itemID == nil && trackRatingKey == nil && linkedTrackRatingKey == nil ? objectID : nil
    }
}

struct PlaylistMembershipPosition: Hashable {
    let order: Int32
    let item: PlaylistMembershipItem
}

@objc(CDPlaylistTrack)
public class CDPlaylistTrack: NSManagedObject {
    @NSManaged public var order: Int32
    @NSManaged public var playlistItemID: String?
    /// Copies of the owning playlist's identity: Core Data constraints cannot name a
    /// relationship. Position within a playlist is unique; the same track may repeat.
    @NSManaged public var playlistRatingKey: String?
    @NSManaged public var playlistSourceCompositeKey: String?
    @NSManaged public var trackRatingKey: String?
    @NSManaged public var trackSourceCompositeKey: String?
    @NSManaged public var trackKey: String?
    @NSManaged public var trackTitle: String?
    @NSManaged public var trackArtistName: String?
    @NSManaged public var trackAlbumName: String?
    @NSManaged public var trackDuration: Double
    @NSManaged public var trackThumbPath: String?
    @NSManaged public var playlist: CDPlaylist?
    @NSManaged public var track: CDTrack?
}

extension CDPlaylistTrack {
    @nonobjc public class func fetchRequest() -> NSFetchRequest<CDPlaylistTrack> {
        return NSFetchRequest<CDPlaylistTrack>(entityName: "CDPlaylistTrack")
    }
}

// MARK: - CDDownload

@objc(CDDownload)
public class CDDownload: NSManagedObject {
    @NSManaged public var status: String?
    @NSManaged public var progress: Float
    @NSManaged public var quality: String?
    @NSManaged public var filePath: String?
    @NSManaged public var fileSize: Int64
    @NSManaged public var startedAt: Date?
    @NSManaged public var completedAt: Date?
    @NSManaged public var error: String?
    @NSManaged public var track: CDTrack?
}

// MARK: - CDOfflineDownloadTarget

@objc(CDOfflineDownloadTarget)
public class CDOfflineDownloadTarget: NSManagedObject {
    @NSManaged public var key: String
    @NSManaged public var kind: String
    @NSManaged public var ratingKey: String?
    @NSManaged public var sourceCompositeKey: String?
    @NSManaged public var cloudAccount: String?
    @NSManaged public var displayName: String?
    @NSManaged public var status: String?
    @NSManaged public var totalTrackCount: Int32
    @NSManaged public var completedTrackCount: Int32
    @NSManaged public var progress: Float
    @NSManaged public var lastError: String?
    @NSManaged public var createdAt: Date?
    @NSManaged public var updatedAt: Date?
    @NSManaged public var memberships: NSSet?
}

extension CDOfflineDownloadTarget {
    @nonobjc public class func fetchRequest() -> NSFetchRequest<CDOfflineDownloadTarget> {
        return NSFetchRequest<CDOfflineDownloadTarget>(entityName: "CDOfflineDownloadTarget")
    }

    public enum Kind: String {
        case library
        case album
        case artist
        case playlist
        case favorites
    }

    public enum Status: String {
        case pending
        case downloading
        case completed
        case paused
        case failed
    }

    public var targetKind: Kind {
        get { Kind(rawValue: kind) ?? .library }
        set { kind = newValue.rawValue }
    }

    public var targetStatus: Status {
        get { Status(rawValue: status ?? "") ?? .pending }
        set { status = newValue.rawValue }
    }
}

// MARK: - CDOfflineDownloadMembership

@objc(CDOfflineDownloadMembership)
public class CDOfflineDownloadMembership: NSManagedObject {
    @NSManaged public var id: String
    @NSManaged public var targetKey: String
    @NSManaged public var trackRatingKey: String
    @NSManaged public var trackSourceCompositeKey: String
    @NSManaged public var createdAt: Date?
    @NSManaged public var target: CDOfflineDownloadTarget?
    @NSManaged public var track: CDTrack?
}

extension CDOfflineDownloadMembership {
    @nonobjc public class func fetchRequest() -> NSFetchRequest<CDOfflineDownloadMembership> {
        return NSFetchRequest<CDOfflineDownloadMembership>(entityName: "CDOfflineDownloadMembership")
    }
}

extension CDDownload {
    @nonobjc public class func fetchRequest() -> NSFetchRequest<CDDownload> {
        return NSFetchRequest<CDDownload>(entityName: "CDDownload")
    }

    public enum Status: String {
        case pending
        case downloading
        case completed
        case failed
        case paused
    }

    /// A completed artifact can remain playable while its replacement is queued.
    public var hasStoredFile: Bool {
        filePath?.isEmpty == false
    }

    public var downloadStatus: Status {
        get { Status(rawValue: status ?? "") ?? .pending }
        set { status = newValue.rawValue }
    }
}

// MARK: - CDGenre

@objc(CDGenre)
public class CDGenre: NSManagedObject {
    @NSManaged public var ratingKey: String?
    @NSManaged public var key: String
    @NSManaged public var title: String
    @NSManaged public var sourceCompositeKey: String?
    @NSManaged public var source: CDMusicSource?
}

extension CDGenre {
    @nonobjc public class func fetchRequest() -> NSFetchRequest<CDGenre> {
        return NSFetchRequest<CDGenre>(entityName: "CDGenre")
    }
}

// MARK: - CDMood

@objc(CDMood)
public class CDMood: NSManagedObject {
    @NSManaged public var id: String
    @NSManaged public var key: String
    @NSManaged public var title: String
    @NSManaged public var sourceCompositeKey: String?
}

extension CDMood {
    @nonobjc public class func fetchRequest() -> NSFetchRequest<CDMood> {
        return NSFetchRequest<CDMood>(entityName: "CDMood")
    }
}

// MARK: - CDHomeFeedSnapshot

@objc(CDHomeFeedSnapshot)
public class CDHomeFeedSnapshot: NSManagedObject {
    @NSManaged public var id: String
    @NSManaged public var sourceScopeKey: String?
    @NSManaged public var sourceName: String?
    @NSManaged public var createdAt: Date?
    @NSManaged public var fetchedAt: Date?
    @NSManaged public var refreshReason: String?
    @NSManaged public var freshnessState: String?
    @NSManaged public var schemaVersion: Int16
    @NSManaged public var isLastGood: Bool
    @NSManaged public var hubs: NSOrderedSet?
}

extension CDHomeFeedSnapshot {
    @nonobjc public class func fetchRequest() -> NSFetchRequest<CDHomeFeedSnapshot> {
        return NSFetchRequest<CDHomeFeedSnapshot>(entityName: "CDHomeFeedSnapshot")
    }

    public var hubsArray: [CDHub] {
        return hubs?.array as? [CDHub] ?? []
    }
}

// MARK: - CDHub

@objc(CDHub)
public class CDHub: NSManagedObject {
    @NSManaged public var id: String
    @NSManaged public var title: String
    @NSManaged public var type: String
    @NSManaged public var context: String?
    @NSManaged public var order: Int16
    @NSManaged public var semanticKind: String?
    @NSManaged public var sourceScopeServerCompositeKey: String?
    @NSManaged public var sourceScopeSourceCompositeKey: String?
    @NSManaged public var items: NSOrderedSet?
    @NSManaged public var snapshot: CDHomeFeedSnapshot?
}

extension CDHub {
    @nonobjc public class func fetchRequest() -> NSFetchRequest<CDHub> {
        return NSFetchRequest<CDHub>(entityName: "CDHub")
    }

    public var itemsArray: [CDHubItem] {
        return items?.array as? [CDHubItem] ?? []
    }
}

// MARK: - CDHubItem

@objc(CDHubItem)
public class CDHubItem: NSManagedObject {
    @NSManaged public var id: String
    @NSManaged public var key: String?
    @NSManaged public var type: String
    @NSManaged public var title: String
    @NSManaged public var subtitle: String?
    @NSManaged public var thumbPath: String?
    @NSManaged public var sourceCompositeKey: String
    @NSManaged public var year: NSNumber?
    @NSManaged public var addedAt: Date?
    @NSManaged public var lastViewedAt: Date?
    @NSManaged public var viewCount: NSNumber?
    @NSManaged public var order: Int16
    @NSManaged public var hub: CDHub?
}

extension CDHubItem {
    @nonobjc public class func fetchRequest() -> NSFetchRequest<CDHubItem> {
        return NSFetchRequest<CDHubItem>(entityName: "CDHubItem")
    }
}

// MARK: - CDPendingMutation

/// Persisted record for a server-side mutation that couldn't be sent while offline.
/// Drained automatically when the device reconnects.
@objc(CDPendingMutation)
public class CDPendingMutation: NSManagedObject {
    @NSManaged public var id: String
    @NSManaged public var type: String
    @NSManaged public var payload: Data
    @NSManaged public var createdAt: Date
    @NSManaged public var retryCount: Int16
    @NSManaged public var status: String
    @NSManaged public var sourceCompositeKey: String?
}

extension CDPendingMutation {
    @nonobjc public class func fetchRequest() -> NSFetchRequest<CDPendingMutation> {
        return NSFetchRequest<CDPendingMutation>(entityName: "CDPendingMutation")
    }

    public enum MutationType: String, Sendable {
        case trackRating
        case collectionRating
        case playlistAdd
        case playlistRemove
        case playlistRename
        case playlistDelete
        case scrobble
    }

    public enum MutationStatus: String, Sendable {
        case pending
        case failed
    }

    public var mutationType: MutationType {
        get { MutationType(rawValue: type) ?? .trackRating }
        set { type = newValue.rawValue }
    }

    public var mutationStatus: MutationStatus {
        get { MutationStatus(rawValue: status) ?? .pending }
        set { status = newValue.rawValue }
    }
}
