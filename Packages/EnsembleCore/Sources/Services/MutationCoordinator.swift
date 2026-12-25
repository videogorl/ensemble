import AsyncAlgorithms
import Combine
import EnsembleAPI
import EnsemblePersistence
import EnsembleSupport
import Foundation

// MARK: - Mutation Outcome

/// Result of attempting a mutation — either completed immediately or queued for later
public enum MutationOutcome: Sendable {
    case completed
    case queued
}

// MARK: - Mutation Error

/// Errors specific to the mutation coordination layer
public enum MutationError: LocalizedError {
    case unavailableOffline(String)

    public var errorDescription: String? {
        switch self {
        case .unavailableOffline(let action):
            return "\(action) is not available while offline."
        }
    }
}

// MARK: - Mutation Payload Models

/// Payload for a track rating mutation (favorite toggle)
public struct TrackRatingMutationPayload: Codable, Sendable {
    public let trackRatingKey: String
    public let sourceCompositeKey: String
    /// nil = unrate (remove rating), non-nil = set rating (e.g. 10 for loved)
    public let rating: Int?

    public init(trackRatingKey: String, sourceCompositeKey: String, rating: Int?) {
        self.trackRatingKey = trackRatingKey
        self.sourceCompositeKey = sourceCompositeKey
        self.rating = rating
    }
}

enum CollectionRatingKind: String, Codable, Sendable {
    case album
    case playlist
}

struct CollectionRatingMutationPayload: Codable, Sendable {
    let ratingKey: String
    let sourceCompositeKey: String
    let kind: CollectionRatingKind
    let rating: Int?
}

/// Payload for a playlist add/remove mutation
public struct PlaylistMutationPayload: Codable, Sendable {
    public let playlistRatingKey: String
    public let playlistTitle: String?
    public let playlistSourceCompositeKey: String
    public let trackReferences: [OfflineTrackReference]

    public init(
        playlistRatingKey: String,
        playlistTitle: String? = nil,
        playlistSourceCompositeKey: String,
        trackReferences: [OfflineTrackReference]
    ) {
        self.playlistRatingKey = playlistRatingKey
        self.playlistTitle = playlistTitle
        self.playlistSourceCompositeKey = playlistSourceCompositeKey
        self.trackReferences = trackReferences
    }
}

/// Payload for a playlist rename mutation
public struct PlaylistRenameMutationPayload: Codable, Sendable {
    public let playlistRatingKey: String
    public let playlistSourceCompositeKey: String
    public let newTitle: String

    public init(playlistRatingKey: String, playlistSourceCompositeKey: String, newTitle: String) {
        self.playlistRatingKey = playlistRatingKey
        self.playlistSourceCompositeKey = playlistSourceCompositeKey
        self.newTitle = newTitle
    }
}

/// Payload for a playlist delete mutation
public struct PlaylistDeleteMutationPayload: Codable, Sendable {
    public let playlistRatingKey: String
    public let playlistSourceCompositeKey: String

    public init(playlistRatingKey: String, playlistSourceCompositeKey: String) {
        self.playlistRatingKey = playlistRatingKey
        self.playlistSourceCompositeKey = playlistSourceCompositeKey
    }
}

/// Payload for a scrobble mutation (mark track as played)
public struct ScrobbleMutationPayload: Codable, Sendable {
    public let trackRatingKey: String
    public let sourceCompositeKey: String

    public init(trackRatingKey: String, sourceCompositeKey: String) {
        self.trackRatingKey = trackRatingKey
        self.sourceCompositeKey = sourceCompositeKey
    }
}

// MARK: - MutationCoordinator

/// Unified entry point for all server-side mutations. Handles online execution and offline queuing.
/// Mutations are persisted in CoreData and survive app restarts. The queue drains automatically
/// when connectivity resumes.
@MainActor
@Observable
public final class MutationCoordinator {
    @ObservationIgnored let libraryChanges: LibraryChanges?
    /// How many pending (non-failed) mutations are queued. Every refresh is
    /// broadcast, even an unchanged count, since the queue's contents may differ.
    public private(set) var pendingCount: Int = 0 {
        didSet { pendingCountBroadcast.send(pendingCount) }
    }
    @ObservationIgnored private let pendingCountBroadcast = Broadcast<Int>()

    /// The current pending count, then each refresh.
    public func pendingCounts() -> AsyncStream<Int> {
        pendingCountBroadcast.stream(startingWith: pendingCount)
    }

    /// Album and playlist ratings chosen in this session. See `rating(for:)`.
    var chosenCollectionRatings: [String: ChosenCollectionRating] = [:]
    @ObservationIgnored let collectionRatingChanges = LatestChangeQueue<CollectionRating>()
    @ObservationIgnored weak var cloudPlaylistService: CloudPlaylistService?

    private static let maxRetries: Int16 = 3

    private let repository: PendingMutationRepositoryProtocol
    let coreDataStack: CoreDataStack
    let toastCenter: ToastCenter
    private let playlistRepository: PlaylistRepositoryProtocol?
    private let networkMonitor: NetworkMonitor
    let syncCoordinator: SyncCoordinator
    private var cancellables = Set<AnyCancellable>()
    private var subscriptions: [StreamSubscription] = []
    private var isDraining = false
    private var needsAnotherDrain = false
    private var recoveryTask: Task<Void, Never>?
    private var recoveryDelay: TimeInterval = 30

    enum ReplayResult: Equatable {
        case acknowledged, deferred, rejected

        static func failure(_ error: Error) -> Self {
            let classification = PlexErrorClassification.classify(error)
            return classification.isRetryable || classification == .cancelled ? .deferred : .rejected
        }
    }

    /// Whether the device is currently offline
    public var isOffline: Bool { syncCoordinator.isOffline }

