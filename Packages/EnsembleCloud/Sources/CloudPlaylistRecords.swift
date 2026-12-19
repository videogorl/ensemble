import Foundation

/// Zone, record and field names of a Shared Playlist, and how its records decode.
/// Each playlist is its own zone, `CloudPlaylist-<UUID>`, in its owner's private database,
/// and in the shared database of everyone it is shared with.
public enum CloudPlaylistRecord {
    public static let zonePrefix = "CloudPlaylist-"
    public static let rootName = "playlist"
    public static let rootType = "CloudPlaylist"
    public static let itemType = "CloudPlaylistItem"
    /// The schema this build reads and writes. A newer record is never rewritten.
    public static let schemaVersion: Int64 = 1

    public static func zoneName(for id: UUID) -> String { zonePrefix + id.uuidString }

    /// The playlist ID of a zone this feature owns, or nil for any other zone.
    public static func playlistID(ofZone zoneName: String) -> UUID? {
        guard zoneName.hasPrefix(zonePrefix) else { return nil }
        guard let id = UUID(uuidString: String(zoneName.dropFirst(zonePrefix.count))),
              Self.zoneName(for: id) == zoneName else { return nil }
        return id
    }

    /// True only for an item record name this feature makes: an uppercase UUID.
    static func isPlaylistRecordName(_ name: String) -> Bool { name == rootName || isItemName(name) }

    /// Never the root, a zone share or another feature's record.
    public static func isItemName(_ name: String) -> Bool {
        UUID(uuidString: name)?.uuidString == name
    }

    enum Field {
        static let schemaVersion = "schemaVersion"
        static let title = "title"
        static let createdAt = "createdAt"
        static let summary = "summary"
        static let cover = "cover"
        static let position = "position"
        static let addedAt = "addedAt"
        static let artist = "artist"
        static let album = "album"
        static let trackNumber = "trackNumber"
        static let discNumber = "discNumber"
        static let durationMs = "durationMs"
        static let plexServerID = "plexServerID"
        static let plexRatingKey = "plexRatingKey"
        static let appleCatalogID = "appleCatalogID"
        static let appleLibraryID = "appleLibraryID"
    }

    /// Decodes a record from its fields. `field` returns a record's raw value, so this
    /// stays free of CloudKit. Unknown fields are ignored.
    static func decode(name: String, type: String, field: (String) -> Any?) -> CloudPlaylistDecoded {
        // Other record types, such as `cloudkit.zoneshare`, are not ours.
        guard type == rootType || type == itemType else { return .foreign }
        // Only `playlist` may be a root, and only a UUID name an item.
        guard (name == rootName) == (type == rootType), type == rootType || isItemName(name) else {
            return .unreadable(.malformed)
        }
        let version = field(Field.schemaVersion) as? Int64
        if let version, version > schemaVersion { return .unreadable(.newer) }
        switch type {
        case rootType:
            guard version != nil,
                  let title = field(Field.title) as? String,
                  let createdAt = field(Field.createdAt) as? Date else { return .unreadable(.malformed) }
            return .root(
                CloudPlaylistRoot(title: title, createdAt: createdAt, summary: field(Field.summary) as? String))
        case itemType:
            guard version != nil,
                  let addedAt = field(Field.addedAt) as? Date,
                  let title = field(Field.title) as? String else { return .unreadable(.malformed) }
            return .item(CloudPlaylistItem(
                addedAt: addedAt,
                title: title,
                artist: field(Field.artist) as? String,
                album: field(Field.album) as? String,
                trackNumber: (field(Field.trackNumber) as? Int64).map(Int.init),
                discNumber: (field(Field.discNumber) as? Int64).map(Int.init),
                durationMs: field(Field.durationMs) as? Int64,
                plexServerID: field(Field.plexServerID) as? String,
                plexRatingKey: field(Field.plexRatingKey) as? String,
                appleCatalogID: field(Field.appleCatalogID) as? String,
                    appleLibraryID: field(Field.appleLibraryID) as? String,
                    position: field(Field.position) as? Double
            ))
        default:
            return .foreign
        }
    }

    /// The fields an edit writes, keyed by field name. Nil values are left out.
    static func fields(of root: CloudPlaylistRoot) -> [String: any Sendable] {
        var fields: [String: any Sendable] = [
            Field.schemaVersion: schemaVersion, Field.title: root.title, Field.createdAt: root.createdAt,
        ]
        if let summary = root.summary { fields[Field.summary] = summary }
        return fields
    }

    static func fields(of item: CloudPlaylistItem) -> [String: any Sendable] {
        let optional: [String: (any Sendable)?] = [
            Field.artist: item.artist,
            Field.album: item.album,
            Field.trackNumber: item.trackNumber.map { Int64($0) },
            Field.discNumber: item.discNumber.map { Int64($0) },
            Field.durationMs: item.durationMs,
            Field.plexServerID: item.plexServerID,
            Field.plexRatingKey: item.plexRatingKey,
            Field.appleCatalogID: item.appleCatalogID,
            Field.appleLibraryID: item.appleLibraryID,
            Field.position: item.position
        ]
        var fields: [String: any Sendable] = [
            Field.schemaVersion: schemaVersion, Field.addedAt: item.addedAt, Field.title: item.title,
        ]
        for case let (name, value?) in optional { fields[name] = value }
        return fields
    }
}

