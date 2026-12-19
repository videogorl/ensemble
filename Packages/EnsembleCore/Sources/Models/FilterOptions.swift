import EnsembleDomain
import Foundation

public typealias SortDirection = EnsembleDomain.SortDirection

public enum FavoriteFilter: String, Codable, Sendable {
    case favorites
    case disliked = "unfavorited"

    func includes(rating: Int, isFavorite: Bool? = nil) -> Bool {
        let mediaRating = MediaRating(rating: rating, isFavorite: isFavorite)
        switch self {
        case .favorites: return mediaRating == .favorite
        case .disliked: return mediaRating == .disliked
        }
    }
}

// MARK: - Sort Options

// MARK: - Filter Options

/// Filtering and sorting options for list views
public struct FilterOptions: Codable, Equatable, Sendable {
    // Search/Filter text
    public var searchText: String = ""
    
    // Sort configuration
    public var sortBy: String = "default"  // View-specific sort key
    public var sortDirection: SortDirection = .ascending
    
    // Genre filtering (include/exclude)
    public var selectedGenres: Set<String> = []
    public var excludedGenres: Set<String> = []

    // Favorite filtering (nil shows all items)
    public var favoriteFilter: FavoriteFilter?

    // Artist filtering (for albums/songs)
    public var selectedArtists: Set<String> = []
    
    // Year range filtering (for albums)
    public var yearRange: ClosedRange<Int>? = nil
    
    // Downloaded content only
    public var showDownloadedOnly: Bool = false

    // Hide single-track albums (Albums view only)
    public var hideSingles: Bool = false

    // Shared Playlists only (Playlists view only)
    public var showsSharedPlaylistsOnly: Bool = false

    public var groupBy: PlaylistGrouping = .none

    public init() {}

    private enum CodingKeys: String, CodingKey {
        case searchText, sortBy, sortDirection, selectedGenres, excludedGenres, favoriteFilter, selectedArtists
        case yearRange, showDownloadedOnly, hideSingles, showsSharedPlaylistsOnly, groupBy
    }

    /// Saved filters from before a field existed still load, with that field at its default.
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        searchText = try values.decodeIfPresent(String.self, forKey: .searchText) ?? ""
        sortBy = try values.decodeIfPresent(String.self, forKey: .sortBy) ?? "default"
        sortDirection = try values.decodeIfPresent(SortDirection.self, forKey: .sortDirection) ?? .ascending
        selectedGenres = try values.decodeIfPresent(Set<String>.self, forKey: .selectedGenres) ?? []
        excludedGenres = try values.decodeIfPresent(Set<String>.self, forKey: .excludedGenres) ?? []
        favoriteFilter = try values.decodeIfPresent(FavoriteFilter.self, forKey: .favoriteFilter)
        selectedArtists = try values.decodeIfPresent(Set<String>.self, forKey: .selectedArtists) ?? []
        yearRange = try values.decodeIfPresent(ClosedRange<Int>.self, forKey: .yearRange)
        showDownloadedOnly = try values.decodeIfPresent(Bool.self, forKey: .showDownloadedOnly) ?? false
        hideSingles = try values.decodeIfPresent(Bool.self, forKey: .hideSingles) ?? false
        showsSharedPlaylistsOnly = try values.decodeIfPresent(Bool.self, forKey: .showsSharedPlaylistsOnly) ?? false
        groupBy = try values.decodeIfPresent(PlaylistGrouping.self, forKey: .groupBy) ?? .none
    }
    
    /// Check if any filters are active (excluding search text)
    public var hasActiveFilters: Bool {
        !selectedGenres.isEmpty ||
        !excludedGenres.isEmpty ||
        favoriteFilter != nil ||
        !selectedArtists.isEmpty ||
        yearRange != nil ||
        showDownloadedOnly ||
        hideSingles ||
        showsSharedPlaylistsOnly
    }
    
    /// Clear all filters but keep search text
    public mutating func clearFilters() {
        selectedGenres.removeAll()
        excludedGenres.removeAll()
        favoriteFilter = nil
        selectedArtists.removeAll()
        yearRange = nil
        showDownloadedOnly = false
        hideSingles = false
        showsSharedPlaylistsOnly = false
    }
    
    /// Reset to default state
    public mutating func reset() {
        searchText = ""
        sortBy = "default"
        sortDirection = .ascending
        groupBy = .none
        clearFilters()
    }
}

// MARK: - Filter Persistence

/// Manages saving and loading filter options to UserDefaults
public final class FilterPersistence {
    private static let keyPrefix = "Ensemble.FilterOptions."
    
    /// Save filter options for a specific view type
    public static func save(_ options: FilterOptions, for viewType: String) {
        let key = keyPrefix + viewType
        if let encoded = try? JSONEncoder().encode(options) {
            UserDefaults.standard.set(encoded, forKey: key)
        }
    }
    
    /// Load filter options for a specific view type
    public static func load(for viewType: String) -> FilterOptions {
        let key = keyPrefix + viewType
        guard let data = UserDefaults.standard.data(forKey: key),
              let options = try? JSONDecoder().decode(FilterOptions.self, from: data) else {
            return FilterOptions()
        }
        return options
    }
    
    /// Clear saved filters for a specific view type
    public static func clear(for viewType: String) {
        let key = keyPrefix + viewType
        UserDefaults.standard.removeObject(forKey: key)
    }
}
