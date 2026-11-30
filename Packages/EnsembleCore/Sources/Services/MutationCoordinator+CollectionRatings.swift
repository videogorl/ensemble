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
        MediaRating(rating: shownRating(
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

    @discardableResult
    public func setRating(_ rating: MediaRating, for playlist: Playlist) async throws -> MutationOutcome {
        try await changeRating(
            to: rating,
            kind: .playlist,
            ratingKey: playlist.id,
            sourceCompositeKey: playlist.sourceCompositeKey,
            itemID: playlist.sourceScopedID,
            title: playlist.title,
            stored: CollectionRating(rating: playlist.rating ?? 0, ratedAt: playlist.lastRatedAt)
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
            if !collectionRatingChanges.hasChanges(for: key) {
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
            if !collectionRatingChanges.hasChanges(for: key) {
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
