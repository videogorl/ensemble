import EnsembleDomain
import Foundation
#if os(iOS) || os(tvOS)
import MusicKit
#endif

/// A song as MusicKit reports it. Numbers stay nil when absent: the app's own converters default a missing
/// disc to 1, which would let a song with no disc match.
struct AppleMusicLookupSong: Sendable, Equatable {
    let id: String
    let title: String
    let artist: String?
    let album: String?
    let trackNumber: Int?
    let discNumber: Int?
    let duration: TimeInterval?
}

/// The two network reads design section 3.3 allows. Tests substitute fakes.
protocol CloudPlaylistLookupClient: Sendable {
    /// One page (up to 100) of the user's Apple Music library songs titled exactly `title`. Never the catalog.
    func librarySongs(titled title: String) async throws -> [AppleMusicLookupSong]
    /// Up to 25 catalog songs for a title and artist.
    func catalogSongs(title: String, artist: String?) async throws -> [AppleMusicLookupSong]
}

/// Saved catalog matches for Shared Playlist items, as IDs only, keyed by zone and record name.
struct CloudPlaylistCatalogMatchStore {
    private let defaults: UserDefaults
    private let key = "CloudPlaylistCatalogMatches"

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    var matches: [String: String] { defaults.dictionary(forKey: key) as? [String: String] ?? [:] }

    func save(_ matches: [String: String]) {
        if matches.isEmpty { defaults.removeObject(forKey: key) } else { defaults.set(matches, forKey: key) }
    }
}

/// The lookups behind a Shared Playlist page: the user's Apple Music library, then the catalog (design 3.2
/// steps 3 and 5, 3.3). The page runs them one song at a time while it is open. Reading saved results never
/// starts a lookup, so tap-time playback uses only `saved`.
///
/// Library matches and misses live in memory and are dropped when the library, a source, visibility or
/// authorization changes (`Epoch`). Catalog matches are saved as IDs until the item is removed or Apple Music
/// is turned off. Errors, timeouts and cancellation are never saved as misses.
@MainActor
final class CloudPlaylistLookups {
    /// What invalidates memory results. Preferred Libraries order is deliberately absent: ranking runs again
    /// over the same results.
    struct Epoch: Equatable {
        let sourceKeys: [String]
        let isAppleMusicEnabled: Bool
        let isAppleMusicAuthorized: Bool
        let libraryRevision: UInt64
    }

    /// What is already known about one item.
    struct Saved: Equatable {
        var libraryCopy: Track?
        var catalogID: String?
        var libraryMissed = false
        var catalogMissed = false
    }

    /// One item that still needs a lookup, and which ones.
    struct Target: Equatable {
        let recordName: String
        let query: TrackCopyQuery
        let searchesLibrary: Bool
        let searchesCatalog: Bool
    }

    static let memoryLimit = 1_000

    let supportsLibraryLookup: Bool
    let supportsCatalogSearch: Bool
    private let client: CloudPlaylistLookupClient
    private let store: CloudPlaylistCatalogMatchStore
    private var epoch: Epoch?
    private var libraryMatches: [String: Track] = [:]
    private var libraryMisses: Set<String> = []
    private var catalogMisses: Set<String> = []

    init(
        client: CloudPlaylistLookupClient = LiveCloudPlaylistLookupClient(),
        store: CloudPlaylistCatalogMatchStore = CloudPlaylistCatalogMatchStore(),
        supportsLibraryLookup: Bool = CloudPlaylistLookups.platformSupportsLibraryLookup,
        supportsCatalogSearch: Bool = CloudPlaylistLookups.platformSupportsCatalogSearch
    ) {
        self.client = client
        self.store = store
        self.supportsLibraryLookup = supportsLibraryLookup
        self.supportsCatalogSearch = supportsCatalogSearch
    }

    /// iOS 18 only, where `AppleMusicConnector` exists: a library match on tvOS has just a library ID and can't
    /// play, and the Mac is Plex-only.
    nonisolated static var platformSupportsLibraryLookup: Bool {
        #if os(iOS)
        if #available(iOS 18, *) { return true }
        #endif
        return false
    }

    /// iOS 18 and tvOS.
    nonisolated static var platformSupportsCatalogSearch: Bool {
        #if os(iOS) || os(tvOS)
        if #available(iOS 18, *) { return true }
        #endif
        return false
    }