    public init(
        repository: PendingMutationRepositoryProtocol,
        coreDataStack: CoreDataStack,
        toastCenter: ToastCenter,
        networkMonitor: NetworkMonitor,
        syncCoordinator: SyncCoordinator,
        playlistRepository: PlaylistRepositoryProtocol? = nil,
        libraryChanges: LibraryChanges? = nil
    ) {
        self.libraryChanges = libraryChanges
        self.repository = repository
        self.coreDataStack = coreDataStack
        self.toastCenter = toastCenter
        self.networkMonitor = networkMonitor
        self.syncCoordinator = syncCoordinator
        self.playlistRepository = playlistRepository

        // Drain queue when connectivity is restored
        subscriptions.append(networkMonitor.snapshots().map(\.isConnected).removeDuplicates().observe(self) { coordinator, isConnected in
            guard isConnected else { return }
            Task { await coordinator.drainQueue() }
        })

        // Load the initial pending count so the published value is correct from the start
        Task { @MainActor [weak self] in
            await self?.refreshCount()
        }
    }

    // MARK: - Unified Mutation API

    /// Rate a track (or unrate with nil). Queues when offline or server unreachable.
    @discardableResult
    public func rateTrack(_ track: Track, rating: Int?) async throws -> MutationOutcome {
        #if DEBUG
        if try await RatingAutomation.holdsSave(itemID: track.id) { return .completed }
        #endif
        guard let sourceKey = track.sourceCompositeKey,
              MusicSourceIdentifier(compositeKey: sourceKey) != nil else {
            throw MusicSourceRoutingError.invalidSourceKey(track.sourceCompositeKey)
        }
        let supportsQueuedMutations = track.sourceCapabilities.supportsQueuedRatingMutations

        if !supportsQueuedMutations, syncCoordinator.isOffline {
            throw URLError(.notConnectedToInternet)
        }

        // Queue immediately if we know we're offline
        if syncCoordinator.isOffline {
            let payload = TrackRatingMutationPayload(
                trackRatingKey: track.id, sourceCompositeKey: sourceKey, rating: rating
            )
            guard await enqueueMutation(type: .trackRating, payload: payload, sourceCompositeKey: sourceKey) else {
                throw MusicSourceRoutingError.providerUnavailable(sourceKey: sourceKey)
            }
            return .queued
        }

        // Try the server; queue on connection failure so the mutation isn't lost
        do {
            let older = await queuedRatings(for: track.id, sourceCompositeKey: sourceKey, kind: nil)
            try await syncCoordinator.rateTrack(track: track, rating: rating)
            await discardQueuedRatings(older)
            return .completed
        } catch where isConnectionFailure(error) && supportsQueuedMutations {
            let payload = TrackRatingMutationPayload(
                trackRatingKey: track.id, sourceCompositeKey: sourceKey, rating: rating
            )
            guard await enqueueMutation(type: .trackRating, payload: payload, sourceCompositeKey: sourceKey) else {
                throw MusicSourceRoutingError.providerUnavailable(sourceKey: sourceKey)
            }
            return .queued
        }
    }

    @discardableResult
    public func rateAlbum(_ album: Album, rating: Int?) async throws -> MutationOutcome {
        try await rateCollection(
            ratingKey: album.id,
            sourceCompositeKey: album.sourceCompositeKey,
            kind: .album,
            rating: rating
        )
    }

    @discardableResult
    public func ratePlaylist(_ playlist: Playlist, rating: Int?) async throws -> MutationOutcome {
        try await rateCollection(
            ratingKey: playlist.id,
            sourceCompositeKey: playlist.sourceCompositeKey,
            kind: .playlist,
            rating: rating
        )
    }

    private func rateCollection(
        ratingKey: String,
        sourceCompositeKey: String?,
        kind: CollectionRatingKind,
        rating: Int?
    ) async throws -> MutationOutcome {
        #if DEBUG
        if try await RatingAutomation.holdsSave(itemID: ratingKey) { return .completed }
        #endif
        guard let sourceCompositeKey,
              let sourceIdentity = MediaSourceIdentity.parse(sourceCompositeKey) else {
            throw MusicSourceRoutingError.invalidSourceKey(sourceCompositeKey)
        }
        guard sourceIdentity.sourceType.capabilities.supportsCollectionRatings else {
            throw MusicSourceRoutingError.capabilityUnavailable(
                sourceKey: sourceCompositeKey,
                capability: "collection ratings"
            )
        }

        let payload = CollectionRatingMutationPayload(
            ratingKey: ratingKey,
            sourceCompositeKey: sourceCompositeKey,
            kind: kind,
            rating: rating
        )
        if syncCoordinator.isOffline {
            guard await enqueueMutation(
                type: .collectionRating,
                payload: payload,
                sourceCompositeKey: sourceCompositeKey
            ) else {
                throw MusicSourceRoutingError.providerUnavailable(sourceKey: sourceCompositeKey)
            }
            return .queued
        }

        do {
            let older = await queuedRatings(for: ratingKey, sourceCompositeKey: sourceCompositeKey, kind: kind)
            try await syncCoordinator.rateCollection(
                ratingKey: ratingKey,
                sourceCompositeKey: sourceCompositeKey,
                rating: rating
            )
            await discardQueuedRatings(older)
            return .completed
        } catch where isConnectionFailure(error) {
            guard await enqueueMutation(
                type: .collectionRating,
                payload: payload,
                sourceCompositeKey: sourceCompositeKey
            ) else {
                throw MusicSourceRoutingError.providerUnavailable(sourceKey: sourceCompositeKey)
            }
            return .queued
        }
    }

