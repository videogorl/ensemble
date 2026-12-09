import EnsembleCloud
import Foundation

/// Shared Playlist edits. They reuse this coordinator's toasts and removal feedback but not its queue: an edit
/// needs a connection, changes the list only after iCloud confirms, and is never retried automatically. Each
/// command takes the generation the screen captured when it showed the rows or presented the sheet.
extension MutationCoordinator {
    private enum CloudIcon {
        static let success = "checkmark.circle.fill"
        static let failure = "xmark.octagon.fill"
        static let warning = "exclamationmark.triangle.fill"
    }

    static let couldNotConfirmMessage = "Couldn’t confirm the change. Your Shared Playlists will refresh to show what iCloud has."

    /// Creates the playlist and adds `items` to it. The new playlist's ID when it exists.
    public func createCloudPlaylist(
        title: String, items: [CloudPlaylistItem], service: CloudPlaylistService, generation: Int
    ) async -> CloudPlaylistID? {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return nil }
        do {
            switch try await service.create(title: title, generation: generation) {
            case let .saved(id):
                if items.isEmpty {
                    show(.success, CloudIcon.success, "Created \(title)", key: "cloud-create-\(id.scopedZoneName)")
                } else {
                    await addToCloudPlaylist(
                        items: items, id: id, title: title, service: service, generation: generation, created: true
                    )
                }
                return id
            case .rejected:
                show(
                    .error, CloudIcon.failure, "Couldn’t create playlist", "iCloud didn’t accept the playlist.",
                    key: "cloud-create-error")
            case .unknown:
                show(
                    .warning, CloudIcon.warning, "Couldn’t confirm “\(title)”", Self.couldNotConfirmMessage,
                    key: "cloud-create-unconfirmed")
            }
        } catch {
            showCloudFailure("Couldn’t create playlist", error, key: "cloud-create-error")
        }
        return nil
    }

    public func editCloudPlaylistDetails(
        id: CloudPlaylistID, title: String, _ details: PlaylistDetailsEdit, service: CloudPlaylistService,
        generation: Int
    ) async -> Bool {
        do {
            try await service.editDetails(id: id, details, generation: generation)
            if let renamed = details.title {
                syncCoordinator.renameLastPlaylistTarget(id: id.playlistRowID, sourceCompositeKey: nil, title: renamed)
            }
            show(
                .success, CloudIcon.success, "Saved \(details.title ?? title)",
                key: "cloud-details-\(id.scopedZoneName)"
            )
            return true
        } catch {
            let zone = id.scopedZoneName
            if let renamed = details.title {
                let saved = await settledOutcome(
                    error, service, generation: generation,
                    landed: { service.playlists.first { $0.id == id }?.title == renamed }
                )
                if saved == true {
                    syncCoordinator.renameLastPlaylistTarget(
                        id: id.playlistRowID, sourceCompositeKey: nil, title: renamed
                    )
                    show(.success, CloudIcon.success, "Saved \(renamed)", key: "cloud-details-\(zone)")
                    return true
                }
                if saved == false {
                    show(
                        .error, CloudIcon.failure, "Couldn’t save \(title)", "Try again.",
                        key: "cloud-details-error-\(zone)"
                    )
                    return false
                }
            }
            showCloudFailure("Couldn’t save playlist details", error, playlist: id, key: "cloud-details-error-\(zone)")
            return false
        }
    }

    public func saveCloudPlaylistEdits(
        id: CloudPlaylistID, title: String, removing removed: [String], order: [String],
        service: CloudPlaylistService, generation: Int
    ) async -> Bool {
        let zone = id.scopedZoneName
        do {
            if !removed.isEmpty {
                let result = try await service.remove(removed, from: id, generation: generation)
                if result.failed + result.unknown > 0 {
                    let message = result.unknown > 0 ? Self.couldNotConfirmMessage : "iCloud didn’t remove every song."
                    show(
                        .warning, CloudIcon.warning, "Couldn’t save \(title)", message, key: "cloud-edit-error-\(zone)"
                    )
                    return false
                }
            }
            try await service.reorder(order, in: id, generation: generation)
            show(.success, CloudIcon.success, "Saved \(title)", key: "cloud-edit-\(zone)")
            return true
        } catch {
            showCloudFailure("Couldn’t save \(title)", error, playlist: id, key: "cloud-edit-error-\(zone)")
            return false
        }
    }

    /// Owner only. Call only after the user confirmed.
    public func deleteCloudPlaylist(
        id: CloudPlaylistID, title: String, service: CloudPlaylistService, generation: Int
    ) async -> Bool {
        let zone = id.scopedZoneName
        do {
            try await service.delete(id: id, generation: generation)
            show(.success, CloudIcon.success, "Deleted \(title)", key: "cloud-delete-\(zone)")
            return true
        } catch {
            let deleted = await settledOutcome(
                error, service, generation: generation, landed: { !service.playlists.contains { $0.id == id } }
            )
            if deleted == true {
                show(.success, CloudIcon.success, "Deleted \(title)", key: "cloud-delete-\(zone)")
                return true
            }
            if deleted == false {
                show(
                    .error, CloudIcon.failure, "Couldn’t delete \(title)", "It is still in iCloud. Try again.",
                    key: "cloud-delete-error-\(zone)")
                return false
            }
            showCloudFailure("Couldn’t delete \(title)", error, playlist: id, key: "cloud-delete-error-\(zone)")
            return false
        }
    }

    /// Participant only. Call only after the user confirmed.
    public func leaveCloudPlaylist(
        id: CloudPlaylistID, title: String, service: CloudPlaylistService, generation: Int
    ) async -> Bool {
        let zone = id.scopedZoneName
        do {
            try await service.leave(id, generation: generation)
            show(.success, CloudIcon.success, "Left \(title)", key: "cloud-leave-\(zone)")
            return true
        } catch {
            let left = await settledOutcome(
                error, service, generation: generation, landed: { !service.playlists.contains { $0.id == id } }
            )
            if left == true {
                show(.success, CloudIcon.success, "Left \(title)", key: "cloud-leave-\(zone)")
                return true
            }
            if left == false {
                show(
                    .error, CloudIcon.failure, "Couldn’t leave \(title)", "You are still in it. Try again.",
                    key: "cloud-leave-error-\(zone)")
                return false
            }
            showCloudFailure("Couldn’t leave \(title)", error, playlist: id, key: "cloud-leave-error-\(zone)")
            return false
        }
    }

    private func settledOutcome(
        _ error: Error, _ service: CloudPlaylistService, generation: Int, landed: () -> Bool
    ) async -> Bool? {
        guard (error as? CloudPlaylistServiceError) == .couldNotConfirm else { return nil }
        await service.refresh(.unconfirmedEdit)
        guard service.lastRefreshReadCloud, service.generation == generation, service.isCurrent(generation: generation)
        else { return nil }
        return landed()
    }

    /// Adds any song, from any source. False when no add could be confirmed.
    @discardableResult
    public func addToCloudPlaylist(
        _ tracks: [Track], id: CloudPlaylistID, title: String, service: CloudPlaylistService, generation: Int, created: Bool = false
    ) async -> Bool {
        await addToCloudPlaylist(
            items: tracks.map { CloudPlaylistItem(track: $0) }, id: id, title: title, service: service,
            generation: generation, created: created
        )
    }

    /// Adds `items` as they are, so another Shared Playlist's songs keep the hints this device can't play.
    @discardableResult
    public func addToCloudPlaylist(
        items songs: [CloudPlaylistItem], id: CloudPlaylistID, title: String, service: CloudPlaylistService,
        generation: Int, created: Bool = false
    ) async -> Bool {
        let zone = id.scopedZoneName
        let existing = await service.playlist(id: id)
            .flatMap { $0.generation == generation ? $0.snapshot.items.map(\.value) : nil } ?? []
        let items = CloudPlaylistItem.itemsToAdd(songs, existing: existing)
        guard !items.isEmpty else {
            show(.warning, CloudIcon.warning, "Already in \(title)", "These songs are already in this playlist.", key: "cloud-add-\(zone)")
            return true
        }
        do {
            let result = try await service.add(items, to: id, generation: generation)
            if Self.isUnconfirmedAdd(result) {
                show(
                    .warning, CloudIcon.warning, "Couldn’t confirm add to \(title)",
                     Self.couldNotConfirmMessage, key: "cloud-add-unconfirmed-\(zone)")
                return false
            }
            let added = result.saved.count
            guard added > 0 else {
                let message = result.accessDenied ? CloudPlaylistService.viewOnlyMessage : "iCloud didn’t save any songs."
                show(.error, CloudIcon.failure, "Couldn’t add to \(title)", message, key: "cloud-add-error-\(zone)")
                return false
            }
            syncCoordinator.rememberLastPlaylistTarget(Playlist(id: id.playlistRowID, key: Playlist.cloudPlaylistKey, title: title))
            let notAdded = items.count - added
            let heading = created ? "Created \(title)" : "Added to \(title)"
            let count = "\(PlaylistActionService.songCount(added)) added."
            if notAdded == 0 {
                show(.success, CloudIcon.success, heading, count, key: "cloud-add-\(zone)")
            } else {
                let reason = result.unknown > 0 ? " The rest couldn’t be confirmed." : ""
                show(.warning, CloudIcon.warning, heading, "\(count) \(notAdded) couldn’t be added.\(reason)", key: "cloud-add-\(zone)")
            }
            return true
        } catch {
            showCloudFailure("Couldn’t add to \(title)", error, playlist: id, key: "cloud-add-error-\(zone)")
            return false
        }
    }

    static func isUnconfirmedAdd(_ result: CloudPlaylistAddResult) -> Bool {
        result.saved.isEmpty && result.unknown > 0
    }

    /// Removes the one song `recordName` names, the ID its row carried when the menu was built. The result toast's
    /// Undo puts the same saved song back, dated as before, so it returns to its place.
    @discardableResult
    public func removeFromCloudPlaylist(
        recordName: String, trackTitle: String, id: CloudPlaylistID, service: CloudPlaylistService, generation: Int
    ) async -> Bool {
        let removed = await service.playlist(id: id).flatMap { read in
            read.generation == generation ? read.snapshot.items.first { $0.recordName == recordName }?.value : nil
        }
        let undo = removed.map { item in
            { [weak self] in
                Task { await self?.undoCloudRemoval(item, trackTitle: trackTitle, id: id, service: service, generation: generation) }
                return
            }
        }
        return await showingPlaylistRemovalFeedback(trackTitle: trackTitle, dedupeSuffix: "cloud-\(recordName)", undo: undo) {
            guard service.editTarget(id: id)?.generation == generation else {
                return service.editBlockedReason(forPlaylist: id)
                    ?? Self.cloudFailureMessage(CloudPlaylistStoreError.accountChanged)
            }
            do {
                let result = try await service.remove([recordName], from: id, generation: generation)
                if result.removed.contains(recordName) { return nil }
                return result.unknown > 0 ? Self.couldNotConfirmMessage : "iCloud didn’t remove it."
            } catch {
                return Self.cloudFailureMessage(error, playlist: id)
            }
        }
    }

    /// Puts a removed song back under the generation it was removed in, so another account's playlist is never edited.
    @discardableResult
    func undoCloudRemoval(
        _ item: CloudPlaylistItem, trackTitle: String, id: CloudPlaylistID, service: CloudPlaylistService, generation: Int
    ) async -> Bool {
        let zone = id.scopedZoneName
        let title = service.playlists.first { $0.id == id }?.title ?? "Shared Playlist"
        // Put back already, or added again meanwhile here or by someone else: a second copy would be a duplicate.
        let existing = await service.playlist(id: id)
            .flatMap { $0.generation == generation ? $0.snapshot.items.map(\.value) : nil } ?? []
        guard !existing.contains(item), !CloudPlaylistItem.itemsToAdd([item], existing: existing).isEmpty else {
            show(.warning, CloudIcon.warning, "Already in \(title)", trackTitle, key: "cloud-add-\(zone)")
            return true
        }
        do {
            let result = try await service.add([item], to: id, generation: generation, keepsAddedAt: true)
            if Self.isUnconfirmedAdd(result) {
                show(
                    .warning, CloudIcon.warning, "Couldn’t confirm add to \(title)", Self.couldNotConfirmMessage,
                     key: "cloud-add-unconfirmed-\(zone)")
                return false
            }
            guard !result.saved.isEmpty else {
                let message = result.accessDenied ? CloudPlaylistService.viewOnlyMessage : "iCloud didn’t save any songs."
                show(.error, CloudIcon.failure, "Couldn’t add to \(title)", message, key: "cloud-add-error-\(zone)")
                return false
            }
            show(.success, CloudIcon.success, "Put back in \(title)", trackTitle, key: "cloud-add-\(zone)")
            return true
        } catch {
            showCloudFailure("Couldn’t add to \(title)", error, playlist: id, key: "cloud-add-error-\(zone)")
            return false
        }
    }

    private func show(
        _ style: ToastStyle, _ icon: String, _ title: String, _ message: String? = nil, key: String
    ) {
        toastCenter.show(ToastPayload(style: style, iconSystemName: icon, title: title, message: message, dedupeKey: key))
    }

    private func showCloudFailure(_ title: String, _ error: Error, playlist: CloudPlaylistID? = nil, key: String) {
        let unconfirmed = (error as? CloudPlaylistServiceError) == .couldNotConfirm
        show(unconfirmed ? .warning : .error, unconfirmed ? CloudIcon.warning : CloudIcon.failure,
             title, Self.cloudFailureMessage(error, playlist: playlist), key: key)
    }

    /// `playlist` is the one the edit named, if any: a missing joined playlist means the owner stopped sharing it.
    static func cloudFailureMessage(_ error: Error, playlist: CloudPlaylistID? = nil) -> String {
        switch error {
        case CloudPlaylistServiceError.couldNotConfirm: couldNotConfirmMessage
        case CloudPlaylistServiceError.syncOff, CloudPlaylistServiceError.cloudUnavailable, CloudPlaylistServiceError.signedOut:
            "Shared Playlists need iCloud Sync and a connection."
        case CloudPlaylistStoreError.viewOnly: CloudPlaylistService.viewOnlyMessage
        case CloudPlaylistStoreError.playlistMissing where playlist?.isOwned == false: "No longer shared with you"
        default: "Try again later."
        }
    }
}
