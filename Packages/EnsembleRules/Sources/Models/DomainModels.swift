import EnsembleDomain
#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif

public func sourceScopedIdentity(ratingKey: String, sourceCompositeKey: String?) -> String {
    guard let sourceCompositeKey, !sourceCompositeKey.isEmpty else {
        return ratingKey
    }
    return "\(sourceCompositeKey)||\(ratingKey)"
}

// MARK: - Track

public struct Track: Identifiable, Hashable, Sendable, Codable {
    public let id: String
    public let key: String
    public let title: String
    public let artistName: String?
    public let albumArtistName: String?
    public let albumName: String?
    public let albumRatingKey: String?
    public let artistRatingKey: String?
    public let trackNumber: Int
    public let discNumber: Int
    public let duration: TimeInterval
    public let thumbPath: String?
    public let fallbackThumbPath: String?
    public let fallbackRatingKey: String?
    public let streamKey: String?
    public let streamId: Int?
    public let localFilePath: String?
    public let downloadedQuality: String?
    public let dateAdded: Date?
    public let dateModified: Date?
    public let lastPlayed: Date?
    public let lastRatedAt: Date?
    public let rating: Int
    public let favoriteState: Bool?
    public let playCount: Int
    public let genres: [String]
    public let sourceCompositeKey: String?
    public let unavailableReason: String?
    public let actionCapabilities: MusicItemActionCapabilities?

    public init(
        id: String,
        key: String,
        title: String,
        artistName: String? = nil,
        albumArtistName: String? = nil,
        albumName: String? = nil,
        albumRatingKey: String? = nil,
        artistRatingKey: String? = nil,
        trackNumber: Int = 0,
        discNumber: Int = 1,
        duration: TimeInterval = 0,
        thumbPath: String? = nil,
        fallbackThumbPath: String? = nil,
        fallbackRatingKey: String? = nil,
        streamKey: String? = nil,
        streamId: Int? = nil,
        localFilePath: String? = nil,
        downloadedQuality: String? = nil,
        dateAdded: Date? = nil,
        dateModified: Date? = nil,
        lastPlayed: Date? = nil,
        lastRatedAt: Date? = nil,
        rating: Int = 0,
        favoriteState: Bool? = nil,
        playCount: Int = 0,
        genres: [String] = [],
        sourceCompositeKey: String? = nil,
        unavailableReason: String? = nil,
        actionCapabilities: MusicItemActionCapabilities? = nil
    ) {
        self.id = id
        self.key = key
        self.title = Self.normalizedTrackTitle(
            rawTitle: title,
            localFilePath: localFilePath,
            streamKey: streamKey
        )
        self.artistName = artistName
        self.albumArtistName = albumArtistName
        self.albumName = albumName
        self.albumRatingKey = albumRatingKey
        self.artistRatingKey = artistRatingKey
        self.trackNumber = trackNumber
        self.discNumber = discNumber
        self.duration = duration
        self.thumbPath = thumbPath
        self.fallbackThumbPath = fallbackThumbPath
        self.fallbackRatingKey = fallbackRatingKey
        self.streamKey = streamKey
        self.streamId = streamId
        self.localFilePath = localFilePath
        self.downloadedQuality = downloadedQuality
        self.dateAdded = dateAdded
        self.dateModified = dateModified
        self.lastPlayed = lastPlayed
        self.lastRatedAt = lastRatedAt
        self.rating = rating
        self.favoriteState = favoriteState
        self.playCount = playCount
        self.genres = genres
        self.sourceCompositeKey = sourceCompositeKey
        self.unavailableReason = unavailableReason
        self.actionCapabilities = actionCapabilities
    }

    public var isDownloaded: Bool {
        localFilePath != nil
    }

    public var isLibraryAvailable: Bool {
        unavailableReason == nil
    }

    public var platformUnplayableReason: String? {
        #if os(tvOS)
        Self.platformUnplayableReason(
            isAppleMusic: isAppleMusic, hasCatalogID: appleMusicCatalogID != nil, isTVOS: true)
        #else
        Self.platformUnplayableReason(
            isAppleMusic: isAppleMusic, hasCatalogID: appleMusicCatalogID != nil, isTVOS: false)
        #endif
    }

    public var isPlayable: Bool {
        isLibraryAvailable && platformUnplayableReason == nil
    }

    static func platformUnplayableReason(isAppleMusic: Bool, hasCatalogID: Bool, isTVOS: Bool) -> String? {
        isTVOS && isAppleMusic && !hasCatalogID ? "Not playable on Apple TV" : nil
    }

    public var isFavorite: Bool { mediaRating == .favorite }

    public var mediaRating: MediaRating {
        MediaRating(rating: rating, isFavorite: favoriteState)
    }

    public var sourceScopedID: String {
        sourceScopedIdentity(ratingKey: id, sourceCompositeKey: sourceCompositeKey)
    }

    public var playbackIdentity: String {
        if let catalogID = appleMusicCatalogID {
            return sourceScopedIdentity(ratingKey: catalogID, sourceCompositeKey: sourceCompositeKey)
        }
        return sourceScopedID
    }

