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
        func value(_ name: String) -> String? { query.first { $0.name == name }?.value }
        let user = value("user") ?? CloudPlaylistService.memoryUsers[0]
        let title = value("title") ?? "Zz Library Playlist"
        let count = min(max(Int(value("count") ?? "") ?? 3, 2), 500)
        let service = container.cloudPlaylistService
        let plexKeys = Set(container.accountManager.enabledSources().filter { $0.type == .plex }.map(\.compositeKey))
        Task {
            let songs = await librarySongs(count: count, sourceKeys: plexKeys, repository: container.libraryRepository)
            guard songs.count >= 2, let memoryCloud = service.memoryCloud else {
                EnsembleLogger.error("CLOUD_PLAYLIST_DEBUG memoryseedlibrary found \(songs.count) library songs")
                return
            }
            let missing = CloudPlaylistItem(
                addedAt: Date(), title: "Zz Song Nobody Has", artist: "Zz Nobody", album: "Zz Nowhere",
                trackNumber: 1, discNumber: 1, durationMs: 123_000
            )
            var wrongHint = songs[0]
            wrongHint.plexServerID = songs[1].plexServerID
            wrongHint.plexRatingKey = songs[1].plexRatingKey
            let items = [missing] + songs + [wrongHint]
            _ = await memoryCloud.seed(user: user, title: title, items: items)
            await service.refresh(.debug)
            EnsembleLogger.info("CLOUD_PLAYLIST_DEBUG memory seeded from library songs=\(songs.count)")
        }
        return true
    }

    /// Up to `count` Plex songs with every field a merge key needs, spread across the library by rating key.
    private static func librarySongs(
        count: Int, sourceKeys: Set<String>, repository: LibraryRepositoryProtocol
    ) async -> [CloudPlaylistItem] {
        let all: [CloudPlaylistItem] = ((try? await repository.mapTracks(forSources: sourceKeys, batchSize: 200) { row -> CloudPlaylistItem? in
            let track = Track(from: row)
            guard let artist = track.artistName ?? track.albumArtistName, let album = track.albumName,
                  track.trackNumber > 0, track.discNumber > 0, track.duration > 0,
                  let scope = EnsembleSourceScope(sourceKey: track.sourceCompositeKey) else { return nil }
            return CloudPlaylistItem(
                addedAt: Date(), title: track.title, artist: artist, album: album,
                trackNumber: track.trackNumber, discNumber: track.discNumber,
                durationMs: Int64((track.duration * 1000).rounded(.down)),
                plexServerID: scope.serverID, plexRatingKey: track.id
            )
        }) ?? [])
        let sorted = all.sorted { ($0.plexRatingKey ?? "") < ($1.plexRatingKey ?? "") }
        guard sorted.count > count else { return sorted }
        let stride = sorted.count / count
        return (0 ..< count).map { sorted[$0 * stride] }
    }
}
#endif
