import EnsembleDomain
import EnsemblePersistence
import Foundation
import Observation

/// Quick figures for an item's context menu, read from the local library only.
public struct MediaItemStats: Equatable, Sendable {
    /// Nil for a single song.
    public let trackCount: Int?
    public let albumCount: Int?
    public let duration: TimeInterval
    /// Plays summed over every source's copy; nil where plays aren't tracked (playlists).
    public let playCount: Int?
    public let downloadedCount: Int

    /// One song, given its copies on every source.
    public static func song(copies: [Track]) -> MediaItemStats {
        MediaItemStats(
            trackCount: nil,
            albumCount: nil,
            duration: copies.first?.duration ?? 0,
            playCount: copies.reduce(0) { $0 + $1.playCount },
            downloadedCount: copies.contains { $0.localFilePath != nil } ? 1 : 0
        )
    }

    /// A collection whose songs aren't read yet, such as a Shared Playlist in a list.
    public static func songCount(_ count: Int) -> MediaItemStats {
        MediaItemStats(trackCount: count, albumCount: nil, duration: 0, playCount: nil, downloadedCount: 0)
    }

    /// A collection: `songs` are the copies that play once merged, `allCopies` every source's copy.
    public static func collection(
        songs: [Track],
        allCopies: [Track],
        albumCount: Int? = nil,
        countsPlays: Bool = true
    ) -> MediaItemStats {
        MediaItemStats(
            trackCount: songs.count,
            albumCount: albumCount,
            // Whole seconds, cut off as page headers cut them: a sum of fractional lengths changes with the songs'
            // order, and a reload that only reorders them must compare equal, or an open menu jumps back to its top.
            duration: songs.reduce(0) { $0 + $1.duration }.rounded(.down),
            playCount: countsPlays ? allCopies.reduce(0) { $0 + $1.playCount } : nil,
            downloadedCount: songs.filter { $0.localFilePath != nil }.count
        )
    }

    @MainActor
    public static func album(
        _ albums: [Album],
        repository: LibraryRepositoryProtocol,
        preferences: EnsembleMergingPreferences
    ) async throws -> MediaItemStats {
        var copies: [Track] = []
        for album in albums {
            copies += try await album.resolvedTracks(using: repository)
        }
        return .collection(songs: MergingProjection.albumTracks(copies, preferences: preferences), allCopies: copies)
    }

    /// Counts what the artist page shows: visible albums grouped as the library groups them, and visible songs.
    @MainActor
    public static func artist(
        _ artists: [Artist],
        repository: LibraryRepositoryProtocol,
        preferences: EnsembleMergingPreferences,
        hidden: HiddenMediaSnapshot
    ) async throws -> MediaItemStats {
        var albums: [Album] = []
        var copies: [Track] = []
        for artist in artists {
            guard let sourceKey = artist.sourceCompositeKey, MediaSourceIdentity.parse(sourceKey) != nil else { continue }
            albums += try await repository.fetchAlbums(forArtist: artist.id, sourceCompositeKey: sourceKey).map { Album(from: $0) }
            copies += try await repository.fetchTracks(forArtist: artist.id, sourceCompositeKey: sourceKey).map { Track(from: $0) }
        }
        let visibleCopies = hidden.visibleTracks(copies)
        return .collection(
            songs: MergingProjection.tracks(visibleCopies, preferences: preferences),
            allCopies: visibleCopies,
            albumCount: DisplayAlbum.group(albums.filter { !hidden.isHidden($0) }, preferences: preferences).count
        )
    }

    @MainActor
    public static func playlist(
        _ playlists: [Playlist],
        repository: PlaylistRepositoryProtocol
    ) async throws -> MediaItemStats {
        // Every song the page lists, including those from a library this device doesn't sync.
        let tracks = try await DisplayPlaylist.resolvedItems(for: playlists, using: repository).map(\.track)
        return .collection(songs: tracks, allCopies: tracks, countsPlays: false)
    }
}

/// The most recent context-menu figures per item. Menus read from here rather than holding the figures
/// themselves, because SwiftUI may show a different copy of a menu's view than the one that loaded them.
@MainActor
@Observable
public final class MediaItemStatsStore {
    private static let capacity = 64
    private var entries: [String: MediaItemStats] = [:]
    private var recentKeys: [String] = []

    public nonisolated init() {}

    public func stats(for key: String) -> MediaItemStats? {
        entries[key]
    }

    /// Loads fresh figures for `key`; the last ones stay visible until the new ones arrive.
    public func refresh(_ key: String, load: @MainActor () async throws -> MediaItemStats) async throws {
        let stats = try await load()
        if entries[key] != stats { entries[key] = stats }
        recentKeys.removeAll { $0 == key }
        recentKeys.append(key)
        if recentKeys.count > Self.capacity {
            entries[recentKeys.removeFirst()] = nil
        }
    }
}
