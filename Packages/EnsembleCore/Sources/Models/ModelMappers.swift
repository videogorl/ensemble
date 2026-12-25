import EnsembleAPI
import EnsemblePersistence
import Foundation

extension CDDownload {
    /// The retained file's quality can differ from an in-progress replacement request.
    var installedQuality: String? {
        filePath.flatMap { AudioQualityPreference.fileQuality(at: URL(fileURLWithPath: $0)) }
            ?? (downloadStatus == .completed ? quality : nil)
    }
}

// MARK: - Audio File Info Mapper

public extension AudioFileInfo {
    /// Extract audio format metadata from a PlexTrack's media/stream objects
    init?(from plexTrack: PlexTrack) {
        guard let media = plexTrack.media?.first else { return nil }
        let part = media.part?.first
        let audioStream = part?.stream?.first(where: { $0.streamType == 2 })

        self.init(
            filePath: part?.file,
            codec: audioStream?.codec ?? media.audioCodec,
            bitrate: audioStream?.bitrate ?? media.bitrate,
            sampleRate: audioStream?.samplingRate,
            bitDepth: audioStream?.bitDepth,
            fileSize: part?.size,
            channels: audioStream?.channels ?? media.audioChannels,
            container: media.container
        )
    }
}

final class TrackBatchMapper {
    private lazy var filenames = Set(
        (try? FileManager.default.contentsOfDirectory(atPath: DownloadManager.downloadsDirectory.path)) ?? []
    )
    private var capabilities: [Data: MusicItemActionCapabilities] = [:]
    private var genres: [String: [String]] = [:]

    func track(_ row: CDTrack) -> Track {
        let actions = row.actionCapabilitiesData.flatMap { data -> MusicItemActionCapabilities? in
            if let cached = capabilities[data] { return cached }
            let decoded = MusicItemActionCapabilities(persistenceData: data)
            if capabilities.count < 128 { capabilities[data] = decoded }
            return decoded
        }
        let names = row.genreNames ?? row.album?.genreNames ?? ""
        let parsed: [String]
        if let cached = genres[names] {
            parsed = cached
        } else {
            parsed = names.components(separatedBy: ", ").filter { !$0.isEmpty }
            if genres.count < 1024 { genres[names] = parsed }
        }
        return Track(
            from: row, downloadedFilenames: row.localFilePath == nil ? nil : filenames,
            genres: parsed, capabilities: actions
        )
    }
}

extension Track {
    fileprivate func logUnknownTitle(rawTitle: String) {
        guard title == "Unknown Track", rawTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return
        }
        EnsembleLogger.debug(
            "[Track] normalizedTrackTitle fell through to 'Unknown Track' — rawTitle='\(rawTitle)', localFilePath=\(localFilePath ?? "nil"), streamKey=\(streamKey ?? "nil")"
        )
    }
}

// MARK: - Plex API to Domain Model Mappers

public extension Track {
    init(from plex: PlexTrack) {
        self.init(
            id: plex.ratingKey,
            key: plex.key,
            title: plex.title,
            artistName: plex.originalTitle ?? plex.grandparentTitle,  // Prefer track artist over album artist
            albumArtistName: plex.grandparentTitle,
            albumName: plex.parentTitle,
            albumRatingKey: plex.parentRatingKey,
            artistRatingKey: plex.grandparentRatingKey,
            trackNumber: plex.index ?? 0,
            discNumber: plex.parentIndex ?? 1,
            duration: plex.durationSeconds,
            thumbPath: plex.thumb ?? plex.parentThumb ?? plex.grandparentThumb,
            fallbackThumbPath: plex.parentThumb,  // Album artwork as fallback
            fallbackRatingKey: plex.parentRatingKey,  // Album ratingKey
            streamKey: plex.streamURL,
            streamId: plex.audioStreamId,
            localFilePath: nil,
            dateAdded: plex.addedAt.map { Date(timeIntervalSince1970: TimeInterval($0)) },
            dateModified: plex.updatedAt.map { Date(timeIntervalSince1970: TimeInterval($0)) },
            lastPlayed: plex.lastViewedAt.map { Date(timeIntervalSince1970: TimeInterval($0)) },
            lastRatedAt: plex.lastRatedAt.map { Date(timeIntervalSince1970: TimeInterval($0)) },
            rating: 0,
            playCount: plex.viewCount ?? 0
        )
        logUnknownTitle(rawTitle: plex.title)
    }