    /// Add tracks to a playlist. Queues when the source supports delayed mutations.
    public func addTracksToPlaylist(
        _ tracks: [Track],
        playlist: Playlist
    ) async throws -> (PlaylistMutationResult?, MutationOutcome) {
        let sourceKey = try requireSourceKey(for: playlist)
        guard playlist.supportsPlaylistTrackAdds else {
            throw PlaylistMutationError.smartPlaylistReadOnly
        }
        let supportsQueuedMutations = supportsQueuedPlaylistMutations(playlist)

        if !supportsQueuedMutations, syncCoordinator.isOffline {
            throw MutationError.unavailableOffline("Add to playlist")
        }

        if syncCoordinator.isOffline {
            let payload = try makePlaylistAddPayload(tracks: tracks, playlist: playlist, sourceKey: sourceKey)
            guard try await playlistEdit({ await self.enqueueMutation(
                type: .playlistAdd,
                payload: payload,
                sourceCompositeKey: sourceKey,
                relatedSourceCompositeKeys: Set(payload.trackReferences.map(\.trackSourceCompositeKey))
            ) }) else {
                throw MusicSourceRoutingError.providerUnavailable(sourceKey: sourceKey)
            }
            return (nil, .queued)
        }

        do {
            let result = try await syncCoordinator.addTracksToPlaylist(tracks, playlist: playlist)
            return (result, .completed)
        } catch where isConnectionFailure(error) && supportsQueuedMutations {
            let payload = try makePlaylistAddPayload(tracks: tracks, playlist: playlist, sourceKey: sourceKey)
            guard try await playlistEdit({ await self.enqueueMutation(
                type: .playlistAdd,
                payload: payload,
                sourceCompositeKey: sourceKey,
                relatedSourceCompositeKeys: Set(payload.trackReferences.map(\.trackSourceCompositeKey))
            ) }) else {
                throw MusicSourceRoutingError.providerUnavailable(sourceKey: sourceKey)
            }
            return (nil, .queued)
        }
    }

    private func makePlaylistAddPayload(
        tracks: [Track],
        playlist: Playlist,
        sourceKey: String
    ) throws -> PlaylistMutationPayload {
        for track in tracks {
            guard let trackSourceKey = track.sourceCompositeKey,
                  MusicSourceIdentifier(compositeKey: trackSourceKey) != nil else {
                throw MusicSourceRoutingError.invalidSourceKey(track.sourceCompositeKey)
            }
        }
        let compatibleTracks = PlaylistActionService().tracks(
            tracks,
            compatibleWithServerSourceKey: sourceKey
        )
        guard !compatibleTracks.isEmpty else { throw PlaylistMutationError.emptySelection }
        let references = try compatibleTracks.map { track in
            guard let trackSourceKey = track.sourceCompositeKey,
                  MusicSourceIdentifier(compositeKey: trackSourceKey) != nil else {
                throw MusicSourceRoutingError.invalidSourceKey(track.sourceCompositeKey)
            }
            return OfflineTrackReference(
                trackRatingKey: track.id,
                trackSourceCompositeKey: trackSourceKey
            )
        }
        return PlaylistMutationPayload(
            playlistRatingKey: playlist.id,
            playlistTitle: playlist.title,
            playlistSourceCompositeKey: sourceKey,
            trackReferences: references
        )
    }

    /// Optimistic playlist-add path used by interactive UI surfaces.
    /// The mutation is persisted first, then drained in the background when online.
    @discardableResult
    public func enqueuePlaylistAddOptimistically(
        _ tracks: [Track],
        playlist: Playlist
    ) async throws -> MutationOutcome {
        try await enqueuePlaylistAddWithCount(tracks, playlist: playlist).outcome
    }

    func enqueuePlaylistAddWithCount(
        _ tracks: [Track],
        playlist: Playlist
    ) async throws -> (outcome: MutationOutcome, count: Int) {
        let sourceKey = try requireSourceKey(for: playlist)
        guard playlist.supportsPlaylistTrackAdds else {
            throw PlaylistMutationError.smartPlaylistReadOnly
        }
        let supportsQueuedMutations = supportsQueuedPlaylistMutations(playlist)

        if !supportsQueuedMutations {
            guard !syncCoordinator.isOffline else {
                throw MutationError.unavailableOffline("Add to playlist")
            }
            let result = try await syncCoordinator.addTracksToPlaylist(tracks, playlist: playlist)
            return (.completed, result.addedCount)
        }

        let payload = try makePlaylistAddPayload(tracks: tracks, playlist: playlist, sourceKey: sourceKey)
        guard try await playlistEdit({ await self.enqueueMutation(
            type: .playlistAdd,
            payload: payload,
            sourceCompositeKey: sourceKey,
            relatedSourceCompositeKeys: Set(payload.trackReferences.map(\.trackSourceCompositeKey))
        ) }) else {
            throw MusicSourceRoutingError.providerUnavailable(sourceKey: sourceKey)
        }
        rememberLastPlaylistTargetIfCurrent(playlist, sourceKey: sourceKey)

        if networkMonitor.isConnected {
            Task { @MainActor [weak self] in
                await self?.drainQueue()
            }
            return (.completed, payload.trackReferences.count)
        }

        return (.queued, payload.trackReferences.count)
    }

    /// Rename a playlist. Queues when the source supports delayed mutations.
    @discardableResult
    public func renamePlaylist(_ playlist: Playlist, to newTitle: String) async throws -> MutationOutcome {
        let sourceKey = try requireSourceKey(for: playlist)
        guard playlist.supportsPlaylistRenaming else {
            throw PlaylistMutationError.smartPlaylistReadOnly
        }
        let supportsQueuedMutations = supportsQueuedPlaylistMutations(playlist)

        if !supportsQueuedMutations, syncCoordinator.isOffline {
            throw MutationError.unavailableOffline("Rename playlist")
        }

        if syncCoordinator.isOffline {
            let payload = PlaylistRenameMutationPayload(
                playlistRatingKey: playlist.id, playlistSourceCompositeKey: sourceKey, newTitle: newTitle
            )
            let queued = try await playlistEdit(editing: (playlist.id, sourceKey)) {
                guard await self.enqueueMutation(type: .playlistRename, payload: payload, sourceCompositeKey: sourceKey) else { return false }
                await self.persistPlaylistRename(playlist, title: newTitle, sourceKey: sourceKey)
                return true
            }
            guard queued else { throw MusicSourceRoutingError.providerUnavailable(sourceKey: sourceKey) }
            playlistCatalogChanged()
            return .queued
        }

        do {
            try await syncCoordinator.renamePlaylist(playlist, to: newTitle)
            try await playlistEdit(editing: (playlist.id, sourceKey)) { await self.persistPlaylistRename(playlist, title: newTitle, sourceKey: sourceKey) }
            playlistCatalogChanged()
            return .completed
        } catch where isConnectionFailure(error) && supportsQueuedMutations {
            let payload = PlaylistRenameMutationPayload(
                playlistRatingKey: playlist.id, playlistSourceCompositeKey: sourceKey, newTitle: newTitle
            )
            let queued = try await playlistEdit(editing: (playlist.id, sourceKey)) {
                guard await self.enqueueMutation(type: .playlistRename, payload: payload, sourceCompositeKey: sourceKey) else { return false }
                await self.persistPlaylistRename(playlist, title: newTitle, sourceKey: sourceKey)
                return true
            }
            guard queued else { throw MusicSourceRoutingError.providerUnavailable(sourceKey: sourceKey) }
            playlistCatalogChanged()
            return .queued
        }
    }

