#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif

// MARK: - Music Source Type

public enum MusicSourceType: String, Codable, Sendable, CaseIterable {
    case plex
    case appleMusic
}

public struct MusicSourceCapabilities: Sendable, Equatable {
    public let displayName: String
    public let defaultLibraryName: String
    public let requiresServerConnection: Bool
    public let supportsWaveform: Bool
    public let supportsLyrics: Bool
    public let lyricsUnavailableMessage: String?
    public let lyricsStatusDescription: String?
    public let managedPlaybackQualityDescription: String?
    public let supportsAudioFileInfo: Bool
    public let supportsInstrumentalMode: Bool
    public let supportsAudioFileSharing: Bool
    public let supportsMetadataEditing: Bool
    public let supportsTrackDeletion: Bool
    public let supportsFavoriteRemoval: Bool
    public let supportsDislikes: Bool
    public let supportsCollectionRatings: Bool
    public let supportsCatalogLibraryAdds: Bool
    public let supportsQueuedRatingMutations: Bool
    public let supportsQueuedPlaylistMutations: Bool
    public let supportsRegularPlaylistMutationsByDefault: Bool
    public let playlistEditsRequireItemIdentifiers: Bool
    public let playlistDetails: PlaylistDetailsCapabilities
    public let playlistsAreServerScoped: Bool
    public let supportsOfflineDownloads: Bool
    public let supportsAnimatedLockScreenArtwork: Bool
    public let supportsRemoteArtistAlbumSupplement: Bool
    public let retainsHubItemsWithoutLocalCache: Bool
    public let smartMixCrossSourceNotice: String?

    static let unavailable = MusicSourceCapabilities(
        displayName: "Unknown Source",
        defaultLibraryName: "Unknown Library",
        requiresServerConnection: false,
        supportsWaveform: false,
        supportsLyrics: false,
        lyricsUnavailableMessage: "Lyrics aren’t available because this track’s music source is unknown.",
        lyricsStatusDescription: "Unavailable",
        managedPlaybackQualityDescription: nil,
        supportsAudioFileInfo: false,
        supportsInstrumentalMode: false,
        supportsAudioFileSharing: false,
        supportsMetadataEditing: false,
        supportsTrackDeletion: false,
        supportsFavoriteRemoval: false,
        supportsDislikes: false,
        supportsCollectionRatings: false,
        supportsCatalogLibraryAdds: false,
        supportsQueuedRatingMutations: false,
        supportsQueuedPlaylistMutations: false,
        supportsRegularPlaylistMutationsByDefault: false,
        playlistEditsRequireItemIdentifiers: true,
        playlistDetails: .nameOnly,
        playlistsAreServerScoped: false,
        supportsOfflineDownloads: false,
        supportsAnimatedLockScreenArtwork: false,
        supportsRemoteArtistAlbumSupplement: false,
        retainsHubItemsWithoutLocalCache: false,
        smartMixCrossSourceNotice: nil
    )
}

