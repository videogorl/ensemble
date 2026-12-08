import EnsembleDomain
import Foundation

public typealias MusicItemAction = EnsembleDomain.MusicItemAction
public typealias MusicItemActionAvailability = EnsembleDomain.MusicItemActionAvailability
public typealias MusicItemActionCapabilities = EnsembleDomain.MusicItemActionCapabilities

private struct MusicItemActionCapabilitiesPersistencePayload: Codable {
    struct Entry: Codable {
        let action: MusicItemAction
        let availability: MusicItemActionAvailability
    }

    let version: Int
    let entries: [Entry]
}

extension MusicItemActionCapabilities {
    var persistenceData: Data? {
        let payload = MusicItemActionCapabilitiesPersistencePayload(
            version: 1,
            entries: availabilityByAction
                .map { .init(action: $0.key, availability: $0.value) }
                .sorted { $0.action.rawValue < $1.action.rawValue }
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try? encoder.encode(payload)
    }

    init?(persistenceData: Data?) {
        guard let persistenceData,
              let payload = try? JSONDecoder().decode(
                MusicItemActionCapabilitiesPersistencePayload.self,
                from: persistenceData
              ),
              payload.version == 1 else {
            return nil
        }
        self.init(payload.entries.reduce(into: [:]) { result, entry in
            result[entry.action] = entry.availability
        })
    }
}

public extension Track {
    func actionAvailability(
        for action: MusicItemAction,
        isFavorited: Bool? = nil
    ) -> MusicItemActionAvailability {
        if let availability = actionCapabilities?.availability(for: action) {
            return availability
        }
        guard let sourceType else { return unknownSourceAvailability }
        let sourceCapabilities = sourceType.capabilities
        switch action {
        case .addItems:
            return isLibraryAvailable
                ? .available
                : .unavailable(reason: unavailableReason ?? "This track is unavailable.")
        case .download:
            return sourceActionAvailability(
                isSupported: sourceCapabilities.supportsOfflineDownloads,
                unavailableReason: "\(sourceCapabilities.displayName) tracks cannot be downloaded in Ensemble."
            )
        case .favorite:
            let isFavorited = isFavorited ?? isFavorite
            guard sourceCapabilities.supportsFavoriteRemoval || !isFavorited else {
                return .unavailable(
                    reason: "\(sourceCapabilities.displayName) favorites cannot be removed in Ensemble."
                )
            }
            return .available
        case .editMetadata:
            return sourceCapabilities.supportsMetadataEditing
                ? .available
                : .unavailable(
                    reason: "\(sourceCapabilities.displayName) track metadata cannot be edited in Ensemble."
                )
        case .delete:
            return sourceCapabilities.supportsTrackDeletion
                ? .available
                : .unavailable(reason: "\(sourceCapabilities.displayName) tracks cannot be deleted in Ensemble.")
        case .rename, .reorder:
            return .unavailable(reason: "This action is not available for tracks.")
        }
    }

