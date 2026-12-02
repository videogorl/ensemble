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

    /// Creates the playlist and adds `tracks` to it. True when the playlist exists.
    public func createCloudPlaylist(
        title: String, tracks: [Track], service: CloudPlaylistService, generation: Int
    ) async -> Bool {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return false }
        do {
            switch try await service.create(title: title, generation: generation) {
            case let .saved(zone):
                if tracks.isEmpty {
                    show(.success, CloudIcon.success, "Created \(title)", key: "cloud-create-\(zone)")
                } else {
                    await addToCloudPlaylist(
                        tracks, zone: zone, title: title, service: service, generation: generation, created: true
                    )
                }
                return true
            case .rejected:
                show(.error, CloudIcon.failure, "Could not create playlist", "iCloud didn’t accept the playlist.", key: "cloud-create-error")
            case .unknown:
                show(.warning, CloudIcon.warning, "Could not confirm “\(title)”", Self.couldNotConfirmMessage, key: "cloud-create-unconfirmed")
            }
        } catch {
            showCloudFailure("Could not create playlist", error, key: "cloud-create-error")
        }
        return false
    }

    public func renameCloudPlaylist(
        zone: String, to title: String, service: CloudPlaylistService, generation: Int
    ) async -> Bool {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return false }
        do {
            try await service.rename(zone: zone, title: title, generation: generation)
            show(.success, CloudIcon.success, "Renamed playlist", key: "cloud-rename-\(zone)")
            return true
        } catch {
            showCloudFailure("Could not rename playlist", error, key: "cloud-rename-error-\(zone)")
            return false
        }
    }

    /// Call only after the user confirmed.
    public func deleteCloudPlaylist(
        zone: String, title: String, service: CloudPlaylistService, generation: Int
    ) async -> Bool {
        do {
            try await service.delete(zone: zone, generation: generation)
            show(.success, CloudIcon.success, "Deleted \(title)", key: "cloud-delete-\(zone)")
            return true
        } catch {
            showCloudFailure("Could not delete \(title)", error, key: "cloud-delete-error-\(zone)")
            return false
        }
    }

    /// Adds any song, from any source. False when no add could be confirmed.
    @discardableResult
    public func addToCloudPlaylist(
        _ tracks: [Track], zone: String, title: String, service: CloudPlaylistService, generation: Int, created: Bool = false
    ) async -> Bool {
        let existing = await service.playlist(zone: zone)
            .flatMap { $0.generation == generation ? $0.snapshot.items.map(\.value) : nil } ?? []
        let items = CloudPlaylistItem.itemsToAdd(from: tracks, existing: existing)
        guard !items.isEmpty else {
            show(.warning, CloudIcon.warning, "Already in \(title)", "Selected songs are already in this playlist.", key: "cloud-add-\(zone)")
            return true
        }
        do {
            let result = try await service.add(items, to: zone, generation: generation)
            if Self.isUnconfirmedAdd(result) {
                show(.warning, CloudIcon.warning, "Could not confirm add to \(title)",
                     Self.couldNotConfirmMessage, key: "cloud-add-unconfirmed-\(zone)")
                return false
            }
            let added = result.saved.count
            let notAdded = items.count - added
            let heading = created ? "Created \(title)" : "Added to \(title)"
            let count = added == 1 ? "1 song added." : "\(added) songs added."
            if notAdded == 0 {
                show(.success, CloudIcon.success, heading, count, key: "cloud-add-\(zone)")
            } else {
                let reason = result.unknown > 0 ? " The rest couldn’t be confirmed." : ""
                show(.warning, CloudIcon.warning, heading, "\(count) \(notAdded) couldn’t be added.\(reason)", key: "cloud-add-\(zone)")
            }
            return true
        } catch {
            showCloudFailure("Could not add to \(title)", error, key: "cloud-add-error-\(zone)")
            return false
        }
    }

    static func isUnconfirmedAdd(_ result: CloudPlaylistAddResult) -> Bool {
        result.saved.isEmpty && result.unknown > 0
    }

    /// Removes the one song `recordName` names, the ID its row carried when the menu was built.
    @discardableResult
    public func removeFromCloudPlaylist(
        recordName: String, trackTitle: String, zone: String, service: CloudPlaylistService, generation: Int
    ) async -> Bool {
        await showingPlaylistRemovalFeedback(trackTitle: trackTitle, dedupeSuffix: "cloud-\(recordName)") {
            do {
                let result = try await service.remove([recordName], from: zone, generation: generation)
                if result.removed.contains(recordName) { return nil }
                return result.unknown > 0 ? Self.couldNotConfirmMessage : "iCloud didn’t remove it."
            } catch {
                return Self.cloudFailureMessage(error)
            }
        }
    }

    private func show(
        _ style: ToastStyle, _ icon: String, _ title: String, _ message: String? = nil, key: String
    ) {
        toastCenter.show(ToastPayload(style: style, iconSystemName: icon, title: title, message: message, dedupeKey: key))
    }

    private func showCloudFailure(_ title: String, _ error: Error, key: String) {
        let unconfirmed = (error as? CloudPlaylistServiceError) == .couldNotConfirm
        show(unconfirmed ? .warning : .error, unconfirmed ? CloudIcon.warning : CloudIcon.failure,
             title, Self.cloudFailureMessage(error), key: key)
    }

    private static func cloudFailureMessage(_ error: Error) -> String {
        switch error as? CloudPlaylistServiceError {
        case .couldNotConfirm: couldNotConfirmMessage
        case .syncUnavailable: "Shared Playlists need iCloud Sync and a connection."
        case nil: "Try again later."
        }
    }
}