extension MusicSourceType {
    public var capabilities: MusicSourceCapabilities {
        switch self {
        case .plex:
            MusicSourceCapabilities(
                displayName: "Plex",
                defaultLibraryName: "Library",
                requiresServerConnection: true,
                supportsWaveform: true,
                supportsLyrics: true,
                lyricsUnavailableMessage: nil,
                lyricsStatusDescription: nil,
                managedPlaybackQualityDescription: nil,
                supportsAudioFileInfo: true,
                supportsInstrumentalMode: true,
                supportsAudioFileSharing: true,
                supportsMetadataEditing: true,
                supportsTrackDeletion: true,
                supportsFavoriteRemoval: true,
                supportsDislikes: true,
                supportsCollectionRatings: true,
                supportsCatalogLibraryAdds: false,
                supportsQueuedRatingMutations: true,
                supportsQueuedPlaylistMutations: true,
                supportsRegularPlaylistMutationsByDefault: true,
                playlistEditsRequireItemIdentifiers: true,
                playlistDetails: .all,
                playlistsAreServerScoped: true,
                supportsOfflineDownloads: true,
                supportsAnimatedLockScreenArtwork: true,
                supportsRemoteArtistAlbumSupplement: true,
                retainsHubItemsWithoutLocalCache: false,
                smartMixCrossSourceNotice: nil
            )
        case .appleMusic:
            MusicSourceCapabilities(
                displayName: "Apple Music",
                defaultLibraryName: "Apple Music",
                requiresServerConnection: false,
                supportsWaveform: false,
                supportsLyrics: false,
                lyricsUnavailableMessage: "Lyrics aren’t supported for Apple Music tracks in Ensemble.",
                lyricsStatusDescription: "Not Supported",
                managedPlaybackQualityDescription: "Managed by Apple Music",
                supportsAudioFileInfo: false,
                supportsInstrumentalMode: false,
                supportsAudioFileSharing: false,
                supportsMetadataEditing: false,
                supportsTrackDeletion: false,
                supportsFavoriteRemoval: false,
                supportsDislikes: false,
                supportsCollectionRatings: false,
                supportsCatalogLibraryAdds: true,
                supportsQueuedRatingMutations: false,
                supportsQueuedPlaylistMutations: false,
                supportsRegularPlaylistMutationsByDefault: false,
                playlistEditsRequireItemIdentifiers: false,
                playlistDetails: .init(canEditSummary: true, canEditCover: false),
                playlistsAreServerScoped: false,
                supportsOfflineDownloads: false,
                supportsAnimatedLockScreenArtwork: false,
                supportsRemoteArtistAlbumSupplement: false,
                retainsHubItemsWithoutLocalCache: true,
                smartMixCrossSourceNotice:
                    "SmartMix cannot transition between songs from Apple Music and other services"
            )
        }
    }
}

// MARK: - Music Source Identifier

public struct MusicSourceIdentifier: Hashable, Codable, Sendable, Identifiable {
    public static let appleMusic = MusicSourceIdentifier(
        type: .appleMusic,
        accountId: "device",
        serverId: "system",
        libraryId: "library"
    )

    public let type: MusicSourceType
    public let accountId: String
    public let serverId: String
    public let libraryId: String

    public var id: String { compositeKey }

    public var compositeKey: String {
        "\(type.rawValue):\(accountId):\(serverId):\(libraryId)"
    }

    public var libraryFlagKey: String {
        "\(accountId):\(serverId):\(libraryId)"
    }

    public init(type: MusicSourceType, accountId: String, serverId: String, libraryId: String) {
        self.type = type
        self.accountId = accountId
        self.serverId = serverId
        self.libraryId = libraryId
    }

    public init?(compositeKey: String) {
        guard let identity = MediaSourceIdentity.parse(compositeKey),
            let libraryId = identity.libraryId
        else {
            return nil
        }
        self.init(
            type: identity.sourceType,
            accountId: identity.accountId,
            serverId: identity.serverId,
            libraryId: libraryId
        )
    }
}

extension Track {
    public var sourceType: MusicSourceType? {
        MusicSourceIdentifier(compositeKey: sourceCompositeKey ?? "")?.type
    }

    public var isAppleMusic: Bool { sourceType == .appleMusic }

    public var sourceCapabilities: MusicSourceCapabilities {
        sourceType?.capabilities ?? .unavailable
    }

    public var canAddToSourceLibrary: Bool {
        sourceCapabilities.supportsCatalogLibraryAdds && key == "apple-catalog"
    }

    public var appleMusicCatalogID: String? {
        if key == "apple-catalog" || key == "apple-catalog-library" { return id }
        if key.hasPrefix("apple-library-catalog:") {
            let value = String(key.dropFirst("apple-library-catalog:".count))
            return value.isEmpty ? nil : value
        }
        guard key.hasPrefix("apple-library:") else { return nil }
        let value = String(key.dropFirst("apple-library:".count))
        return value.isEmpty || value == id ? nil : value
    }

    public var appleMusicLibraryID: String? {
        guard key.hasPrefix("apple-library:") || key.hasPrefix("apple-library-catalog:") else {
            return nil
        }
        return id.isEmpty ? nil : id
    }
}