    /// Initialize from PlexTrack with explicit sourceKey for radio providers
    init(from plex: PlexTrack, sourceKey: String) {
        self.init(
            id: plex.ratingKey,
            key: plex.key,
            title: plex.title,
            artistName: plex.originalTitle ?? plex.grandparentTitle,  // Prefer track artist over album artist
            albumArtistName: plex.grandparentTitle,
            albumName: plex.parentTitle,
            albumRatingKey: plex.parentRatingKey,
            artistRatingKey: plex.grandparentRatingKey,
            trackNumber: plex.index ?? 0,
            discNumber: plex.parentIndex ?? 1,
            duration: plex.durationSeconds,
            thumbPath: plex.thumb ?? plex.parentThumb ?? plex.grandparentThumb,
            fallbackThumbPath: plex.parentThumb,  // Album artwork as fallback
            fallbackRatingKey: plex.parentRatingKey,  // Album ratingKey
            streamKey: plex.streamURL,
            streamId: plex.audioStreamId,
            localFilePath: nil,
            dateAdded: plex.addedAt.map { Date(timeIntervalSince1970: TimeInterval($0)) },
            dateModified: plex.updatedAt.map { Date(timeIntervalSince1970: TimeInterval($0)) },
            lastPlayed: plex.lastViewedAt.map { Date(timeIntervalSince1970: TimeInterval($0)) },
            lastRatedAt: plex.lastRatedAt.map { Date(timeIntervalSince1970: TimeInterval($0)) },
            rating: 0,
            playCount: plex.viewCount ?? 0,
            sourceCompositeKey: sourceKey
        )
        logUnknownTitle(rawTitle: plex.title)
    }

    init(from cd: CDTrack) {
        self.init(from: cd, downloadedFilenames: nil)
    }

    /// Batch-optimized initializer that checks a pre-computed set of downloaded filenames
    /// instead of calling FileManager.fileExists() per track.
    init(from cd: CDTrack, downloadedFilenames: Set<String>?) {
        self.init(
            from: cd, downloadedFilenames: downloadedFilenames,
            genres: (cd.genreNames ?? cd.album?.genreNames)?.components(separatedBy: ", ").filter { !$0.isEmpty } ?? [],
            capabilities: MusicItemActionCapabilities(persistenceData: cd.actionCapabilitiesData)
        )
    }

    fileprivate init(
        from cd: CDTrack, downloadedFilenames: Set<String>?,
        genres: [String], capabilities: MusicItemActionCapabilities?
    ) {
        // Resolve stored filename to absolute path in the current sandbox.
        // CoreData stores just the filename; we reconstruct the full path here
        // so all downstream code gets a valid, current absolute path.
        let resolvedLocalFilePath: String? = cd.localFilePath.flatMap { stored in
            guard !stored.isEmpty else { return nil }
            let filename = DownloadManager.extractFilename(from: stored)
            if let downloadedFilenames {
                guard downloadedFilenames.contains(filename) else { return nil }
                return DownloadManager.absolutePath(forFilename: filename)
            }
            let absolute = DownloadManager.absolutePath(forFilename: filename)
            return FileManager.default.fileExists(atPath: absolute) ? absolute : nil
        }
        let downloadedQuality: String? = resolvedLocalFilePath.flatMap { path in
            if let quality = AudioQualityPreference.fileQuality(at: URL(fileURLWithPath: path, isDirectory: false)) {
                return quality
            }
            if let download = cd.download,
               download.downloadStatus == .completed,
               let quality = AudioQualityPreference.normalizedQuality(download.quality) {
                return quality
            }
            return nil
        }

        let album = cd.album
        let artist = album?.artist
        let albumID = album?.ratingKey
        let rawTitle = cd.title
        self.init(
            id: cd.ratingKey,
            key: cd.key,
            title: rawTitle,
            artistName: cd.artistName,
            albumArtistName: artist?.name,  // Album artist from artist entity
            albumName: cd.albumName,
            albumRatingKey: albumID,
            artistRatingKey: artist?.ratingKey,
            trackNumber: Int(cd.trackNumber),
            discNumber: Int(cd.discNumber),
            duration: cd.durationSeconds,
            thumbPath: cd.thumbPath,
            fallbackThumbPath: album?.thumbPath,  // Album artwork as fallback
            fallbackRatingKey: albumID,  // Album ratingKey
            streamKey: cd.streamKey,
            streamId: cd.streamId > 0 ? Int(cd.streamId) : nil,
            localFilePath: resolvedLocalFilePath,
            downloadedQuality: downloadedQuality,
            dateAdded: cd.dateAdded,
            dateModified: cd.dateModified,
            lastPlayed: cd.lastPlayed,
            lastRatedAt: cd.lastRatedAt,
            rating: Int(cd.rating),
            favoriteState: cd.isFavorite?.boolValue,
            playCount: Int(cd.playCount),
            genres: genres,
            sourceCompositeKey: cd.sourceCompositeKey,
            actionCapabilities: capabilities
        )
        logUnknownTitle(rawTitle: rawTitle)
    }
}

