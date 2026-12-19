import AsyncAlgorithms
import XCTest
@testable import EnsembleCore
@testable import EnsembleAPI
import EnsemblePersistence

@MainActor
final class SyncCoordinatorNetworkHealthTests: XCTestCase {

    private actor SyncInvocationProbe {
        private var libraryCallCount = 0
        private var cancellationCount = 0
        private var isReleased = false

        func beginAndWait() async throws {
            libraryCallCount += 1
            do {
                while !isReleased {
                    try await Task.sleep(nanoseconds: 5_000_000)
                }
            } catch {
                cancellationCount += 1
                throw error
            }
        }

        func release() {
            isReleased = true
        }

        func counts() -> (libraryCalls: Int, cancellations: Int) {
            (libraryCallCount, cancellationCount)
        }
    }

    private struct MockSyncProvider: MusicSourceConnector, @unchecked Sendable {
        let sourceIdentifier: MusicSourceIdentifier
        var libraryResult: Result<LibraryBatch, Error> = .success(LibraryBatch(queryStartedAt: Date()))
        var playlistResult: Result<PlaylistHeaderList, Error> = .success(.writing())
        var invocationProbe: SyncInvocationProbe?
        var onPlaylistList: (@Sendable () async -> Void)?

        func fetchLibrary(plan: LibrarySyncPlan) async throws -> LibraryBatch {
            if plan.since == nil { try await invocationProbe?.beginAndWait() }
            return try libraryResult.get()
        }

        func fetchPlaylistHeaders() async throws -> PlaylistHeaderList {
            await onPlaylistList?()
            return try playlistResult.get()
        }

        func fetchPlaylistBodies(for headers: [PlaylistUpsertInput]) async throws -> [PlaylistEntry] { [] }

        func getStreamURL(
            for trackRatingKey: String,
            trackStreamKey: String?,
            quality: StreamingQuality,
            metadataDurationSeconds: Double?
        ) async throws -> StreamResolution {
            throw MockError.unimplemented
        }

        func getArtworkURL(path: String?, size: Int) async throws -> URL? { nil }
        func rateTrack(ratingKey: String, rating: Int?) async throws {}
        func reportTimeline(ratingKey: String, key: String, state: String, time: Int, duration: Int) async throws {}
        func scrobble(ratingKey: String) async throws {}
        func getAlbumTracks(albumKey: String) async throws -> [Track] { [] }
        func getArtistAlbums(artistKey: String) async throws -> [Album] { [] }
        func getArtistTracks(artistKey: String) async throws -> [Track] { [] }
    }

    private enum MockError: Error {
        case unimplemented
    }

    private func makeCoordinator(initialState: NetworkState? = nil) -> (SyncCoordinator, NetworkMonitor) {
        let networkMonitor = NetworkMonitor(
            defaults: .isolated(),
            debounceNanoseconds: 1_000,
            monitorQueue: DispatchQueue(label: "test.network.monitor"),
            monitorFactory: { SystemNetworkPathMonitor() }
        )
        if let initialState {
            networkMonitor.injectNetworkStateForTesting(initialState, debounced: false)
        }
        let accountManager = AccountManager(keychain: TestKeychain(), networkMonitor: networkMonitor)
        accountManager.addPlexAccount(
            PlexAccountConfig(
                id: "account-1",
                displayTitle: "tester",
                authToken: "auth",
                servers: [
                    PlexServerConfig(
                        id: "server-1",
                        name: "Server",
                        url: "https://example.com",
                        token: "token",
                        libraries: [
                            PlexLibraryConfig(id: "lib-1", key: "1", title: "Music", isEnabled: true)
                        ]
                    )
                ]
            )
        )

        let serverHealthChecker = ServerHealthChecker(accountManager: accountManager, networkMonitor: networkMonitor)
        let stack = CoreDataStack.inMemory()
        let coordinator = SyncCoordinator(
            accountManager: accountManager,
            libraryRepository: LibraryRepository(coreDataStack: stack),
            playlistRepository: PlaylistRepository(coreDataStack: stack),
            artworkDownloadManager: EmptyArtworkDownloadManager(),
            networkMonitor: networkMonitor,
            serverHealthChecker: serverHealthChecker
        )
        return (coordinator, networkMonitor)
    }

