import CloudKit
import EnsemblePersistence
@testable import EnsembleCore
@testable import EnsembleCloud
import XCTest
import os

@MainActor
final class CloudPlaylistEditTests: XCTestCase {
    func testAddWithNoConfirmedSavesAndAnUnknownResultIsUnconfirmed() {
        XCTAssertTrue(MutationCoordinator.isUnconfirmedAdd(CloudPlaylistAddResult(unknown: 1)))
        XCTAssertFalse(MutationCoordinator.isUnconfirmedAdd(CloudPlaylistAddResult(saved: ["saved"], unknown: 1)))
        XCTAssertFalse(MutationCoordinator.isUnconfirmedAdd(CloudPlaylistAddResult(failed: 1)))
    }

    /// What each failure says, and who may edit: a joined playlist that is gone means the owner stopped sharing it,
    /// and a view-only one refuses every edit with the same words.
    func testSharedPlaylistFailureMessagesAndViewOnlyRefusal() async throws {
        let owned = CloudPlaylistID(uuid: UUID()), joined = CloudPlaylistID(uuid: UUID(), owner: "alex")
        let cases: [(error: Error, playlist: CloudPlaylistID?, message: String)] = [
            (CloudPlaylistStoreError.playlistMissing, joined, "No longer shared with you"),
            (CloudPlaylistStoreError.playlistMissing, owned, "Try again later."),
            (CloudPlaylistStoreError.viewOnly, joined, CloudPlaylistService.viewOnlyMessage),
            (CloudPlaylistServiceError.couldNotConfirm, joined, MutationCoordinator.couldNotConfirmMessage),
        ]
        for testCase in cases {
            XCTAssertEqual(MutationCoordinator.cloudFailureMessage(testCase.error, playlist: testCase.playlist), testCase.message)
        }

        #if DEBUG
        let name = UUID().uuidString
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        let syncSettings = SyncSettingsManager()
        let previous = syncSettings.isMasterSyncEnabled
        syncSettings.isMasterSyncEnabled = true
        defer {
            syncSettings.isMasterSyncEnabled = previous
            try? FileManager.default.removeItem(at: folder)
        }
        let cloud = CloudPlaylistMemoryCloud(user: "user-a")
        let service = CloudPlaylistService(store: cloud.makeStore(directory: folder, isSyncAllowed: { true }), syncSettings: syncSettings)
        let item = CloudPlaylistItem(addedAt: Date(), title: "Song", artist: "Artist", album: "Album", trackNumber: 1, discNumber: 1, durationMs: 1)
        for title in ["Viewing", "Editing"] { await cloud.seed(user: "user-a", title: title, items: [item]) }
        await cloud.share(title: "Viewing", with: "user-b", access: .view)
        await cloud.share(title: "Editing", with: "user-b", access: .edit)
        await cloud.switchUser("user-b")
        await service.refresh(.launch)

        let rows = Dictionary(uniqueKeysWithValues: service.playlists.map { ($0.title ?? "", $0) })
        let viewing = try XCTUnwrap(rows["Viewing"]), editing = try XCTUnwrap(rows["Editing"])
        XCTAssertEqual([viewing.access, editing.access], [.view, .edit])
        XCTAssertEqual(service.editBlockedReason(forPlaylist: viewing.id), CloudPlaylistService.viewOnlyMessage)
        XCTAssertNil(service.editBlockedReason(forPlaylist: editing.id))
        XCTAssertNil(service.editTarget(id: viewing.id))
        XCTAssertNotNil(service.editTarget(id: editing.id))
        let generation = try XCTUnwrap(service.generation)
        do {
            _ = try await service.add([item], to: viewing.id, generation: generation)
            XCTFail("A view-only playlist accepted an add")
        } catch {
            XCTAssertEqual(error as? CloudPlaylistStoreError, .viewOnly)
        }
        #endif
    }

