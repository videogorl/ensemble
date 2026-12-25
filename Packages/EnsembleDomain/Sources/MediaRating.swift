#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif

/// The app's one rule for reading a 0–10 rating: 8 and up is a favorite, 1–4 is
/// a dislike, and anything else counts as no rating. Reading a rating never
/// changes it, so a 5–7 set elsewhere stays until the user picks a new one.
public enum MediaRating: String, CaseIterable, Sendable {
    case favorite, unrated, disliked

    /// - Parameter isFavorite: The source's own favorite state, which wins over the number.
    public init(rating: Int, isFavorite: Bool? = nil) {
        if isFavorite ?? (rating >= 8) {
            self = .favorite
        } else if (1 ... 4).contains(rating) {
            self = .disliked
        } else {
            self = .unrated
        }
    }

    /// The number saved locally for this choice.
    public var storedRating: Int {
        switch self {
        case .favorite: 10
        case .unrated: 0
        case .disliked: 2
        }
    }

    /// The number sent to the source, or `nil` to clear the rating.
    public var sourceRating: Int? {
        self == .unrated ? nil : storedRating
    }

    public var title: String {
        switch self {
        case .favorite: "Favorite"
        case .unrated: "No Rating"
        case .disliked: "Dislike"
        }
    }

    /// The icon for the single heart button that cycles through the ratings.
    public var nowPlayingIcon: String {
        switch self {
        case .favorite: "heart.fill"
        case .unrated: "heart"
        case .disliked: "heart.slash"
        }
    }

    public func systemImage(isSelected: Bool) -> String {
        let name = switch self {
        case .favorite: "heart"
        case .unrated: "minus.circle"
        case .disliked: "heart.slash"
        }
        return isSelected ? name + ".fill" : name
    }
}