public extension PlaylistItem {
    init(from membership: CDPlaylistTrack) {
        self.init(from: membership, track: membership.track.map(Track.init(from:)))
    }

    internal init(from membership: CDPlaylistTrack, track linkedTrack: Track?) {
        let ratingKey = linkedTrack?.id ?? membership.trackRatingKey ?? "unknown"
        let sourceKey = linkedTrack?.sourceCompositeKey ?? membership.trackSourceCompositeKey
        let track: Track
        if let linkedTrack {
            track = linkedTrack
        } else {
            let rawTitle = membership.trackTitle ?? "Unavailable Track"
            track = Track(
                id: ratingKey,
                key: membership.trackKey ?? "/library/metadata/\(ratingKey)",
                title: rawTitle,
                artistName: membership.trackArtistName,
                albumName: membership.trackAlbumName,
                duration: membership.trackDuration,
                thumbPath: membership.trackThumbPath,
                fallbackThumbPath: membership.trackThumbPath,
                sourceCompositeKey: sourceKey,
                unavailableReason: sourceKey == MusicSourceIdentifier.appleMusic.compositeKey
                    ? nil
                    : "Library not synced"
            )
            track.logUnknownTitle(rawTitle: rawTitle)
        }
        let order = Int(membership.order)
        let itemID = membership.playlistItemID
        self.init(
            id: itemID ?? "\(order):\(ratingKey)",
            playlistItemID: itemID,
            track: track
        )
    }
}

public extension Album {
    /// Maps a hub metadata item (from /related endpoint) to an Album
    init(from hub: PlexHubMetadata, sourceKey: String? = nil) {
        self.init(
            id: hub.ratingKey,
            key: hub.key,
            title: hub.displayTitle,
            artistName: hub.parentTitle,
            albumArtist: hub.parentTitle,
            artistRatingKey: hub.parentRatingKey,
            year: hub.year,
            trackCount: hub.leafCount ?? 0,
            thumbPath: hub.thumb,
            artPath: hub.art,
            dateAdded: hub.addedAt.map { Date(timeIntervalSince1970: TimeInterval($0)) },
            dateModified: hub.updatedAt.map { Date(timeIntervalSince1970: TimeInterval($0)) },
            rating: 0,
            sourceCompositeKey: sourceKey
        )
    }

    init(from plex: PlexAlbum, sourceKey: String? = nil, releaseFormat: AlbumReleaseFormat? = nil) {
        self.init(
            id: plex.ratingKey,
            key: plex.key,
            title: plex.title,
            artistName: plex.parentTitle,
            albumArtist: plex.parentTitle,
            artistRatingKey: plex.parentRatingKey,
            year: plex.year,
            trackCount: plex.leafCount ?? 0,
            thumbPath: plex.thumb,
            artPath: plex.art,
            dateAdded: plex.addedAt.map { Date(timeIntervalSince1970: TimeInterval($0)) },
            dateModified: plex.updatedAt.map { Date(timeIntervalSince1970: TimeInterval($0)) },
            lastRatedAt: plex.lastRatedAt.map { Date(timeIntervalSince1970: TimeInterval($0)) },
            rating: Int(plex.userRating ?? 0),
            genres: plex.genreNames,
            sourceCompositeKey: sourceKey,
            releaseFormat: releaseFormat ?? AlbumReleaseFormat(plexTag: plex.format?.first?.tag)
        )
    }