    /// Network states drive the offline flag in the snapshot stream; states
    /// that do not change it emit nothing. Events reach every listener in order.
    func testSnapshotAndEventStreams() async {
        let (coordinator, networkMonitor) = makeCoordinator(initialState: .online(.wifi))
        var offline = coordinator.snapshots().map(\.isOffline).removeDuplicates().makeAsyncIterator()
        let initial = await offline.next()
        XCTAssertEqual(initial, false)
        let rows: [(state: NetworkState, isOffline: Bool?)] = [
            (.offline, true),
            (.limited, nil),
            (.online(.cellular), false),
            (.online(.wifi), nil),
            (.limited, true),
            // End online: NetworkMonitor persists its last state for the next launch.
            (.online(.wifi), false),
        ]
        for row in rows {
            networkMonitor.injectNetworkStateForTesting(row.state, debounced: false)
            guard let expected = row.isOffline else { continue }
            let received = await offline.next()
            XCTAssertEqual(received, expected, "\(row.state)")
        }

        let events = [SyncCoordinator.Event.sourceCleanedUp(sourceKey: "a"), .playlistsRefreshed(serverSourceKey: "b")]
        var first = coordinator.events().makeAsyncIterator()
        var second = coordinator.events().makeAsyncIterator()
        events.forEach(coordinator.emit)
        for _ in events {
            let a = await first.next(), b = await second.next()
            XCTAssertEqual(a.map(String.init(describing:)), b.map(String.init(describing:)))
        }
    }

    /// A process launched in the background runs no startup health pass; the on-demand refresh that
    /// `prepareForBackgroundPlayback` calls must still produce a health result by itself.
    func testOnDemandHealthRefreshRunsWithoutStartupHealthPass() async {
        let (coordinator, networkMonitor) = makeCoordinator()
        networkMonitor.injectNetworkStateForTesting(.online(.wifi), debounced: false)
        var forced: [Bool] = []
        coordinator.healthCheckRunnerForTesting = { force, _ in
            forced.append(force)
            return ServerHealthChecker.CheckSummary(checkedCount: 1, skippedCount: 0)
        }

        await coordinator.refreshServerHealthStates()

        XCTAssertEqual(forced, [true])
        XCTAssertNotNil(coordinator.lastHealthCheckCompletion)
    }

    func testInitialUnknownConnectionSkipsOnceButOfflineReconnectRefreshes() async {
        for startsOffline in [false, true] {
            let (coordinator, _) = makeCoordinator(initialState: .unknown)
            var now = Date(timeIntervalSince1970: 9_000)
            coordinator.nowProviderForTesting = { now }
            var events: [String] = []
            coordinator.onConnectionsRefreshed = { events.append("artwork") }
            coordinator.healthCheckRunnerForTesting = { force, keys in
                XCTAssertTrue(force)
                XCTAssertEqual(keys, Set(["account-1:server-1"]))
                events.append("health")
                return ServerHealthChecker.CheckSummary(checkedCount: keys.count, skippedCount: 0)
            }

            if startsOffline {
                await coordinator.handleObservedNetworkStateForTesting(.offline)
                XCTAssertTrue(coordinator.isOffline)
            }
            await coordinator.handleObservedNetworkStateForTesting(.online(.wifi))
            await coordinator.awaitHealthRefreshForTesting()
            XCTAssertFalse(coordinator.isOffline)
            XCTAssertEqual(events, startsOffline ? ["artwork", "health"] : [])

            if !startsOffline {
                now = now.addingTimeInterval(31)
                await coordinator.handleObservedNetworkStateForTesting(.unknown)
                await coordinator.handleObservedNetworkStateForTesting(.online(.wifi))
                await coordinator.awaitHealthRefreshForTesting()
                XCTAssertEqual(events, ["artwork", "health"])
            }
        }
    }

    func testDownloadedPlaylistTimerRefreshesOnlyItsRequestedAccountServer() async throws {
        let (coordinator, _) = makeCoordinator(initialState: .online(.wifi))
        let source = MusicSourceIdentifier(type: .plex, accountId: "account-1", serverId: "server-1", libraryId: "1")
        let otherAccountSource = MusicSourceIdentifier(type: .plex, accountId: "account-2", serverId: "server-1", libraryId: "1")
        let refreshed = expectation(description: "downloaded playlist refresh completed")
        coordinator.setSyncProvidersForTesting([
            source.compositeKey: MockSyncProvider(
                sourceIdentifier: source,
                playlistResult: .success(.writing(1))
            ),
            otherAccountSource.compositeKey: MockSyncProvider(
                sourceIdentifier: otherAccountSource,
                onPlaylistList: { XCTFail("Must not refresh the same server under a different account") }
            )
        ])
        coordinator.downloadedPlaylistServerSourceKeys = { ["plex:account-1:server-1"] }
        let events = coordinator.events()
        let listener = Task {
            for await event in events {
                guard case let .playlistsRefreshed(serverKey) = event else { continue }
                XCTAssertEqual(serverKey, "plex:account-1:server-1")
                refreshed.fulfill()
            }
        }
        defer { listener.cancel() }
        coordinator.startPeriodicSync()
        defer { coordinator.stopPeriodicSync() }
        coordinator.adjustTimersForWebSocket(hasActiveWebSocket: true)
        let timer = try XCTUnwrap(coordinator.periodicSyncTimer)
        timer.fire()
        await fulfillment(of: [refreshed], timeout: 2)
    }