    private static func normalizedTrackTitle(
        rawTitle: String,
        localFilePath: String?,
        streamKey: String?
    ) -> String {
        if let normalized = rawTitle.nonEmpty {
            return normalized
        }
        if let localFileName = filenameStem(fromPath: localFilePath) {
            return localFileName
        }
        if let streamFileName = filenameStem(fromPath: streamKey) {
            return streamFileName
        }
        return "Unknown Track"
    }

    private static func filenameStem(fromPath rawPath: String?) -> String? {
        guard let rawPath = rawPath?.nonEmpty else { return nil }
        var components = URLComponents()
        if let parsed = URLComponents(string: rawPath) {
            components.percentEncodedPath = parsed.percentEncodedPath
        }
        let decodedPath = components.path
        let path = decodedPath.isEmpty ? rawPath : decodedPath
        if path.hasPrefix("http://") || path.hasPrefix("https://") {
            return URL(string: path)?.deletingPathExtension().lastPathComponent.nonEmpty
        }
        let absolutePath: String
        if path.hasPrefix("/") {
            absolutePath = path
        } else {
            var parts: [Substring] = []
            for part in path.split(separator: "/") {
                switch part {
                case ".": break
                case "..": if !parts.isEmpty { parts.removeLast() }
                default: parts.append(part)
                }
            }
            guard !parts.isEmpty else { return nil }
            absolutePath = "/" + parts.joined(separator: "/")
        }
        components.scheme = "file"
        components.host = ""
        components.path = EnsembleText.decomposedFilePath(absolutePath)
        return components.url?.deletingPathExtension().lastPathComponent.nonEmpty
    }
}

// MARK: - Album

public enum AlbumReleaseFormat: String, Sendable, Codable {
    case album
    case ep
    case single

    public init?(plexTag: String?) {
        guard let plexTag else { return nil }
        let normalized = EnsembleText.folded(EnsembleText.trimmed(plexTag), widthInsensitive: false).lowercased()

        switch normalized {
        case "album":
            self = .album
        case "ep":
            self = .ep
        case "single":
            self = .single
        default:
            return nil
        }
    }
}

public struct Album: Identifiable, Hashable, Sendable, Codable {
    public let id: String
    public let key: String
    public let title: String
    public let artistName: String?
    public let albumArtist: String?
    public let artistRatingKey: String?
    public let year: Int?
    public let trackCount: Int
    public let thumbPath: String?
    public let artPath: String?
    public let dateAdded: Date?
    public let dateModified: Date?
    public let lastRatedAt: Date?
    public let rating: Int
    public let genres: [String]
    public let sourceCompositeKey: String?
    public let releaseFormat: AlbumReleaseFormat?
    public let actionCapabilities: MusicItemActionCapabilities?

    public init(
        id: String,
        key: String,
        title: String,
        artistName: String? = nil,
        albumArtist: String? = nil,
        artistRatingKey: String? = nil,
        year: Int? = nil,
        trackCount: Int = 0,
        thumbPath: String? = nil,
        artPath: String? = nil,
        dateAdded: Date? = nil,
        dateModified: Date? = nil,
        lastRatedAt: Date? = nil,
        rating: Int = 0,
        genres: [String] = [],
        sourceCompositeKey: String? = nil,
        releaseFormat: AlbumReleaseFormat? = nil,
        actionCapabilities: MusicItemActionCapabilities? = nil
    ) {
        self.id = id
        self.key = key
        self.title = title
        self.artistName = artistName
        self.albumArtist = albumArtist
        self.artistRatingKey = artistRatingKey
        self.year = year
        self.trackCount = trackCount
        self.thumbPath = thumbPath
        self.artPath = artPath
        self.dateAdded = dateAdded
        self.dateModified = dateModified
        self.lastRatedAt = lastRatedAt
        self.rating = rating
        self.genres = genres
        self.sourceCompositeKey = sourceCompositeKey
        self.releaseFormat = releaseFormat
        self.actionCapabilities = actionCapabilities
    }

    public init?(id: String?, title: String?, artistName: String?) {
        guard let id = id, let title = title else { return nil }
        self.init(
            id: id,
            key: "/library/metadata/\(id)",
            title: title,
            artistName: artistName
        )
    }

    public var sourceScopedID: String {
        sourceScopedIdentity(ratingKey: id, sourceCompositeKey: sourceCompositeKey)
    }

    public var isFavorite: Bool { MediaRating(rating: rating) == .favorite }

    public static func == (lhs: Album, rhs: Album) -> Bool {
        lhs.sourceScopedID == rhs.sourceScopedID && lhs.key == rhs.key && lhs.title == rhs.title
            && lhs.artistName == rhs.artistName && lhs.albumArtist == rhs.albumArtist
            && lhs.artistRatingKey == rhs.artistRatingKey && lhs.year == rhs.year && lhs.trackCount == rhs.trackCount
            && lhs.thumbPath == rhs.thumbPath && lhs.artPath == rhs.artPath && lhs.dateAdded == rhs.dateAdded
            && lhs.dateModified == rhs.dateModified && lhs.lastRatedAt == rhs.lastRatedAt && lhs.rating == rhs.rating
            && lhs.genres == rhs.genres && lhs.releaseFormat == rhs.releaseFormat
            && lhs.actionCapabilities == rhs.actionCapabilities
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(sourceScopedID)
    }
}