    init(from cd: CDAlbum) {
        self.init(from: cd, trackCount: Int(cd.trackCount))
    }

    init(from cd: CDAlbum, trackCount: Int) {
        self.init(
            id: cd.ratingKey,
            key: cd.key,
            title: cd.title,
            artistName: cd.artistName ?? cd.artist?.name,
            albumArtist: cd.albumArtist ?? cd.artistName ?? cd.artist?.name,
            artistRatingKey: cd.artist?.ratingKey,
            year: cd.year > 0 ? Int(cd.year) : nil,
            trackCount: trackCount,
            thumbPath: cd.thumbPath,
            artPath: cd.artPath,
            dateAdded: cd.dateAdded,
            dateModified: cd.dateModified,
            lastRatedAt: cd.lastRatedAt,
            rating: Int(cd.rating),
            genres: cd.genreNames?.components(separatedBy: ", ").filter { !$0.isEmpty } ?? [],
            sourceCompositeKey: cd.sourceCompositeKey,
            releaseFormat: AlbumReleaseFormat(rawValue: cd.releaseFormat ?? ""),
            actionCapabilities: MusicItemActionCapabilities(
                persistenceData: cd.actionCapabilitiesData
            )
        )
    }
}

public extension Artist {
    init(from plex: PlexArtist, sourceKey: String? = nil) {
        self.init(
            id: plex.ratingKey,
            key: plex.key,
            name: plex.title,
            summary: plex.summary,
            thumbPath: plex.thumb,
            artPath: plex.art,
            dateAdded: plex.addedAt.map { Date(timeIntervalSince1970: TimeInterval($0)) },
            dateModified: plex.updatedAt.map { Date(timeIntervalSince1970: TimeInterval($0)) },
            sourceCompositeKey: sourceKey
        )
    }

    init(from cd: CDArtist) {
        let firstAlbum = cd.newestAlbum
        
        self.init(
            id: cd.ratingKey,
            key: cd.key,
            name: cd.name,
            summary: cd.summary,
            thumbPath: cd.thumbPath,
            artPath: cd.artPath,
            dateAdded: cd.dateAdded,
            dateModified: cd.dateModified,
            sourceCompositeKey: cd.sourceCompositeKey,
            fallbackThumbPath: firstAlbum?.thumbPath,
            fallbackRatingKey: firstAlbum?.ratingKey,
            actionCapabilities: MusicItemActionCapabilities(
                persistenceData: cd.actionCapabilitiesData
            )
        )
    }
}

public extension ArtistDetail {
    /// Maps the rich PlexArtistDetail response into a lightweight domain model
    init(from plex: PlexArtistDetail) {
        self.init(
            genres: plex.genre?.map(\.tag) ?? [],
            country: plex.country?.first?.tag,
            similarArtists: plex.similar?.map(\.tag) ?? [],
            styles: plex.style?.map(\.tag) ?? [],
            artistName: plex.title
        )
    }
}

public extension AlbumDetail {
    /// Maps the rich PlexAlbumDetail response into a lightweight domain model
    init(from plex: PlexAlbumDetail) {
        self.init(
            genres: plex.genre?.map(\.tag) ?? [],
            styles: plex.style?.map(\.tag) ?? [],
            studio: plex.studio,
            summary: plex.summary,
            albumTitle: plex.title,
            artistName: plex.parentTitle
        )
    }
}

public extension Genre {
    init(from plex: PlexGenre) {
        self.init(
            id: plex.id,
            key: plex.key,
            title: plex.title
        )
    }

    init(from cd: CDGenre) {
        self.init(
            id: cd.ratingKey ?? cd.key,
            key: cd.key,
            title: cd.title,
            sourceCompositeKey: cd.sourceCompositeKey
        )
    }
}