/// The `playlist` record.
public struct CloudPlaylistRoot: Codable, Equatable, Sendable {
    public var title: String
    public var createdAt: Date
    public var summary: String?

    public init(title: String, createdAt: Date, summary: String? = nil) {
        self.title = title
        self.createdAt = createdAt
        self.summary = summary
    }
}

/// One song in a playlist. Unknown values are nil, never 0 or 1.
public struct CloudPlaylistItem: Codable, Equatable, Sendable {
    public var addedAt: Date
    public var title: String
    /// The track artist, else the album artist.
    public var artist: String?
    public var album: String?
    public var trackNumber: Int?
    public var discNumber: Int?
    /// `floor(duration * 1000)`.
    public var durationMs: Int64?
    public var plexServerID: String?
    public var plexRatingKey: String?
    public var appleCatalogID: String?
    public var appleLibraryID: String?
    public var position: Double?

    public init(
        addedAt: Date, title: String, artist: String? = nil, album: String? = nil,
        trackNumber: Int? = nil, discNumber: Int? = nil, durationMs: Int64? = nil,
        plexServerID: String? = nil, plexRatingKey: String? = nil,
        appleCatalogID: String? = nil, appleLibraryID: String? = nil, position: Double? = nil
    ) {
        self.addedAt = addedAt
        self.title = title
        self.artist = artist
        self.album = album
        self.trackNumber = trackNumber
        self.discNumber = discNumber
        self.durationMs = durationMs
        self.plexServerID = plexServerID
        self.plexRatingKey = plexRatingKey
        self.appleCatalogID = appleCatalogID
        self.appleLibraryID = appleLibraryID
        self.position = position
    }

    /// One add gives its songs times 1 ms apart, so they keep their order.
    public static func stamped(_ items: [CloudPlaylistItem], from start: Date) -> [CloudPlaylistItem] {
        let startMs = Int64((start.timeIntervalSince1970 * 1000).rounded(.down))
        return items.enumerated().map { offset, item in
            var item = item
            item.addedAt = Date(timeIntervalSince1970: Double(startMs + Int64(offset)) / 1000)
            item.position = nil
            return item
        }
    }

    static func positions(for order: [String], in items: [String: CloudPlaylistItem]) -> [String: Double] {
        let current = order.map { items[$0]?.position }
        var assigned = current
        var start = 0
        for end in keptRun(current) + [order.count] {
            let count = end - start
            let low = start > 0 ? assigned[start - 1] : nil
            let high = end < order.count ? current[end] : nil
            for offset in 0..<max(count, 0) {
                assigned[start + offset] =
                    switch (low, high) {
                    case let (low?, high?): low + (high - low) * Double(offset + 1) / Double(count + 1)
                    case let (low?, nil): low + Double(offset + 1)
                    case let (nil, high?): high - Double(count - offset)
                    case (nil, nil): Double(offset + 1)
                    }
            }
            start = end + 1
        }
        let values = assigned.compactMap { $0 }
        if zip(values, values.dropFirst()).contains(where: { $0 >= $1 }) {
            let lowest = items.values.compactMap(\.position).min() ?? Double(order.count + 1)
            assigned = order.indices.map { lowest - Double(order.count - $0) }
        }
        var changes: [String: Double] = [:]
        for (name, position) in zip(order, assigned) where position != items[name]?.position {
            changes[name] = position
        }
        return changes
    }

    private static func keptRun(_ positions: [Double?]) -> [Int] {
        var tails: [Int] = []
        var previous = Array(repeating: -1, count: positions.count)
        for (index, position) in positions.enumerated() {
            guard let position else { continue }
            var low = 0
            var high = tails.count
            while low < high {
                let middle = (low + high) / 2
                if positions[tails[middle]]! < position { low = middle + 1 } else { high = middle }
            }
            if low > 0 { previous[index] = tails[low - 1] }
            if low == tails.count { tails.append(index) } else { tails[low] = index }
        }
        var run: [Int] = []
        var index = tails.last ?? -1
        while index >= 0 {
            run.append(index)
            index = previous[index]
        }
        return run.reversed()
    }
}

enum CloudPlaylistUnreadable: Equatable {
    /// A schema newer than this build.
    case newer
    /// Missing or mistyped required fields.
    case malformed
}

enum CloudPlaylistDecoded: Equatable {
    case root(CloudPlaylistRoot)
    case item(CloudPlaylistItem)
    case unreadable(CloudPlaylistUnreadable)
    /// A record type this feature doesn't own; skipped.
    case foreign
}
