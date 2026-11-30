import EnsembleDomain
import Foundation

/// Rating messages shared by songs, albums, and playlists.
extension MutationCoordinator {
    func ratingProgressToast(itemID: String, from current: MediaRating, to rating: MediaRating) -> ToastPayload {
        let title = switch (current, rating) {
        case (_, .favorite): "Adding to Favorites..."
        case (.favorite, .unrated): "Removing from Favorites..."
        default: "Updating Rating..."
        }
        return ToastPayload(
            style: .info,
            iconSystemName: rating.systemImage(isSelected: true),
            title: title,
            isPersistent: true,
            dedupeKey: "rating-progress-\(itemID)",
            showsActivityIndicator: true
        )
    }

    func ratingResultToast(
        itemTitle: String,
        itemID: String,
        from current: MediaRating,
        to rating: MediaRating,
        outcome: MutationOutcome
    ) -> ToastPayload {
        let isQueued = outcome == .queued
        let title = switch (current, rating) {
        case (_, .favorite): isQueued ? "Saved — will sync when online" : "Added to Favorites"
        case (.favorite, .unrated): isQueued ? "Removed — will sync when online" : "Removed from Favorites"
        case (_, .unrated): isQueued ? "Rating removed — will sync when online" : "Rating Removed"
        case (_, .disliked): isQueued ? "Disliked — will sync when online" : "Disliked"
        }
        return ToastPayload(
            style: isQueued ? .info : .success,
            iconSystemName: rating.systemImage(isSelected: true),
            title: title,
            message: itemTitle,
            dedupeKey: "rating-\(isQueued ? "queued" : "success")-\(itemID)-\(rating.rawValue)"
        )
    }

    func ratingFailureToast(itemID: String, error: Error) -> ToastPayload {
        ToastPayload(
            style: .error,
            iconSystemName: "xmark.octagon.fill",
            title: "Could not update rating",
            message: error.localizedDescription,
            dedupeKey: "rating-error-\(itemID)"
        )
    }
}