    /// Whether the rating can change from `current` to `choice`. Keeping the
    /// current rating needs no change, so only the source's favorite support matters.
    func ratingAvailability(
        for choice: MediaRating,
        current: MediaRating
    ) -> MusicItemActionAvailability {
        let clearsRating = choice == .unrated && current != .unrated
        let favoriteAvailability = actionAvailability(for: .favorite, isFavorited: clearsRating)
        guard choice == .disliked, favoriteAvailability.isAvailable,
              !sourceCapabilities.supportsDislikes else { return favoriteAvailability }
        return .unavailable(
            reason: "\(sourceCapabilities.displayName) songs cannot be disliked in Ensemble."
        )
    }
}

public extension Album {
    func actionAvailability(for action: MusicItemAction) -> MusicItemActionAvailability {
        if let availability = actionCapabilities?.availability(for: action) {
            return availability
        }
        guard let capabilities = sourceCapabilities else { return unknownSourceAvailability }
        switch action {
        case .addItems:
            return .available
        case .download:
            return sourceActionAvailability(
                isSupported: capabilities.supportsOfflineDownloads,
                unavailableReason: "\(capabilities.displayName) albums cannot be downloaded in Ensemble."
            )
        case .editMetadata:
            return capabilities.supportsMetadataEditing
                ? .available
                : .unavailable(
                    reason: "\(capabilities.displayName) album metadata cannot be edited in Ensemble."
                )
        case .delete:
            return capabilities.supportsTrackDeletion
                ? .available
                : .unavailable(reason: "\(capabilities.displayName) albums cannot be deleted in Ensemble.")
        case .favorite:
            return sourceActionAvailability(
                isSupported: capabilities.supportsCollectionRatings,
                unavailableReason: "\(capabilities.displayName) albums cannot be favorited in Ensemble."
            )
        case .rename, .reorder:
            return .unavailable(reason: "This action is not available for albums.")
        }
    }
}

public extension Artist {
    func actionAvailability(for action: MusicItemAction) -> MusicItemActionAvailability {
        if let availability = actionCapabilities?.availability(for: action) {
            return availability
        }
        guard let capabilities = sourceCapabilities else { return unknownSourceAvailability }
        switch action {
        case .addItems:
            return .available
        case .download:
            return sourceActionAvailability(
                isSupported: capabilities.supportsOfflineDownloads,
                unavailableReason: "\(capabilities.displayName) artists cannot be downloaded in Ensemble."
            )
        case .editMetadata:
            return capabilities.supportsMetadataEditing
                ? .available
                : .unavailable(
                    reason: "\(capabilities.displayName) artist metadata cannot be edited in Ensemble."
                )
        case .delete, .favorite, .rename, .reorder:
            return .unavailable(reason: "This action is not available for artists.")
        }
    }
}

public extension Playlist {
    func actionAvailability(for action: MusicItemAction) -> MusicItemActionAvailability {
        if cloudPlaylistID != nil, action == .download || action == .favorite { return .available }
        guard let sourceCapabilities else { return unknownSourceAvailability }
        switch action {
        case .addItems:
            return playlistMutationAvailability(
                isSupported: resolvedActionCapabilities.canAddItems,
                action: action
            )
        case .rename:
            return playlistMutationAvailability(
                isSupported: resolvedActionCapabilities.canRename,
                action: action
            )
        case .reorder:
            return playlistMutationAvailability(
                isSupported: resolvedActionCapabilities.canReorder,
                action: action
            )
        case .delete:
            return playlistMutationAvailability(
                isSupported: resolvedActionCapabilities.canDelete,
                action: action
            )
        case .download:
            return sourceActionAvailability(
                isSupported: sourceCapabilities.supportsOfflineDownloads,
                unavailableReason: "\(sourceCapabilities.displayName) playlists cannot be downloaded in Ensemble."
            )
        case .favorite:
            return sourceActionAvailability(
                isSupported: sourceCapabilities.supportsCollectionRatings,
                unavailableReason: "\(sourceCapabilities.displayName) playlists cannot be favorited in Ensemble."
            )
        case .editMetadata:
            return .unavailable(reason: "This action is not available for playlists.")
        }
    }

    private func playlistMutationAvailability(
        isSupported: Bool,
        action: MusicItemAction
    ) -> MusicItemActionAvailability {
        guard !isSupported else { return .available }
        let reason = playlistActionUnavailableReason(for: action)
        if isSmart {
            return .readOnly(reason: reason)
        }
        if action == .delete {
            return .unavailable(reason: reason)
        }
        return .readOnly(reason: reason)
    }

    private func playlistActionUnavailableReason(for action: MusicItemAction) -> String {
        if isSmart {
            return "Smart playlists are read-only."
        }
        if action == .delete {
            return "This playlist cannot be deleted in Ensemble."
        }
        if let unavailableReason = resolvedActionCapabilities.unavailableReason,
           !unavailableReason.isEmpty {
            return unavailableReason
        }
        switch action {
        case .addItems:
            return "This playlist does not accept new songs."
        case .rename:
            return "This playlist cannot be renamed in Ensemble."
        case .reorder:
            return "This playlist cannot be reordered in Ensemble."
        case .delete:
            return "This playlist cannot be deleted in Ensemble."
        case .download, .favorite, .editMetadata:
            return "This action is not available for playlists."
        }
    }
}

private extension Album {
    var sourceCapabilities: MusicSourceCapabilities? {
        libraryCapabilities(for: sourceCompositeKey)
    }
}

private extension Artist {
    var sourceCapabilities: MusicSourceCapabilities? {
        libraryCapabilities(for: sourceCompositeKey)
    }
}

private extension Playlist {
    var sourceCapabilities: MusicSourceCapabilities? {
        capabilities(for: sourceCompositeKey)
    }
}

private var unknownSourceAvailability: MusicItemActionAvailability {
    .unavailable(reason: "This item’s music source is unknown.")
}

private func capabilities(for sourceCompositeKey: String?) -> MusicSourceCapabilities? {
    MediaSourceIdentity.parse(sourceCompositeKey)?.sourceType.capabilities
}

private func libraryCapabilities(for sourceCompositeKey: String?) -> MusicSourceCapabilities? {
    guard let sourceCompositeKey else { return nil }
    return MusicSourceIdentifier(compositeKey: sourceCompositeKey)?.type.capabilities
}

private func sourceActionAvailability(
    isSupported: Bool,
    unavailableReason: String
) -> MusicItemActionAvailability {
    guard isSupported else {
        return .unavailable(reason: unavailableReason)
    }
    return .available
}