    /// Saved results for a page's items, in order. Drops what the epoch or the item list invalidates. Never
    /// starts a lookup.
    func saved(zone: String, items: [(recordName: String, query: TrackCopyQuery)], epoch: Epoch) -> [Saved] {
        prepare(epoch)
        let prefix = Self.keyPrefix(zone)
        var matches = store.matches
        let names = Set(items.map(\.recordName))
        let kept = matches.filter { entry in !entry.key.hasPrefix(prefix) || names.contains(String(entry.key.dropFirst(prefix.count))) }
        if kept.count != matches.count || !epoch.isAppleMusicEnabled {
            matches = epoch.isAppleMusicEnabled ? kept : [:]
            store.save(matches)
        }
        return items.map { item in
            let identity = item.query.identity
            return Saved(
                libraryCopy: identity.flatMap { libraryMatches[$0] },
                catalogID: matches[prefix + item.recordName],
                libraryMissed: identity.map(libraryMisses.contains) ?? false,
                catalogMissed: identity.map(catalogMisses.contains) ?? false
            )
        }
    }

    /// Runs the lookups `target` asks for, library first. Returns whether it saved a match.
    func lookUp(_ target: Target, zone: String, epoch: Epoch, isCurrent: @MainActor () -> Bool) async -> Bool {
        guard !Task.isCancelled, isCurrent() else { return false }
        prepare(epoch)
        func canContinue() -> Bool {
            !Task.isCancelled && self.epoch == epoch && isCurrent()
        }

        let query = target.query
        guard let identity = query.identity else { return false }
        if target.searchesLibrary, supportsLibraryLookup {
            do {
                let songs = try await client.librarySongs(titled: query.title)
                guard canContinue() else { return false }
                if let song = CloudPlaylistResolver.exactMatch(in: songs, for: query) {
                    remember(libraryMatch: CloudPlaylistResolver.libraryTrack(for: song), identity: identity)
                    return true
                }
                libraryMisses.insert(identity)
            } catch {
                guard canContinue() else { return false }
                EnsembleLogger.info("[CloudPlaylistLookups] library lookup failed: \(error.localizedDescription)")
                return false
            }
        }
        if target.searchesCatalog, supportsCatalogSearch {
            guard canContinue() else { return false }
            do {
                let songs = try await client.catalogSongs(title: query.title, artist: query.artist)
                guard canContinue() else { return false }
                if let song = CloudPlaylistResolver.exactMatch(in: songs, for: query) {
                    var matches = store.matches
                    matches[Self.keyPrefix(zone) + target.recordName] = song.id
                    store.save(matches)
                    return true
                }
                catalogMisses.insert(identity)
            } catch {
                guard canContinue() else { return false }
                EnsembleLogger.info("[CloudPlaylistLookups] catalog search failed: \(error.localizedDescription)")
            }
        }
        return false
    }

    private func prepare(_ epoch: Epoch) {
        guard self.epoch != epoch else { return }
        self.epoch = epoch
        libraryMatches.removeAll()
        libraryMisses.removeAll()
        catalogMisses.removeAll()
    }

    private func remember(libraryMatch track: Track, identity: String) {
        if libraryMatches.count >= Self.memoryLimit { libraryMatches.removeAll() }
        libraryMatches[identity] = track
    }

    private static func keyPrefix(_ zone: String) -> String { "\(zone)/" }
}

struct LiveCloudPlaylistLookupClient: CloudPlaylistLookupClient {
    private static let timeoutNanoseconds: UInt64 = 15_000_000_000

    func librarySongs(titled title: String) async throws -> [AppleMusicLookupSong] {
        #if os(iOS) || os(tvOS)
        guard #available(iOS 18, *) else { throw CloudPlaylistLookupError.unavailable }
        return try await AppleMusicCatalogRequestBoundary.run(timeoutNanoseconds: Self.timeoutNanoseconds) {
            try await AppleMusicConnector.librarySongs(titled: title)
        }
        #else
        throw CloudPlaylistLookupError.unavailable
        #endif
    }

    func catalogSongs(title: String, artist: String?) async throws -> [AppleMusicLookupSong] {
        #if os(iOS) || os(tvOS)
        guard #available(iOS 18, *) else { throw CloudPlaylistLookupError.unavailable }
        var request = MusicCatalogSearchRequest(term: [title, artist].compactMap { $0 }.joined(separator: " "), types: [Song.self])
        request.limit = 25
        let configured = request
        let response = try await AppleMusicCatalogRequestBoundary.run(timeoutNanoseconds: Self.timeoutNanoseconds) {
            try await configured.response()
        }
        return response.songs.map(AppleMusicLookupSong.init)
        #else
        throw CloudPlaylistLookupError.unavailable
        #endif
    }
}

private enum CloudPlaylistLookupError: Error { case unavailable }

#if os(iOS) || os(tvOS)
extension AppleMusicLookupSong {
    init(_ song: Song) {
        self.init(
            id: song.id.rawValue,
            title: song.title,
            artist: song.artistName,
            album: song.albumTitle,
            trackNumber: song.trackNumber,
            discNumber: song.discNumber,
            duration: song.duration
        )
    }
}
#endif