extension String {
    fileprivate var nonEmpty: String? {
        let trimmed = EnsembleText.trimmed(self)
        return trimmed.isEmpty ? nil : trimmed
    }
}

// MARK: - Artist

public struct Artist: Identifiable, Hashable, Sendable, Codable {
    public let id: String
    public let key: String
    public let name: String
    public let summary: String?
    public let thumbPath: String?
    public let artPath: String?
    public let dateAdded: Date?
    public let dateModified: Date?
    public let sourceCompositeKey: String?
    public let actionCapabilities: MusicItemActionCapabilities?

    public let fallbackThumbPath: String?
    public let fallbackRatingKey: String?

    public init(
        id: String,
        key: String,
        name: String,
        summary: String? = nil,
        thumbPath: String? = nil,
        artPath: String? = nil,
        dateAdded: Date? = nil,
        dateModified: Date? = nil,
        sourceCompositeKey: String? = nil,
        fallbackThumbPath: String? = nil,
        fallbackRatingKey: String? = nil,
        actionCapabilities: MusicItemActionCapabilities? = nil
    ) {
        self.id = id
        self.key = key
        self.name = name
        self.summary = summary
        self.thumbPath = thumbPath
        self.artPath = artPath
        self.dateAdded = dateAdded
        self.dateModified = dateModified
        self.sourceCompositeKey = sourceCompositeKey
        self.fallbackThumbPath = fallbackThumbPath
        self.fallbackRatingKey = fallbackRatingKey
        self.actionCapabilities = actionCapabilities
    }

    public init?(id: String?, name: String?) {
        guard let id = id, let name = name else { return nil }
        self.init(
            id: id,
            key: "/library/metadata/\(id)",
            name: name
        )
    }

    public var sourceScopedID: String {
        sourceScopedIdentity(ratingKey: id, sourceCompositeKey: sourceCompositeKey)
    }
}

extension Album {
    public func isLikelySingleOrEP() -> Bool {
        releaseFormat == .single || releaseFormat == .ep
    }
}

// MARK: - Genre

public struct Genre: Identifiable, Hashable, Sendable, Codable {
    public let id: String
    public let key: String
    public let title: String
    public let sourceCompositeKey: String?

    public init(id: String, key: String, title: String, sourceCompositeKey: String? = nil) {
        self.id = id
        self.key = key
        self.title = title
        self.sourceCompositeKey = sourceCompositeKey
    }

    public var sourceScopedID: String {
        sourceScopedIdentity(ratingKey: id, sourceCompositeKey: sourceCompositeKey)
    }
}

public struct DisplayGenre: Identifiable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let genres: [Genre]

    public var isMerged: Bool { genres.count > 1 }
    public var primaryGenre: Genre { genres[0] }
    public var sourceKeys: [String] { genres.compactMap(\.sourceCompositeKey) }

    public init(id: String, title: String, genres: [Genre]) {
        precondition(!genres.isEmpty, "DisplayGenre requires at least one backing genre")
        self.id = id
        self.title = title
        self.genres = genres
    }

    public static func single(_ genre: Genre) -> DisplayGenre {
        DisplayGenre(
            id: "single:\(genre.sourceScopedID)",
            title: genre.title,
            genres: [genre]
        )
    }

    public static func merged(title: String, normalizedTitle: String, genres: [Genre]) -> DisplayGenre {
        DisplayGenre(
            id: "merged:\(normalizedTitle)",
            title: title,
            genres: genres
        )
    }

    public static func group(
        _ genres: [Genre],
        preferences: EnsembleMergingPreferences = .default
    ) -> [DisplayGenre] {
        var groups: [(normalizedTitle: String, genres: [Genre])] = []
        var indexByTitle: [String: Int] = [:]

        for genre in genres {
            let normalizedTitle = Self.normalizedTitle(genre.title)
            if let index = indexByTitle[normalizedTitle] {
                groups[index].genres.append(genre)
            } else {
                indexByTitle[normalizedTitle] = groups.count
                groups.append((normalizedTitle: normalizedTitle, genres: [genre]))
            }
        }

        return groups.map { group in
            let ordered = preferences.ordered(group.genres, sourceKey: \.sourceCompositeKey)
            if ordered.count == 1 {
                return .single(ordered[0])
            }
            return .merged(
                title: ordered[0].title,
                normalizedTitle: group.normalizedTitle,
                genres: ordered
            )
        }
    }

    public static func normalizedTitle(_ title: String) -> String {
        EnsembleText.folded(title).unicodeScalars
            .split(whereSeparator: EnsembleText.isWhitespace)
            .map(String.init)
            .joined(separator: " ")
            .lowercased()
    }

    public func matches(album: Album) -> Bool {
        let normalizedDisplayTitle = Self.normalizedTitle(title)
        return album.genres.contains { albumGenre in
            Self.normalizedTitle(albumGenre) == normalizedDisplayTitle
        }
    }
}