    /// Siri and Shortcuts list playlists from the shared media index, so a local playlist change rebuilds it.
    public func editPlaylistDetails(_ playlist: Playlist, _ edit: PlaylistDetailsEdit) async throws {
        _ = try requireSourceKey(for: playlist)
        if syncCoordinator.isOffline { throw MutationError.unavailableOffline("Edit playlist details") }
        do {
            try await syncCoordinator.editPlaylistDetails(playlist, edit)
        } catch PlaylistMutationError.coverNotSaved {
            playlistCatalogChanged()
            throw PlaylistMutationError.coverNotSaved
        }
        playlistCatalogChanged()
    }

    private func playlistCatalogChanged() {
        libraryChanges?.send(.catalogChanged)
    }

    private func persistPlaylistRename(_ playlist: Playlist, title: String, sourceKey: String) async {
        guard let playlistRepository,
              let persistenceWork = syncCoordinator.beginCurrentSourcePersistenceWork(sourceKey: sourceKey) else {
            return
        }
        defer { syncCoordinator.finishSourcePersistenceWork(persistenceWork) }
        do {
            try await playlistRepository.updatePlaylistTitle(
                ratingKey: playlist.id,
                sourceCompositeKey: playlist.sourceCompositeKey,
                title: title
            )
            syncCoordinator.renameLastPlaylistTarget(id: playlist.id, sourceCompositeKey: playlist.sourceCompositeKey, title: title)
            syncCoordinator.emit(.playlistRenamedLocally(sourceKey: sourceKey))
        } catch {
            EnsembleLogger.debug("Playlist rename succeeded but local cache update failed: \(error.localizedDescription)")
        }
    }

    private func rememberLastPlaylistTargetIfCurrent(_ playlist: Playlist, sourceKey: String) {
        guard let persistenceWork = syncCoordinator.beginCurrentSourcePersistenceWork(sourceKey: sourceKey) else {
            return
        }
        defer { syncCoordinator.finishSourcePersistenceWork(persistenceWork) }
        syncCoordinator.rememberLastPlaylistTarget(playlist)
    }

    /// Delete a playlist. Queues when the source supports delayed mutations and purges related queued mutations.
    @discardableResult
    public func deletePlaylist(_ playlist: Playlist) async throws -> MutationOutcome {
        let sourceKey = try requireSourceKey(for: playlist)
        guard playlist.supportsPlaylistDeletion else {
            throw PlaylistMutationError.smartPlaylistReadOnly
        }
        let supportsQueuedMutations = supportsQueuedPlaylistMutations(playlist)

        if syncCoordinator.isOffline {
            guard supportsQueuedMutations else {
                throw MutationError.unavailableOffline("Delete playlist")
            }
            try await enqueuePlaylistDelete(playlist: playlist, sourceKey: sourceKey)
            playlistCatalogChanged()
            return .queued
        }

        do {
            try await syncCoordinator.deletePlaylist(playlist)
            playlistCatalogChanged()
            return .completed
        } catch where isConnectionFailure(error) && supportsQueuedMutations {
            try await enqueuePlaylistDelete(playlist: playlist, sourceKey: sourceKey)
            playlistCatalogChanged()
            return .queued
        }
    }

    /// Enqueue a playlist deletion and purge any now-irrelevant queued mutations for it
    private func enqueuePlaylistDelete(playlist: Playlist, sourceKey: String) async throws {
        let payload = PlaylistDeleteMutationPayload(
            playlistRatingKey: playlist.id, playlistSourceCompositeKey: sourceKey
        )
        let queued = try await playlistEdit {
            await self.purgePlaylistMutations(playlistRatingKey: playlist.id, playlistSourceCompositeKey: sourceKey)
            return await self.enqueueMutation(type: .playlistDelete, payload: payload, sourceCompositeKey: sourceKey)
        }
        guard queued else { throw MusicSourceRoutingError.providerUnavailable(sourceKey: sourceKey) }
    }

    /// Create a playlist. Throws `MutationError.unavailableOffline` when offline or server
    /// unreachable — cannot be queued because no server ID exists yet.
    public func createPlaylist(
        title: String,
        tracks: [Track],
        serverSourceKey: String
    ) async throws -> PlaylistMutationResult {
        if syncCoordinator.isOffline {
            throw MutationError.unavailableOffline("Create playlist")
        }
        do {
            let result = try await syncCoordinator.createPlaylist(title: title, tracks: tracks, serverSourceKey: serverSourceKey)
            playlistCatalogChanged()
            return result
        } catch where isConnectionFailure(error) {
            throw MutationError.unavailableOffline("Create playlist")
        }
    }