public extension Playlist {
    init(from plex: PlexPlaylist) {
        self.init(
            id: plex.ratingKey,
            key: plex.key,
            title: plex.title,
            summary: plex.summary,
            isSmart: plex.smart ?? false,
            trackCount: plex.leafCount ?? 0,
            duration: TimeInterval(plex.duration ?? 0) / 1000.0,
            compositePath: plex.composite,
            dateAdded: plex.addedAt.map { Date(timeIntervalSince1970: TimeInterval($0)) },
            dateModified: plex.updatedAt.map { Date(timeIntervalSince1970: TimeInterval($0)) },
            lastPlayed: plex.lastViewedAt.map { Date(timeIntervalSince1970: TimeInterval($0)) },
            lastRatedAt: plex.lastRatedAt.map { Date(timeIntervalSince1970: TimeInterval($0)) },
            rating: plex.userRating.map(Int.init)
        )
    }

    init(from cd: CDPlaylist) {
        self.init(
            id: cd.ratingKey,
            key: cd.key,
            title: cd.title,
            summary: cd.summary,
            isSmart: cd.isSmart,
            trackCount: Int(cd.trackCount),
            duration: TimeInterval(cd.duration) / 1000.0,
            compositePath: cd.compositePath,
            fallbackArtworkPath: cd.fallbackArtworkPath?.isEmpty == false ? cd.fallbackArtworkPath : nil,
            fallbackArtworkRatingKey: cd.fallbackArtworkRatingKey,
            fallbackArtworkSourceCompositeKey: cd.fallbackArtworkSourceCompositeKey,
            dateAdded: cd.dateAdded,
            dateModified: cd.dateModified,
            lastPlayed: cd.lastPlayed,
            lastRatedAt: cd.lastRatedAt,
            rating: Int(cd.rating),
            sourceCompositeKey: cd.sourceCompositeKey,
            actionCapabilities: cd.persistedActionCapabilities
        )
    }
}

public extension Server {
    init(from plex: PlexDevice) {
        let connection = plex.bestConnection
        let connections = plex.connections.map { ServerConnection(from: $0) }
        self.init(
            id: plex.clientIdentifier,
            name: plex.name,
            url: connection?.uri ?? "",
            connections: connections,
            accessToken: plex.accessToken,
            platform: plex.platform,
            isLocal: connection?.local ?? false
        )
    }
}

public extension ServerConnection {
    init(from plex: PlexConnection) {
        self.init(
            uri: plex.uri,
            local: plex.local,
            relay: plex.relay ?? false,
            address: plex.address,
            port: plex.port,
            protocol: plex.protocol
        )
    }
}

public extension Library {
    init(from plex: PlexLibrarySection) {
        self.init(
            id: plex.key,
            key: plex.key,
            title: plex.title,
            type: plex.type
        )
    }
}

public extension Download {
    init(from cd: CDDownload) {
        let mappedTrack = cd.track.map { Track(from: $0) } ?? Track(
            id: "unknown",
            key: "",
            title: "Unknown Track",
            artistName: "Unknown Artist",
            albumName: "Unknown Album"
        )

        // Resolve download.filePath (filename) to absolute path for the domain model.
        let resolvedFilePath: String? = cd.filePath.flatMap { stored in
            guard !stored.isEmpty else { return nil }
            let filename = DownloadManager.extractFilename(from: stored)
            return DownloadManager.absolutePath(forFilename: filename)
        }

        // Use download.filePath as a safety net when track.localFilePath has not been populated yet.
        let track: Track
        if mappedTrack.localFilePath == nil, let resolvedFilePath, !resolvedFilePath.isEmpty,
           FileManager.default.fileExists(atPath: resolvedFilePath) {
            track = Track(
                id: mappedTrack.id,
                key: mappedTrack.key,
                title: mappedTrack.title,
                artistName: mappedTrack.artistName,
                albumName: mappedTrack.albumName,
                albumRatingKey: mappedTrack.albumRatingKey,
                artistRatingKey: mappedTrack.artistRatingKey,
                trackNumber: mappedTrack.trackNumber,
                discNumber: mappedTrack.discNumber,
                duration: mappedTrack.duration,
                thumbPath: mappedTrack.thumbPath,
                fallbackThumbPath: mappedTrack.fallbackThumbPath,
                fallbackRatingKey: mappedTrack.fallbackRatingKey,
                streamKey: mappedTrack.streamKey,
                streamId: mappedTrack.streamId,
                localFilePath: resolvedFilePath,
                downloadedQuality: cd.downloadStatus == .completed
                    ? AudioQualityPreference.normalizedQuality(cd.quality)
                    : AudioQualityPreference.fileQuality(at: URL(fileURLWithPath: resolvedFilePath)),
                dateAdded: mappedTrack.dateAdded,
                dateModified: mappedTrack.dateModified,
                lastPlayed: mappedTrack.lastPlayed,
                lastRatedAt: mappedTrack.lastRatedAt,
                rating: mappedTrack.rating,
                playCount: mappedTrack.playCount,
                sourceCompositeKey: mappedTrack.sourceCompositeKey
            )
        } else {
            track = mappedTrack
        }

        let status: DownloadStatus
        switch cd.downloadStatus {
        case .pending: status = .pending
        case .downloading: status = .downloading
        case .completed: status = .completed
        case .failed: status = .failed
        case .paused: status = .paused
        }

        self.init(
            id: track.id,
            track: track,
            status: status,
            progress: cd.progress,
            filePath: resolvedFilePath,
            fileSize: cd.fileSize,
            error: cd.error
        )
    }
}