    func testReconnectAndInterfaceSwitchTriggerHealthRefresh() async {
        let (coordinator, _) = makeCoordinator()
        var now = Date(timeIntervalSince1970: 10_000)
        coordinator.nowProviderForTesting = { now }

        var invocations: [(force: Bool, keys: Set<String>)] = []
        coordinator.healthCheckRunnerForTesting = { force, keys in
            invocations.append((force, keys))
            return ServerHealthChecker.CheckSummary(checkedCount: keys.count, skippedCount: 0)
        }

        await coordinator.handleObservedNetworkStateForTesting(.offline)
        await coordinator.awaitHealthRefreshForTesting()

        now = now.addingTimeInterval(31)
        await coordinator.handleObservedNetworkStateForTesting(.online(.wifi))
        await coordinator.awaitHealthRefreshForTesting()

        now = now.addingTimeInterval(31)
        await coordinator.handleObservedNetworkStateForTesting(.online(.cellular))
        await coordinator.awaitHealthRefreshForTesting()

        XCTAssertEqual(invocations.count, 2)
        XCTAssertTrue(invocations.allSatisfy { $0.force })
        XCTAssertEqual(invocations.first?.keys, Set(["account-1:server-1"]))
    }

    func testSameInterfaceOnlineTransitionDoesNotTriggerHealthRefresh() async {
        let (coordinator, _) = makeCoordinator()
        var now = Date(timeIntervalSince1970: 20_000)
        coordinator.nowProviderForTesting = { now }

        var healthRefreshCount = 0
        coordinator.healthCheckRunnerForTesting = { _, _ in
            healthRefreshCount += 1
            return ServerHealthChecker.CheckSummary(checkedCount: 1, skippedCount: 0)
        }

        await coordinator.handleObservedNetworkStateForTesting(.online(.wifi))
        await coordinator.awaitHealthRefreshForTesting()

        healthRefreshCount = 0
        now = now.addingTimeInterval(31)

        await coordinator.handleObservedNetworkStateForTesting(.online(.wifi))
        await coordinator.awaitHealthRefreshForTesting()

        XCTAssertEqual(healthRefreshCount, 0)
    }

    func testCooldownSuppressesRedundantHealthRefresh() async {
        let (coordinator, _) = makeCoordinator()
        var now = Date(timeIntervalSince1970: 30_000)
        coordinator.nowProviderForTesting = { now }

        var healthRefreshCount = 0
        coordinator.healthCheckRunnerForTesting = { _, _ in
            healthRefreshCount += 1
            return ServerHealthChecker.CheckSummary(checkedCount: 1, skippedCount: 0)
        }

        await coordinator.handleObservedNetworkStateForTesting(.offline)
        await coordinator.awaitHealthRefreshForTesting()

        now = now.addingTimeInterval(31)
        await coordinator.handleObservedNetworkStateForTesting(.online(.wifi))
        await coordinator.awaitHealthRefreshForTesting()

        now = now.addingTimeInterval(5)
        await coordinator.handleObservedNetworkStateForTesting(.offline)
        await coordinator.awaitHealthRefreshForTesting()
        await coordinator.handleObservedNetworkStateForTesting(.online(.cellular))
        await coordinator.awaitHealthRefreshForTesting()

        XCTAssertEqual(healthRefreshCount, 1)
    }