    /// Replace playlist contents. Throws `MutationError.unavailableOffline` when offline or
    /// server unreachable — multi-step clear+add is ordering-sensitive and risks data loss if queued.
    public func replacePlaylistContents(_ playlist: Playlist, with orderedTracks: [Track]) async throws {
        _ = try requireSourceKey(for: playlist)
        guard playlist.supportsPlaylistEditing else {
            throw PlaylistMutationError.smartPlaylistReadOnly
        }
        if syncCoordinator.isOffline {
            throw MutationError.unavailableOffline("Edit playlist tracks")
        }
        do {
            try await syncCoordinator.replacePlaylistContents(playlist, with: orderedTracks)
        } catch where isConnectionFailure(error) {
            throw MutationError.unavailableOffline("Edit playlist tracks")
        }
    }

    /// Edit playlist items without clearing memberships that are unavailable locally.
    public func editPlaylistItems(
        _ playlist: Playlist,
        originalItems: [PlaylistItem],
        editedItems: [PlaylistItem]
    ) async throws {
        _ = try requireSourceKey(for: playlist)
        guard playlist.supportsPlaylistEditing else {
            throw PlaylistMutationError.smartPlaylistReadOnly
        }
        if syncCoordinator.isOffline {
            throw MutationError.unavailableOffline("Edit playlist tracks")
        }
        do {
            try await syncCoordinator.editPlaylistItems(
                playlist,
                originalItems: originalItems,
                editedItems: editedItems
            )
        } catch where isConnectionFailure(error) {
            throw MutationError.unavailableOffline("Edit playlist tracks")
        }
    }

    /// Removes `track` from the stored playlist `origin` names, only when the playlist holds it exactly once,
    /// by that entry's own identifier. Online only, never queued, and the queue and history are untouched.
    ///
    /// The whole stored list is sent as the original and the same list without that entry as the edit, so
    /// the provider can only compute the removal of that one identifier, however stale the stored list is.
    /// Only a source that removes by identifier is accepted; one that rewrites the whole body would receive
    /// the stored list as the playlist's new contents.
    public func removePlaylistEntry(from origin: PlaylistQueueOrigin, track: Track) async throws {
        guard case let .source(playlistID, sourceKey) = origin.target else { throw PlaylistMutationError.invalidSource }
        let cached = try await playlistRepository?.fetchPlaylist(ratingKey: playlistID, sourceCompositeKey: sourceKey)
        guard let cached else { throw PlaylistMutationError.playlistNotFound }
        let playlist = Playlist(from: cached)
        guard playlist.supportsPlaylistEditing else { throw PlaylistMutationError.smartPlaylistReadOnly }
        guard playlist.sourceType?.capabilities.playlistEditsRequireItemIdentifiers == true else {
            throw PlaylistMutationError.invalidSource
        }
        let items = cached.playlistItemsArray.map(PlaylistItem.init(from:))
        guard MediaSourceIdentity.playlistScopeKey(from: track.sourceCompositeKey)
                == MediaSourceIdentity.playlistScopeKey(from: playlist.sourceCompositeKey),
              items.contains(where: { $0.track.id == track.id }) else {
            throw PlaylistMutationError.trackNotInPlaylist
        }
        // The same rule that offered it, on the list as it is stored now.
        guard let index = PlaylistQueueOrigins.soleEntries(of: playlist, items: items)[track.id] else {
            throw PlaylistMutationError.trackNeedsPlaylistPage
        }
        var edited = items
        edited.remove(at: index)
        try await editPlaylistItems(playlist, originalItems: items, editedItems: edited)
    }

    private func requireSourceKey(for playlist: Playlist) throws -> String {
        guard let sourceKey = playlist.sourceCompositeKey,
              MediaSourceIdentity.parse(sourceKey) != nil else {
            throw MusicSourceRoutingError.invalidSourceKey(playlist.sourceCompositeKey)
        }
        return sourceKey
    }

    /// Scrobble a track (mark as played). Queues when offline or server unreachable
    /// so play counts are not lost on flaky connections.
    @discardableResult
    public func scrobbleTrack(_ track: Track) async -> MutationOutcome {
        guard let sourceKey = track.sourceCompositeKey,
              MusicSourceIdentifier(compositeKey: sourceKey) != nil else {
            return .completed
        }

        if syncCoordinator.isOffline {
            let payload = ScrobbleMutationPayload(
                trackRatingKey: track.id, sourceCompositeKey: sourceKey
            )
            return await enqueueMutation(type: .scrobble, payload: payload, sourceCompositeKey: sourceKey)
                ? .queued
                : .completed
        }

        do {
            try await syncCoordinator.scrobbleTrackThrowing(track)
            return .completed
        } catch where isConnectionFailure(error) {
            let payload = ScrobbleMutationPayload(
                trackRatingKey: track.id, sourceCompositeKey: sourceKey
            )
            return await enqueueMutation(type: .scrobble, payload: payload, sourceCompositeKey: sourceKey)
                ? .queued
                : .completed
        } catch {
            // Non-retryable error (semantic) — log and drop
            EnsembleLogger.debug("⚠️ MutationCoordinator: Scrobble failed with non-retryable error: \(error)")
            return .completed
        }
    }

    // MARK: - Queue Management

    /// Drain queued mutations now (called on app launch when online, or after reconnect)
    public func drainQueue() async {
        guard networkMonitor.isConnected, !Task.isCancelled else { return }
        guard !isDraining else {
            needsAnotherDrain = true
            return
        }
        isDraining = true
        defer { isDraining = false }

        repeat {
            needsAnotherDrain = false
            await drainPendingMutations()
        } while needsAnotherDrain && networkMonitor.isConnected && !Task.isCancelled
    }

