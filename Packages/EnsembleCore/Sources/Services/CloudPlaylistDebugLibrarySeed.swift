#if DEBUG
import EnsembleCloud
import EnsembleDomain
import EnsemblePersistence
import Foundation

extension CloudPlaylistDebugRoute {
    /// `ensemble://debug/cloud-playlists?action=memoryseedlibrary&user=user-a|user-b&title=&count=3` seeds the
    /// memory cloud with a playlist built from songs already in this device's Plex library, so playback has real
    /// copies to find. Rows, in order:
    ///  1. a song that exists nowhere,
    ///  2. `count` library songs (A, B, C, …) with correct hints,
    ///  3. a copy of song A's metadata whose Plex hint names song B, to prove the hint check rejects it.
    /// Needs `ENSEMBLE_AUTOMATION_CLOUD_PLAYLISTS_MEMORY=1`. Returns true when the URL is this action.
    @MainActor
    public static func handleLibrarySeed(_ url: URL, container: DependencyContainer) -> Bool {
        guard url.scheme == "ensemble", url.host == "debug", url.path == "/cloud-playlists",
              let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
              query.first(where: { $0.name == "action" })?.value == "memoryseedlibrary" else { return false }
        let service = container.cloudPlaylistService
        guard let memoryCloud = service.memoryCloud else {
            EnsembleLogger.error("CLOUD_PLAYLIST_DEBUG memoryseedlibrary requires the memory transport")
            return true
        }
        func value(_ name: String) -> String? { query.first { $0.name == name }?.value }
        let user = value("user") ?? CloudPlaylistService.memoryUsers[0]
        let title = value("title") ?? "Zz Library Playlist"
        let count = min(max(Int(value("count") ?? "") ?? 3, 2), 500)
        let plexKeys = Set(container.cloudPlaylistResolverContext.sources.keys.filter {
            MusicSourceIdentifier(compositeKey: $0)?.type == .plex
        })
        Task {
            let songs = await librarySongs(count: count, sourceKeys: plexKeys, repository: container.libraryRepository)
            guard songs.count == count else {
                EnsembleLogger.error("CLOUD_PLAYLIST_DEBUG memoryseedlibrary found \(songs.count) library songs")
                return
            }
            let missing = CloudPlaylistItem(
                addedAt: Date(), title: "Zz Song Nobody Has", artist: "Zz Nobody", album: "Zz Nowhere",
                trackNumber: 1, discNumber: 1, durationMs: 123_000
            )
            var wrongHint = songs[0].item
            wrongHint.plexServerID = songs[1].item.plexServerID
            wrongHint.plexRatingKey = songs[1].item.plexRatingKey
            let items = [missing] + songs.map(\.item) + [wrongHint]
            _ = await memoryCloud.seed(user: user, title: title, items: items)
            service.automationSeededTrackIDs = songs.map(\.sourceScopedID) + [songs[0].sourceScopedID]
            await service.refresh(.debug)
            EnsembleLogger.info("CLOUD_PLAYLIST_DEBUG memory seeded from library songs=\(songs.count)")
        }
        return true
    }

    private struct SeedSong: Sendable {
        let item: CloudPlaylistItem
        let identity: String
        let sourceScopedID: String
    }

    /// Spreads distinct Plex recordings across the library. Each recording has one
    /// eligible copy so the expected queue IDs come directly from the seed.
    private static func librarySongs(
        count: Int, sourceKeys: Set<String>, repository: LibraryRepositoryProtocol
    ) async -> [SeedSong] {
        let all = (try? await repository.mapTracks(forSources: sourceKeys, batchSize: 200) { row -> SeedSong? in
            let track = Track(from: row)
            guard let artist = track.artistName ?? track.albumArtistName, let album = track.albumName,
                  let identity = MergingProjection.trackIdentity(track),
                  let scope = EnsembleSourceScope(sourceKey: track.sourceCompositeKey) else { return nil }
            let item = CloudPlaylistItem(
                addedAt: Date(), title: track.title, artist: artist, album: album,
                trackNumber: track.trackNumber, discNumber: track.discNumber,
                durationMs: Int64((track.duration * 1000).rounded(.down)),
                plexServerID: scope.serverID, plexRatingKey: track.id
            )
            return SeedSong(item: item, identity: identity, sourceScopedID: track.sourceScopedID)
        }) ?? []
        let grouped = Dictionary(grouping: all, by: \.identity)
        let sorted = all.filter { grouped[$0.identity]?.count == 1 }.sorted { $0.sourceScopedID < $1.sourceScopedID }
        guard sorted.count > count else { return sorted }
        let stride = sorted.count / count
        return (0 ..< count).map { sorted[$0 * stride] }
    }
}
#endif