    func testForegroundRefreshHonorsStalenessThreshold() async {
        let (coordinator, networkMonitor) = makeCoordinator()
        let now = Date(timeIntervalSince1970: 40_000)
        coordinator.nowProviderForTesting = { now }
        networkMonitor.injectNetworkStateForTesting(.online(.wifi), debounced: false)

        var healthRefreshCount = 0
        coordinator.healthCheckRunnerForTesting = { _, _ in
            healthRefreshCount += 1
            return ServerHealthChecker.CheckSummary(checkedCount: 1, skippedCount: 0)
        }

        coordinator.setLastHealthRefreshForTesting(now.addingTimeInterval(-30))
        await coordinator.handleAppWillEnterForeground()
        await coordinator.awaitHealthRefreshForTesting()

        XCTAssertEqual(healthRefreshCount, 0)

        coordinator.setLastHealthRefreshForTesting(now.addingTimeInterval(-61))
        await coordinator.handleAppWillEnterForeground()
        await coordinator.awaitHealthRefreshForTesting()

        XCTAssertEqual(healthRefreshCount, 1)
    }

    func testForegroundRefreshDefersDuringInteractivePlaybackLoad() async {
        let (coordinator, networkMonitor) = makeCoordinator()
        let now = Date(timeIntervalSince1970: 41_000)
        coordinator.nowProviderForTesting = { now }
        coordinator.shouldDeferForegroundHealthRefresh = { true }
        networkMonitor.injectNetworkStateForTesting(.online(.wifi), debounced: false)

        var healthRefreshCount = 0
        coordinator.healthCheckRunnerForTesting = { _, _ in
            healthRefreshCount += 1
            return ServerHealthChecker.CheckSummary(checkedCount: 1, skippedCount: 0)
        }

        coordinator.setLastHealthRefreshForTesting(now.addingTimeInterval(-120))
        await coordinator.handleAppWillEnterForeground()
        await coordinator.awaitHealthRefreshForTesting()

        XCTAssertEqual(healthRefreshCount, 0)
    }

    func testForegroundRefreshStillRunsWhenDeferredLoadStateIsTooStale() async {
        let (coordinator, networkMonitor) = makeCoordinator()
        let now = Date(timeIntervalSince1970: 42_000)
        coordinator.nowProviderForTesting = { now }
        coordinator.shouldDeferForegroundHealthRefresh = { true }
        networkMonitor.injectNetworkStateForTesting(.online(.wifi), debounced: false)

        var healthRefreshCount = 0
        coordinator.healthCheckRunnerForTesting = { _, _ in
            healthRefreshCount += 1
            return ServerHealthChecker.CheckSummary(checkedCount: 1, skippedCount: 0)
        }

        coordinator.setLastHealthRefreshForTesting(now.addingTimeInterval(-301))
        await coordinator.handleAppWillEnterForeground()
        await coordinator.awaitHealthRefreshForTesting()

        XCTAssertEqual(healthRefreshCount, 1)
    }

    func testOfflineTransitionUpdatesStateWithoutHealthRefresh() async {
        let (coordinator, _) = makeCoordinator()

        var healthRefreshCount = 0
        coordinator.healthCheckRunnerForTesting = { _, _ in
            healthRefreshCount += 1
            return ServerHealthChecker.CheckSummary(checkedCount: 1, skippedCount: 0)
        }

        await coordinator.handleObservedNetworkStateForTesting(.offline)
        await coordinator.awaitHealthRefreshForTesting()

        XCTAssertTrue(coordinator.isOffline)
        XCTAssertEqual(healthRefreshCount, 0)
    }

    func testInterfaceSwitchQueuesFollowupAfterReconnectHealthRefresh() async {
        let (coordinator, _) = makeCoordinator()
        var now = Date(timeIntervalSince1970: 50_000)
        coordinator.nowProviderForTesting = { now }

        var startedCount = 0
        coordinator.healthCheckRunnerForTesting = { _, keys in
            startedCount += 1
            try? await Task.sleep(nanoseconds: 80_000_000)
            return ServerHealthChecker.CheckSummary(checkedCount: keys.count, skippedCount: 0)
        }

        await coordinator.handleObservedNetworkStateForTesting(.offline)
        now = now.addingTimeInterval(31)
        await coordinator.handleObservedNetworkStateForTesting(.online(.wifi))
        await coordinator.handleObservedNetworkStateForTesting(.online(.cellular))
        await coordinator.awaitHealthRefreshForTesting()

        XCTAssertEqual(startedCount, 2)
    }

    func testStartupCoversInventoryPublishedJustBeforeHealthPass() async throws {
        let (coordinator, _) = makeCoordinator(initialState: .online(.wifi))
        let account = try XCTUnwrap(coordinator.accountManager.plexAccounts.first)
        coordinator.accountManager.removePlexAccount(id: account.id)
        await coordinator.awaitSourceConfigurationHealthRefreshForTesting()
        var invocations: [Set<String>] = []
        coordinator.healthCheckRunnerForTesting = { _, keys in
            invocations.append(keys)
            return .init(checkedCount: keys.count, skippedCount: 0)
        }
        coordinator.accountManager.addPlexAccount(account)
        await coordinator.performStartupHealthChecks()
        await coordinator.awaitSourceConfigurationHealthRefreshForTesting()
        XCTAssertEqual(invocations, [["account-1:server-1"]])
    }

