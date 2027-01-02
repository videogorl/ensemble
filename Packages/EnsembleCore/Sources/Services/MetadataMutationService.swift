import EnsembleAPI
import EnsemblePersistence
import Foundation

public protocol MetadataMutationClient: Sendable {
    func deleteMetadata(ids: [String]) async throws
    func updateMetadata(
        sectionId: String,
        metadataType: Int,
        ids: [String],
        fieldUpdates: [PlexMetadataFieldUpdate]
    ) async throws
}

extension PlexAPIClient: MetadataMutationClient {}

public enum MetadataMutationError: LocalizedError, Equatable {
    case unavailableOffline(String)
    case invalidSource
    case clientUnavailable
    case insufficientPermissions
    case noChangesRequested

    public var errorDescription: String? {
        switch self {
        case let .unavailableOffline(action):
            return "\(action) is only available while online."
        case .invalidSource:
            return "This item is missing a valid Plex library source."
        case .clientUnavailable:
            return "The selected Plex server is not available for metadata changes."
        case .insufficientPermissions:
            return "Only Plex server admins can edit or delete library metadata."
        case .noChangesRequested:
            return "No metadata changes were requested."
        }
    }
}


@MainActor
public final class MetadataMutationService {
    private let libraryChanges: LibraryChanges?

    private struct SourceContext {
        let accountId: String
        let serverId: String
        let libraryId: String
    }

    private let libraryRepository: LibraryRepositoryProtocol
    private let downloadManager: DownloadManagerProtocol
    private let targetRepository: OfflineDownloadTargetRepositoryProtocol
    private let artworkDownloadManager: ArtworkDownloadManagerProtocol
    private let isOffline: () -> Bool
    private let canManageServer: (_ accountId: String, _ serverId: String) -> Bool
    private let makeClient: (_ accountId: String, _ serverId: String) -> MetadataMutationClient?
    private let clearLyricsCache: (_ ratingKey: String, _ sourceCompositeKey: String) async -> Void
    private let removeDeletedTracksFromPlayback: @MainActor (Set<String>) -> Void

    public init(
        libraryRepository: LibraryRepositoryProtocol,
        downloadManager: DownloadManagerProtocol,
        targetRepository: OfflineDownloadTargetRepositoryProtocol,
        artworkDownloadManager: ArtworkDownloadManagerProtocol,
        isOffline: @escaping () -> Bool,
        canManageServer: @escaping (_ accountId: String, _ serverId: String) -> Bool,
        makeClient: @escaping (_ accountId: String, _ serverId: String) -> MetadataMutationClient?,
        clearLyricsCache: @escaping (_ ratingKey: String, _ sourceCompositeKey: String) async -> Void,
        removeDeletedTracksFromPlayback: @escaping @MainActor (Set<String>) -> Void,
        libraryChanges: LibraryChanges? = nil
    ) {
        self.libraryChanges = libraryChanges
        self.libraryRepository = libraryRepository
        self.downloadManager = downloadManager
        self.targetRepository = targetRepository
        self.artworkDownloadManager = artworkDownloadManager
        self.isOffline = isOffline
        self.canManageServer = canManageServer
        self.makeClient = makeClient
        self.clearLyricsCache = clearLyricsCache
        self.removeDeletedTracksFromPlayback = removeDeletedTracksFromPlayback
    }

    @discardableResult
    public func deleteTrack(
        _ track: Track,
        scope: MetadataMutationToastScope = .track
    ) async throws -> ToastPayload {
        let (_, client) = try mutationClient(action: "Delete Track", sourceKey: track.sourceCompositeKey)

        do {
            try await client.deleteMetadata(ids: [track.id])
        } catch {
            throw mapMutationError(error)
        }
        try await cleanupTrackArtifacts(track)
        try await libraryRepository.deleteTrack(ratingKey: track.id, sourceCompositeKey: track.sourceCompositeKey)
        removeDeletedTracksFromPlayback(Set([track.sourceScopedID]))
        postMetadataDidChange()
        return deleteSuccessToast(noun: "Track", itemID: track.sourceScopedID, itemTitle: track.title, scope: scope)
    }

    @discardableResult
    public func deleteAlbum(
        _ album: Album,
        scope: MetadataMutationToastScope = .album
    ) async throws -> ToastPayload {
        let (source, client) = try mutationClient(action: "Delete Album", sourceKey: album.sourceCompositeKey)

        let albumSourceKey = album.sourceCompositeKey ?? "plex:\(source.accountId):\(source.serverId):\(source.libraryId)"
        let albumTracks = try await libraryRepository.fetchTracks(
            forAlbum: album.id,
            sourceCompositeKey: albumSourceKey
        )
        let trackModels = albumTracks.map(Track.init(from:))

        do {
            try await client.deleteMetadata(ids: [album.id])
        } catch {
            throw mapMutationError(error)
        }

        for track in trackModels {
            try await cleanupTrackArtifacts(track)
        }
        artworkDownloadManager.deleteArtwork(
            ratingKey: album.id,
            type: .album,
            sourceCompositeKey: album.sourceCompositeKey
        )
        try await libraryRepository.deleteAlbum(ratingKey: album.id, sourceCompositeKey: album.sourceCompositeKey)
        removeDeletedTracksFromPlayback(Set(trackModels.map(\.sourceScopedID)))
        postMetadataDidChange()
        return deleteSuccessToast(noun: "Album", itemID: album.sourceScopedID, itemTitle: album.title, scope: scope)
    }

