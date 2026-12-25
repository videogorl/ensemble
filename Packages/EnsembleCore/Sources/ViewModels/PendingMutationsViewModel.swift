import AsyncAlgorithms
import Combine
import EnsemblePersistence
import EnsembleSupport
import Foundation
import Observation

/// Display model for a single pending or failed mutation
public struct PendingMutationRow: Identifiable {
    public let id: String
    public let description: String
    public let status: CDPendingMutation.MutationStatus
    public let createdAt: Date
    public let retryCount: Int16
    public let mutationType: CDPendingMutation.MutationType
}

/// ViewModel for the Pending Mutations screen showing offline-queued changes
@MainActor
@Observable
public final class PendingMutationsViewModel {
    public private(set) var rows: [PendingMutationRow] = []
    public private(set) var isLoading = false

    private let mutationCoordinator: MutationCoordinator
    private let repository: PendingMutationRepositoryProtocol
    private let libraryRepository: LibraryRepositoryProtocol
    private let playlistRepository: PlaylistRepositoryProtocol
    private var cancellables = Set<AnyCancellable>()
    @ObservationIgnored private var subscriptions: [StreamSubscription] = []
    @ObservationIgnored private var isStarted = false

    public init(
        mutationCoordinator: MutationCoordinator,
        repository: PendingMutationRepositoryProtocol,
        libraryRepository: LibraryRepositoryProtocol,
        playlistRepository: PlaylistRepositoryProtocol
    ) {
        self.mutationCoordinator = mutationCoordinator
        self.repository = repository
        self.libraryRepository = libraryRepository
        self.playlistRepository = playlistRepository
    }

    /// Starts refreshing rows whenever the queue count changes (drain and
    /// enqueue events). Safe to call on every appearance.
    public func start() {
        guard !isStarted else { return }
        isStarted = true
        subscriptions.append(mutationCoordinator.pendingCounts().observe(self) { model, _ in
            Task { await model.loadMutations() }
        })
    }

    // MARK: - Public

    public func loadMutations() async {
        isLoading = true
        defer { isLoading = false }

        do {
            let mutations = try await repository.fetchAllMutations()
            var result: [PendingMutationRow] = []

            for mutation in mutations {
                let description = await describePayload(mutation)
                result.append(PendingMutationRow(
                    id: mutation.id,
                    description: description,
                    status: mutation.mutationStatus,
                    createdAt: mutation.createdAt,
                    retryCount: mutation.retryCount,
                    mutationType: mutation.mutationType
                ))
            }

            rows = result
        } catch {
            EnsembleLogger.debug("❌ PendingMutationsViewModel: Failed loading mutations: \(error)")
        }
    }

    /// Retry a single failed mutation (reset to pending so the queue picks it up)
    public func retryMutation(id: String) async {
        do {
            try await repository.resetToRetry(id: id)
            await mutationCoordinator.refreshCount()
            await mutationCoordinator.drainQueue()
            await loadMutations()
        } catch {
            EnsembleLogger.debug("❌ PendingMutationsViewModel: Failed retrying mutation \(id): \(error)")
        }
    }

    /// Delete a single mutation
    public func deleteMutation(id: String) async {
        do {
            try await repository.deleteMutation(id: id)
            await mutationCoordinator.refreshCount()
            await loadMutations()
        } catch {
            EnsembleLogger.debug("❌ PendingMutationsViewModel: Failed deleting mutation \(id): \(error)")
        }
    }

    /// Clear all failed mutations
    public func clearAllFailed() async {
        let failedIDs = rows.filter { $0.status == .failed }.map(\.id)
        for id in failedIDs {
            try? await repository.deleteMutation(id: id)
        }
        await mutationCoordinator.refreshCount()
        await loadMutations()
    }

    public var hasFailedMutations: Bool {
        rows.contains { $0.status == .failed }
    }

    // MARK: - Private

    /// Decode mutation payload and resolve human-readable descriptions from repositories
    private func describePayload(_ mutation: CDPendingMutation) async -> String {
        switch mutation.mutationType {
        case .trackRating:
            return await describeTrackRating(mutation)
        case .collectionRating:
            return await describeCollectionRating(mutation)
        case .playlistAdd:
            return await describePlaylistAdd(mutation)
        case .playlistRemove:
            return await describePlaylistRemove(mutation)
        case .playlistRename:
            return await describePlaylistRename(mutation)
        case .playlistDelete:
            return await describePlaylistDelete(mutation)
        case .scrobble:
            return await describeScrobble(mutation)
        }
    }