    #if DEBUG
    /// Each way a join can end, on a cold launch (no refresh before it), with the memory cloud.
    func testJoinReportsOneOutcomePerAcceptRow() async throws {
        enum Case: CaseIterable {
            case joined, ownerOpensOwnLink, notAPlaylistZone, syncOff, cloudUnavailable, signedOut
            case offline, removedShare, accountChangesMidJoin
        }
        for scenario in Case.allCases {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            let syncSettings = SyncSettingsManager()
            let previous = syncSettings.isMasterSyncEnabled
            syncSettings.isMasterSyncEnabled = scenario != .syncOff
            defer {
                syncSettings.isMasterSyncEnabled = previous
                try? FileManager.default.removeItem(at: folder)
            }
            let cloud = CloudPlaylistMemoryCloud(user: "user-a")
            let item = CloudPlaylistItem(addedAt: Date(), title: "Song", artist: "Artist", album: "Album", trackNumber: 1, discNumber: 1, durationMs: 1)
            let own = await cloud.seed(user: "user-a", title: "Mine", items: [item])
            let theirs = await cloud.seed(user: "user-b", title: "Theirs", items: [item])
            if scenario == .signedOut { await cloud.switchUser(nil) }
            let service = scenario == .cloudUnavailable
                ? CloudPlaylistService(store: nil, syncSettings: syncSettings)
                : CloudPlaylistService(store: cloud.makeStore(directory: folder, isSyncAllowed: { true }), syncSettings: syncSettings)

            func root(_ id: CloudPlaylistID, owner: String) -> CKRecord.ID {
                CKRecord.ID(recordName: CloudPlaylistRecord.rootName, zoneID: CKRecordZone.ID(zoneName: id.zoneName, ownerName: owner))
            }
            let outcome = await service.join { store, generation in
                switch scenario {
                case .ownerOpensOwnLink:
                    return try await store.accept(root: root(own, owner: "user-a"), role: .owner, status: .accepted, generation: generation) {}
                case .notAPlaylistZone:
                    let settings = CKRecord.ID(recordName: CloudPlaylistRecord.rootName, zoneID: CKRecordZone.ID(zoneName: "EnsembleSettings", ownerName: "user-b"))
                    return try await store.accept(root: settings, role: .privateUser, status: .pending, generation: generation) {}
                default:
                    return try await store.accept(root: root(theirs, owner: "user-b"), role: .privateUser, status: .pending, generation: generation) {
                        switch scenario {
                        case .offline: throw CKError(.networkFailure)
                        case .removedShare: throw CKError(.unknownItem)
                        case .accountChangesMidJoin: await cloud.switchUser("user-c")
                        case .joined: await cloud.share(title: "Theirs", with: "user-a", access: .edit, as: "user-b")
                        default: break
                        }
                    }
                }
            }
            let generation = service.generation ?? -1
            let expected: CloudPlaylistJoinOutcome = switch scenario {
            case .joined: .joined(CloudPlaylistID(uuid: theirs.uuid, owner: "user-b"), generation: generation)
            case .ownerOpensOwnLink: .alreadyOwner(own, generation: generation)
            case .notAPlaylistZone: .notASharedPlaylist
            case .syncOff: .syncOff
            case .cloudUnavailable: .cloudUnavailable
            case .signedOut: .signedOut
            case .offline: .retryable
            case .removedShare: .noLongerShared
            case .accountChangesMidJoin: .accountChanged
            }
            XCTAssertEqual(outcome, expected, "\(scenario)")
            if scenario == .joined { XCTAssertEqual(service.playlists.count, 2, "The joined playlist is listed with the owned one") }
        }
    }

    func testDeniedAddReportsFailureAndRefreshesAccess() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let syncSettings = SyncSettingsManager()
        let previous = syncSettings.isMasterSyncEnabled
        syncSettings.isMasterSyncEnabled = true
        defer {
            syncSettings.isMasterSyncEnabled = previous
            try? FileManager.default.removeItem(at: folder)
        }
        let cloud = CloudPlaylistMemoryCloud(user: "user-a")
        let service = CloudPlaylistService(store: cloud.makeStore(directory: folder, isSyncAllowed: { true }), syncSettings: syncSettings)
        let own = await cloud.seed(user: "user-a", title: "Mix", items: [])
        await cloud.share(title: "Mix", with: "user-b", access: .edit)
        await cloud.switchUser("user-b")
        await service.refresh(.launch)
        let id = CloudPlaylistID(uuid: own.uuid, owner: "user-a")
        let generation = try XCTUnwrap(service.generation)
        XCTAssertNotNil(service.editTarget(id: id))