// MARK: - Hub Mappers

public extension HubItem {
    /// Create a HubItem from PlexHubMetadata
    init(from plex: PlexHubMetadata, sourceKey: String) {
        let type = plex.type?.lowercased() ?? "track"
        
        // Determine subtitle based on type
        let subtitle: String?
        if type == "track" {
            subtitle = plex.originalTitle ?? plex.grandparentTitle ?? plex.parentTitle
        } else {
            subtitle = plex.parentTitle
        }
        
        // Determine best thumb path
        let thumbPath: String?
        if type == "track" {
            thumbPath = plex.parentThumb ?? plex.grandparentThumb ?? plex.thumb
        } else {
            thumbPath = plex.thumb ?? plex.art
        }
        
        // Create album or track reference if applicable
        var album: Album? = nil
        var track: Track? = nil
        var artist: Artist? = nil
        var playlist: Playlist? = nil
        
        if type == "album" {
            album = Album(
                id: plex.ratingKey,
                key: plex.key,
                title: plex.displayTitle,
                artistName: plex.parentTitle,
                artistRatingKey: plex.parentRatingKey,
                year: plex.year,
                thumbPath: plex.thumb,
                artPath: plex.art,
                dateAdded: plex.addedAt.map { Date(timeIntervalSince1970: TimeInterval($0)) },
                dateModified: plex.updatedAt.map { Date(timeIntervalSince1970: TimeInterval($0)) },
                sourceCompositeKey: sourceKey
            )
        } else if type == "track" {
            let rawTitle = plex.displayTitle
            track = Track(
                id: plex.ratingKey,
                key: plex.key,
                title: rawTitle,
                artistName: plex.originalTitle ?? plex.grandparentTitle,  // Prefer track artist over album artist
                albumArtistName: plex.grandparentTitle,
                albumName: plex.parentTitle,
                albumRatingKey: plex.parentRatingKey,
                artistRatingKey: plex.grandparentRatingKey,
                duration: plex.duration.map { TimeInterval($0) / 1000.0 } ?? 0,
                thumbPath: plex.parentThumb ?? plex.grandparentThumb,
                dateAdded: plex.addedAt.map { Date(timeIntervalSince1970: TimeInterval($0)) },
                dateModified: plex.updatedAt.map { Date(timeIntervalSince1970: TimeInterval($0)) },
                lastPlayed: plex.lastViewedAt.map { Date(timeIntervalSince1970: TimeInterval($0)) },
                sourceCompositeKey: sourceKey
            )
            track?.logUnknownTitle(rawTitle: rawTitle)
        } else if type == "artist" {
            artist = Artist(
                id: plex.ratingKey,
                key: plex.key,
                name: plex.displayTitle,
                thumbPath: plex.thumb,
                artPath: plex.art,
                dateAdded: plex.addedAt.map { Date(timeIntervalSince1970: TimeInterval($0)) },
                dateModified: plex.updatedAt.map { Date(timeIntervalSince1970: TimeInterval($0)) },
                sourceCompositeKey: sourceKey
            )
        } else if type == "playlist" {
            playlist = Playlist(
                id: plex.ratingKey,
                key: plex.key,
                title: plex.displayTitle,
                dateAdded: plex.addedAt.map { Date(timeIntervalSince1970: TimeInterval($0)) },
                dateModified: plex.updatedAt.map { Date(timeIntervalSince1970: TimeInterval($0)) },
                lastPlayed: plex.lastViewedAt.map { Date(timeIntervalSince1970: TimeInterval($0)) },
                sourceCompositeKey: sourceKey
            )
        }
        
        self.init(
            id: plex.ratingKey,
            type: type,
            title: plex.displayTitle,
            subtitle: subtitle,
            thumbPath: thumbPath,
            year: plex.year,
            sourceCompositeKey: sourceKey,
            addedAt: plex.addedAt.map { Date(timeIntervalSince1970: TimeInterval($0)) },
            lastViewedAt: plex.lastViewedAt.map { Date(timeIntervalSince1970: TimeInterval($0)) },
            viewCount: plex.viewCount,
            album: album,
            track: track,
            artist: artist,
            playlist: playlist
        )
    }
}

