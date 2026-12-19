import CoreData
import EnsemblePersistence
import Foundation

/// An album or playlist rating and when it was set.
struct CollectionRating: Equatable {
    let rating: Int
    let ratedAt: Date?
}

/// A rating chosen here and the ones it replaced, which a screen may still hold.
/// Matching those exactly avoids comparing this device's clock with the server's.
struct ChosenCollectionRating {
    private(set) var current: CollectionRating
    private var replaced: [CollectionRating] = []

    init(_ current: CollectionRating) {
        self.current = current
    }

    mutating func show(_ rating: CollectionRating) {
        guard rating != current else { return }
        replaced.removeAll { $0 == rating }
        replaced.append(current)
        current = rating
    }

    func shown(insteadOf stored: CollectionRating) -> CollectionRating {
        replaced.contains(stored) ? current : stored
    }
}

extension MutationCoordinator {
    /// The rating to show. A choice made here covers only the ratings it replaced.
    public func rating(for album: Album) -> MediaRating {
        MediaRating(rating: shownRating(
            for: ratingChangeKey(.album, id: album.sourceScopedID),
            stored: CollectionRating(rating: album.rating, ratedAt: album.lastRatedAt)
        ).rating)
    }

    /// The rating to show. A choice made here covers only the ratings it replaced.
    public func rating(for playlist: Playlist) -> MediaRating {
        if let id = playlist.cloudPlaylistID { return cloudPlaylistService?.rating(id) ?? .unrated }
        return MediaRating(
            rating: shownRating(
                for: ratingChangeKey(.playlist, id: playlist.sourceScopedID),
                stored: CollectionRating(rating: playlist.rating ?? 0, ratedAt: playlist.lastRatedAt)
            ).rating)
    }

    @discardableResult
    public func setRating(_ rating: MediaRating, for album: Album) async throws -> MutationOutcome {
        try await changeRating(
            to: rating,
            kind: .album,
            ratingKey: album.id,
            sourceCompositeKey: album.sourceCompositeKey,
            itemID: album.sourceScopedID,
            title: album.title,
            stored: CollectionRating(rating: album.rating, ratedAt: album.lastRatedAt)
        ) {
            try await self.rateAlbum(album, rating: rating.sourceRating)
        }
    }

    /// A merged playlist's rating, which every copy that can be rated has to share.
    public func rating(for playlists: [Playlist]) -> MediaRating {
        let ratings = Set(playlists.filter(\.canBeRated).map { rating(for: $0) })
        return ratings.count == 1 ? ratings.first ?? .unrated : .unrated
    }

    /// Rates every copy of a merged playlist that can be rated, then shows one result.
    /// A copy that fails goes back to its saved rating, and the others keep the new one.
    @discardableResult
    public func setRating(_ newRating: MediaRating, for playlists: [Playlist]) -> Task<Void, Never> {
        let previous = rating(for: playlists)
        // A copy that already has this rating keeps its exact value, such as 9.
        let changing = playlists.filter { ratingAvailability(for: $0).isAvailable && rating(for: $0) != newRating }
        let saves = changing.map { playlist in
            let target = personalTarget(for: playlist)
            return Task { try await self.setRating(newRating, for: playlist, target: target, showsResult: false) }
        }
        return Task { await showResult(of: saves, changing: changing, from: previous, to: newRating) }
    }

    private func showResult(
        of saves: [Task<MutationOutcome, Error>], changing: [Playlist], from previous: MediaRating,
        to newRating: MediaRating
    ) async {
        var outcomes: [MutationOutcome] = []
        var failure: Error?
        var isSuperseded = false
        for save in saves {
            do {
                outcomes.append(try await save.value)
            } catch is LatestChangeQueue<CollectionRating>.Superseded {
                isSuperseded = true
            } catch {
                failure = failure ?? error
            }
        }
        guard !isSuperseded, let first = changing.first, !changing.contains(where: {
            collectionRatingChanges.hasChanges(for: ratingChangeKey(.playlist, id: $0.sourceScopedID))
        }) else { return }

        let itemID = changing.map(\.sourceScopedID).joined(separator: "|")
        if let failure {
            toastCenter.show(ratingFailureToast(itemID: itemID, error: failure, isPartial: !outcomes.isEmpty))
        } else {
            toastCenter.show(ratingResultToast(
                itemTitle: first.title,
                itemID: itemID,
                from: previous,
                to: newRating,
                outcome: outcomes.contains(.queued) ? .queued : .completed
            ))
        }
    }

    public func ratingAvailability(for playlist: Playlist) -> MusicItemActionAvailability {
        if playlist.cloudPlaylistID != nil, let reason = cloudPlaylistService?.editBlockedReason() {
            return .readOnly(reason: reason)
        }
        return playlist.actionAvailability(for: .favorite)
    }

    @discardableResult
    public func setRating(_ rating: MediaRating, for playlist: Playlist) async throws -> MutationOutcome {
        try await setRating(rating, for: playlist, target: personalTarget(for: playlist), showsResult: true)
    }

    private func personalTarget(for playlist: Playlist) -> CloudPlaylistService.PersonalTarget? {
        playlist.cloudPlaylistID.flatMap { cloudPlaylistService?.personalTarget($0) }
    }

