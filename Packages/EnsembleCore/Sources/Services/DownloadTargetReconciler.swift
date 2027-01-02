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
        let targetWasRemoved: Bool
    }

    struct Dependencies {
        let targetRepository: OfflineDownloadTargetRepositoryProtocol
        let libraryRepository: LibraryRepositoryProtocol
        let playlistRepository: PlaylistRepositoryProtocol
        let downloadManager: DownloadManagerProtocol
        let currentDownloadQuality: @MainActor () -> String
        let didRemoveDownloads: ([OfflineTrackReference]) async -> Void
        var sharedPlaylistContents: @MainActor (String) async -> SharedPlaylistContents = { _ in .unavailable }
        var committedSharedPlaylist: @MainActor (String) async -> SharedPlaylistContents = { _ in .unavailable }
        var filterVisibleFavoriteTracks: @MainActor ([Track]) -> [Track] = { $0 }
    }

    struct SharedPlaylistItem {
        let recordName: String
        let copies: [Track]
    }

    enum SharedPlaylistContents {
        case items([SharedPlaylistItem], isComplete: Bool, account: String)
        case removed(account: String)
        case unavailable
    }

    enum ReconcileError: Error {
        case sharedPlaylistUnavailable
    }

    private let dependencies: Dependencies
    private var sharedPlaylistLane: Task<Void, Never>?
    private var favoritesLane: Task<Void, Never>?

    init(dependencies: Dependencies) {
        self.dependencies = dependencies
    }

    func reconcileTarget(
        _ target: TargetDescriptor, keepsRemovedTracks: Bool = false
    ) async throws -> ReconcileResult {
        if target.kind == .playlist, target.sourceCompositeKey == Playlist.cloudPlaylistKey,
            let rowID = target.ratingKey
        {
            return try await inSharedPlaylistLane {
                try await self.reconcileSharedPlaylist(target, rowID: rowID, keepsRemovedTracks: keepsRemovedTracks)
            }
        }
        if target.kind == .favorites {
            return try await inFavoritesLane {
                try await self.reconcileStandardTarget(target, keepsRemovedTracks: keepsRemovedTracks)
            }
        }
        return try await reconcileStandardTarget(target, keepsRemovedTracks: keepsRemovedTracks)
    }

    private func reconcileStandardTarget(
        _ target: TargetDescriptor, keepsRemovedTracks: Bool
    ) async throws -> ReconcileResult {
        let previousReferences = try await dependencies.targetRepository.fetchTrackReferences(targetKey: target.key)
        let downloadQuality = dependencies.currentDownloadQuality()
        guard let trackReferences = try await resolveTrackReferences(for: target) else {
            guard !keepsRemovedTracks else {
                return ReconcileResult(
                    trackReferenceCount: previousReferences.count, newPendingCount: 0, targetWasRemoved: false)
            }
            return try await removeTarget(
                target, previousReferences: previousReferences)
        }
        let removedReferences = Array(Set(previousReferences).subtracting(trackReferences))
        let memberships = keepsRemovedTracks ? trackReferences + removedReferences : trackReferences
        let membershipsChanged = previousReferences != memberships
        if membershipsChanged {
            try await dependencies.targetRepository.replaceMemberships(
                targetKey: target.key,
                trackReferences: memberships
            )
        }

        let newPendingCount = try await dependencies.downloadManager.batchCreateDownloads(
            references: trackReferences,
            quality: downloadQuality
        )

        if membershipsChanged, !keepsRemovedTracks {
            try await release(removedReferences)
        }

        return ReconcileResult(
            trackReferenceCount: trackReferences.count,
            newPendingCount: newPendingCount,
            targetWasRemoved: false
        )
    }

    private func removeTarget(
        _ target: TargetDescriptor, previousReferences: [OfflineTrackReference]
    ) async throws -> ReconcileResult {
        try await dependencies.targetRepository.deleteTarget(key: target.key)
        try await release(previousReferences)
        return ReconcileResult(
            trackReferenceCount: 0,
            newPendingCount: 0,
            targetWasRemoved: true
        )
    }

    private func release(_ references: [OfflineTrackReference]) async throws {
        let unreferenced = try await dependencies.targetRepository.unreferencedTrackReferences(from: references)
        try await dependencies.downloadManager.deleteDownloads(forReferences: unreferenced)
        await dependencies.didRemoveDownloads(unreferenced)
    }

    private func inSharedPlaylistLane<T: Sendable>(
        _ pass: @escaping @MainActor () async throws -> T
    ) async throws -> T {
        let previous = sharedPlaylistLane
        let task = Task { @MainActor in
            await previous?.value
            return try await pass()
        }
        sharedPlaylistLane = Task { _ = try? await task.value }
        return try await task.value
    }

    private func inFavoritesLane<T: Sendable>(
        _ pass: @escaping @MainActor () async throws -> T
    ) async throws -> T {
        let previous = favoritesLane
        let task = Task { @MainActor in
            await previous?.value
            return try await pass()
        }
        favoritesLane = Task { _ = try? await task.value }
        return try await task.value
    }

    private func reconcileSharedPlaylist(
        _ target: TargetDescriptor, rowID: String, keepsRemovedTracks: Bool
    ) async throws -> ReconcileResult {
        let repository = dependencies.targetRepository
        let downloadQuality = dependencies.currentDownloadQuality()
        let items: [SharedPlaylistItem]
        let isComplete: Bool
        let account: String
        switch await dependencies.sharedPlaylistContents(rowID) {
        case .unavailable:
            throw ReconcileError.sharedPlaylistUnavailable
        case let .removed(removedFrom):
            guard !keepsRemovedTracks, try await repository.cloudAccount(ofTarget: target.key) == removedFrom,
                case .removed(removedFrom) = await dependencies.committedSharedPlaylist(rowID)
            else { throw ReconcileError.sharedPlaylistUnavailable }
            let previous = try await repository.fetchTrackReferences(targetKey: target.key)
            return try await removeTarget(target, previousReferences: previous)
        case let .items(contents, complete, readFrom):
            guard try await repository.cloudAccount(ofTarget: target.key) == readFrom
            else { throw ReconcileError.sharedPlaylistUnavailable }
            items = contents
            isComplete = complete
            account = readFrom
        }

        let previous = try await repository.fetchKeyedTrackReferences(targetKey: target.key)
        let present = Set(items.map(\.recordName))
        var next = previous.filter { key, _ in present.contains(key) || !isComplete || !Self.isItemKey(key) }
        var unclaimed = previous.filter { !Self.isItemKey($0.key) }
        for item in items where next[item.recordName] == nil {
            let copies = item.copies.compactMap { copy -> OfflineTrackReference? in
                guard let source = copy.sourceCompositeKey, Self.isDownloadable(source) else { return nil }
                return OfflineTrackReference(trackRatingKey: copy.id, trackSourceCompositeKey: source)
            }
            if let (key, reference) = unclaimed.first(where: { copies.contains($0.value) }) {
                unclaimed[key] = nil
                next[key] = nil
                next[item.recordName] = reference
            } else if let reference = copies.first {
                next[item.recordName] = reference
            }
        }
        if keepsRemovedTracks {
            for (key, reference) in previous where Self.isItemKey(key) && next[key] == nil { next[key] = reference }
        }
        if previous.keys.contains(where: { Self.isItemKey($0) && next[$0] == nil }) {
            guard
                case let .items(latest, latestIsComplete, latestAccount) = await dependencies.committedSharedPlaylist(
                    rowID),
                latestAccount == account
            else { throw ReconcileError.sharedPlaylistUnavailable }
            let latestNames = Set(latest.map(\.recordName))
            for (key, reference) in previous where Self.isItemKey(key) && next[key] == nil {
                if !latestIsComplete || latestNames.contains(key) { next[key] = reference }
            }
        }
        if next != previous {
            try await repository.replaceMemberships(targetKey: target.key, keyedReferences: next)
        }
        let references = Set(next.values).sorted { $0.membershipID < $1.membershipID }
        let newPendingCount = try await dependencies.downloadManager.batchCreateDownloads(
            references: references, quality: downloadQuality
        )
        let released = Set(previous.values).subtracting(next.values)
        if !released.isEmpty { try await release(Array(released)) }
        return ReconcileResult(
            trackReferenceCount: references.count,
            newPendingCount: newPendingCount,
            targetWasRemoved: false
        )
    }

    private static func isItemKey(_ key: String) -> Bool { !key.contains("|") }

    private static func isDownloadable(_ sourceCompositeKey: String) -> Bool {
        MediaSourceIdentity.parse(sourceCompositeKey)?.sourceType.capabilities.supportsOfflineDownloads == true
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
            let tracks = try await dependencies.libraryRepository.fetchFavoriteTracks().map(Track.init(from:))
            let visible = dependencies.filterVisibleFavoriteTracks(tracks)
            return normalizedTrackReferences(
                from: visible.map { ($0.id, $0.sourceCompositeKey) },
                for: target
            )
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
            guard let sourceCompositeKey = track.sourceCompositeKey, Self.isDownloadable(sourceCompositeKey) else {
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
            return trackSourceCompositeKey == targetSourceCompositeKey
                || MediaSourceIdentity.isSameServer(trackSourceCompositeKey, targetSourceCompositeKey)
        case .library, .album, .artist:
            return trackSourceCompositeKey == targetSourceCompositeKey
        case .favorites:
            return true
        }
    }
}