    private func mutationClient(action: String, sourceKey: String?) throws -> (SourceContext, MetadataMutationClient) {
        try ensureOnline(action: action)
        let source = try sourceContext(for: sourceKey)
        logServerCapabilityIfUnknown(source: source)
        guard let client = makeClient(source.accountId, source.serverId) else {
            throw MetadataMutationError.clientUnavailable
        }
        return (source, client)
    }

    private func validatedTitle(_ requestedTitle: String) throws -> String {
        let title = requestedTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { throw MetadataMutationError.noChangesRequested }
        return title
    }

    func editTrack(_ track: Track, requestedTitle: String) async throws {
        let title = try validatedTitle(requestedTitle)
        let (source, client) = try mutationClient(action: "Edit Track", sourceKey: track.sourceCompositeKey)

        do {
            try await client.updateMetadata(
                sectionId: source.libraryId,
                metadataType: 10,
                ids: [track.id],
                fieldUpdates: [PlexMetadataFieldUpdate(fieldName: "title", value: title)]
            )
        } catch {
            throw mapMutationError(error)
        }

        try await libraryRepository.updateTrackTitle(
            ratingKey: track.id,
            sourceCompositeKey: track.sourceCompositeKey,
            title: title
        )
        postMetadataDidChange()
    }

    func editAlbum(_ album: Album, requestedTitle: String) async throws {
        let title = try validatedTitle(requestedTitle)
        let (source, client) = try mutationClient(action: "Edit Album", sourceKey: album.sourceCompositeKey)

        do {
            try await client.updateMetadata(
                sectionId: source.libraryId,
                metadataType: 9,
                ids: [album.id],
                fieldUpdates: [PlexMetadataFieldUpdate(fieldName: "title", value: title)]
            )
        } catch {
            throw mapMutationError(error)
        }

        try await libraryRepository.updateAlbumTitle(
            ratingKey: album.id,
            sourceCompositeKey: album.sourceCompositeKey,
            title: title
        )
        postMetadataDidChange()
    }

    func editArtist(_ artist: Artist, requestedTitle: String) async throws {
        let title = try validatedTitle(requestedTitle)
        let (source, client) = try mutationClient(action: "Edit Artist", sourceKey: artist.sourceCompositeKey)

        do {
            try await client.updateMetadata(
                sectionId: source.libraryId,
                metadataType: 8,
                ids: [artist.id],
                fieldUpdates: [PlexMetadataFieldUpdate(fieldName: "title", value: title)]
            )
        } catch {
            throw mapMutationError(error)
        }

        try await libraryRepository.updateArtistName(
            ratingKey: artist.id,
            sourceCompositeKey: artist.sourceCompositeKey,
            name: title
        )
        postMetadataDidChange()
    }

    private func cleanupTrackArtifacts(_ track: Track) async throws {
        if let sourceCompositeKey = track.sourceCompositeKey {
            try? await downloadManager.deleteDownload(
                forTrackRatingKey: track.id,
                sourceCompositeKey: sourceCompositeKey
            )
            try await removeTrackMemberships(
                OfflineTrackReference(
                    trackRatingKey: track.id,
                    trackSourceCompositeKey: sourceCompositeKey
                )
            )
            await clearLyricsCache(track.id, sourceCompositeKey)
        }

        artworkDownloadManager.deleteArtwork(
            ratingKey: track.id,
            type: .track,
            sourceCompositeKey: track.sourceCompositeKey
        )
    }

    private func removeTrackMemberships(_ reference: OfflineTrackReference) async throws {
        let targetKeys = try await targetRepository.fetchTargetKeys(containing: reference)
        for targetKey in targetKeys {
            let remaining = try await targetRepository.fetchKeyedTrackReferences(targetKey: targetKey)
                .filter { $0.value != reference }

            let target = try await targetRepository.fetchTarget(key: targetKey)
            if remaining.isEmpty, target?.sourceCompositeKey != Playlist.cloudPlaylistKey {
                try await targetRepository.deleteTarget(key: targetKey)
                continue
            }
            do {
                try await targetRepository.replaceMemberships(targetKey: targetKey, keyedReferences: remaining)
            } catch {
                guard try await targetRepository.fetchTarget(key: targetKey) == nil else { throw error }
                continue
            }
            if remaining.isEmpty {
                try await targetRepository.updateTarget(
                    key: targetKey, status: .completed, totalTrackCount: 0, completedTrackCount: 0, progress: 1,
                    lastError: nil
                )
            }
        }
    }

    private func ensureOnline(action: String) throws {
        if isOffline() {
            throw MetadataMutationError.unavailableOffline(action)
        }
    }

    private func logServerCapabilityIfUnknown(source: SourceContext) {
        guard !canManageServer(source.accountId, source.serverId) else { return }
        EnsembleLogger.info(
            "Metadata mutation permission unknown for \(source.accountId):\(source.serverId); attempting request and deferring auth to Plex."
        )
    }

    private func mapMutationError(_ error: Error) -> Error {
        if case PlexAPIError.notAuthenticated = error {
            return MetadataMutationError.insufficientPermissions
        }

        if case let PlexAPIError.httpError(statusCode) = error,
           statusCode == 401 || statusCode == 403
        {
            return MetadataMutationError.insufficientPermissions
        }

        return error
    }

    private func postMetadataDidChange() {
        libraryChanges?.send(.metadataChanged)
    }

    private func sourceContext(for sourceCompositeKey: String?) throws -> SourceContext {
        guard let identity = MediaSourceIdentity.parse(sourceCompositeKey),
              let libraryId = identity.libraryId else {
            throw MetadataMutationError.invalidSource
        }
        return SourceContext(
            accountId: identity.accountId,
            serverId: identity.serverId,
            libraryId: libraryId
        )
    }
}