public extension Hub {
    init(from cd: CDHub) {
        let hasNormalizedMetadata = cd.semanticKind != nil
            || cd.sourceScopeSourceCompositeKey != nil
            || cd.sourceScopeServerCompositeKey != nil
        self.init(
            id: cd.id,
            title: cd.title,
            type: cd.type,
            items: cd.itemsArray.map { HubItem(from: $0) },
            context: cd.context,
            semanticKind: cd.semanticKind.map(HubSemanticKind.init(rawValue:)),
            sourceScope: hasNormalizedMetadata
                ? HubSourceScope(
                    sourceCompositeKey: cd.sourceScopeSourceCompositeKey,
                    serverCompositeKey: cd.sourceScopeServerCompositeKey
                )
                : nil
        )
    }
}

public extension HubItem {
    init(from cd: CDHubItem) {
        let type = cd.type
        let itemKey = cd.key ?? (MusicSourceIdentifier(compositeKey: cd.sourceCompositeKey)?.type == .appleMusic
            ? "apple-catalog"
            : cd.id)
        
        var album: Album? = nil
        var track: Track? = nil
        var artist: Artist? = nil
        var playlist: Playlist? = nil
        
        if type == "album" {
            album = Album(
                id: cd.id,
                key: itemKey,
                title: cd.title,
                artistName: cd.subtitle,
                year: cd.year?.intValue,
                thumbPath: cd.thumbPath,
                dateAdded: cd.addedAt,
                sourceCompositeKey: cd.sourceCompositeKey
            )
        } else if type == "track" {
            let rawTitle = cd.title
            track = Track(
                id: cd.id,
                key: itemKey,
                title: rawTitle,
                artistName: cd.subtitle,
                thumbPath: cd.thumbPath,
                dateAdded: cd.addedAt,
                lastPlayed: cd.lastViewedAt,
                playCount: cd.viewCount?.intValue ?? 0,
                sourceCompositeKey: cd.sourceCompositeKey
            )
            track?.logUnknownTitle(rawTitle: rawTitle)
        } else if type == "artist" {
            artist = Artist(
                id: cd.id,
                key: itemKey,
                name: cd.title,
                thumbPath: cd.thumbPath,
                dateAdded: cd.addedAt,
                sourceCompositeKey: cd.sourceCompositeKey
            )
        } else if type == "playlist" {
            playlist = Playlist(
                id: cd.id,
                key: itemKey,
                title: cd.title,
                sourceCompositeKey: cd.sourceCompositeKey
            )
        }

        self.init(
            id: cd.id,
            type: type,
            title: cd.title,
            subtitle: cd.subtitle,
            thumbPath: cd.thumbPath,
            year: cd.year?.intValue,
            sourceCompositeKey: cd.sourceCompositeKey,
            addedAt: cd.addedAt,
            lastViewedAt: cd.lastViewedAt,
            viewCount: cd.viewCount?.intValue,
            album: album,
            track: track,
            artist: artist,
            playlist: playlist
        )
    }
}
