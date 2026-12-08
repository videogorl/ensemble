import CloudKit
import Foundation

/// A Shared Playlist's identity: its UUID, plus the owner's user record name when it is
/// one that another person shared with this account. Zone names are unique only per owner.
/// Design: section 7.2 of `git show 8c97b893:docs/reference/cross-source-playlists-design.md`.
public struct CloudPlaylistID: Hashable, Codable, Sendable {
    public let uuid: UUID
    /// Nil for a playlist in this account's private database.
    public let owner: String?

    public init(uuid: UUID, owner: String? = nil) {
        self.uuid = uuid
        self.owner = owner
    }

    public var zoneName: String { CloudPlaylistRecord.zoneName(for: uuid) }
    public var isOwned: Bool { owner == nil }

    /// The ID of a playlist zone listed by `database`, or nil for any other zone.
    init?(zoneID: CKRecordZone.ID, database: CloudPlaylistDatabase) {
        guard let uuid = CloudPlaylistRecord.playlistID(ofZone: zoneID.zoneName) else { return nil }
        switch database {
        case .private: self.init(uuid: uuid)
        case .shared:
            guard zoneID.ownerName != CKCurrentUserDefaultName, !zoneID.ownerName.isEmpty else { return nil }
            self.init(uuid: uuid, owner: zoneID.ownerName)
        }
    }

    var database: CloudPlaylistDatabase { owner == nil ? .private : .shared }

    var zoneID: CKRecordZone.ID {
        CKRecordZone.ID(zoneName: zoneName, ownerName: owner ?? CKCurrentUserDefaultName)
    }

    var rootID: CKRecord.ID { CKRecord.ID(recordName: CloudPlaylistRecord.rootName, zoneID: zoneID) }

    /// The index key: the zone name for a private playlist, which keeps stage 1 caches
    /// valid, and `<owner>/<zone name>` for a joined one.
    var key: String { owner.map { "\($0)/\(zoneName)" } ?? zoneName }

    init?(key: String) {
        if let slash = key.lastIndex(of: "/") {
            let owner = String(key[..<slash])
            guard !owner.isEmpty, let uuid = CloudPlaylistRecord.playlistID(ofZone: String(key[key.index(after: slash)...]))
            else { return nil }
            self.init(uuid: uuid, owner: owner)
        } else {
            guard let uuid = CloudPlaylistRecord.playlistID(ofZone: key) else { return nil }
            self.init(uuid: uuid)
        }
    }
}

/// The two databases one store reads: the private database holds playlists this account
/// owns, the shared database the ones other people shared with it.
enum CloudPlaylistDatabase: CaseIterable {
    case `private`, shared
}

/// What this account may do to a playlist.
public enum CloudPlaylistAccess: String, Codable, Equatable, Sendable {
    case owner, edit, view
}

/// A zone's share, as CloudKit reports it for this user. Cached with the playlist.
public struct CloudPlaylistShareInfo: Codable, Equatable, Sendable {
    /// This user's role and permission. A participant who joined by link gets the link's permission.
    public var access: CloudPlaylistAccess
    /// Other accepted participants, not counting the owner or this user.
    public var sharedWith: Int
    public var ownerName: String?
    /// The name of the zone's `cloudkit.share` record, which a participant deletes to leave. Nil in files
    /// cached before sharing, and until the share is read.
    public var recordName: String?
    /// People the owner invited who have not accepted yet. 0 in files cached before it was kept.
    public var invited: Int
    /// Anyone with the link may join. False in files cached before it was kept.
    public var isLinkOpen: Bool

    public init(
        access: CloudPlaylistAccess, sharedWith: Int = 0, ownerName: String? = nil, recordName: String? = nil,
        invited: Int = 0, isLinkOpen: Bool = false
    ) {
        self.access = access
        self.sharedWith = sharedWith
        self.ownerName = ownerName
        self.recordName = recordName
        self.invited = invited
        self.isLinkOpen = isLinkOpen
    }

    private enum CodingKeys: String, CodingKey {
        case access, sharedWith, ownerName, recordName, invited, isLinkOpen
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        access = try values.decode(CloudPlaylistAccess.self, forKey: .access)
        sharedWith = try values.decode(Int.self, forKey: .sharedWith)
        ownerName = try values.decodeIfPresent(String.self, forKey: .ownerName)
        recordName = try values.decodeIfPresent(String.self, forKey: .recordName)
        invited = try values.decodeIfPresent(Int.self, forKey: .invited) ?? 0
        isLinkOpen = try values.decodeIfPresent(Bool.self, forKey: .isLinkOpen) ?? false
    }
}
