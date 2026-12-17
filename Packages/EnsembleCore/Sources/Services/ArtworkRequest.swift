import EnsembleAPI
import EnsemblePersistence
import Foundation
import Nuke

public enum ArtworkImagePriority: Sendable {
    case low
    case normal
    case high
}

public struct ArtworkRequest: Sendable {
    public enum Tier: Int, Sendable {
        case thumbnail = 160
        case standard = 512
        case hero = 1_000

        func decodeDimension(forLocalMinimum minimum: Int?) -> Int {
            if self == .standard, minimum == Tier.hero.rawValue {
                return Tier.hero.rawValue / 2
            }
            return rawValue
        }
    }

    public struct Identity: Sendable, Hashable {
        public enum Kind: String, Sendable, Codable, Hashable {
            case album
            case artist
            case track
            case playlist

            public init?(_ pinnedItemType: PinnedItemType) {
                switch pinnedItemType {
                case .album: self = .album
                case .artist: self = .artist
                case .playlist: self = .playlist
                }
            }

            public init?(_ downloadTargetKind: CDOfflineDownloadTarget.Kind) {
                switch downloadTargetKind {
                case .album: self = .album
                case .artist: self = .artist
                case .playlist: self = .playlist
                case .library, .favorites: return nil
                }
            }
        }

        public let ratingKey: String
        public let kind: Kind
        public let sourcePath: String
        public let dateModifiedSeconds: Int?
        public let sourceCompositeKey: String?

        public init?(
            ratingKey: String?,
            kind: Kind,
            sourcePath: String?,
            dateModified: Date? = nil,
            sourceCompositeKey: String? = nil
        ) {
            self.init(
                ratingKey: ratingKey,
                kind: kind,
                sourcePath: sourcePath,
                dateModifiedSeconds: dateModified.map { Int($0.timeIntervalSince1970) },
                sourceCompositeKey: sourceCompositeKey
            )
        }

        public init?(
            ratingKey: String?,
            kind: Kind,
            sourcePath: String?,
            dateModifiedSeconds: Int?,
            sourceCompositeKey: String? = nil
        ) {
            guard let ratingKey, !ratingKey.isEmpty,
                  let sourcePath, !sourcePath.isEmpty else {
                return nil
            }
            self.ratingKey = ratingKey
            self.kind = kind
            self.sourcePath = sourcePath
            self.dateModifiedSeconds = dateModifiedSeconds
            self.sourceCompositeKey = sourceCompositeKey
        }

        public init?(album: Album) {
            self.init(
                ratingKey: album.id,
                kind: .album,
                sourcePath: album.thumbPath,
                dateModified: album.dateModified,
                sourceCompositeKey: album.sourceCompositeKey
            )
        }

        public init?(artist: Artist) {
            self.init(
                ratingKey: artist.id,
                kind: .artist,
                sourcePath: artist.thumbPath,
                dateModified: artist.dateModified,
                sourceCompositeKey: artist.sourceCompositeKey
            )
        }

        public init?(playlist: Playlist) {
            self.init(
                ratingKey: playlist.id,
                kind: .playlist,
                sourcePath: playlist.compositePath,
                dateModified: playlist.dateModified,
                sourceCompositeKey: playlist.sourceCompositeKey
            )
        }

        func scoped(to sourceCompositeKey: String?) -> Self {
            Self(
                ratingKey: ratingKey,
                kind: kind,
                sourcePath: sourcePath,
                dateModifiedSeconds: dateModifiedSeconds,
                sourceCompositeKey: sourceCompositeKey ?? self.sourceCompositeKey
            )!
        }
    }

    public let path: String?
    public let sourceKey: String?
    public let ratingKey: String?
    public let fallbackPath: String?
    public let fallbackRatingKey: String?
    public let fallbackSourceKey: String?
    public let identity: Identity?
    public let fallbackIdentity: Identity?
    public let tier: Tier
    public let priority: ArtworkImagePriority

    public init(
        path: String?,
        sourceKey: String?,
        ratingKey: String?,
        fallbackPath: String?,
        fallbackRatingKey: String?,
        fallbackSourceKey: String? = nil,
        identity: Identity?,
        fallbackIdentity: Identity?,
        tier: Tier,
        priority: ArtworkImagePriority
    ) {
        self.path = path
        self.sourceKey = sourceKey
        self.ratingKey = ratingKey
        self.fallbackPath = fallbackPath
        self.fallbackRatingKey = fallbackRatingKey
        self.fallbackSourceKey = fallbackSourceKey
        self.identity = identity
        self.fallbackIdentity = fallbackIdentity
        self.tier = tier
        self.priority = priority
    }

