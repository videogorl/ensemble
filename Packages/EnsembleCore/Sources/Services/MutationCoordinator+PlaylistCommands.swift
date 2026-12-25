import Foundation

public enum PlaylistMutationToastScope: String, Sendable {
    case playlist
    case sidebarPlaylist = "sidebar-playlist"
}

public struct PlaylistBatchMutationResult {
    public let succeededCount: Int
    public let totalCount: Int
    public let failedSourceKeys: [String]
    public let resultToast: ToastPayload

    public init(
        succeededCount: Int,
        totalCount: Int,
        failedSourceKeys: [String] = [],
        resultToast: ToastPayload
    ) {
        self.succeededCount = succeededCount
        self.totalCount = totalCount
        self.failedSourceKeys = failedSourceKeys
        self.resultToast = resultToast
    }
}

extension MutationCoordinator {
    private enum PlaylistIcon {
        static let delete = "trash"
        static let edit = "pencil"
        static let editSuccess = "pencil.circle.fill"
        static let failure = "xmark.octagon.fill"
        static let playlistCreate = "plus.circle.fill"
        static let queued = "clock.arrow.circlepath"
        static let removeTrack = "text.badge.minus"
        static let success = "checkmark.circle.fill"
        static let warning = "exclamationmark.triangle.fill"
    }

    public func addTracks(
        _ tracks: [Track],
        to playlist: Playlist,
        openPlaylist: (() -> Void)? = nil
    ) async throws -> (mutationResult: PlaylistMutationResult, outcome: MutationOutcome, toast: ToastPayload) {
        let (resultOrNil, outcome) = try await addTracksToPlaylist(tracks, playlist: playlist)

        if outcome == .queued {
            return (
                mutationResult: PlaylistMutationResult(addedCount: 0, skippedCount: 0),
                outcome: outcome,
                toast: queuedAddToast(playlist: playlist)
            )
        }

        let result = resultOrNil ?? PlaylistMutationResult(addedCount: 0, skippedCount: 0)
        return (
            mutationResult: result,
            outcome: outcome,
            toast: addToast(playlist: playlist, result: result, openPlaylist: openPlaylist)
        )
    }

    /// Shows the pending, then success or error, toasts for removing one song from a playlist. `removal` returns
    /// nil on success, or the message to show. Playlist detail and the queue menus share this feedback.
    @discardableResult
    /// `undo`, when given, is the result toast's Undo after a removal.
    public func showingPlaylistRemovalFeedback(
        trackTitle: String,
        dedupeSuffix: String,
        undo: (() -> Void)? = nil,
        _ removal: () async -> String?
    ) async -> Bool {
        let pendingToast = ToastPayload(
            style: .info,
            iconSystemName: PlaylistIcon.removeTrack,
            title: "Removing from Playlist…",
            message: trackTitle,
            isPersistent: true,
            dedupeKey: "playlist-track-remove-pending-\(dedupeSuffix)",
            showsActivityIndicator: true
        )
        toastCenter.show(pendingToast)
        let failureMessage = await removal()
        toastCenter.dismiss(id: pendingToast.id)
        let didRemove = failureMessage == nil
        toastCenter.show(ToastPayload(
            style: didRemove ? .success : .error,
            iconSystemName: didRemove ? PlaylistIcon.removeTrack : PlaylistIcon.warning,
            title: didRemove ? "Removed from Playlist" : "Couldn’t Remove Song",
            message: failureMessage,
            action: didRemove ? undo.map { ToastAction(title: "Undo", handler: $0) } : nil,
            dedupeKey: "playlist-track-remove-result-\(dedupeSuffix)"
        ))
        return didRemove
    }

    public func addTracksOptimistically(
        _ tracks: [Track],
        to playlist: Playlist,
        openPlaylist: (() -> Void)? = nil
    ) async throws -> (outcome: MutationOutcome, toast: ToastPayload) {
        guard !tracks.isEmpty else {
            throw PlaylistMutationError.emptySelection
        }

        let (outcome, count) = try await enqueuePlaylistAddWithCount(tracks, playlist: playlist)
        return (
            outcome: outcome,
            toast: optimisticAddToast(
                playlist: playlist,
                addedCount: count,
                outcome: outcome,
                openPlaylist: openPlaylist
            )
        )
    }

