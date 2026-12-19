import EnsembleAPI
import EnsemblePersistence
import XCTest

@testable import EnsembleCore

@MainActor
final class SyncCoordinatorPlaylistCoverInvalidationTests: XCTestCase {

    private actor EmptyPlaylistWithoutCoverProvider: MusicSourceConnector, MusicSourcePlaylistMutating {
        let sourceIdentifier = MusicSourceIdentifier(
            type: .plex,
            accountId: "account-1",
            serverId: "server-1",
            libraryId: "lib-1"
        )
        private let header: PlaylistUpsertInput

        init(header: PlaylistUpsertInput) {
            self.header = header
        }

        private(set) var removedCovers: [String] = []

        func editPlaylistDetails(_ playlistID: String, _ edit: PlaylistDetailsEdit) async throws {
            guard edit.cover == .remove else { return }
            removedCovers.append(playlistID)
        }

        func createPlaylist(title: String, tracks: [Track]) async throws -> Playlist? { nil }
        func addTracks(_ tracks: [Track], to playlistID: String) async throws -> Int { 0 }
        func renamePlaylist(_ playlistID: String, title: String) async throws {}
        func deletePlaylist(_ playlistID: String) async throws {}
        func replacePlaylistContents(_ playlistID: String, tracks: [Track]) async throws {}
        func editPlaylistItems(
            _ playlistID: String,
            originalItems: [PlaylistItem],
            editedItems: [PlaylistItem]
        ) async throws {}

        func fetchLibrary(plan: LibrarySyncPlan) async throws -> LibraryBatch { LibraryBatch(queryStartedAt: Date()) }

        func fetchPlaylistHeaders() async throws -> PlaylistHeaderList {
            PlaylistHeaderList(headers: [header], inventory: nil, queryStartedAt: Date())
        }

        func fetchPlaylistBodies(for headers: [PlaylistUpsertInput]) async throws -> [PlaylistEntry] {
            headers.map { PlaylistEntry(header: $0, body: []) }
        }

        func getArtworkURL(path: String?, size: Int) async throws -> URL? { nil }
    }

    func testRemovingTheCoverOfAnEmptyPlaylistInvalidatesItsCachedArtwork() async throws {
        let scope = "plex:account-1:server-1"
        let stack = CoreDataStack.inMemory()
        let libraryRepository = LibraryRepository(coreDataStack: stack)
        let playlistRepository = PlaylistRepository(coreDataStack: stack)
        let uploaded = PlaylistUpsertInput(
            ratingKey: "p1",
            key: "/playlists/p1/items",
            title: "ZZ Test Empty",
            summary: nil,
            compositePath: "/library/metadata/p1/thumb/1000",
            isSmart: false,
            duration: 0,
            trackCount: 0,
            dateAdded: Date(timeIntervalSince1970: 1_000),
            dateModified: Date(timeIntervalSince1970: 1_000),
            lastPlayed: nil
        )
        _ = try await playlistRepository.upsertPlaylist(uploaded, sourceCompositeKey: scope)
        _ = playlistRepository.drainArtworkInvalidationInfo()

        let provider = EmptyPlaylistWithoutCoverProvider(
            header: PlaylistUpsertInput(
                ratingKey: uploaded.ratingKey,
                key: uploaded.key,
                title: uploaded.title,
                summary: nil,
                compositePath: nil,
                isSmart: false,
                duration: 0,
                trackCount: 0,
                dateAdded: uploaded.dateAdded,
                dateModified: Date(timeIntervalSince1970: 2_000),
                lastPlayed: nil
            )
        )

        let accountManager = AccountManager(keychain: TestKeychain())
        let networkMonitor = NetworkMonitor(defaults: .isolated())
        let coordinator = SyncCoordinator(
            accountManager: accountManager,
            libraryRepository: libraryRepository,
            playlistRepository: playlistRepository,
            artworkDownloadManager: EmptyArtworkDownloadManager(),
            networkMonitor: networkMonitor,
            serverHealthChecker: ServerHealthChecker(accountManager: accountManager, networkMonitor: networkMonitor)
        )
        coordinator.setSyncProvidersForTesting([provider.sourceIdentifier.compositeKey: provider])
        var published: [ArtworkInvalidationInfo] = []
        coordinator.onArtworkMetadataChanged = { published += $0 }

        let playlist = Playlist(id: "p1", key: "/playlists/p1/items", title: "ZZ Test Empty", sourceCompositeKey: scope)
        try await coordinator.editPlaylistDetails(playlist, PlaylistDetailsEdit(cover: .remove))

        let removedCovers = await provider.removedCovers
        XCTAssertEqual(removedCovers, ["p1"])
        let stored = try await playlistRepository.fetchPlaylist(ratingKey: "p1", sourceCompositeKey: scope)
        XCTAssertNil(try XCTUnwrap(stored).compositePath)
        XCTAssertEqual(
            published.filter { $0.ratingKey == "p1" && $0.type == .playlist }.map(\.reason),
            [.pathChanged],
            "The refresh after a cover edit must publish the artwork invalidation its own write recorded"
        )
        XCTAssertTrue(
            playlistRepository.drainArtworkInvalidationInfo().isEmpty,
            "Publishing drains the queue, so a later library sync cannot replay it"
        )
    }
}