    public init(
        track: Track,
        fallbackSourceKey: String? = nil,
        tier: Tier,
        priority: ArtworkImagePriority
    ) {
        let sourceKey = track.sourceCompositeKey ?? fallbackSourceKey
        let albumRatingKey = track.fallbackRatingKey ?? track.albumRatingKey
        let primaryIsAlbumArtwork = track.thumbPath?.isEmpty == false
            && track.thumbPath == track.fallbackThumbPath
            && albumRatingKey?.isEmpty == false
        let primaryIdentity = Identity(
            ratingKey: primaryIsAlbumArtwork ? albumRatingKey : track.id,
            kind: primaryIsAlbumArtwork ? .album : .track,
            sourcePath: track.thumbPath,
            dateModified: primaryIsAlbumArtwork ? nil : track.dateModified,
            sourceCompositeKey: sourceKey
        )
        self.init(
            path: track.thumbPath,
            sourceKey: sourceKey,
            ratingKey: track.id,
            fallbackPath: track.fallbackThumbPath,
            fallbackRatingKey: albumRatingKey,
            fallbackSourceKey: fallbackSourceKey,
            identity: primaryIdentity,
            fallbackIdentity: Identity(
                ratingKey: albumRatingKey,
                kind: .album,
                sourcePath: track.fallbackThumbPath,
                sourceCompositeKey: sourceKey
            ),
            tier: tier,
            priority: priority
        )
    }

    public static func artist(
        _ artist: Artist,
        tier: Tier,
        priority: ArtworkImagePriority,
        hiddenMedia: HiddenMediaSnapshot = .empty,
        allowsHiddenAlbumFallback: Bool = false
    ) -> ArtworkRequest {
        let base = ArtworkRequest(
            path: artist.thumbPath,
            sourceKey: artist.sourceCompositeKey,
            ratingKey: artist.id,
            fallbackPath: artist.fallbackThumbPath,
            fallbackRatingKey: artist.fallbackRatingKey,
            identity: Identity(artist: artist),
            fallbackIdentity: Identity(
                ratingKey: artist.fallbackRatingKey,
                kind: .album,
                sourcePath: artist.fallbackThumbPath,
                sourceCompositeKey: artist.sourceCompositeKey
            ),
            tier: tier,
            priority: priority
        )
        return allowsHiddenAlbumFallback ? base : base.strippingHiddenAlbumFallback(in: hiddenMedia)
    }

    public static func artistHero(
        _ artists: [Artist],
        hiddenMedia: HiddenMediaSnapshot,
        allowsHiddenAlbumFallback: Bool
    ) -> [ArtworkRequest] {
        let requests = artists.map {
            artist(
                $0, tier: .hero, priority: .high, hiddenMedia: hiddenMedia,
                allowsHiddenAlbumFallback: allowsHiddenAlbumFallback)
        }
        let arts = artists.map { artist in
            ArtworkRequest(
                path: artist.artPath, sourceKey: artist.sourceCompositeKey, ratingKey: artist.id,
                fallbackPath: nil, fallbackRatingKey: nil, identity: nil, fallbackIdentity: nil,
                tier: .hero, priority: .high
            )
        }
        let ordered =
            requests.filter { $0.path?.isEmpty == false }.compactMap(\.candidates.first)
            + arts
            + requests.filter { $0.fallbackPath?.isEmpty == false }.compactMap(\.candidates.last)
        var seen = Set<String>()
        return ordered.filter {
            guard let path = $0.path, !path.isEmpty else { return false }
            return seen.insert("\($0.sourceKey ?? "")|\(path)").inserted
        }
    }

    public func strippingHiddenAlbumFallback(in hiddenMedia: HiddenMediaSnapshot) -> ArtworkRequest {
        guard fallbackIdentity?.kind == .album,
            let fallbackRatingKey,
            !fallbackRatingKey.isEmpty,
            hiddenMedia.isAlbumHidden(
                ratingKey: fallbackRatingKey,
                sourceCompositeKey: fallbackSourceKey ?? fallbackIdentity?.sourceCompositeKey ?? sourceKey
            )
        else {
            return self
        }
        return ArtworkRequest(
            path: path,
            sourceKey: sourceKey,
            ratingKey: ratingKey,
            fallbackPath: nil,
            fallbackRatingKey: nil,
            fallbackSourceKey: nil,
            identity: identity,
            fallbackIdentity: nil,
            tier: tier,
            priority: priority
        )
    }

    var effectiveIdentity: Identity? {
        if let path, !path.isEmpty {
            return identity
        }
        return fallbackIdentity
    }

    private var effectiveSourceKey: String? {
        if let path, !path.isEmpty {
            return sourceKey
        }
        return fallbackSourceKey ?? fallbackIdentity?.sourceCompositeKey ?? sourceKey
    }

    var resolutionKey: String {
        guard fallbackPath?.isEmpty == false,
            identity != fallbackIdentity || fallbackPath != path || (fallbackSourceKey ?? sourceKey) != sourceKey
        else { return stableBlurCacheKey }
        return candidates.map(\.stableBlurCacheKey).joined(separator: "|fallback|")
    }

    public var stableBlurCacheKey: String {
        "\(stableIdentityKey)|\(tier.rawValue)"
    }