    func testStartupHealthChecksCoalesceWithForegroundRefresh() async {
        let (coordinator, networkMonitor) = makeCoordinator()
        let now = Date(timeIntervalSince1970: 55_000)
        coordinator.nowProviderForTesting = { now }
        networkMonitor.injectNetworkStateForTesting(.online(.wifi), debounced: false)

        var healthRefreshCount = 0
        coordinator.healthCheckRunnerForTesting = { _, keys in
            healthRefreshCount += 1
            try? await Task.sleep(nanoseconds: 80_000_000)
            return ServerHealthChecker.CheckSummary(checkedCount: keys.count, skippedCount: 0)
        }

        let startupTask = Task {
            await coordinator.performStartupHealthChecks()
        }

        try? await Task.sleep(nanoseconds: 10_000_000)
        await coordinator.handleAppWillEnterForeground()
        await startupTask.value
        await coordinator.awaitHealthRefreshForTesting()

        XCTAssertEqual(healthRefreshCount, 1)
    }

    func testNewlyEnabledServerGetsFollowupAfterInflightHealthRefresh() async {
        let (coordinator, networkMonitor) = makeCoordinator()
        networkMonitor.injectNetworkStateForTesting(.online(.wifi), debounced: false)

        var invocations: [Set<String>] = []
        coordinator.healthCheckRunnerForTesting = { _, keys in
            invocations.append(keys)
            try? await Task.sleep(nanoseconds: 80_000_000)
            return ServerHealthChecker.CheckSummary(checkedCount: keys.count, skippedCount: 0)
        }

        await coordinator.handleAppWillEnterForeground()
        try? await Task.sleep(nanoseconds: 10_000_000)

        coordinator.accountManager.updatePlexAccount(PlexAccountConfig(
            id: "account-1",
            displayTitle: "tester",
            authToken: "auth",
            servers: [
                PlexServerConfig(
                    id: "server-1",
                    name: "Server",
                    url: "https://example.com",
                    token: "token",
                    libraries: [
                        PlexLibraryConfig(id: "lib-1", key: "1", title: "Music", isEnabled: true)
                    ]
                ),
                PlexServerConfig(
                    id: "server-2",
                    name: "Restored Server",
                    url: "https://restored.example.com",
                    token: "token",
                    libraries: [
                        PlexLibraryConfig(id: "lib-2", key: "2", title: "Music", isEnabled: true)
                    ]
                )
            ]
        ))
        await Task.yield()
        coordinator.accountManager.setAwaitingCloudSources(true)

        await coordinator.awaitSourceConfigurationHealthRefreshForTesting()

        XCTAssertEqual(invocations, [
            Set(["account-1:server-1"]),
            Set(["account-1:server-1", "account-1:server-2"])
        ])
    }

    func testPossiblyAvailableTreatsUnknownHealthAsPlayable() {
        let (coordinator, networkMonitor) = makeCoordinator()
        let sourceKey = "plex:account-1:server-1:lib-1"

        networkMonitor.injectNetworkStateForTesting(.online(.wifi), debounced: false)
        coordinator.serverHealthChecker.prepopulateUnknownStates()
        let resolver = TrackAvailabilityResolver(
            networkMonitor: networkMonitor,
            serverHealthChecker: coordinator.serverHealthChecker
        )
        let track = Track(
            id: "track-1",
            key: "/library/metadata/track-1",
            title: "Track",
            sourceCompositeKey: sourceKey
        )

        XCTAssertFalse(coordinator.isServerAvailable(sourceKey: sourceKey))
        XCTAssertTrue(coordinator.isServerPossiblyAvailable(sourceKey: sourceKey))
        XCTAssertEqual(resolver.availability(for: track), .available)
    }