    public func createPlaylistWithFeedback(
        title: String,
        tracks: [Track],
        serverSourceKey: String
    ) async throws -> (mutationResult: PlaylistMutationResult, toast: ToastPayload) {
        let result = try await createPlaylist(
            title: title,
            tracks: tracks,
            serverSourceKey: serverSourceKey
        )

        return (
            mutationResult: result,
            toast: createToast(title: title, serverSourceKey: serverSourceKey, result: result)
        )
    }

    public func createPlaylists(
        title: String,
        tracks: [Track],
        serverSourceKeys: [String],
        createPlaylist: ((String) async throws -> Void)? = nil,
        retryHandler: (([String]) -> Void)? = nil
    ) async -> PlaylistBatchMutationResult {
        var succeededCount = 0
        var failedSourceKeys: [String] = []
        for sourceKey in serverSourceKeys {
            do {
                if let createPlaylist {
                    try await createPlaylist(sourceKey)
                } else {
                    _ = try await self.createPlaylist(
                        title: title,
                        tracks: tracks,
                        serverSourceKey: sourceKey
                    )
                }
                succeededCount += 1
            } catch {
                failedSourceKeys.append(sourceKey)
                EnsembleLogger.debug("Playlist creation failed for \(sourceKey): \(error.localizedDescription)")
            }
        }

        let totalCount = serverSourceKeys.count
        let completedAll = succeededCount == totalCount
        return PlaylistBatchMutationResult(
            succeededCount: succeededCount,
            totalCount: totalCount,
            failedSourceKeys: failedSourceKeys,
            resultToast: ToastPayload(
                style: completedAll ? .success : (succeededCount > 0 ? .warning : .error),
                iconSystemName: completedAll ? PlaylistIcon.playlistCreate : PlaylistIcon.failure,
                title: completedAll ? "Created \(title)" : "Created on \(succeededCount)/\(totalCount) sources",
                message: completedAll ? nil : "Some sources could not create this playlist.",
                action: failedSourceKeys.isEmpty || retryHandler == nil ? nil : ToastAction(title: "Retry") {
                    retryHandler?(failedSourceKeys)
                },
                isPersistent: !completedAll,
                dedupeKey: "playlist-create-all-\(serverSourceKeys.sorted().joined(separator: ","))-\(title.lowercased())"
            )
        )
    }

    public func beginRename(
        playlist: Playlist,
        to proposedTitle: String,
        scope: PlaylistMutationToastScope = .playlist
    ) -> (trimmedTitle: String, pendingToast: ToastPayload)? {
        let trimmedTitle = proposedTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty, playlist.supportsPlaylistEditing else { return nil }

        return (
            trimmedTitle: trimmedTitle,
            pendingToast: ToastPayload(
                style: .info,
                iconSystemName: PlaylistIcon.edit,
                title: "Renaming \(playlist.title)...",
                isPersistent: true,
                dedupeKey: dedupeKey(scope: scope, action: "rename", state: "pending", playlistID: playlist.sourceScopedID),
                showsActivityIndicator: true
            )
        )
    }

    public func finishRename(
        playlist: Playlist,
        trimmedTitle: String,
        scope: PlaylistMutationToastScope = .playlist
    ) async throws -> (outcome: MutationOutcome, successToast: ToastPayload) {
        let outcome = try await renamePlaylist(playlist, to: trimmedTitle)

        return (
            outcome: outcome,
            successToast: ToastPayload(
                style: outcome == .queued ? .info : .success,
                iconSystemName: outcome == .queued ? PlaylistIcon.queued : PlaylistIcon.editSuccess,
                title: outcome == .queued ? "Rename queued — will sync when online" : "Renamed playlist",
                dedupeKey: dedupeKey(scope: scope, action: "rename", state: "success", playlistID: playlist.sourceScopedID)
            )
        )
    }

    public func renameFailureToast(
        playlist: Playlist,
        error: Error,
        scope: PlaylistMutationToastScope = .playlist
    ) -> ToastPayload {
        ToastPayload(
            style: .error,
            iconSystemName: PlaylistIcon.failure,
            title: "Could not rename playlist",
            message: error.localizedDescription,
            dedupeKey: dedupeKey(scope: scope, action: "rename", state: "error", playlistID: playlist.sourceScopedID)
        )
    }

    public func beginDelete(
        playlist: Playlist,
        scope: PlaylistMutationToastScope = .playlist
    ) -> ToastPayload? {
        guard playlist.supportsPlaylistDeletion else { return nil }

        return ToastPayload(
            style: .info,
            iconSystemName: PlaylistIcon.delete,
            title: "Deleting \(playlist.title)...",
            isPersistent: true,
            dedupeKey: dedupeKey(scope: scope, action: "delete", state: "pending", playlistID: playlist.sourceScopedID),
            showsActivityIndicator: true
        )
    }

