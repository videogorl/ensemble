import EnsembleDomain
import EnsemblePersistence
import Foundation

extension DisplayAlbum {
    @MainActor
    public func resolvedTracks(
        using repository: LibraryRepositoryProtocol,
        preferences: EnsembleMergingPreferences,
        syncCoordinator: SyncCoordinator? = nil,
        visibleCatalogPool: VisibleCatalogPool? = nil,
        includesHidden: Bool = false,
        canPlay: ((Track) -> Bool)? = nil
    ) async throws -> [Track] {
        let candidateAlbums =
            visibleCatalogPool?.filterAlbums(albums, includesHidden: includesHidden) ?? albums
        var tracks: [Track] = []
        var lastError: Error?
        for album in candidateAlbums {
            do {
                tracks.append(
                    contentsOf: try await album.resolvedTracks(using: repository, syncCoordinator: syncCoordinator))
            } catch {
                lastError = error
            }
        }
        if tracks.isEmpty, let lastError { throw lastError }
        let visibleTracks =
            visibleCatalogPool?.filterTracks(tracks, includesHidden: includesHidden) ?? tracks
        return MergingProjection.albumTracks(visibleTracks, preferences: preferences, canPlay: canPlay)
    }
}

extension Album {
    @MainActor
    public func resolvedTracks(
        using repository: LibraryRepositoryProtocol,
        syncCoordinator: SyncCoordinator? = nil
    ) async throws -> [Track] {
        guard let sourceKey = sourceCompositeKey,
            MediaSourceIdentity.parse(sourceKey) != nil
        else { return [] }
        do {
            let cached = try await repository.fetchTracks(forAlbum: id, sourceCompositeKey: sourceKey)
            if !cached.isEmpty { return cached.map { Track(from: $0) } }
        } catch {
            guard syncCoordinator != nil else { throw error }
        }
        return try await syncCoordinator?.getAlbumTracks(albumId: id, sourceKey: sourceKey) ?? []
    }
}