    func testSyncPublishesOnlyMaterialLibraryChanges() async {
        let (coordinator, _) = makeCoordinator()
        let source = MusicSourceIdentifier(type: .plex, accountId: "account-1", serverId: "server-1", libraryId: "lib-1")
        let previousSyncDate = Date(timeIntervalSince1970: 1_000)

        coordinator.installSyncProviderForTesting(
            MockSyncProvider(
                sourceIdentifier: source,
                libraryResult: .success(LibraryBatch(queryStartedAt: Date())),
                playlistResult: .success(PlaylistHeaderList.writing(1))
            ),
            status: MusicSourceStatus(syncStatus: .lastSynced(previousSyncDate), connectionState: .connected(url: "https://example.com"))
        )

        await coordinator.sync(source: source)
        XCTAssertTrue(coordinator.lastContentChange?.affectsLibraryBrowse == false)
        XCTAssertTrue(coordinator.lastContentChange?.affectsPlaylists == true)

        coordinator.installSyncProviderForTesting(
            MockSyncProvider(
                sourceIdentifier: source,
                libraryResult: .success(.writing(tracks: 2)),
                playlistResult: .success(.writing())
            ),
            status: coordinator.sourceStatuses[source]
        )

        await coordinator.sync(source: source)

        XCTAssertEqual(coordinator.lastContentChange?.source, source)
        XCTAssertEqual(coordinator.lastContentChange?.libraryResult?.changedTracks, 2)
        XCTAssertTrue(coordinator.lastContentChange?.affectsLibraryBrowse == true)
    }

    func testConcurrentFullSyncEntrypointsShareOneSourceOperation() async throws {
        let (coordinator, _) = makeCoordinator()
        let source = MusicSourceIdentifier(
            type: .plex,
            accountId: "account-1",
            serverId: "server-1",
            libraryId: "1"
        )
        let probe = SyncInvocationProbe()
        coordinator.installSyncProviderForTesting(
            MockSyncProvider(sourceIdentifier: source, invocationProbe: probe),
            status: MusicSourceStatus(connectionState: .connected(url: "https://example.com"))
        )

        let allSourcesTask = Task { await coordinator.syncAll() }
        try await waitForLibraryCall(in: probe)
        let singleSourceTask = Task { await coordinator.sync(source: source) }
        try await Task.sleep(nanoseconds: 30_000_000)

        let concurrentCounts = await probe.counts()
        XCTAssertEqual(concurrentCounts.libraryCalls, 1)

        await probe.release()
        await allSourcesTask.value
        let outcome = await singleSourceTask.value
        let finalCounts = await probe.counts()
        XCTAssertEqual(outcome, .success)
        XCTAssertEqual(finalCounts.libraryCalls, 1)
    }

    func testUnchangedProviderRefreshDoesNotInvalidateSourceSync() async throws {
        let (coordinator, _) = makeCoordinator()
        let source = MusicSourceIdentifier(
            type: .plex,
            accountId: "account-1",
            serverId: "server-1",
            libraryId: "1"
        )
        let probe = SyncInvocationProbe()
        coordinator.installSyncProviderForTesting(
            MockSyncProvider(sourceIdentifier: source, invocationProbe: probe),
            status: MusicSourceStatus(connectionState: .connected(url: "https://example.com"))
        )

        let syncTask = Task { await coordinator.sync(source: source) }
        try await waitForLibraryCall(in: probe)
        coordinator.refreshProviders()
        await probe.release()

        let outcome = await syncTask.value
        XCTAssertEqual(outcome, .success)
        guard case .lastSynced = coordinator.sourceStatuses[source]?.syncStatus else {
            return XCTFail("Expected unchanged source work to complete")
        }
    }

    func testSourceCleanupCancelsActiveSourceSyncBeforePurging() async throws {
        let (coordinator, _) = makeCoordinator()
        let source = MusicSourceIdentifier(
            type: .plex,
            accountId: "account-1",
            serverId: "server-1",
            libraryId: "1"
        )
        let probe = SyncInvocationProbe()
        coordinator.installSyncProviderForTesting(
            MockSyncProvider(sourceIdentifier: source, invocationProbe: probe),
            status: MusicSourceStatus(connectionState: .connected(url: "https://example.com"))
        )

        let syncTask = Task { await coordinator.sync(source: source) }
        try await waitForLibraryCall(in: probe)
        coordinator.accountManager.removeMusicSource(source)

        let cleanupSucceeded = await coordinator.cleanupRemovedSource(source)
        _ = await syncTask.value
        let counts = await probe.counts()
        XCTAssertTrue(cleanupSucceeded)
        XCTAssertEqual(counts.libraryCalls, 1)
        XCTAssertEqual(counts.cancellations, 1)
        XCTAssertNil(coordinator.sourceStatuses[source])
    }