    private func setRating(
        _ rating: MediaRating,
        for playlist: Playlist,
        target: CloudPlaylistService.PersonalTarget?,
        showsResult: Bool
    ) async throws -> MutationOutcome {
        if let id = playlist.cloudPlaylistID, let cloudPlaylistService {
            let previous = cloudPlaylistService.rating(id)
            guard let target, await cloudPlaylistService.setRating(rating, for: target) else {
                let error = CloudPlaylistServiceError.couldNotConfirm
                if showsResult { toastCenter.show(ratingFailureToast(itemID: playlist.sourceScopedID, error: error)) }
                throw error
            }
            if showsResult {
                toastCenter.show(
                    ratingResultToast(
                        itemTitle: playlist.title, itemID: playlist.sourceScopedID, from: previous, to: rating,
                        outcome: .completed
                    ))
            }
            return .completed
        }
        return try await changeRating(
            to: rating,
            kind: .playlist,
            ratingKey: playlist.id,
            sourceCompositeKey: playlist.sourceCompositeKey,
            itemID: playlist.sourceScopedID,
            title: playlist.title,
            stored: CollectionRating(rating: playlist.rating ?? 0, ratedAt: playlist.lastRatedAt),
            showsResult: showsResult
        ) {
            try await self.ratePlaylist(playlist, rating: rating.sourceRating)
        }
    }

    private func ratingChangeKey(_ kind: CollectionRatingKind, id: String) -> String {
        "\(kind.rawValue)|\(id)"
    }

    private func shownRating(for key: String, stored: CollectionRating) -> CollectionRating {
        chosenCollectionRatings[key]?.shown(insteadOf: stored) ?? stored
    }

    private func changeRating(
        to rating: MediaRating,
        kind: CollectionRatingKind,
        ratingKey: String,
        sourceCompositeKey: String?,
        itemID: String,
        title: String,
        stored: CollectionRating,
        showsResult: Bool = true,
        sendToSource: @escaping @MainActor () async throws -> MutationOutcome
    ) async throws -> MutationOutcome {
        guard let sourceCompositeKey,
              MediaSourceIdentity.parse(sourceCompositeKey) != nil else {
            throw MusicSourceRoutingError.invalidSourceKey(sourceCompositeKey)
        }

        let key = ratingChangeKey(kind, id: itemID)
        let current = shownRating(for: key, stored: stored)
        let new = CollectionRating(rating: rating.storedRating, ratedAt: Date())
        var chosen = chosenCollectionRatings[key] ?? ChosenCollectionRating(current)
        chosen.show(current)
        chosen.show(new)
        chosenCollectionRatings[key] = chosen
        let save: @MainActor (CollectionRating) async throws -> Void = { value in
            try await self.storeCollectionRating(
                kind: kind,
                ratingKey: ratingKey,
                sourceCompositeKey: sourceCompositeKey,
                rating: value.rating,
                lastRatedAt: value.ratedAt
            )
        }

        do {
            let outcome = try await collectionRatingChanges.run(key, from: current, to: new) {
                try await save(new)
                return try await sendToSource()
            } restore: { saved in
                self.chosenCollectionRatings[key]?.show(saved)
                try? await save(saved)
            }
            notifyCollectionRatingChange()
            if showsResult, !collectionRatingChanges.hasChanges(for: key) {
                toastCenter.show(ratingResultToast(
                    itemTitle: title,
                    itemID: itemID,
                    from: MediaRating(rating: current.rating),
                    to: rating,
                    outcome: outcome
                ))
            }
            return outcome
        } catch let error as LatestChangeQueue<CollectionRating>.Superseded {
            throw error
        } catch {
            notifyCollectionRatingChange()
            if showsResult, !collectionRatingChanges.hasChanges(for: key) {
                toastCenter.show(ratingFailureToast(itemID: itemID, error: error))
            }
            throw error
        }
    }

    private func storeCollectionRating(
        kind: CollectionRatingKind,
        ratingKey: String,
        sourceCompositeKey: String,
        rating: Int,
        lastRatedAt: Date?
    ) async throws {
        try await coreDataStack.performBackgroundContext { context in
            switch kind {
            case .album:
                let request = CDAlbum.fetchRequest()
                request.predicate = NSPredicate(
                    format: "ratingKey == %@ AND sourceCompositeKey == %@",
                    ratingKey,
                    sourceCompositeKey
                )
                if let album = try context.fetch(request).first {
                    album.rating = Int16(rating)
                    album.lastRatedAt = lastRatedAt
                }
            case .playlist:
                let request = CDPlaylist.fetchRequest()
                request.predicate = NSPredicate(
                    format: "ratingKey == %@ AND sourceCompositeKey == %@",
                    ratingKey,
                    sourceCompositeKey
                )
                if let playlist = try context.fetch(request).first {
                    playlist.rating = Int16(rating)
                    playlist.lastRatedAt = lastRatedAt
                }
            }
            if context.hasChanges {
                try context.save()
            }
        }
    }

    private func notifyCollectionRatingChange() {
        libraryChanges?.send(.metadataChanged)
    }
}

private extension Playlist {
    var canBeRated: Bool { actionAvailability(for: .favorite).isAvailable }
}