    private func drainPendingMutations() async {
        do {
            let mutations = try await repository.fetchPendingMutationRecords()
            guard !mutations.isEmpty else { return }

            EnsembleLogger.debug("📬 MutationCoordinator: Draining \(mutations.count) mutations")

            var deferredOwners = Set<String>()
            var consecutiveRejections = 0
            for mutation in mutations {
                guard !Task.isCancelled, networkMonitor.isConnected, consecutiveRejections < 5 else { break }
                let owner = mutation.sourceCompositeKey.flatMap { MediaSourceIdentity.parse($0)?.serverSourceKey }
                    ?? mutation.sourceCompositeKey ?? mutation.id
                guard !deferredOwners.contains(owner) else { continue }
                guard let sourceKeys = persistenceSourceKeys(for: mutation) else {
                    try await repository.markFailed(id: mutation.id)
                    continue
                }
                guard let result = await replayMutationIfCurrent(mutation, sourceKeys: sourceKeys) else { continue }
                switch result {
                case .acknowledged:
                    consecutiveRejections = 0
                    try await repository.deleteMutation(id: mutation.id)
                case .deferred:
                    deferredOwners.insert(owner)
                case .rejected:
                    consecutiveRejections += 1
                    try await repository.incrementRetryCount(id: mutation.id)
                    if mutation.retryCount + 1 >= Self.maxRetries {
                        try await repository.markFailed(id: mutation.id)
                    }
                }
            }
            if !deferredOwners.isEmpty {
                scheduleRecovery()
            } else {
                recoveryDelay = 30
            }

            await refreshCount()
        } catch {
            EnsembleLogger.debug("❌ MutationCoordinator: Error draining queue: \(error)")
        }
    }