    func testUnavailableSourceSyncPublishesObservableError() async {
        let (coordinator, _) = makeCoordinator()
        let source = MusicSourceIdentifier(
            type: .plex,
            accountId: "account-1",
            serverId: "server-1",
            libraryId: "1"
        )
        let expectedMessage = "The music source is unavailable. Please try again."

        let outcome = await coordinator.sync(source: source)

        XCTAssertEqual(outcome, .failure(message: expectedMessage))
        guard case .error(let message) = coordinator.sourceStatuses[source]?.syncStatus else {
            return XCTFail("Expected an observable source error")
        }
        XCTAssertEqual(message, expectedMessage)
    }

    func testCancellationRestoresPreviousStatusInsteadOfPublishingError() async {
        let (coordinator, _) = makeCoordinator()
        let source = MusicSourceIdentifier(type: .plex, accountId: "account-1", serverId: "server-1", libraryId: "lib-1")
        let previousSyncDate = Date(timeIntervalSince1970: 2_000)

        coordinator.installSyncProviderForTesting(
            MockSyncProvider(
                sourceIdentifier: source,
                libraryResult: .failure(CancellationError())
            ),
            status: MusicSourceStatus(syncStatus: .lastSynced(previousSyncDate), connectionState: .connected(url: "https://example.com"))
        )

        await coordinator.sync(source: source)

        guard let status = coordinator.sourceStatuses[source] else {
            return XCTFail("Missing source status after cancelled sync")
        }

        XCTAssertEqual(status.connectionState, .connected(url: "https://example.com"))
        XCTAssertEqual(status.syncStatus, .lastSynced(previousSyncDate))
    }

    func testIncrementalSyncFallsBackToFullSyncWhenNoPreviousSyncExists() async {
        let (coordinator, _) = makeCoordinator()
        let source = MusicSourceIdentifier(type: .plex, accountId: "account-1", serverId: "server-1", libraryId: "lib-1")

        coordinator.installSyncProviderForTesting(
            MockSyncProvider(
                sourceIdentifier: source,
                libraryResult: .success(.writing(albums: 1)),
                playlistResult: .success(PlaylistHeaderList.writing(1))
            ),
            status: MusicSourceStatus(syncStatus: .idle, connectionState: .connected(url: "https://example.com"))
        )

        await coordinator.syncIncremental(source: source)

        XCTAssertEqual(coordinator.lastContentChange?.source, source)
        XCTAssertEqual(coordinator.lastContentChange?.libraryResult?.changedAlbums, 1)
        XCTAssertTrue(coordinator.lastContentChange?.affectsPlaylists == true)
    }

    private func waitForLibraryCall(in probe: SyncInvocationProbe) async throws {
        let deadline = Date().addingTimeInterval(2)
        while Date() < deadline {
            guard await probe.counts().libraryCalls == 0 else { break }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        let counts = await probe.counts()
        XCTAssertEqual(counts.libraryCalls, 1)
    }
}

@MainActor
final class ServerHealthCheckerCachePolicyTests: XCTestCase {
    private func makeAccountManager(session: URLSession) -> AccountManager {
        let accountManager = AccountManager(keychain: TestKeychain(), urlSession: session)
        accountManager.addPlexAccount(
            PlexAccountConfig(
                id: "account-1",
                displayTitle: "tester",
                authToken: "auth",
                servers: [
                    PlexServerConfig(
                        id: "server-1",
                        name: "Server",
                        url: "https://example.com",
                        connections: [
                            PlexConnectionConfig(
                                uri: "https://example.com",
                                local: false,
                                relay: false,
                                protocol: "https"
                            )
                        ],
                        token: "token",
                        libraries: [
                            PlexLibraryConfig(id: "lib-1", key: "1", title: "Music", isEnabled: true)
                        ]
                    )
                ]
            )
        )
        return accountManager
    }

