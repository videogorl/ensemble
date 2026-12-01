import XCTest
import EnsemblePersistence
@testable import EnsembleCore

/// The playlist entry each queue item remembers, and the removal that uses it.
@MainActor
final class PlaylistQueueOriginTests: XCTestCase {
    private let serverKey = "plex:account-1:server-1"
    private let libraryKey = "plex:account-1:server-1:lib-1"

    private func track(_ id: String, source: String? = nil) -> Track {
        Track(id: id, key: "/library/metadata/\(id)", title: id, sourceCompositeKey: source ?? libraryKey)
    }

    private func playlist(
        _ id: String = "p1",
        source: String? = nil,
        isSmart: Bool = false,
        trackCount: Int = 3
    ) -> Playlist {
        Playlist(
            id: id,
            key: "/playlists/\(id)",
            title: "Mix",
            isSmart: isSmart,
            trackCount: trackCount,
            sourceCompositeKey: source ?? serverKey
        )
    }

    private func items(_ entries: [(track: String, item: String?)], source: String? = nil) -> [PlaylistItem] {
        entries.map { PlaylistItem(id: $0.item ?? $0.track, playlistItemID: $0.item, track: track($0.track, source: source)) }
    }

    // MARK: Persistence and rebuilds

    func testOriginSurvivesSavesRebuildsAndOldPayloadsDecode() throws {
        let origin = PlaylistQueueOrigin(playlistID: "p1", sourceCompositeKey: serverKey, title: "Mix", playlistItemID: "i1")
        let item = QueueItem(id: "q1", track: track("a"), source: .upNext, streamingQuality: "high", playlistOrigin: origin)

        // A saved queue keeps it, and an item rebuilt around a refreshed track keeps it.
        let saved = PlaybackQueueSnapshot(queue: [item], history: [item], currentIndex: 0, currentTime: 0, originalQueue: [item])
        let restored = try JSONDecoder().decode(PlaybackQueueSnapshot.self, from: JSONEncoder().encode(saved))
        XCTAssertEqual(restored.queue.first?.playlistOrigin, origin)
        XCTAssertEqual(restored.history.first?.playlistOrigin, origin)
        XCTAssertEqual(restored.originalQueue?.first?.playlistOrigin, origin)
        XCTAssertEqual(item.withTrack(track("a").withRating(10), streamingQuality: nil).playlistOrigin, origin)

        // An item saved before the field existed decodes without one.
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(item)) as? [String: Any])
        json.removeValue(forKey: "playlistOrigin")
        let legacy = try JSONDecoder().decode(QueueItem.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertNil(legacy.playlistOrigin)
        XCTAssertEqual(legacy.id, "q1")
    }

    // MARK: Which entries are offered

    func testOnlyRemovableEntriesAreOfferedAndDuplicatesTakeTheirOwnEntry() {
        let mixed = items([("a", "i1"), ("b", "i2"), ("a", "i3")])
        let appleKey = MusicSourceIdentifier.appleMusic.compositeKey
        let cases: [(name: String, origins: PlaylistQueueOrigins, queued: [String], expected: [String?])] = [
            ("duplicates take entries in playlist order", PlaylistQueueOrigins(title: "Mix", playlists: [(playlist(), mixed)]),
             ["a", "a", "b"], ["i1", "i3", "i2"]),
            ("a song hidden everywhere leaves the rest in place", PlaylistQueueOrigins(title: "Mix", playlists: [(playlist(), mixed)]),
             ["a", "a"], ["i1", "i3"]),
            ("a third copy has no entry", PlaylistQueueOrigins(title: "Mix", playlists: [(playlist(), mixed)]),
             ["b", "b"], ["i2", nil]),
            ("smart playlists offer none", PlaylistQueueOrigins(title: "Mix", playlists: [(playlist(isSmart: true), mixed)]),
             ["a"], [nil]),
            ("entries without identifiers offer none", PlaylistQueueOrigins(title: "Mix", playlists: [(playlist(), items([("a", nil), ("b", "i2")]))]),
             ["a", "b"], [nil, nil]),
            ("Apple Music rewrites its whole body, so offers none",
             PlaylistQueueOrigins(title: "Mix", playlists: [(playlist(source: appleKey), items([("a", "i1")], source: appleKey))]),
             ["a"], [nil]),
            ("two playlists on one server leave the owner ambiguous",
             PlaylistQueueOrigins(title: "Mix", playlists: [(playlist("p1"), mixed), (playlist("p2"), items([("a", "j1")]))]),
             ["a"], [nil]),
        ]
        for testCase in cases {
            let tracks = testCase.queued.map { track($0) }
            XCTAssertEqual(
                testCase.origins.origins(for: tracks).map { $0?.playlistItemID },
                testCase.expected,
                testCase.name
            )
        }
        XCTAssertEqual(
            PlaylistQueueOrigins(title: "Mix", playlists: [(playlist(), mixed)]).origins(for: [track("a")]).first??.title,
            "Mix"
        )
    }

    // MARK: Choosing a copy

    func testACopyIsChosenByItsOccurrenceNotByTheFirstMatch() {
        let source = ["a", "b", "a", "c", "a"].map { track($0) }
        let withoutC = source.filter { $0.id != "c" }
        let cases: [(name: String, index: Int, list: [Track], expected: Int?)] = [
            ("the second copy", 2, source, 2),
            ("the third copy", 4, source, 4),
            ("the first copy", 0, source, 0),
            ("a second copy after a filtered row", 4, withoutC, 3),
            ("a row filtered out entirely", 3, withoutC, nil),
            ("an index outside the list", 9, source, nil),
        ]
        for testCase in cases {
            XCTAssertEqual(testCase.list.indexOfCopy(at: testCase.index, in: source), testCase.expected, testCase.name)
        }
    }

    // MARK: Removal

    private actor EditRecorder {
        private(set) var edits: [[String?]] = []
        func record(_ ids: [String?]) { edits.append(ids) }
    }

    private struct RecordingProvider: MusicSourceConnector, MusicSourcePlaylistMutating {
        let sourceIdentifier = MusicSourceIdentifier(type: .plex, accountId: "account-1", serverId: "server-1", libraryId: "lib-1")
        let recorder: EditRecorder

        func createPlaylist(title: String, tracks: [Track]) async throws -> Playlist? { nil }
        func addTracks(_ tracks: [Track], to playlistID: String) async throws -> Int { 0 }
        func renamePlaylist(_ playlistID: String, title: String) async throws {}
        func deletePlaylist(_ playlistID: String) async throws {}
        func replacePlaylistContents(_ playlistID: String, tracks: [Track]) async throws {}
        func editPlaylistItems(_ playlistID: String, originalItems: [PlaylistItem], editedItems: [PlaylistItem]) async throws {
            XCTAssertTrue(editedItems.isEmpty, "only the named entry is sent")
            await recorder.record(originalItems.map(\.playlistItemID))
        }
        func fetchLibrary(plan: LibrarySyncPlan) async throws -> LibraryBatch { LibraryBatch(queryStartedAt: Date()) }
        func fetchPlaylistHeaders() async throws -> PlaylistHeaderList {
            PlaylistHeaderList(headers: [], inventory: nil, queryStartedAt: Date())
        }
        func fetchPlaylistBodies(for headers: [PlaylistUpsertInput]) async throws -> [PlaylistEntry] { [] }
        func getArtworkURL(path: String?, size: Int) async throws -> URL? { nil }
    }

    private final class NoPendingMutations: PendingMutationRepositoryProtocol, @unchecked Sendable {
        func fetchPendingMutations() async throws -> [CDPendingMutation] { [] }
        func fetchAllMutations() async throws -> [CDPendingMutation] { [] }
        func enqueueMutation(id: String, type: CDPendingMutation.MutationType, payload: Data, sourceCompositeKey: String?) async throws {}
        func incrementRetryCount(id: String) async throws {}
        func markFailed(id: String) async throws {}
        func resetToRetry(id: String) async throws {}
        func deleteMutation(id: String) async throws {}
        func deleteAllMutations() async throws {}
        func countPendingMutations() async throws -> Int { 0 }
    }

    private func makeRemovalFixture() async throws -> (
        coordinator: MutationCoordinator,
        repository: PlaylistRepository,
        recorder: EditRecorder
    ) {
        let stack = CoreDataStack.inMemory()
        let repository = PlaylistRepository(coreDataStack: stack)
        _ = try await repository.upsertPlaylist(
            ratingKey: "p1", key: "/playlists/p1", title: "Mix", summary: nil, compositePath: nil, isSmart: false,
            duration: nil, trackCount: 3, dateAdded: nil, dateModified: nil, lastPlayed: nil, sourceCompositeKey: serverKey
        )
        try await repository.setPlaylistTrackSnapshots(
            [("a", "i1"), ("b", "i2"), ("a", "i3")].map {
                PlaylistTrackSnapshot(ratingKey: $0.0, playlistItemID: $0.1, title: $0.0, sourceCompositeKey: libraryKey)
            },
            forPlaylist: "p1",
            sourceCompositeKey: serverKey
        )

        let accountManager = AccountManager(keychain: TestKeychain())
        let networkMonitor = NetworkMonitor()
        networkMonitor.injectNetworkStateForTesting(.online(.wifi), debounced: false)
        let sync = SyncCoordinator(
            accountManager: accountManager,
            libraryRepository: EmptyLibraryRepository(),
            playlistRepository: repository,
            artworkDownloadManager: EmptyArtworkDownloadManager(),
            networkMonitor: networkMonitor,
            serverHealthChecker: ServerHealthChecker(accountManager: accountManager, networkMonitor: networkMonitor)
        )
        let recorder = EditRecorder()
        let provider = RecordingProvider(recorder: recorder)
        sync.setSyncProvidersForTesting([provider.sourceIdentifier.compositeKey: provider])
        sync.refreshServerPlaylistsHandlerForTesting = { _ in }
        let coordinator = MutationCoordinator(
            repository: NoPendingMutations(),
            coreDataStack: stack,
            toastCenter: ToastCenter(),
            networkMonitor: networkMonitor,
            syncCoordinator: sync,
            playlistRepository: repository
        )
        return (coordinator, repository, recorder)
    }

    private func origin(_ itemID: String) -> PlaylistQueueOrigin {
        PlaylistQueueOrigin(playlistID: "p1", sourceCompositeKey: serverKey, title: "Mix", playlistItemID: itemID)
    }

    /// The second copy of a song is removed by its own entry, and the first copy stays.
    func testRemovalSendsTheExactEntryAndKeepsTheOtherCopy() async throws {
        let fixture = try await makeRemovalFixture()

        try await fixture.coordinator.removePlaylistEntry(origin("i3"), track: track("a"))

        let edits = await fixture.recorder.edits
        XCTAssertEqual(edits, [["i3"]])
        let stored = try await fixture.repository.fetchPlaylist(ratingKey: "p1", sourceCompositeKey: serverKey)
        XCTAssertEqual(stored?.playlistItemsArray.map(\.playlistItemID), ["i1", "i2"])
    }

    /// Removals started together run one at a time, each sending its own entry, and both leave the store.
    func testOverlappingRemovalsEachSendTheirOwnEntry() async throws {
        let fixture = try await makeRemovalFixture()

        async let first: Void = fixture.coordinator.removePlaylistEntry(origin("i3"), track: track("a"))
        async let second: Void = fixture.coordinator.removePlaylistEntry(origin("i1"), track: track("a"))
        try await first
        try await second

        let edits = await fixture.recorder.edits
        XCTAssertEqual(Set(edits.flatMap { $0 }), ["i1", "i3"])
        XCTAssertEqual(edits.count, 2)
        let stored = try await fixture.repository.fetchPlaylist(ratingKey: "p1", sourceCompositeKey: serverKey)
        XCTAssertEqual(stored?.playlistItemsArray.map(\.playlistItemID), ["i2"])
    }

    func testRemovalRefusesAMissingEntryOrAnotherSongAndChangesNothing() async throws {
        let fixture = try await makeRemovalFixture()
        let refusals: [(name: String, origin: PlaylistQueueOrigin, track: Track)] = [
            ("entry no longer in the playlist", origin("gone"), track("a")),
            ("entry belongs to another song", origin("i2"), track("a")),
        ]
        for refusal in refusals {
            do {
                try await fixture.coordinator.removePlaylistEntry(refusal.origin, track: refusal.track)
                XCTFail("\(refusal.name) must fail")
            } catch {
                XCTAssertEqual(error as? PlaylistMutationError, .trackNotInPlaylist, refusal.name)
            }
        }
        let edits = await fixture.recorder.edits
        XCTAssertTrue(edits.isEmpty)
        let stored = try await fixture.repository.fetchPlaylist(ratingKey: "p1", sourceCompositeKey: serverKey)
        XCTAssertEqual(stored?.playlistItemsArray.count, 3)
    }

    /// A stored body that lags the server (a shorter count, a row with no entry ID) cannot block removing a named entry.
    func testRemovalIgnoresTheRestOfALaggingStoredBody() async throws {
        let fixture = try await makeRemovalFixture()
        _ = try await fixture.repository.upsertPlaylist(
            ratingKey: "p1", key: "/playlists/p1", title: "Mix", summary: nil, compositePath: nil, isSmart: false,
            duration: nil, trackCount: 5, dateAdded: nil, dateModified: nil, lastPlayed: nil, sourceCompositeKey: serverKey
        )
        try await fixture.repository.setPlaylistTrackSnapshots(
            [("a", "i1"), ("b", nil)].map {
                PlaylistTrackSnapshot(ratingKey: $0.0, playlistItemID: $0.1, title: $0.0, sourceCompositeKey: libraryKey)
            },
            forPlaylist: "p1",
            sourceCompositeKey: serverKey
        )

        try await fixture.coordinator.removePlaylistEntry(origin("i1"), track: track("a"))

        let edits = await fixture.recorder.edits
        XCTAssertEqual(edits, [["i1"]])
    }
}