        let stack = CoreDataStack.inMemory()
        let toasts = ToastCenter()
            let network = NetworkMonitor(defaults: .isolated())
        let accounts = AccountManager(keychain: TestKeychain())
        let sync = SyncCoordinator(
            accountManager: accounts, libraryRepository: EmptyLibraryRepository(), playlistRepository: EmptyPlaylistRepository(),
            artworkDownloadManager: EmptyArtworkDownloadManager(), networkMonitor: network,
            serverHealthChecker: ServerHealthChecker(accountManager: accounts, networkMonitor: network)
        )
        let mutations = MutationCoordinator(
            repository: PendingMutationRepository(coreDataStack: stack), coreDataStack: stack, toastCenter: toasts,
            networkMonitor: network, syncCoordinator: sync
        )
        await cloud.share(title: "Mix", with: "user-b", access: .view, as: "user-a")
        let added = await mutations.addToCloudPlaylist([plex("1")], id: id, title: "Mix", service: service, generation: generation)
        XCTAssertFalse(added)
        XCTAssertEqual(toasts.currentToast?.style, .error)
        if service.isRefreshing { await service.refresh(.listOpened) }
        XCTAssertTrue(service.isViewOnly(id))
    }

    /// A joined playlist that its owner stops sharing is announced once, by its title. Leaving it on this device
    /// and switching accounts announce nothing.
    func testNoLongerSharedIsAnnouncedOnlyForAnAuthoritativeLoss() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let syncSettings = SyncSettingsManager()
        let previous = syncSettings.isMasterSyncEnabled
        syncSettings.isMasterSyncEnabled = true
        defer {
            syncSettings.isMasterSyncEnabled = previous
            try? FileManager.default.removeItem(at: folder)
        }
        let cloud = CloudPlaylistMemoryCloud(user: "user-a")
        let service = CloudPlaylistService(store: cloud.makeStore(directory: folder, isSyncAllowed: { true }), syncSettings: syncSettings)
        var announced: [String] = []
        service.onNoLongerShared = { announced.append($0) }
        let item = CloudPlaylistItem(addedAt: Date(), title: "Song", artist: "Artist", album: "Album", trackNumber: 1, discNumber: 1, durationMs: 1)
        for title in ["Stopped", "Left"] {
            await cloud.seed(user: "user-a", title: title, items: [item])
            await cloud.share(title: title, with: "user-b", access: .edit)
        }
        await cloud.switchUser("user-b")
        await service.refresh(.launch)
        XCTAssertEqual(service.playlists.count, 2)

        let left = try XCTUnwrap(service.playlists.first { $0.title == "Left" })
        try await service.leave(left.id, generation: try XCTUnwrap(service.generation))
        XCTAssertEqual(announced, [], "Leaving is not a loss")

        await cloud.unshare(title: "Stopped", with: "user-b", as: "user-a")
        await service.refresh(.pullToRefresh)
        XCTAssertEqual(announced, ["Stopped"])
        XCTAssertTrue(service.playlists.isEmpty)
        await service.refresh(.pullToRefresh)
        XCTAssertEqual(announced, ["Stopped"], "Announced once")

        // A playlist left, re-shared from another account and joined again is announced when the owner stops sharing it.
        await cloud.switchUser("user-a")
        await service.refresh(.account)
        await cloud.share(title: "Left", with: "user-b", access: .view)
        await cloud.switchUser("user-b")
        await service.refresh(.account)
        XCTAssertEqual(service.playlists.map(\.title), ["Left"])
        await cloud.unshare(title: "Left", with: "user-b", as: "user-a")
        await service.refresh(.push)
        XCTAssertEqual(announced, ["Stopped", "Left"])
    }
    #endif

    func testJoinCannotAdoptAnAccountThatChangesDuringLaunchOrBeforeRouting() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let syncSettings = SyncSettingsManager()
        let previous = syncSettings.isMasterSyncEnabled
        syncSettings.isMasterSyncEnabled = true
        defer {
            syncSettings.isMasterSyncEnabled = previous
            try? FileManager.default.removeItem(at: folder)
        }
        let probing = expectation(description: "Initial account check started")
        let (released, release) = AsyncStream.makeStream(of: Void.self)
        let account = OSAllocatedUnfairLock(initialState: "_accountA")
        var transport = emptyTransport
        transport.userName = { account.withLock { $0 } }
        transport.accountStatus = {
            if case .terminated = release.yield(()) { return .available }
            probing.fulfill()
            for await _ in released {}
            return .available
        }
        let store = CloudPlaylistStore(transport: transport, sharedTransport: emptyTransport, directory: folder)
        let service = CloudPlaylistService(store: store, syncSettings: syncSettings)
        let id = CloudPlaylistID(uuid: UUID())
        let join = Task {
            await service.join { _, _ in
                XCTFail("The invite reached a different account")
                return id
            }
        }
        await fulfillment(of: [probing], timeout: 5)
        account.withLock { $0 = "_accountB" }
        store.accountDidChange()
        release.finish()
        let outcome = await join.value
        XCTAssertEqual(outcome, .accountChanged)
        await service.refresh(.launch)

        let generation = try XCTUnwrap(service.generation)
        let destination = NavigationCoordinator.Destination.cloudPlaylist(id: id)
        let routed = NavigationCoordinator.routeExternalSearchInActiveScene(to: destination) {
            service.isCurrent(generation: generation)
        }
        XCTAssertFalse(routed, "The route waits for activation")
        store.accountDidChange()
        let scene = NavigationCoordinator()
        NavigationCoordinator.setActiveSceneCoordinator(scene)
        defer { NavigationCoordinator.clearActiveSceneCoordinator(scene) }
        XCTAssertEqual(scene.externalRouteSequence, 0)
    }

    func testPushDuringThrottledPassRunsAfterBackoff() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let syncSettings = SyncSettingsManager()
        let previous = syncSettings.isMasterSyncEnabled
        syncSettings.isMasterSyncEnabled = true
        defer {
            syncSettings.isMasterSyncEnabled = previous
            try? FileManager.default.removeItem(at: folder)
        }
        let first = expectation(description: "First fetch is in progress")
        let second = expectation(description: "Push fetch ran after backoff")
        let (released, release) = AsyncStream.makeStream(of: Void.self)
        var transport = emptyTransport
        transport.databaseChanges = { _ in
            switch release.yield(()) {
            case .terminated:
                second.fulfill()
                return ([], [], Data([1]), false)
            default:
                first.fulfill()
                for await _ in released {}
                throw CKError(.requestRateLimited, userInfo: [CKErrorRetryAfterKey: 0.15])
            }
        }
        let store = CloudPlaylistStore(transport: transport, sharedTransport: emptyTransport, directory: folder)
        let service = CloudPlaylistService(store: store, syncSettings: syncSettings)
        let refresh = Task { await service.refresh(.launch) }
        await fulfillment(of: [first], timeout: 5)
        service.scheduleRefresh(.push)
        release.finish()
        await fulfillment(of: [second], timeout: 5)
        await refresh.value
    }

    private var emptyTransport: CloudPlaylistTransport {
        CloudPlaylistTransport(
            accountStatus: { .available }, userName: { "_user" },
            databaseChanges: { _ in ([], [], Data([1]), false) },
            zoneChanges: { _, _ in .init(records: [:], token: Data([1])) },
            record: { _ in throw CKError(.unknownItem) },
            saveZone: { _ in }, deleteZone: { _ in }, modify: { _, _, _ in ([:], [:]) },
            acceptShare: { _ in }, saveSubscription: {}
        )
    }

    private func plex(_ id: String, title: String = "Song", album: String = "Album", server: String = "srv") -> Track {
        Track(id: id, key: "/library/metadata/\(id)", title: title, artistName: "Artist", albumName: album,
              trackNumber: 2, duration: 200.9, sourceCompositeKey: "plex:acct:\(server):lib")
    }

    /// Design 5: adding keeps the song's identity and its own hint, skips only exact hint matches, keeps similar songs.
    func testAddingSkipsExactHintMatchesAndKeepsSimilarSongs() {
        let existing = [CloudPlaylistItem(track: plex("1"))]
        let cases: [(name: String, tracks: [Track], expected: [String])] = [
            ("same copy is skipped", [plex("1")], []),
            ("same song on another server is kept", [plex("1", server: "other")], ["1"]),
            ("same title, another version is kept", [plex("2", album: "Deluxe")], ["2"]),
            ("repeats within one add are skipped", [plex("3"), plex("3")], ["3"]),
        ]
        for testCase in cases {
            let added = CloudPlaylistItem.itemsToAdd(
                testCase.tracks.map { CloudPlaylistItem(track: $0) }, existing: existing)
            XCTAssertEqual(added.compactMap(\.plexRatingKey), testCase.expected, testCase.name)
        }
        let item = CloudPlaylistItem(track: plex("1"))
        XCTAssertEqual(item.plexServerID, "srv")
        XCTAssertEqual(item.durationMs, 200_900)
        XCTAssertEqual(item.artist, "Artist")
    }

    /// A song held twice: the row that started is the row that plays, through shuffles (item IDs persist) and dropped songs.
    func testPlayingRowFollowsTheStartedCopy() {
        let tracks = [plex("a"), plex("b"), plex("a"), plex("c")]
        let rows = ["r0", "r1", "r2", "r3"]
        let playing = CloudPlaylistPlayingRow()
        let ids = playing.willStart(rowIDs: rows)
        let queue = zip(ids, tracks).map { QueueItem(id: $0, track: $1) }

        playing.queueChanged(queue, currentIndex: 2)
        XCTAssertEqual(playing.rowID, "r2")
        playing.queueChanged(queue, currentIndex: 0)
        XCTAssertEqual(playing.rowID, "r0")
        playing.queueChanged([queue[3], queue[2], queue[1], queue[0]], currentIndex: 1)
        XCTAssertEqual(playing.rowID, "r2", "a reordered queue keeps its item-to-row pairing")

        let unrelated = CloudPlaylistPlayingRow()
        unrelated.queueChanged(queue, currentIndex: 2)
        XCTAssertNil(unrelated.rowID, "a queue that didn't start here highlights by song")

        let withoutB = [queue[0], queue[2], queue[3]]
        playing.queueChanged(withoutB, currentIndex: 1)
        XCTAssertEqual(playing.rowID, "r2", "a song the queue dropped doesn't shift later copies")
    }

    /// A tap on the second copy of a repeated song starts there, with or without hidden songs dropped.
    func testRepeatedSongStartsAtTheTappedCopy() {
        let tracks = [plex("a"), plex("b"), plex("a"), plex("c")]
        XCTAssertEqual(NowPlayingViewModel.visibleIndex(of: 2, in: tracks, visible: tracks), 2)
        XCTAssertEqual(NowPlayingViewModel.visibleIndex(of: 2, in: tracks, visible: [tracks[0], tracks[2], tracks[3]]), 1)
        XCTAssertEqual(NowPlayingViewModel.visibleIndex(of: 0, in: tracks, visible: tracks), 0)
        let items = tracks.enumerated().map { PlaylistItem(id: "r\($0.offset)", playlistItemID: nil, track: $0.element) }
        XCTAssertEqual(CloudPlaylistDetailViewModel.rowIDs(of: items, keeping: [tracks[0], tracks[2]]), ["r0", "r2"])
    }

    func testMosaicCoversAreTheFirstFourDistinctAlbumsInOrderOrElseOneCover() {
        func song(_ id: String, _ album: String?, art: Bool = true) -> Track {
            Track(id: id, key: id, title: id, artistName: "Artist", albumName: album, thumbPath: art ? "/thumb/\(id)" : nil)
        }
        let cases: [(name: String, songs: [Track], covers: [String])] = [
            ("four albums, repeats skipped", [song("a1", "A"), song("a2", "a"), song("b", "B"), song("c", "C"), song("d", "D"), song("e", "E")],
             ["a1", "b", "c", "d"]),
            ("songs without artwork skipped", [song("x", "X", art: false), song("a", "A"), song("b", "B"), song("c", "C"), song("d", "D")],
             ["a", "b", "c", "d"]),
            ("fewer than four albums", [song("a1", "A"), song("b", "B"), song("a2", "A")], ["a1"]),
            ("no artwork", [song("a", "A", art: false)], []),
            ("no album name counts by artwork", [song("1", nil), song("2", nil), song("3", ""), song("4", nil)], ["1", "2", "3", "4"]),
        ]
        for testCase in cases {
            XCTAssertEqual(CloudPlaylistResolverContext.mosaicCovers(testCase.songs).map(\.id), testCase.covers, testCase.name)
        }
    }
}