    /// One bounded-cadence retry covers server recovery without a device path change.
    private func scheduleRecovery() {
        guard recoveryTask == nil, networkMonitor.isConnected else { return }
        let delay = recoveryDelay
        recoveryDelay = min(300, recoveryDelay * 2)
        recoveryTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }
            catch { return }
            guard let self else { return }
            self.recoveryTask = nil
            await self.drainQueue()
        }
    }

    /// Refresh the published pending count from the repository
    public func refreshCount() async {
        pendingCount = (try? await repository.countPendingMutations()) ?? 0
    }

    // MARK: - Server Failure Detection

    /// Returns true if the error is a connection/transport failure (server unreachable,
    /// timeout, connection reset) rather than a semantic API error (bad request, auth, etc.).
    /// Connection failures are safe to queue for retry; semantic errors should propagate.
    private func isConnectionFailure(_ error: Error) -> Bool {
        PlexErrorClassification.classify(error).isRetryable
    }

    private func supportsQueuedPlaylistMutations(_ playlist: Playlist) -> Bool {
        playlist.sourceType?.capabilities.supportsQueuedPlaylistMutations == true
    }

    // MARK: - Private Enqueue Helpers

    /// Runs a local playlist edit (queueing its mutation and caching its effect) in the writer's serial chain,
    /// so a playlist pass that read the queued mutations at its start sees them unchanged to its end.
    /// With `editing`, the playlist is also marked edited locally in the same operation (see `LibraryWriter.performPlaylistEdit`).
    private func playlistEdit<Value: Sendable>(
        editing target: (id: String, scope: String)? = nil,
        _ edit: @escaping () async -> Value
    ) async throws -> Value {
        try await syncCoordinator.performPlaylistEdit(editing: target, edit)
    }

    /// Generic enqueue method for any Codable payload
    @discardableResult
    private func enqueueMutation<T: Codable>(
        type: CDPendingMutation.MutationType,
        payload: T,
        sourceCompositeKey: String,
        relatedSourceCompositeKeys: Set<String> = []
    ) async -> Bool {
        let id = UUID().uuidString
        guard let data = try? JSONEncoder().encode(payload) else { return false }
        let sourceKeys = relatedSourceCompositeKeys.union([sourceCompositeKey])
        guard let persistenceWork = syncCoordinator.beginCurrentSourcePersistenceWork(sourceKeys: sourceKeys) else {
            EnsembleLogger.debug("MutationCoordinator: Skipped enqueue for unavailable source \(sourceCompositeKey)")
            return false
        }
        defer { syncCoordinator.finishSourcePersistenceWork(persistenceWork) }
        do {
            try await repository.enqueueMutation(
                id: id,
                type: type,
                payload: data,
                sourceCompositeKey: sourceCompositeKey
            )
            await refreshCount()
            EnsembleLogger.debug("📬 MutationCoordinator: Enqueued \(type.rawValue)")
            return true
        } catch {
            EnsembleLogger.debug("❌ MutationCoordinator: Failed to enqueue \(type.rawValue): \(error)")
            return false
        }
    }

    /// Finds ratings already waiting to sync for one item.
    /// - Parameter kind: The collection kind, or `nil` for a song.
    private func queuedRatings(
        for ratingKey: String,
        sourceCompositeKey: String,
        kind: CollectionRatingKind?
    ) async -> [String] {
        let pending = (try? await repository.fetchPendingMutationRecords()) ?? []
        return pending.filter { mutation in
            guard mutation.sourceCompositeKey == sourceCompositeKey else { return false }
            switch mutation.mutationType {
            case .trackRating where kind == nil:
                let payload = try? JSONDecoder().decode(TrackRatingMutationPayload.self, from: mutation.payload)
                return payload?.trackRatingKey == ratingKey
            case .collectionRating:
                let payload = try? JSONDecoder().decode(CollectionRatingMutationPayload.self, from: mutation.payload)
                return payload?.ratingKey == ratingKey && payload?.kind == kind
            default:
                return false
            }
        }.map(\.id)
    }

    /// Removes older queued ratings once a newer one is saved, so replay can't undo it.
    private func discardQueuedRatings(_ ids: [String]) async {
        guard !ids.isEmpty else { return }
        for id in ids {
            do {
                try await repository.deleteMutation(id: id)
            } catch {
                EnsembleLogger.error("MutationCoordinator: Failed to discard a replaced rating: \(error)")
            }
        }
        await refreshCount()
    }

    /// Remove queued mutations targeting a playlist being deleted.
    private func purgePlaylistMutations(playlistRatingKey: String, playlistSourceCompositeKey: String) async {
        let playlistTypes: Set<CDPendingMutation.MutationType> = [
            .playlistAdd,
            .playlistRemove,
            .playlistRename,
            .collectionRating,
        ]
        do {
            let pending = try await repository.fetchPendingMutationRecords()
            for mutation in pending {
                guard playlistTypes.contains(mutation.mutationType) else { continue }
                // Check if this mutation targets the playlist being deleted
                if matchesPlaylist(
                    mutation: mutation,
                    playlistRatingKey: playlistRatingKey,
                    playlistSourceCompositeKey: playlistSourceCompositeKey
                ) {
                    try? await repository.deleteMutation(id: mutation.id)
                    EnsembleLogger.debug("🗑️ MutationCoordinator: Purged \(mutation.mutationType.rawValue) for deleted playlist \(playlistRatingKey)")
                }
            }
        } catch {
            EnsembleLogger.debug("❌ MutationCoordinator: Error purging playlist mutations: \(error)")
        }
    }

    /// Check if a queued mutation targets a specific playlist by decoding its payload
    private func matchesPlaylist(
        mutation: PendingMutationRecord,
        playlistRatingKey: String,
        playlistSourceCompositeKey: String
    ) -> Bool {
        switch mutation.mutationType {
        case .playlistAdd, .playlistRemove:
            if let payload = try? JSONDecoder().decode(PlaylistMutationPayload.self, from: mutation.payload) {
                return payload.playlistRatingKey == playlistRatingKey &&
                    payload.playlistSourceCompositeKey == playlistSourceCompositeKey
            }
        case .playlistRename:
            if let payload = try? JSONDecoder().decode(PlaylistRenameMutationPayload.self, from: mutation.payload) {
                return payload.playlistRatingKey == playlistRatingKey &&
                    payload.playlistSourceCompositeKey == playlistSourceCompositeKey
            }
        case .collectionRating:
            if let payload = try? JSONDecoder().decode(CollectionRatingMutationPayload.self, from: mutation.payload) {
                return payload.kind == .playlist &&
                    payload.ratingKey == playlistRatingKey &&
                    payload.sourceCompositeKey == playlistSourceCompositeKey
            }
        case .trackRating, .playlistDelete, .scrobble:
            break
        }
        return false
    }

    private func persistenceSourceKeys(for mutation: PendingMutationRecord) -> Set<String>? {
        guard let ownerKey = mutation.sourceCompositeKey else { return nil }
        switch mutation.mutationType {
        case .trackRating:
            guard let payload = try? JSONDecoder().decode(TrackRatingMutationPayload.self, from: mutation.payload),
                  payload.sourceCompositeKey == ownerKey,
                  MusicSourceIdentifier(compositeKey: ownerKey) != nil else {
                return nil
            }
            return [ownerKey]
        case .collectionRating:
            guard let payload = try? JSONDecoder().decode(CollectionRatingMutationPayload.self, from: mutation.payload),
                  payload.sourceCompositeKey == ownerKey,
                  MediaSourceIdentity.parse(ownerKey) != nil else {
                return nil
            }
            return [ownerKey]
        case .scrobble:
            guard let payload = try? JSONDecoder().decode(ScrobbleMutationPayload.self, from: mutation.payload),
                  payload.sourceCompositeKey == ownerKey,
                  MusicSourceIdentifier(compositeKey: ownerKey) != nil else {
                return nil
            }
            return [ownerKey]
        case .playlistAdd, .playlistRemove:
            guard let payload = try? JSONDecoder().decode(PlaylistMutationPayload.self, from: mutation.payload),
                  payload.playlistSourceCompositeKey == ownerKey,
                  isValidPlaylistSourceKey(ownerKey),
                  payload.trackReferences.allSatisfy({
                      MusicSourceIdentifier(compositeKey: $0.trackSourceCompositeKey) != nil
                  }) else {
                return nil
            }
            return Set(payload.trackReferences.map(\.trackSourceCompositeKey)).union([ownerKey])
        case .playlistRename:
            guard let payload = try? JSONDecoder().decode(PlaylistRenameMutationPayload.self, from: mutation.payload),
                  payload.playlistSourceCompositeKey == ownerKey,
                  isValidPlaylistSourceKey(ownerKey) else {
                return nil
            }
            return [ownerKey]
        case .playlistDelete:
            guard let payload = try? JSONDecoder().decode(PlaylistDeleteMutationPayload.self, from: mutation.payload),
                  payload.playlistSourceCompositeKey == ownerKey,
                  isValidPlaylistSourceKey(ownerKey) else {
                return nil
            }
            return [ownerKey]
        }
    }

    private func isValidPlaylistSourceKey(_ sourceKey: String) -> Bool {
        guard let identity = MediaSourceIdentity.parse(sourceKey) else { return false }
        return !identity.isServerScoped || identity.sourceType.capabilities.playlistsAreServerScoped
    }

    private func replayMutationIfCurrent(
        _ mutation: PendingMutationRecord,
        sourceKeys: Set<String>
    ) async -> ReplayResult? {
        guard let persistenceWork = syncCoordinator.beginCurrentSourcePersistenceWork(sourceKeys: sourceKeys) else {
            return nil
        }
        defer { syncCoordinator.finishSourcePersistenceWork(persistenceWork) }
        let currentMutations = try? await repository.fetchPendingMutationRecords()
        guard currentMutations?.contains(where: { $0.id == mutation.id }) == true else {
            return nil
        }
        return await replayMutation(mutation)
    }

    // MARK: - Replay

    /// Attempt to replay a single persisted mutation against the server
    private func replayMutation(_ mutation: PendingMutationRecord) async -> ReplayResult {
        switch mutation.mutationType {
        case .trackRating:
            return await replayTrackRating(mutation)
        case .collectionRating:
            return await replayCollectionRating(mutation)
        case .playlistAdd:
            return await replayPlaylistAdd(mutation)
        case .playlistRemove:
            // Unsupported work must never be acknowledged without execution.
            return .rejected
        case .playlistRename:
            return await replayPlaylistRename(mutation)
        case .playlistDelete:
            return await replayPlaylistDelete(mutation)
        case .scrobble:
            return await replayScrobble(mutation)
        }
    }

    private func replayTrackRating(_ mutation: PendingMutationRecord) async -> ReplayResult {
        guard let payload = try? JSONDecoder().decode(TrackRatingMutationPayload.self, from: mutation.payload) else {
            return .rejected
        }

        // rateTrack only uses track.id and track.sourceCompositeKey
        let track = Track(
            id: payload.trackRatingKey,
            key: "/library/metadata/\(payload.trackRatingKey)",
            title: "",
            sourceCompositeKey: payload.sourceCompositeKey
        )
        do {
            try await syncCoordinator.rateTrack(track: track, rating: payload.rating)
            EnsembleLogger.debug("✅ MutationCoordinator: Replayed trackRating for \(payload.trackRatingKey)")
            return .acknowledged
        } catch {
            EnsembleLogger.debug("❌ MutationCoordinator: Failed replaying trackRating: \(error)")
            return .failure(error)
        }
    }

    private func replayCollectionRating(_ mutation: PendingMutationRecord) async -> ReplayResult {
        guard let payload = try? JSONDecoder().decode(
            CollectionRatingMutationPayload.self,
            from: mutation.payload
        ) else {
            return .rejected
        }
        do {
            try await syncCoordinator.rateCollection(
                ratingKey: payload.ratingKey,
                sourceCompositeKey: payload.sourceCompositeKey,
                rating: payload.rating
            )
            return .acknowledged
        } catch {
            EnsembleLogger.debug("MutationCoordinator: Failed replaying collection rating: \(error)")
            return .failure(error)
        }
    }

    private func replayPlaylistAdd(_ mutation: PendingMutationRecord) async -> ReplayResult {
        guard let payload = try? JSONDecoder().decode(PlaylistMutationPayload.self, from: mutation.payload) else {
            return .rejected
        }

        let tracks = payload.trackReferences.map { reference in
            Track(
                id: reference.trackRatingKey,
                key: "/library/metadata/\(reference.trackRatingKey)",
                title: "",
                sourceCompositeKey: reference.trackSourceCompositeKey
            )
        }
        let playlist = Playlist(
            id: payload.playlistRatingKey,
            key: "/playlists/\(payload.playlistRatingKey)",
            title: payload.playlistTitle ?? "",
            summary: nil,
            isSmart: false,
            trackCount: 0,
            duration: 0,
            compositePath: nil,
            dateAdded: nil,
            dateModified: nil,
            lastPlayed: nil,
            sourceCompositeKey: payload.playlistSourceCompositeKey
        )

        do {
            _ = try await syncCoordinator.addTracksToPlaylist(tracks, playlist: playlist)
            EnsembleLogger.debug("✅ MutationCoordinator: Replayed playlistAdd for playlist \(payload.playlistRatingKey)")
            return .acknowledged
        } catch {
            EnsembleLogger.debug("❌ MutationCoordinator: Failed replaying playlistAdd: \(error)")
            return .failure(error)
        }
    }

    private func replayPlaylistRename(_ mutation: PendingMutationRecord) async -> ReplayResult {
        guard let payload = try? JSONDecoder().decode(PlaylistRenameMutationPayload.self, from: mutation.payload) else {
            return .rejected
        }

        // renamePlaylist uses playlist.id, playlist.isSmart, and playlist.sourceCompositeKey
        let playlist = Playlist(
            id: payload.playlistRatingKey,
            key: "/playlists/\(payload.playlistRatingKey)",
            title: "",
            summary: nil,
            isSmart: false,
            trackCount: 0,
            duration: 0,
            compositePath: nil,
            dateAdded: nil,
            dateModified: nil,
            lastPlayed: nil,
            sourceCompositeKey: payload.playlistSourceCompositeKey
        )

        do {
            try await syncCoordinator.renamePlaylist(playlist, to: payload.newTitle)
            EnsembleLogger.debug("✅ MutationCoordinator: Replayed playlistRename for \(payload.playlistRatingKey)")
            return .acknowledged
        } catch {
            EnsembleLogger.debug("❌ MutationCoordinator: Failed replaying playlistRename: \(error)")
            return .failure(error)
        }
    }

    private func replayPlaylistDelete(_ mutation: PendingMutationRecord) async -> ReplayResult {
        guard let payload = try? JSONDecoder().decode(PlaylistDeleteMutationPayload.self, from: mutation.payload) else {
            return .rejected
        }

        // deletePlaylist uses playlist.id, playlist.isSmart, and playlist.sourceCompositeKey
        let playlist = Playlist(
            id: payload.playlistRatingKey,
            key: "/playlists/\(payload.playlistRatingKey)",
            title: "",
            summary: nil,
            isSmart: false,
            trackCount: 0,
            duration: 0,
            compositePath: nil,
            dateAdded: nil,
            dateModified: nil,
            lastPlayed: nil,
            sourceCompositeKey: payload.playlistSourceCompositeKey
        )

        do {
            try await syncCoordinator.deletePlaylist(playlist)
            EnsembleLogger.debug("✅ MutationCoordinator: Replayed playlistDelete for \(payload.playlistRatingKey)")
            return .acknowledged
        } catch {
            EnsembleLogger.debug("❌ MutationCoordinator: Failed replaying playlistDelete: \(error)")
            return .failure(error)
        }
    }

    private func replayScrobble(_ mutation: PendingMutationRecord) async -> ReplayResult {
        guard let payload = try? JSONDecoder().decode(ScrobbleMutationPayload.self, from: mutation.payload) else {
            return .rejected
        }

        let track = Track(
            id: payload.trackRatingKey,
            key: "/library/metadata/\(payload.trackRatingKey)",
            title: "",
            sourceCompositeKey: payload.sourceCompositeKey
        )
        do {
            try await syncCoordinator.scrobbleTrackThrowing(track)
            EnsembleLogger.debug("✅ MutationCoordinator: Replayed scrobble for \(payload.trackRatingKey)")
            return .acknowledged
        } catch {
            EnsembleLogger.debug("❌ MutationCoordinator: Failed replaying scrobble: \(error)")
            return .failure(error)
        }
    }
}
