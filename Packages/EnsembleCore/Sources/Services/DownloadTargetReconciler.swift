import EnsemblePersistence
import Foundation

/// Resolves target memberships and download records for offline targets.
/// OfflineDownloadService stays responsible for UI-facing orchestration while this
/// type owns the membership + orphan-cleanup algorithm.
@MainActor
final class DownloadTargetReconciler {
    struct TargetDescriptor: Equatable {
        let key: String
        let kind: CDOfflineDownloadTarget.Kind
        let ratingKey: String?
        let sourceCompositeKey: String?
    }

    struct ReconcileResult: Equatable {
        let trackReferenceCount: Int
        let newPendingCount: Int
        let downloadQuality: String
        let targetWasRemoved: Bool
    }

    struct Dependencies {
        let targetRepository: OfflineDownloadTargetRepositoryProtocol
        let libraryRepository: LibraryRepositoryProtocol
        let playlistRepository: PlaylistRepositoryProtocol
        let downloadManager: DownloadManagerProtocol
        let currentDownloadQuality: @MainActor () -> String
        let didRemoveDownloads: ([OfflineTrackReference]) async -> Void
        var sharedPlaylistTracks: @MainActor (String) async -> [Track]? = { _ in nil }
    }

    enum ReconcileError: Error {
        case sharedPlaylistUnavailable
    }

    private let dependencies: Dependencies

    init(dependencies: Dependencies) {
        self.dependencies = dependencies
    }

    func reconcileTarget(_ target: TargetDescriptor) async throws -> ReconcileResult {
        let previousReferences = try await dependencies.targetRepository.fetchTrackReferences(targetKey: target.key)
        let downloadQuality = dependencies.currentDownloadQuality()
        guard let trackReferences = try await resolveTrackReferences(for: target) else {
            try await dependencies.targetRepository.deleteTarget(key: target.key)
            let unreferenced = try await dependencies.targetRepository.unreferencedTrackReferences(
                from: previousReferences
            )
            try await dependencies.downloadManager.deleteDownloads(forReferences: unreferenced)
            await dependencies.didRemoveDownloads(unreferenced)
            return ReconcileResult(
                trackReferenceCount: 0,
                newPendingCount: 0,
                downloadQuality: downloadQuality,
                targetWasRemoved: true
            )
        }
        let membershipsChanged = previousReferences != trackReferences
        if membershipsChanged {
            try await dependencies.targetRepository.replaceMemberships(
                targetKey: target.key,
                trackReferences: trackReferences
            )
        }

        let newPendingCount = try await dependencies.downloadManager.batchCreateDownloads(
            references: trackReferences,
            quality: downloadQuality
        )

        if membershipsChanged {
            let removedReferences = Array(Set(previousReferences).subtracting(Set(trackReferences)))
            let unreferenced = try await dependencies.targetRepository.unreferencedTrackReferences(
                from: removedReferences
            )
            try await dependencies.downloadManager.deleteDownloads(forReferences: unreferenced)
            await dependencies.didRemoveDownloads(unreferenced)
        }

        return ReconcileResult(
            trackReferenceCount: trackReferences.count,
            newPendingCount: newPendingCount,
            downloadQuality: downloadQuality,
            targetWasRemoved: false
        )
    }

    private func resolveTrackReferences(for target: TargetDescriptor) async throws -> [OfflineTrackReference]? {
        switch target.kind {
        case .library:
            guard let sourceKey = target.sourceCompositeKey else { return [] }
            let tracks = try await dependencies.libraryRepository.fetchTracks(forSource: sourceKey)
            return normalizedTrackReferences(from: tracks, for: target)

        case .album:
            guard let ratingKey = target.ratingKey,
                  let sourceKey = target.sourceCompositeKey,
                  MediaSourceIdentity.parse(sourceKey) != nil else { return [] }
            let tracks = try await dependencies.libraryRepository.fetchTracks(
                forAlbum: ratingKey,
                sourceCompositeKey: sourceKey
            )
            return normalizedTrackReferences(from: tracks, for: target)

        case .artist:
            guard let ratingKey = target.ratingKey,
                  let sourceKey = target.sourceCompositeKey,
                  MediaSourceIdentity.parse(sourceKey) != nil else { return [] }
            let tracks = try await dependencies.libraryRepository.fetchTracks(
                forArtist: ratingKey,
                sourceCompositeKey: sourceKey
            )
            return normalizedTrackReferences(from: tracks, for: target)

        case .playlist:
            if target.sourceCompositeKey == Playlist.cloudPlaylistKey, let rowID = target.ratingKey {
                guard let tracks = await dependencies.sharedPlaylistTracks(rowID) else {
                    throw ReconcileError.sharedPlaylistUnavailable
                }
                return normalizedTrackReferences(from: tracks.map { ($0.id, $0.sourceCompositeKey) }, for: target)
            }
            guard let ratingKey = target.ratingKey,
                  let sourceKey = target.sourceCompositeKey,
                  MediaSourceIdentity.parse(sourceKey) != nil else { return nil }
            guard let playlist = try await dependencies.playlistRepository.fetchPlaylist(
                ratingKey: ratingKey,
                sourceCompositeKey: sourceKey
            ) else {
                return nil
            }
            return normalizedTrackReferences(from: playlist.tracksArray, for: target)

        case .favorites:
            let tracks = try await dependencies.libraryRepository.fetchFavoriteTracks()
            return normalizedTrackReferences(from: tracks, for: target)
        }
    }

    private func normalizedTrackReferences(
        from tracks: [CDTrack],
        for target: TargetDescriptor
    ) -> [OfflineTrackReference] {
        normalizedTrackReferences(from: tracks.map { ($0.ratingKey, $0.sourceCompositeKey) }, for: target)
    }

    private func normalizedTrackReferences(
        from tracks: [(ratingKey: String, sourceCompositeKey: String?)],
        for target: TargetDescriptor
    ) -> [OfflineTrackReference] {
        let references = tracks.compactMap { track -> OfflineTrackReference? in
            guard let sourceCompositeKey = track.sourceCompositeKey else { return nil }
            guard MediaSourceIdentity.parse(sourceCompositeKey)?.sourceType.capabilities.supportsOfflineDownloads == true else {
                return nil
            }
            guard isSourceCompatible(sourceCompositeKey, with: target) else { return nil }
            return OfflineTrackReference(
                trackRatingKey: track.ratingKey,
                trackSourceCompositeKey: sourceCompositeKey
            )
        }

        return Array(Set(references)).sorted {
            if $0.trackSourceCompositeKey != $1.trackSourceCompositeKey {
                return $0.trackSourceCompositeKey < $1.trackSourceCompositeKey
            }
            return $0.trackRatingKey < $1.trackRatingKey
        }
    }

    private func isSourceCompatible(
        _ trackSourceCompositeKey: String,
        with target: TargetDescriptor
    ) -> Bool {
        guard let targetSourceCompositeKey = target.sourceCompositeKey else { return true }

        switch target.kind {
        case .playlist:
            return targetSourceCompositeKey == Playlist.cloudPlaylistKey
                || trackSourceCompositeKey == targetSourceCompositeKey
                || MediaSourceIdentity.isSameServer(trackSourceCompositeKey, targetSourceCompositeKey)
        case .library, .album, .artist:
            return trackSourceCompositeKey == targetSourceCompositeKey
        case .favorites:
            return true
        }
    }
}