    private func describeTrackRating(_ mutation: CDPendingMutation) async -> String {
        guard let payload = try? JSONDecoder().decode(TrackRatingMutationPayload.self, from: mutation.payload) else {
            return "Rate track"
        }

        let trackTitle = await resolveTrackTitle(
            ratingKey: payload.trackRatingKey,
            sourceCompositeKey: payload.sourceCompositeKey
        )

        if let rating = payload.rating {
            switch MediaRating(rating: rating) {
            case .favorite: return "Set \(trackTitle) as Loved"
            case .disliked: return "Set \(trackTitle) as Disliked"
            case .unrated: return "Update rating for \(trackTitle)"
            }
        } else {
            return "Removed rating from \(trackTitle)"
        }
    }

    private func describeCollectionRating(_ mutation: CDPendingMutation) async -> String {
        guard let payload = try? JSONDecoder().decode(
            CollectionRatingMutationPayload.self,
            from: mutation.payload
        ) else {
            return "Update favorite"
        }
        let item: String
        switch payload.kind {
        case .album:
            let album = try? await libraryRepository.fetchAlbum(
                ratingKey: payload.ratingKey, sourceCompositeKey: payload.sourceCompositeKey
            )
            item = album?.title ?? "album \(payload.ratingKey)"
        case .playlist:
            item = await resolvePlaylistTitle(
                ratingKey: payload.ratingKey, sourceCompositeKey: payload.sourceCompositeKey)
        }
        switch MediaRating(rating: payload.rating ?? 0) {
        case .favorite: return "Favorite \(item)"
        case .disliked: return "Dislike \(item)"
        case .unrated: return "Remove rating from \(item)"
        }
    }

    private func describePlaylistAdd(_ mutation: CDPendingMutation) async -> String {
        guard let payload = try? JSONDecoder().decode(PlaylistMutationPayload.self, from: mutation.payload) else {
            return "Add tracks to playlist"
        }

        let playlistTitle = await resolvePlaylistTitle(
            ratingKey: payload.playlistRatingKey,
            sourceCompositeKey: payload.playlistSourceCompositeKey
        )
        let count = payload.trackReferences.count
        let noun = count == 1 ? "track" : "tracks"
        return "Add \(count) \(noun) to \(playlistTitle)"
    }

    private func describePlaylistRemove(_ mutation: CDPendingMutation) async -> String {
        guard let payload = try? JSONDecoder().decode(PlaylistMutationPayload.self, from: mutation.payload) else {
            return "Remove tracks from playlist"
        }

        let playlistTitle = await resolvePlaylistTitle(
            ratingKey: payload.playlistRatingKey,
            sourceCompositeKey: payload.playlistSourceCompositeKey
        )
        return "Remove tracks from \(playlistTitle)"
    }

    private func describePlaylistRename(_ mutation: CDPendingMutation) async -> String {
        guard let payload = try? JSONDecoder().decode(PlaylistRenameMutationPayload.self, from: mutation.payload) else {
            return "Rename playlist"
        }

        let playlistTitle = await resolvePlaylistTitle(
            ratingKey: payload.playlistRatingKey,
            sourceCompositeKey: payload.playlistSourceCompositeKey
        )
        return "Rename \(playlistTitle) to \"\(payload.newTitle)\""
    }

    private func describePlaylistDelete(_ mutation: CDPendingMutation) async -> String {
        guard let payload = try? JSONDecoder().decode(PlaylistDeleteMutationPayload.self, from: mutation.payload) else {
            return "Delete playlist"
        }

        let playlistTitle = await resolvePlaylistTitle(
            ratingKey: payload.playlistRatingKey,
            sourceCompositeKey: payload.playlistSourceCompositeKey
        )
        return "Delete \(playlistTitle)"
    }

    private func describeScrobble(_ mutation: CDPendingMutation) async -> String {
        guard let payload = try? JSONDecoder().decode(ScrobbleMutationPayload.self, from: mutation.payload) else {
            return "Mark as played"
        }

        let trackTitle = await resolveTrackTitle(
            ratingKey: payload.trackRatingKey,
            sourceCompositeKey: payload.sourceCompositeKey
        )
        return "Mark \(trackTitle) as played"
    }

    // MARK: - Title Resolution

    private func resolveTrackTitle(ratingKey: String, sourceCompositeKey: String) async -> String {
        if let track = try? await libraryRepository.fetchTrack(ratingKey: ratingKey, sourceCompositeKey: sourceCompositeKey) {
            return track.title
        }
        return ratingKey
    }

    private func resolvePlaylistTitle(ratingKey: String, sourceCompositeKey: String) async -> String {
        if let playlist = try? await playlistRepository.fetchPlaylist(ratingKey: ratingKey, sourceCompositeKey: sourceCompositeKey) {
            return playlist.title
        }
        return ratingKey
    }
}