    public func finishDelete(
        playlist: Playlist,
        scope: PlaylistMutationToastScope = .playlist
    ) async throws -> (outcome: MutationOutcome, successToast: ToastPayload) {
        let outcome = try await deletePlaylist(playlist)

        return (
            outcome: outcome,
            successToast: ToastPayload(
                style: outcome == .queued ? .info : .success,
                iconSystemName: outcome == .queued ? PlaylistIcon.queued : PlaylistIcon.success,
                title: outcome == .queued ? "Delete queued — will sync when online" : "Deleted \(playlist.title)",
                dedupeKey: dedupeKey(scope: scope, action: "delete", state: "success", playlistID: playlist.sourceScopedID)
            )
        )
    }

    public func deleteFailureToast(
        playlist: Playlist,
        error: Error,
        scope: PlaylistMutationToastScope = .playlist
    ) -> ToastPayload {
        ToastPayload(
            style: .error,
            iconSystemName: PlaylistIcon.failure,
            title: "Could not delete \(playlist.title)",
            message: error.localizedDescription,
            dedupeKey: dedupeKey(scope: scope, action: "delete", state: "error", playlistID: playlist.sourceScopedID)
        )
    }

    private func dedupeKey(
        scope: PlaylistMutationToastScope,
        action: String,
        state: String,
        playlistID: String
    ) -> String {
        "\(scope.rawValue)-\(action)-\(state)-\(playlistID)"
    }

    private func queuedAddToast(playlist: Playlist) -> ToastPayload {
        ToastPayload(
            style: .info,
            iconSystemName: PlaylistIcon.queued,
            title: "Queued for \(playlist.title)",
            message: "Will be added when back online.",
            dedupeKey: "playlist-add-queued-\(playlist.sourceScopedID)"
        )
    }

    private func addToast(
        playlist: Playlist,
        result: PlaylistMutationResult,
        openPlaylist: (() -> Void)?
    ) -> ToastPayload {
        if result.skippedCount > 0 {
            return ToastPayload(
                style: .warning,
                iconSystemName: PlaylistIcon.warning,
                title: "Added to \(playlist.title)",
                message: "\(PlaylistActionService.songCount(result.addedCount)) added. \(result.skippedCount) can’t be added here.",
                action: openPlaylist.map { ToastAction(title: "View", handler: $0) },
                dedupeKey: "playlist-add-\(playlist.sourceScopedID)"
            )
        }

        return ToastPayload(
            style: .success,
            iconSystemName: PlaylistIcon.success,
            title: "Added to \(playlist.title)",
            message: "\(PlaylistActionService.songCount(result.addedCount)) added.",
            action: openPlaylist.map { ToastAction(title: "View", handler: $0) },
            dedupeKey: "playlist-add-\(playlist.sourceScopedID)"
        )
    }

    private func optimisticAddToast(
        playlist: Playlist,
        addedCount: Int,
        outcome: MutationOutcome,
        openPlaylist: (() -> Void)?
    ) -> ToastPayload {
        if outcome == .queued {
            return queuedAddToast(playlist: playlist)
        }

        return ToastPayload(
            style: .success,
            iconSystemName: PlaylistIcon.success,
            title: "Added to \(playlist.title)",
            message: "\(PlaylistActionService.songCount(addedCount)) added.",
            action: openPlaylist.map { ToastAction(title: "View", handler: $0) },
            dedupeKey: "playlist-add-optimistic-\(playlist.sourceScopedID)"
        )
    }

    private func createToast(
        title: String,
        serverSourceKey: String,
        result: PlaylistMutationResult
    ) -> ToastPayload {
        if result.skippedCount > 0 {
            return ToastPayload(
                style: .warning,
                iconSystemName: PlaylistIcon.playlistCreate,
                title: "Created \(title)",
                message: "\(PlaylistActionService.songCount(result.addedCount)) added. \(result.skippedCount) can’t be added here.",
                dedupeKey: "playlist-create-\(serverSourceKey)-\(title.lowercased())"
            )
        }

        return ToastPayload(
            style: .success,
            iconSystemName: PlaylistIcon.playlistCreate,
            title: "Created \(title)",
            message: "\(PlaylistActionService.songCount(result.addedCount)) added.",
            dedupeKey: "playlist-create-\(serverSourceKey)-\(title.lowercased())"
        )
    }
}