    func testAvailableAndUnavailableChecksHonorTheirRefreshTTL() async {
        for available in [false, true] {
            let fixture = AccountConnectionFixture { request in
                if !available { throw URLError(.cannotConnectToHost) }
                return AccountConnectionFixture.sectionsResponse(request)
            }
            defer { fixture.close() }
            var now = Date(timeIntervalSince1970: 1_000)
            let checker = ServerHealthChecker(
                accountManager: makeAccountManager(session: fixture.session),
                cacheTTL: 120, unavailableCacheTTL: 10, nowProvider: { now }
            )
            let first = await checker.checkServer(accountId: "account-1", serverId: "server-1", forceRefresh: false)
            XCTAssertEqual(first.isAvailable, available)
            let firstProbeCount = fixture.requests.filter { $0.url?.path == "/identity" }.count
            XCTAssertGreaterThan(firstProbeCount, 0)

            now = now.addingTimeInterval(available ? 119 : 9)
            _ = await checker.checkServer(accountId: "account-1", serverId: "server-1", forceRefresh: false)
            XCTAssertEqual(fixture.requests.filter { $0.url?.path == "/identity" }.count, firstProbeCount)

            now = now.addingTimeInterval(2)
            _ = await checker.checkServer(accountId: "account-1", serverId: "server-1", forceRefresh: false)
            XCTAssertGreaterThan(fixture.requests.filter { $0.url?.path == "/identity" }.count, firstProbeCount)
        }
    }

    func testWebSocketHealthySignalExtendsCachedHealthWithoutProbing() async throws {
        let fixture = AccountConnectionFixture()
        defer { fixture.close() }
        let accountManager = makeAccountManager(session: fixture.session)
        var now = Date(timeIntervalSince1970: 1_000)
        let checker = ServerHealthChecker(
            accountManager: accountManager,
            cacheTTL: 120,
            unavailableCacheTTL: 10,
            nowProvider: { now }
        )

        _ = await checker.checkServer(accountId: "account-1", serverId: "server-1", forceRefresh: false)
        let firstProbeCount = fixture.requests.filter { $0.url?.path == "/identity" }.count
        XCTAssertGreaterThan(firstProbeCount, 0)

        now = now.addingTimeInterval(100)
        let client = try XCTUnwrap(accountManager.makeAPIClient(accountId: "account-1", serverId: "server-1"))
        let snapshot = await client.currentConnectionSnapshot()
        await client.recordServerActivity(expectedRevision: snapshot.revision, expectedRoutingGeneration: snapshot.routingGeneration)
        await checker.markServerHealthy(accountId: "account-1", serverId: "server-1")

        now = now.addingTimeInterval(100)
        _ = await checker.checkServer(accountId: "account-1", serverId: "server-1", forceRefresh: false)

        XCTAssertEqual(fixture.requests.filter { $0.url?.path == "/identity" }.count, firstProbeCount)
    }

    func testWebSocketHealthAfterRoutingResetMakesArtworkAvailableWithoutNetworkStateChange() async throws {
        let fixture = AccountConnectionFixture()
        defer { fixture.close() }
        let accountManager = makeAccountManager(session: fixture.session)
        let monitor = NetworkMonitor(defaults: .isolated())
        monitor.injectNetworkStateForTesting(.online(.wifi), debounced: false)
        let checker = ServerHealthChecker(accountManager: accountManager, networkMonitor: monitor)
        let stack = CoreDataStack.inMemory()
        let changes = LibraryChanges()
        let sync = SyncCoordinator(
            accountManager: accountManager,
            libraryRepository: LibraryRepository(coreDataStack: stack),
            playlistRepository: PlaylistRepository(coreDataStack: stack),
            artworkDownloadManager: EmptyArtworkDownloadManager(),
            networkMonitor: monitor,
            serverHealthChecker: checker,
            libraryChanges: changes
        )
        let sourceKey = "plex:account-1:server-1:1"
        _ = await checker.checkServer(accountId: "account-1", serverId: "server-1")
        XCTAssertTrue(sync.isServerAvailable(sourceKey: sourceKey))

        accountManager.networkConditionsDidChange()
        let client = try XCTUnwrap(accountManager.makeAPIClient(accountId: "account-1", serverId: "server-1"))
        let snapshot = await client.currentConnectionSnapshot()
        let deadline = Date().addingTimeInterval(2)
        while sync.isServerAvailable(sourceKey: sourceKey), Date() < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(checker.getServerState(accountId: "account-1", serverId: "server-1"), .unknown)

        let recovered = expectation(description: "Artwork retry signaled")
        let events = changes.events([.artworkServersAvailable])
        let listener = Task {
            for await _ in events {
                recovered.fulfill()
                break
            }
        }
        defer { listener.cancel() }
        await client.recordServerActivity(
            expectedRevision: snapshot.revision, expectedRoutingGeneration: snapshot.routingGeneration)
        await checker.markServerHealthy(accountId: "account-1", serverId: "server-1")

        await fulfillment(of: [recovered], timeout: 2)
        XCTAssertTrue(sync.isServerAvailable(sourceKey: sourceKey))
        XCTAssertEqual(monitor.networkState, .online(.wifi))
    }
}