    public var stableIdentityKey: String {
        if let identity = effectiveIdentity {
            return [
                "hint",
                effectiveSourceKey ?? identity.sourceCompositeKey ?? "no-source",
                identity.kind.rawValue,
                identity.ratingKey,
                ArtworkPathIdentity.of(identity.sourcePath) ?? identity.sourcePath,
                identity.dateModifiedSeconds.map(String.init) ?? "no-date"
            ].joined(separator: "|")
        }

        return [
            "descriptor",
            effectiveSourceKey ?? "no-source",
            ratingKey ?? "no-rating",
            path ?? "no-path",
            fallbackRatingKey ?? "no-fallback-rating",
            fallbackPath ?? "no-fallback-path"
        ].joined(separator: "|")
    }

    public var candidateIdentityKeys: Set<String> {
        Set(candidates.map(\.stableIdentityKey))
    }

    public var ratingKeys: Set<String> {
        Set([ratingKey, fallbackRatingKey].compactMap { $0?.isEmpty == false ? $0 : nil })
    }

    public var hasArtwork: Bool {
        path?.isEmpty == false || fallbackPath?.isEmpty == false
    }

    public var prefersPrimaryArtwork: Bool {
        guard path?.isEmpty == false, fallbackPath?.isEmpty == false else { return false }
        switch (identity?.kind, fallbackIdentity?.kind) {
        case (.playlist, .playlist), (.artist, .album): return true
        default: return false
        }
    }

    var candidates: [ArtworkRequest] {
        var requests: [ArtworkRequest] = []
        if path?.isEmpty == false {
            requests.append(ArtworkRequest(
                path: path,
                sourceKey: sourceKey,
                ratingKey: ratingKey,
                fallbackPath: nil,
                fallbackRatingKey: nil,
                identity: identity,
                fallbackIdentity: nil,
                tier: tier,
                priority: priority
            ))
        }
        if fallbackPath?.isEmpty == false {
            let fallback = ArtworkRequest(
                path: fallbackPath,
                sourceKey: fallbackSourceKey ?? fallbackIdentity?.sourceCompositeKey ?? sourceKey,
                ratingKey: fallbackRatingKey,
                fallbackPath: nil,
                fallbackRatingKey: nil,
                identity: fallbackIdentity,
                fallbackIdentity: nil,
                tier: tier,
                priority: priority
            )
            if fallback.stableIdentityKey != requests.first?.stableIdentityKey {
                requests.append(fallback)
            }
        }
        return requests
    }
}

public struct ArtworkResolvedImage: Sendable {
    public let url: URL
    public let image: PlatformImage
    public let blurCacheKey: String
    public let identityKey: String

    public init(url: URL, image: PlatformImage, blurCacheKey: String, identityKey: String) {
        self.url = url
        self.image = image
        self.blurCacheKey = blurCacheKey
        self.identityKey = identityKey
    }
}

public enum ArtworkImageResolutionOutcome: Sendable {
    case resolved(ArtworkResolvedImage)
    case unavailable(ArtworkImageResolutionUnavailableReason)
}

public enum ArtworkImageResolutionUnavailableReason: Sendable, Equatable {
    case noArtworkURL
    case imageLoadFailed(URL)
}

public enum ArtworkResolutionPolicy: Sendable, Hashable {
    case cachedOnly
    case allowRemote
    case transient
}

struct SendableArtworkPlatformImage: @unchecked Sendable {
    let value: PlatformImage

    init(_ value: PlatformImage) {
        self.value = value
    }
}

enum ArtworkImageRequest {
    static func image(for request: ImageRequest, pipeline: ImagePipeline = .shared) async throws -> PlatformImage {
        if let cached = pipeline.cache[request] { return cached.image }
        if let url = request.url, !url.isFileURL, !request.options.contains(.disableDiskCacheReads),
            let data = pipeline.cache.cachedData(for: ImageRequest(url: url))
        {
            let cached = ImageRequest(
                id: url.absoluteString, data: { data }, priority: request.priority,
                options: request.options.union(.disableDiskCache), userInfo: request.userInfo
            )
            if let image = try? await pipeline.image(for: cached) { return image }
            try Task.checkCancellation()
        }
        var source = request
        source.options.insert(.disableDiskCacheReads)
        return try await pipeline.image(for: source)
    }

    static func resized(
        url: URL,
        size: Int,
        revision: String = "",
        contentMode: ImageProcessingOptions.ContentMode = .aspectFill,
        priority: ImageRequest.Priority = .normal
    ) -> ImageRequest {
        var request = ImageRequest(url: url, priority: priority)
        if url.isFileURL {
            if let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
                let modified = attributes[.modificationDate] as? Date,
                let inode = attributes[.systemFileNumber] as? NSNumber
            {
                request.userInfo[.imageIdKey] =
                    "v1|\(url.absoluteString)|\(inode)|\(modified.timeIntervalSinceReferenceDate.bitPattern)|\(revision)|\(size)"
            } else {
                request.options.insert(.disableMemoryCache)
            }
        }
        request.userInfo[.thumbnailKey] = ImageRequest.ThumbnailOptions(
            size: CGSize(width: size, height: size), unit: .pixels, contentMode: contentMode
        )
        return request
    }
}

extension ArtworkImagePriority {
    var nukePriority: ImageRequest.Priority {
        switch self {
        case .low:
            return .low
        case .normal:
            return .normal
        case .high:
            return .high
        }
    }
}
