import XCTest
import EnsembleCloud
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
        trackCount: Int = 0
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

    func testOriginSurvivesSavesRebuildsAndOlderPayloadsDecode() throws {
        let origin = PlaylistQueueOrigin(playlistID: "p1", sourceCompositeKey: serverKey, title: "Mix")
        let item = QueueItem(id: "q1", track: track("a"), source: .upNext, streamingQuality: "high", playlistOrigin: origin)

        // A saved queue keeps it, and an item rebuilt around a refreshed track keeps it.
        let saved = PlaybackQueueSnapshot(queue: [item], history: [item], currentIndex: 0, currentTime: 0, originalQueue: [item])
        let restored = try JSONDecoder().decode(PlaybackQueueSnapshot.self, from: JSONEncoder().encode(saved))
        XCTAssertEqual(restored.queue.first?.playlistOrigin, origin)
        XCTAssertEqual(restored.history.first?.playlistOrigin, origin)
        XCTAssertEqual(restored.originalQueue?.first?.playlistOrigin, origin)
        XCTAssertEqual(item.withTrack(track("a").withRating(10), streamingQuality: nil).playlistOrigin, origin)

        // An item saved before the field existed decodes without one, and one saved by the unmerged
        // entry-based version (an extra key in the origin) still loads.
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(item)) as? [String: Any])
        json.removeValue(forKey: "playlistOrigin")
        let legacy = try JSONDecoder().decode(QueueItem.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertNil(legacy.playlistOrigin)
        XCTAssertEqual(legacy.id, "q1")
        json["playlistOrigin"] = ["playlistID": "p1", "sourceCompositeKey": serverKey, "title": "Mix", "playlistItemID": "i1"]
        let entryBased = try JSONDecoder().decode(QueueItem.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertEqual(entryBased.playlistOrigin, origin)
    }

    func testASharedPlaylistOriginNamesItsItemAndSavesInTheCurrentShape() throws {
        let id = CloudPlaylistID(uuid: UUID(), owner: "_owner")
        let origins = PlaylistQueueOrigins(
            shared: id, title: "Road Trip",
            rows: [(track("a"), "item-a"), (track("b"), "item-b1"), (track("b"), "item-b2")]
        )
        let origin = try XCTUnwrap(origins.origin(for: track("a")))
        XCTAssertEqual(origin.target, .shared(id, itemRecordName: "item-a"))
        XCTAssertNil(origins.origin(for: track("b")))

        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(origin)) as? [String: String])
        XCTAssertEqual(json["playlistID"], id.playlistRowID)
        XCTAssertEqual(json["sourceCompositeKey"], Playlist.cloudPlaylistKey)
        XCTAssertEqual(try JSONDecoder().decode(PlaylistQueueOrigin.self, from: JSONEncoder().encode(origin)), origin)
    }

    // MARK: Which songs get an origin

    func testOnlySongsWithOneEntryInAnEditablePlaylistGetAnOrigin() {
        let appleKey = MusicSourceIdentifier.appleMusic.compositeKey
        let otherServer = "plex:account-1:server-2"
        func lookup(_ playlists: [(playlist: Playlist, items: [PlaylistItem])]) -> PlaylistQueueOrigins {
            PlaylistQueueOrigins(title: "Mix", playlists: playlists)
        }
        // "a" is in the playlist twice, "b" once; the same list is what a filtered view would show less of.
        let repeated = items([("a", "i1"), ("b", "i2"), ("a", "i3")])
        // One copy linked to a library, one only stored under the server (its library is not synced).
        let unlinkedCopy = [
            PlaylistItem(id: "i1", playlistItemID: "i1", track: track("a")),
            PlaylistItem(id: "i2", playlistItemID: "i2", track: track("b")),
            PlaylistItem(id: "i3", playlistItemID: "i3", track: track("a", source: serverKey)),
        ]
        let cases: [(name: String, origins: PlaylistQueueOrigins, a: String?, b: String?)] = [
            ("each song once", lookup([(playlist(), items([("a", "i1"), ("b", "i2")]))]), "p1", "p1"),
            ("a repeated song has none, the other keeps its own", lookup([(playlist(), repeated)]), nil, "p1"),
            ("a linked and an unlinked copy", lookup([(playlist(), unlinkedCopy)]), nil, "p1"),
            ("smart playlists", lookup([(playlist(isSmart: true), items([("a", "i1"), ("b", "i2")]))]), nil, nil),
            ("entries without identifiers", lookup([(playlist(), items([("a", nil), ("b", "i2")]))]), nil, nil),
            ("Apple Music rewrites its whole body",
             lookup([(playlist(source: appleKey), items([("a", "i1"), ("b", "i2")], source: appleKey))]), nil, nil),
            ("a merged playlist uses each song's own server",
             lookup([(playlist("p1"), items([("a", "i1")])), (playlist("p2", source: otherServer), items([("b", "j1")], source: "\(otherServer):lib-1"))]),
             "p1", "p2"),
            ("two constituents on one server leave the owner ambiguous",
             lookup([(playlist("p1"), items([("a", "i1")])), (playlist("p2"), items([("a", "j1"), ("b", "j2")]))]), nil, nil),
            ("two constituents on one server, one holding the song twice",
             lookup([(playlist("p1"), items([("a", "i1"), ("a", "i2")])), (playlist("p2"), items([("a", "j1")]))]), nil, nil),
            ("a copy with no source", lookup([(playlist(), items([("a", "i1"), ("b", "i2")]) + [
                PlaylistItem(id: "i3", playlistItemID: "i3", track: Track(id: "a", key: "/a", title: "a")),
            ])]), nil, "p1"),
            ("a list shorter than its count", lookup([(playlist(trackCount: 3), items([("a", "i1"), ("b", "i2")]))]), nil, nil),
            ("a blank identifier", lookup([(playlist(), items([("a", " "), ("b", "i2")]))]), nil, nil),
            ("a repeated identifier", lookup([(playlist(), items([("a", "i1"), ("b", "i1")]))]), nil, nil),
        ]
        for testCase in cases {
            XCTAssertEqual(testCase.origins.origin(for: track("a"))?.playlistID, testCase.a, "\(testCase.name): a")
            let b = testCase.name.contains("merged") ? track("b", source: "\(otherServer):lib-1") : track("b")
            XCTAssertEqual(testCase.origins.origin(for: b)?.playlistID, testCase.b, "\(testCase.name): b")
        }
        XCTAssertEqual(lookup([(playlist(), items([("a", "i1")]))]).origin(for: track("a"))?.title, "Mix")
        XCTAssertNil(PlaylistQueueOrigins().origin(for: track("a")))
    }

    // MARK: Removal

    /// What each edit asked the provider to change: the identifiers it removed from the list it was given.
    private actor EditRecorder {
        private(set) var removals: [[String]] = []
        private(set) var playlistIDs: [String] = []
        func record(_ playlistID: String, original: [PlaylistItem], edited: [PlaylistItem]) {
            let kept = Set(edited.compactMap(\.playlistItemID))
            playlistIDs.append(playlistID)
            removals.append(original.compactMap(\.playlistItemID).filter { !kept.contains($0) })
        }
    }

    private struct RecordingProvider: MusicSourceConnector, MusicSourcePlaylistMutating {
        let sourceIdentifier = MusicSourceIdentifier(type: .plex, accountId: "account-1", serverId: "server-1", libraryId: "lib-1")
        let recorder: EditRecorder

        func createPlaylist(title: String, tracks: [Track]) async throws -> Playlist? { nil }
        func addTracks(_ tracks: [Track], to playlistID: String) async throws -> Int { 0 }
        func renamePlaylist(_ playlistID: String, title: String) async throws {}
        func deletePlaylist(_ playlistID: String) async throws {}
        func replacePlaylistContents(_ playlistID: String, tracks: [Track]) async throws {
            XCTFail("a whole-playlist rewrite must never be sent")
        }
        func editPlaylistItems(_ playlistID: String, originalItems: [PlaylistItem], editedItems: [PlaylistItem]) async throws {
            await recorder.record(playlistID, original: originalItems, edited: editedItems)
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
        let accountManager = AccountManager(keychain: TestKeychain())
        let networkMonitor = NetworkMonitor(defaults: .isolated())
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

    private func store(
        _ rows: [(song: String, item: String?)],
        in repository: PlaylistRepository,
        source: String? = nil,
        trackCount: Int? = nil
    ) async throws {
        let scope = source ?? serverKey
        _ = try await repository.upsertPlaylist(
            ratingKey: "p1", key: "/playlists/p1", title: "Mix", summary: nil, compositePath: nil, isSmart: false,
            duration: nil, trackCount: trackCount ?? rows.count, dateAdded: nil, dateModified: nil, lastPlayed: nil, sourceCompositeKey: scope
        )
        try await repository.setPlaylistTrackSnapshots(
            rows.map { PlaylistTrackSnapshot(ratingKey: $0.song, playlistItemID: $0.item, title: $0.song, sourceCompositeKey: libraryKey) },
            forPlaylist: "p1",
            sourceCompositeKey: scope
        )
    }

    private func origin(source: String? = nil) -> PlaylistQueueOrigin {
        PlaylistQueueOrigin(playlistID: "p1", sourceCompositeKey: source ?? serverKey, title: "Mix")
    }

    /// The provider is sent the whole stored list and the list without the one entry, so the only change
    /// it can compute is that entry's removal; and Plex computes nothing else from them.
    func testRemovalChangesOnlyTheOneEntryOfTheSong() async throws {
        let fixture = try await makeRemovalFixture()
        try await store([("a", "i1"), ("b", "i2"), ("c", "i3")], in: fixture.repository)

        try await fixture.coordinator.removePlaylistEntry(from: origin(), track: track("b"))

        let removals = await fixture.recorder.removals
        XCTAssertEqual(removals, [["i2"]])
        let playlistIDs = await fixture.recorder.playlistIDs
        XCTAssertEqual(playlistIDs, ["p1"])
        let stored = try await fixture.repository.fetchPlaylist(ratingKey: "p1", sourceCompositeKey: serverKey)
        let original = try XCTUnwrap(stored).playlistItemsArray.map(PlaylistItem.init(from:))
        XCTAssertEqual(
            try PlexConnector.playlistEditOperations(originalItems: original, editedItems: original.filter { $0.playlistItemID != "i2" }),
            [.remove(itemID: "i2")]
        )
        // A list with a row that has no identifier is refused by the same validation, so nothing is sent.
        let incomplete = [
            PlaylistItem(id: "i1", playlistItemID: "i1", track: track("a")),
            PlaylistItem(id: "x", playlistItemID: nil, track: track("b")),
        ]
        XCTAssertThrowsError(try PlexConnector.playlistEditOperations(originalItems: incomplete, editedItems: [incomplete[1]]))
    }

    /// Two removals made from the same outdated stored list each remove only their own entry.
    func testTwoRemovalsFromTheSameOutdatedListEachDeleteOnlyTheirOwnEntry() async throws {
        let fixture = try await makeRemovalFixture()
        try await store([("a", "i1"), ("b", "i2"), ("c", "i3")], in: fixture.repository)

        async let first: Void = fixture.coordinator.removePlaylistEntry(from: origin(), track: track("a"))
        async let second: Void = fixture.coordinator.removePlaylistEntry(from: origin(), track: track("c"))
        try await first
        try await second

        let removals = await fixture.recorder.removals
        XCTAssertEqual(Set(removals.map { $0.joined() }), ["i1", "i3"])
        XCTAssertEqual(removals.count, 2)
        XCTAssertTrue(removals.allSatisfy { $0.count == 1 })
    }

    func testRemovalRefusesWhatItCannotNameExactlyAndSendsNothing() async throws {
        let cases: [(name: String, rows: [(song: String, item: String?)], song: String, expected: PlaylistMutationError)] = [
            ("the song is not in the playlist", [("a", "i1"), ("b", "i2")], "z", .trackNotInPlaylist),
            ("the song is in the playlist twice", [("a", "i1"), ("b", "i2"), ("a", "i3")], "a", .trackNeedsPlaylistPage),
            ("the song's entry has a blank identifier", [("a", "  "), ("b", "i2")], "a", .trackNeedsPlaylistPage),
            ("the song's identifier is on another row too", [("a", "i1"), ("b", "i1")], "a", .trackNeedsPlaylistPage),
        ]
        for testCase in cases {
            let fixture = try await makeRemovalFixture()
            try await store(testCase.rows, in: fixture.repository)
            do {
                try await fixture.coordinator.removePlaylistEntry(from: origin(), track: track(testCase.song))
                XCTFail("\(testCase.name) must fail")
            } catch {
                XCTAssertEqual(error as? PlaylistMutationError, testCase.expected, testCase.name)
            }
            let removals = await fixture.recorder.removals
            XCTAssertTrue(removals.isEmpty, testCase.name)
        }

        // The header says more songs than the stored list holds, so one entry is not proof of one entry.
        let fixture = try await makeRemovalFixture()
        try await store([("a", "i1"), ("b", "i2")], in: fixture.repository, trackCount: 3)
        do {
            try await fixture.coordinator.removePlaylistEntry(from: origin(), track: track("a"))
            XCTFail("an incomplete list must fail")
        } catch {
            XCTAssertEqual(error as? PlaylistMutationError, .trackNeedsPlaylistPage)
        }
        let removals = await fixture.recorder.removals
        XCTAssertTrue(removals.isEmpty)
    }

    /// A source that rewrites the whole playlist is never sent this edit.
    func testRemovalRefusesASourceThatRewritesTheWholePlaylist() async throws {
        let fixture = try await makeRemovalFixture()
        let appleKey = MusicSourceIdentifier.appleMusic.compositeKey
        try await store([("a", "i1"), ("b", "i2")], in: fixture.repository, source: appleKey)
        do {
            try await fixture.coordinator.removePlaylistEntry(from: origin(source: appleKey), track: track("a", source: appleKey))
            XCTFail("a whole-playlist source must be refused")
        } catch {
            // Refused as read-only (the stored copy carries no edit permission) or as a source that rewrites the body.
            XCTAssertTrue([.smartPlaylistReadOnly, .invalidSource].contains(error as? PlaylistMutationError), "\(error)")
        }
        let removals = await fixture.recorder.removals
        XCTAssertTrue(removals.isEmpty)
    }
}
