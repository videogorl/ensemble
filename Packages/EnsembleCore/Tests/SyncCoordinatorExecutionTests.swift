import XCTest
import CoreData
import EnsembleAPI
import EnsemblePersistence
@testable import EnsembleCore

private let asyncWaitLimit = Duration.seconds(5)

private final class BoundedContinuation<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Value, Never>?

    init(_ continuation: CheckedContinuation<Value, Never>, valueAfterLimit: Value) {
        self.continuation = continuation
        Task { [weak self] in
            try? await Task.sleep(for: asyncWaitLimit)
            self?.resume(returning: valueAfterLimit)
        }
    }

    func resume(returning value: Value) {
        let pending = lock.withLock {
            defer { continuation = nil }
            return continuation
        }
        pending?.resume(returning: value)
    }
}

@MainActor
final class SyncCoordinatorExecutionTests: XCTestCase {
    private enum TestError: LocalizedError {
        case unused
        case playlistSync

        var errorDescription: String? {
            switch self {
            case .unused: "Unused test error."
            case .playlistSync: "Apple Music playlist body failed."
            }
        }
    }

    private actor EventRecorder {
        private var events: [String] = []

        func record(_ event: String) {
            events.append(event)
        }

        func snapshot() -> [String] {
            events
        }
    }

    private actor AsyncGate {
        private var didEnter = false
        private var isReleased = false
        private var entryWaiters: [BoundedContinuation<Bool>] = []
        private var releaseWaiters: [BoundedContinuation<Bool>] = []

        func enterAndWait() async {
            didEnter = true
            entryWaiters.forEach { $0.resume(returning: true) }
            entryWaiters.removeAll()
            guard !isReleased else { return }
            _ = await withCheckedContinuation { releaseWaiters.append(BoundedContinuation($0, valueAfterLimit: false)) }
        }

        func waitUntilEntered(file: StaticString = #filePath, line: UInt = #line) async {
            guard !didEnter else { return }
            let entered = await withCheckedContinuation {
                entryWaiters.append(BoundedContinuation($0, valueAfterLimit: false))
            }
            XCTAssertTrue(entered, "The gated work did not start within \(asyncWaitLimit)", file: file, line: line)
        }

        func release() {
            isReleased = true
            releaseWaiters.forEach { $0.resume(returning: true) }
            releaseWaiters.removeAll()
        }
    }

    private final class RecordingProvider: MusicSourceConnector, @unchecked Sendable {
        let sourceIdentifier: MusicSourceIdentifier
        private let recorder: EventRecorder
        private let fetchLibraryHandler: (@Sendable (LibrarySyncPlan) async throws -> LibraryBatch)?
        private let playlistListHandler: (@Sendable () async throws -> PlaylistHeaderList)?
        private(set) var lastIncrementalSince: TimeInterval?

        init(
            sourceIdentifier: MusicSourceIdentifier,
            recorder: EventRecorder,
            fetchLibraryHandler: (@Sendable (LibrarySyncPlan) async throws -> LibraryBatch)? = nil,
            playlistListHandler: (@Sendable () async throws -> PlaylistHeaderList)? = nil
        ) {
            self.sourceIdentifier = sourceIdentifier
            self.recorder = recorder
            self.fetchLibraryHandler = fetchLibraryHandler
            self.playlistListHandler = playlistListHandler
        }

        func fetchLibrary(plan: LibrarySyncPlan) async throws -> LibraryBatch {
            if let since = plan.since { lastIncrementalSince = since.timeIntervalSince1970 }
            await recorder.record(plan.since == nil ? "library" : "library-incremental")
            if let fetchLibraryHandler { return try await fetchLibraryHandler(plan) }
            return .writing(albums: 1)
        }

        func fetchPlaylistHeaders() async throws -> PlaylistHeaderList {
            await recorder.record("playlists")
            if let playlistListHandler { return try await playlistListHandler() }
            return .writing()
        }

        func fetchPlaylistBodies(for headers: [PlaylistUpsertInput]) async throws -> [PlaylistEntry] { [] }

        func getStreamURL(
            for trackRatingKey: String,
            trackStreamKey: String?,
            quality: StreamingQuality,
            metadataDurationSeconds: Double?
        ) async throws -> StreamResolution {
            throw TestError.unused
        }

        func getArtworkURL(path: String?, size: Int) async throws -> URL? {
            URL(string: "https://example.com\(path ?? "/artwork")")
        }

        func rateTrack(ratingKey: String, rating: Int?) async throws {}
        func reportTimeline(ratingKey: String, key: String, state: String, time: Int, duration: Int) async throws {}
        func scrobble(ratingKey: String) async throws {}
        func getAlbumTracks(albumKey: String) async throws -> [Track] { [] }
        func getArtistAlbums(artistKey: String) async throws -> [Album] { [] }
        func getArtistTracks(artistKey: String) async throws -> [Track] { [] }
    }

    func testSourcePersistenceFenceDrainsWorkAndBlocksUntilCleanupFinishes() async throws {
        let fence = SourcePersistenceFence()
        let sourceKey = "plex:account:server:library"
        let activeLease = try XCTUnwrap(fence.begin(sourceKey: sourceKey))
        var cleanupEntered = false

        let cleanupTask = Task { @MainActor in
            await fence.beginCleanup(sourceKey: sourceKey)
            cleanupEntered = true
        }
        for _ in 0..<5 { await Task.yield() }
        XCTAssertFalse(cleanupEntered)
        XCTAssertNil(fence.begin(sourceKey: sourceKey))

        fence.finish(activeLease)
        await value(of: cleanupTask)
        XCTAssertTrue(cleanupEntered)
        XCTAssertNil(
            fence.begin(sourceKey: sourceKey),
            "Cleanup keeps rejecting same-key work while its final purge is running"
        )

        fence.finishCleanup(sourceKey: sourceKey)
        let readdedLease = try XCTUnwrap(fence.begin(sourceKey: sourceKey))
        fence.finish(readdedLease)
    }

    func testServerCleanupFenceDrainsAndBlocksLibraryWork() async throws {
        let fence = SourcePersistenceFence()
        let serverKey = "plex:account:server"
        let libraryKey = "\(serverKey):library"
        let activeLease = try XCTUnwrap(fence.begin(sourceKey: libraryKey))
        var cleanupEntered = false

        let cleanupTask = Task { @MainActor in
            await fence.beginCleanup(sourceKey: serverKey)
            cleanupEntered = true
        }
        for _ in 0..<5 { await Task.yield() }
        XCTAssertFalse(cleanupEntered)
        XCTAssertNil(fence.begin(sourceKey: libraryKey))

        fence.finish(activeLease)
        await value(of: cleanupTask)
        XCTAssertTrue(cleanupEntered)
        XCTAssertNil(fence.begin(sourceKey: libraryKey))

        fence.finishCleanup(sourceKey: serverKey)
        let restoredLease = try XCTUnwrap(fence.begin(sourceKey: libraryKey))
        fence.finish(restoredLease)
    }

    private final class NotificationCounter: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        func increment() { lock.withLock { value += 1 } }
        var count: Int { lock.withLock { value } }
    }

    private final class RecordingArtworkDownloadManager: ArtworkDownloadManagerProtocol, @unchecked Sendable {
        let recorder: EventRecorder
        init(recorder: EventRecorder) { self.recorder = recorder }
        func getLocalArtworkPath(for album: CDAlbum) async throws -> String? { nil }
        func getLocalArtworkPath(for artist: CDArtist) async throws -> String? { nil }
        func getLocalArtworkPath(for playlist: CDPlaylist) async throws -> String? { nil }
        func downloadAndCacheArtwork(from url: URL, ratingKey: String, type: ArtworkType) async throws {}
        func downloadAndCacheArtwork(from url: URL, identity: ArtworkIdentity) async throws {
            await recorder.record("cache-\(identity.type.rawValue)-\(identity.sourcePath ?? "")")
        }
        func deleteArtwork(ratingKey: String, type: ArtworkType) {}
        func deleteArtwork(forRatingKeys ratingKeys: Set<String>) {}
        func clearArtworkCache() async throws {}
        func getArtworkCacheSize() async throws -> Int64 { 0 }
    }

    private final class GatedCursorRepository: SyncCursorRepositoryProtocol, @unchecked Sendable {
        let repository: SyncCursorRepository
        let gate: AsyncGate
        init(stack: CoreDataStack, gate: AsyncGate) {
            repository = SyncCursorRepository(coreDataStack: stack)
            self.gate = gate
        }
        func fetchCursor(scopeKey: String, scopeType: SyncCursorScopeType) async throws -> SyncCursorRecord? {
            try await repository.fetchCursor(scopeKey: scopeKey, scopeType: scopeType)
        }
        func recordIncrementalSync(scopeKey: String, scopeType: SyncCursorScopeType, at date: Date) async throws {
            try await repository.recordIncrementalSync(scopeKey: scopeKey, scopeType: scopeType, at: date)
        }
        func recordInventorySync(scopeKey: String, scopeType: SyncCursorScopeType, at date: Date) async throws {
            try await repository.recordInventorySync(scopeKey: scopeKey, scopeType: scopeType, at: date)
        }
        func recordFullSync(scopeKey: String, scopeType: SyncCursorScopeType, at date: Date) async throws {
            try await repository.recordFullSync(scopeKey: scopeKey, scopeType: scopeType, at: date)
        }
        func recordFullRead(scopeKey: String, scopeType: SyncCursorScopeType, at date: Date) async throws {
            try await repository.recordFullRead(scopeKey: scopeKey, scopeType: scopeType, at: date)
        }
        func invalidateInventorySync(scopeKey: String, scopeType: SyncCursorScopeType) async throws {
            try await repository.invalidateInventorySync(scopeKey: scopeKey, scopeType: scopeType)
        }
        func recordScopeValue(scopeKey: String, scopeType: SyncCursorScopeType, value: String) async throws {
            try await repository.recordScopeValue(scopeKey: scopeKey, scopeType: scopeType, value: value)
        }
        func deleteCursor(scopeKey: String, scopeType: SyncCursorScopeType) async throws {
            await gate.enterAndWait()
            try await repository.deleteCursor(scopeKey: scopeKey, scopeType: scopeType)
        }
    }

    func testSuccessfulSyncRequestsSiriRebuildOnlyForMaterialChanges() async throws {
        for incremental in [false, true] {
            let stack = CoreDataStack.inMemory()
            let source = makeSourceIdentifier()
            let libraryChanges = LibraryChanges()
            let coordinator = makeCoordinator(stack: stack, sources: [source], libraryChanges: libraryChanges)
            try await recordPreviousSync(stack: stack, source: source)
            let counter = NotificationCounter()
            let catalogChanges = libraryChanges.events([.catalogChanged])
            let listener = Task { for await _ in catalogChanges { counter.increment() } }
            defer { listener.cancel() }
            let recorder = EventRecorder()
            let noOp = RecordingProvider(
                sourceIdentifier: source, recorder: recorder,
                fetchLibraryHandler: { _ in LibraryBatch(queryStartedAt: Date()) }
            )
            coordinator.setSyncProvidersForTesting([source.compositeKey: noOp])
            if incremental { await coordinator.syncIncremental(source: source) }
            else { _ = await coordinator.sync(source: source) }
            await waitUntil { counter.count == 0 }
            XCTAssertEqual(counter.count, 0)
            XCTAssertNil(coordinator.lastContentChange)

            let changed = RecordingProvider(
                sourceIdentifier: source, recorder: recorder,
                fetchLibraryHandler: { _ in .writing(tracks: 1) }
            )
            coordinator.setSyncProvidersForTesting([source.compositeKey: changed])
            if incremental { await coordinator.syncIncremental(source: source) }
            else { _ = await coordinator.sync(source: source) }
            await waitUntil { counter.count == 1 }
            XCTAssertEqual(counter.count, 1)
            XCTAssertEqual(coordinator.lastContentChange?.source, source)
            XCTAssertEqual(coordinator.lastContentChange?.libraryResult?.changedTracks, 1)
        }
    }

    /// lastSyncedAt is stamped when a sync finishes; changes made while it ran
    /// must fall inside the next window, which starts at that sync's query start.
    func testIncrementalSyncWindowStartsAtThePreviousQueryStart() async throws {
        let stack = CoreDataStack.inMemory()
        let source = makeSourceIdentifier()
        let cursors = SyncCursorRepository(coreDataStack: stack)
        let coordinator = makeCoordinator(stack: stack, sources: [source], cursors: cursors)
        try await recordPreviousSync(stack: stack, source: source)
        let queryStartedAt = Date().addingTimeInterval(-600)
        try await cursors.recordIncrementalSync(scopeKey: source.compositeKey, scopeType: .library, at: queryStartedAt)
        let provider = RecordingProvider(
            sourceIdentifier: source, recorder: EventRecorder(),
            fetchLibraryHandler: { _ in LibraryBatch(queryStartedAt: Date()) }
        )
        coordinator.setSyncProvidersForTesting([source.compositeKey: provider])

        await coordinator.syncIncremental(source: source)

        let since = try XCTUnwrap(provider.lastIncrementalSince)
        XCTAssertEqual(since, queryStartedAt.timeIntervalSince1970 - 5, accuracy: 1)
    }

    /// Removing a source clears its rows and library cursor, whatever its type, and no other source's.
    func testSourceRemovalClearsRowsAndCursorsForThatSourceOnly() async throws {
        for (removed, retained) in [(MusicSourceIdentifier.appleMusic, makeSourceIdentifier()), (makeSourceIdentifier(), MusicSourceIdentifier.appleMusic)] {
            let stack = CoreDataStack.inMemory()
            let library = LibraryRepository(coreDataStack: stack)
            let cursors = SyncCursorRepository(coreDataStack: stack)
            // The removed source is not configured (another Plex library keeps the configuration
            // authoritative), so removing it is a real removal.
            let configured = MusicSourceIdentifier(type: .plex, accountId: "account-1", serverId: "server-1", libraryId: "other")
            let coordinator = makeCoordinator(stack: stack, sources: retained.type == .plex ? [retained, configured] : [configured], cursors: cursors)
            for source in [removed, retained] {
                try await recordPreviousSync(stack: stack, source: source)
                try await library.batchUpsertAlbums(albumInputs(thumb: "/album"), sourceCompositeKey: source.compositeKey)
                try await cursors.recordFullSync(scopeKey: source.compositeKey, scopeType: .library, at: Date())
            }

            let cleaned = await coordinator.cleanupRemovedSource(removed)

            XCTAssertTrue(cleaned)
            let removedCursor = try await cursors.fetchCursor(scopeKey: removed.compositeKey, scopeType: .library)
            let retainedCursor = try await cursors.fetchCursor(scopeKey: retained.compositeKey, scopeType: .library)
            XCTAssertNil(removedCursor, "\(removed.type) cursor cleared")
            XCTAssertNotNil(retainedCursor, "\(retained.type) cursor kept")
            let removedAlbums = try await library.fetchAlbumSyncMetadata(forSource: removed.compositeKey)
            let retainedAlbums = try await library.fetchAlbumSyncMetadata(forSource: retained.compositeKey)
            XCTAssertTrue(removedAlbums.isEmpty)
            XCTAssertEqual(retainedAlbums.count, 2)
        }
    }

    /// A playlist whose body was needed but not read keeps the pass from reporting success, so a caller
    /// that tracks completion (background recovery) keeps the source pending; what was read stays committed.
    func testAPlaylistBodyThatCouldNotBeReadMakesTheSyncPartial() async throws {
        let stack = CoreDataStack.inMemory()
        let source = makeSourceIdentifier()
        let coordinator = makeCoordinator(stack: stack, sources: [source])
        let header = PlaylistUpsertInput(
            ratingKey: "p1", key: "/playlists/p1", title: "Unread", summary: nil, compositePath: nil, isSmart: false,
            duration: nil, trackCount: 3, dateAdded: nil, dateModified: Date(timeIntervalSince1970: 100), lastPlayed: nil
        )
        let provider = RecordingProvider(
            sourceIdentifier: source, recorder: EventRecorder(),
            playlistListHandler: { PlaylistHeaderList(headers: [header], inventory: nil, queryStartedAt: Date()) }
        )
        coordinator.installSyncProviderForTesting(provider, status: nil)

        let outcome = await coordinator.sync(source: source)

        guard case .partial = outcome else { return XCTFail("expected a partial outcome, got \(outcome)") }
        XCTAssertEqual(coordinator.lastContentChange?.playlistResult?.unresolvedPlaylists, ["p1"])
        let states = try await PlaylistRepository(coreDataStack: stack).fetchPlaylistSyncStates(
            forSource: MediaSourceIdentity.playlistScopeKey(from: source.compositeKey) ?? ""
        )
        XCTAssertEqual(states["p1"]?.title, "Unread", "the header was committed")
        XCTAssertNil(states["p1"]?.dateModified, "with no date, so the next pass reads its body")
        if case .lastSynced = coordinator.sourceStatuses[source]?.syncStatus {} else { XCTFail("the committed pass is a last sync") }
    }

    func testPlaylistFailurePreservesCommittedLibraryAndTruthfulStatus() async throws {
        for incremental in [false, true] {
            for cancelled in [false, true] {
                let stack = CoreDataStack.inMemory()
                let source = makeSourceIdentifier()
                let previousDate = Date(timeIntervalSince1970: 1000)
                let previousStatus = MusicSourceStatus(syncStatus: .lastSynced(previousDate), connectionState: .connected(url: "https://example.com"))
                let libraryChanges = LibraryChanges()
                let coordinator = makeCoordinator(stack: stack, sources: [source], libraryChanges: libraryChanges)
                try await recordPreviousSync(stack: stack, source: source)
                let libraryCommit: @Sendable (LibrarySyncPlan) async throws -> LibraryBatch = { _ in
                    LibraryBatch(albums: self.albumInputs(thumb: "/album/committed"), queryStartedAt: Date())
                }
                let provider = RecordingProvider(
                    sourceIdentifier: source, recorder: EventRecorder(),
                    fetchLibraryHandler: libraryCommit,
                    playlistListHandler: {
                        if cancelled { throw CancellationError() }
                        throw TestError.playlistSync
                    }
                )
                coordinator.installSyncProviderForTesting(provider, status: previousStatus)
                let counter = NotificationCounter()
                let catalogChanges = libraryChanges.events([.catalogChanged])
                let listener = Task { for await _ in catalogChanges { counter.increment() } }
                defer { listener.cancel() }
                if incremental { await coordinator.syncIncremental(source: source) }
                else {
                    let outcome = await coordinator.sync(source: source)
                    XCTAssertEqual(outcome, .failure(message: cancelled ? "Sync was cancelled." : TestError.playlistSync.localizedDescription))
                }
                XCTAssertEqual(coordinator.lastContentChange?.libraryResult?.changedAlbums, 2)
                XCTAssertNil(coordinator.lastContentChange?.playlistResult)
                await waitUntil { counter.count == 1 }
                XCTAssertEqual(counter.count, 1)
                let albums = try await LibraryRepository(coreDataStack: stack).fetchAlbums(forSource: source.compositeKey)
                XCTAssertEqual(Set(albums.map(\.ratingKey)), ["album-old", "album-new"])
                if cancelled { XCTAssertEqual(coordinator.sourceStatuses[source]?.syncStatus, previousStatus.syncStatus) }
                else { XCTAssertEqual(coordinator.sourceStatuses[source]?.syncStatus, .error(TestError.playlistSync.localizedDescription)) }
            }
        }
    }

    func testDelayedOldProviderCompletionIsDiscardedAfterSameKeyReplacement() async {
        for source in [makeSourceIdentifier(), .appleMusic] {
            let recorder = EventRecorder()
            let gate = AsyncGate()
            let coordinator = makeCoordinator(sources: [source])
            let old = RecordingProvider(
                sourceIdentifier: source, recorder: recorder,
                fetchLibraryHandler: { _ in
                    await gate.enterAndWait()
                    return .writing(albums: 1)
                }
            )
            coordinator.setSyncProvidersForTesting([source.compositeKey: old])
            let task = Task { await coordinator.sync(source: source) }
            await gate.waitUntilEntered()
            let replacement = RecordingProvider(sourceIdentifier: source, recorder: EventRecorder())
            coordinator.setSyncProvidersForTesting([source.compositeKey: replacement])
            await gate.release()
            let outcome = await value(of: task)
            XCTAssertEqual(outcome, .failure(message: "The music source changed while syncing. Please try again."))
            XCTAssertNil(coordinator.lastContentChange)
            let events = await recorder.snapshot()
            XCTAssertEqual(events, ["library"])
        }
    }

    func testStartupKeepsCapturedProviderAcrossHealthAndFallback() async throws {
        for hasPreviousSync in [false, true] {
            let stack = CoreDataStack.inMemory()
            let source = makeSourceIdentifier()
            let coordinator = makeCoordinator(stack: stack, sources: [source])
            if hasPreviousSync { try await recordPreviousSync(stack: stack, source: source) }
            let recorder = EventRecorder()
            let old = RecordingProvider(sourceIdentifier: source, recorder: recorder)
            coordinator.setSyncProvidersForTesting([source.compositeKey: old])
            let healthGate = AsyncGate()
            coordinator.healthCheckRunnerForTesting = { _, _ in
                await healthGate.enterAndWait()
                return ServerHealthChecker.CheckSummary(checkedCount: 1, skippedCount: 0)
            }
            let task = Task { await coordinator.performStartupSync() }
            await healthGate.waitUntilEntered()
            coordinator.setSyncProvidersForTesting([
                source.compositeKey: RecordingProvider(sourceIdentifier: source, recorder: recorder)
            ])
            await healthGate.release()
            await value(of: task)
            let events = await recorder.snapshot()
            XCTAssertTrue(events.isEmpty)
            XCTAssertEqual(coordinator.sourceStatuses[source]?.syncStatus, .error("The music source changed while syncing. Please try again."))
        }
    }

    func testDeferredStartupWaitsThroughTargetedCheckAndUsesReenabledProvider() async {
        let source = makeSourceIdentifier()
        let other = MusicSourceIdentifier(
            type: .plex, accountId: source.accountId, serverId: "server-2", libraryId: "library-2")
        let coordinator = makeCoordinator(sources: [source, other])
        let checker = coordinator.serverHealthChecker
        func setState(_ state: ServerConnectionState, for target: MusicSourceIdentifier) {
            checker.setServerStateForTesting(state, accountId: target.accountId, serverId: target.serverId)
        }
        let old = EventRecorder()
        let gate = AsyncGate()
        let otherProvider = RecordingProvider(sourceIdentifier: other, recorder: EventRecorder()) { _ in
            await gate.enterAndWait()
            return .writing(albums: 1)
        }
        coordinator.setSyncProvidersForTesting([
            source.compositeKey: RecordingProvider(sourceIdentifier: source, recorder: old),
            other.compositeKey: otherProvider,
        ])
        setState(.offline, for: source)
        setState(.offline, for: other)
        await coordinator.performStartupSync()

        setState(.connecting, for: source)
        setState(.connected(url: "https://example.com"), for: other)
        await gate.waitUntilEntered()
        let attempts = await old.snapshot()
        XCTAssertTrue(attempts.isEmpty)
        setState(.offline, for: source)
        let recovered = expectation(description: "Replacement synced after recovery")
        coordinator.setSyncProvidersForTesting([other.compositeKey: otherProvider])
        coordinator.setSyncProvidersForTesting([
            source.compositeKey: RecordingProvider(sourceIdentifier: source, recorder: EventRecorder()) { _ in
                recovered.fulfill()
                return .writing(albums: 1)
            },
            other.compositeKey: otherProvider,
        ])
        await gate.release()
        setState(.connected(url: "https://example.com"), for: source)
        await fulfillment(of: [recovered], timeout: 5)
        let staleEvents = await old.snapshot()
        XCTAssertTrue(staleEvents.isEmpty)
    }

    func testStartupReconcilesOnlyPlexLibrariesWithExpiredFullReads() async throws {
        let stack = CoreDataStack.inMemory()
        let cursors = SyncCursorRepository(coreDataStack: stack)
        let fresh = makeSourceIdentifier()
        let stale = MusicSourceIdentifier(
            type: .plex, accountId: fresh.accountId, serverId: fresh.serverId, libraryId: "library-2")
        let coordinator = makeCoordinator(stack: stack, sources: [fresh, stale], cursors: cursors)
        let since = Date(timeIntervalSinceNow: -60)
        var providers: [String: RecordingProvider] = [:]
        for (source, hours) in [(fresh, 23), (stale, 25)] {
            let key = source.compositeKey
            try await recordPreviousSync(stack: stack, source: source)
            try await cursors.recordFullSync(scopeKey: key, scopeType: .library, at: since - Double(hours * 3600))
            try await cursors.recordIncrementalSync(scopeKey: key, scopeType: .library, at: since)
            providers[key] = RecordingProvider(sourceIdentifier: source, recorder: EventRecorder()) { plan in
                XCTAssertEqual(plan.inventoryDue, source == stale)
                XCTAssertEqual(plan.fullMetadataDue, source == stale)
                return LibraryBatch(queryStartedAt: Date())
            }
        }
        coordinator.setSyncProvidersForTesting(providers)
        await coordinator.performStartupSync()

        for source in [fresh, stale] {
            let start = try XCTUnwrap(providers[source.compositeKey]?.lastIncrementalSince)
            XCTAssertEqual(start, since.timeIntervalSince1970 - 5, accuracy: 1)
        }
    }

    func testMissedEventReconciliationFinishesBeforeProviderCapture() async throws {
        let stack = CoreDataStack.inMemory()
        let source = makeSourceIdentifier()
        let gate = AsyncGate()
        let cursors = GatedCursorRepository(stack: stack, gate: gate)
        let coordinator = makeCoordinator(stack: stack, sources: [source], cursors: cursors)
        let oldRecorder = EventRecorder()
        let newRecorder = EventRecorder()
        coordinator.setSyncProvidersForTesting([
            source.compositeKey: RecordingProvider(sourceIdentifier: source, recorder: oldRecorder)
        ])
        let task = Task { await coordinator.syncAllIncremental(reconcileMissedPlexEvents: true) }
        await gate.waitUntilEntered()
        coordinator.setSyncProvidersForTesting([
            source.compositeKey: RecordingProvider(sourceIdentifier: source, recorder: newRecorder)
        ])
        await gate.release()
        await value(of: task)
        let oldEvents = await oldRecorder.snapshot()
        let newEvents = await newRecorder.snapshot()
        XCTAssertTrue(oldEvents.isEmpty)
        XCTAssertEqual(newEvents.filter { $0 == "library" }.count, 1)
        XCTAssertEqual(newEvents.filter { $0 == "playlists" }.count, 1)
    }

    func testAllSourcePlaylistDeduplicationKeepsProviderAndAccountScope() async {
        let first = makeSourceIdentifier()
        let sibling = MusicSourceIdentifier(type: .plex, accountId: first.accountId, serverId: first.serverId, libraryId: "library-2")
        let otherAccount = MusicSourceIdentifier(type: .plex, accountId: "account-2", serverId: first.serverId, libraryId: first.libraryId)
        for incremental in [false, true] {
            for sources in [[first, sibling], [first, otherAccount], [first, .appleMusic]] {
                let coordinator = makeCoordinator(sources: sources)
                let recorder = EventRecorder()
                coordinator.setSyncProvidersForTesting(Dictionary(uniqueKeysWithValues: sources.map {
                    ($0.compositeKey, RecordingProvider(sourceIdentifier: $0, recorder: recorder))
                }))
                if incremental { await coordinator.syncAllIncremental() }
                else { await coordinator.syncAll() }
                let events = await recorder.snapshot()
                XCTAssertEqual(events.filter { $0 == "library" }.count, sources.count)
                XCTAssertEqual(events.filter { $0 == "playlists" }.count, sources == [first, sibling] ? 1 : 2)
                XCTAssertFalse(coordinator.isSyncing)
            }
        }
    }

    func testNativeReparentAndArtworkInvalidationsPrecedeRecaching() async throws {
        for incremental in [false, true] {
            let stack = CoreDataStack.inMemory()
            let source = makeSourceIdentifier()
            let library = LibraryRepository(coreDataStack: stack)
            let playlists = PlaylistRepository(coreDataStack: stack)
            try await library.batchUpsertAlbums(albumInputs(thumb: "/album/old"), sourceCompositeKey: source.compositeKey)
            try await library.batchUpsertTracks([trackInput(album: "album-old")], sourceCompositeKey: source.compositeKey)
            try await upsertPlaylist(in: playlists, source: source, path: "/playlist/old", modified: 1000)
            XCTAssertTrue(library.drainTrackReparentInfo().isEmpty)
            _ = library.drainArtworkInvalidationInfo()
            XCTAssertTrue(playlists.drainArtworkInvalidationInfo().isEmpty)
            let recorder = EventRecorder()
            let coordinator = makeCoordinator(
                stack: stack, sources: [source],
                library: library, playlists: playlists,
                artwork: RecordingArtworkDownloadManager(recorder: recorder)
            )
            try await recordPreviousSync(stack: stack, source: source)
            coordinator.onTrackAlbumChanged = { changes in
                XCTAssertEqual(changes.map(\.trackRatingKey), ["track"])
                await recorder.record("reparent")
            }
            coordinator.onArtworkMetadataChanged = { changes in
                for change in changes {
                    XCTAssertEqual(change.sourceCompositeKey, change.type == .playlist ? MediaSourceIdentity.serverSourceKey(for: source) : source.compositeKey)
                    await recorder.record("invalidate-\(change.type.rawValue)")
                }
            }
            let libraryUpdate: @Sendable (LibrarySyncPlan) async throws -> LibraryBatch = { _ in
                LibraryBatch(
                    albums: self.albumInputs(thumb: "/album/new"),
                    tracks: [self.trackInput(album: "album-new")],
                    queryStartedAt: Date()
                )
            }
            let playlistUpdate: @Sendable () async throws -> PlaylistHeaderList = {
                PlaylistHeaderList(
                    headers: [self.playlistHeader(path: "/playlist/new", modified: 1001)],
                    inventory: nil, queryStartedAt: Date()
                )
            }
            let provider = RecordingProvider(
                sourceIdentifier: source, recorder: recorder,
                fetchLibraryHandler: libraryUpdate,
                playlistListHandler: playlistUpdate
            )
            coordinator.setSyncProvidersForTesting([source.compositeKey: provider])
            if incremental { await coordinator.syncIncremental(source: source) }
            else { await coordinator.syncAll() }
            let events = await recorder.snapshot()
            let libraryPhase = try XCTUnwrap(events.firstIndex(of: incremental ? "library-incremental" : "library"))
            let playlistPhase = try XCTUnwrap(events.firstIndex(of: "playlists"))
            let reparent = try XCTUnwrap(events.firstIndex(of: "reparent"))
            let albumInvalidation = try XCTUnwrap(events.firstIndex(of: "invalidate-album"))
            let playlistInvalidation = try XCTUnwrap(events.firstIndex(of: "invalidate-playlist"))
            let albumCache = try XCTUnwrap(events.firstIndex(of: "cache-album-/album/new"))
            let playlistCache = try XCTUnwrap(events.firstIndex(of: "cache-playlist-/playlist/new"))
            XCTAssertLessThan(libraryPhase, reparent)
            XCTAssertLessThan(reparent, playlistPhase)
            XCTAssertLessThan(albumInvalidation, playlistPhase)
            XCTAssertLessThan(albumInvalidation, albumCache)
            XCTAssertLessThan(playlistPhase, playlistInvalidation)
            XCTAssertLessThan(playlistInvalidation, playlistCache)
            XCTAssertEqual(coordinator.lastContentChange?.source, source)
            XCTAssertTrue(library.drainTrackReparentInfo().isEmpty)
            XCTAssertTrue(library.drainArtworkInvalidationInfo().isEmpty)
            XCTAssertTrue(playlists.drainArtworkInvalidationInfo().isEmpty)
        }
    }

    private func makeSourceIdentifier() -> MusicSourceIdentifier {
        MusicSourceIdentifier(type: .plex, accountId: "account-1", serverId: "server-1", libraryId: "library-1")
    }

    private func makeCoordinator(
        stack: CoreDataStack = .inMemory(),
        sources: [MusicSourceIdentifier],
        library: LibraryRepositoryProtocol? = nil,
        playlists: PlaylistRepositoryProtocol? = nil,
        artwork: ArtworkDownloadManagerProtocol = EmptyArtworkDownloadManager(),
        cursors: SyncCursorRepositoryProtocol? = nil,
        libraryChanges: LibraryChanges? = nil
    ) -> SyncCoordinator {
        let network = NetworkMonitor(defaults: .isolated())
        network.injectNetworkStateForTesting(.online(.wifi), debounced: false)
        let accounts = AccountManager(keychain: TestKeychain(), networkMonitor: network)
        for accountID in Set(sources.filter { $0.type == .plex }.map(\.accountId)).sorted() {
            let accountSources = sources.filter { $0.type == .plex && $0.accountId == accountID }
            let servers = Set(accountSources.map(\.serverId)).sorted().map { serverID in
                PlexServerConfig(
                    id: serverID, name: "Server", url: "https://example.com", token: "token",
                    libraries: accountSources.filter { $0.serverId == serverID }.map {
                        PlexLibraryConfig(id: $0.libraryId, key: $0.libraryId, title: "Music", isEnabled: true)
                    }
                )
            }
            accounts.addPlexAccount(PlexAccountConfig(id: accountID, displayTitle: "Test", authToken: "auth", servers: servers))
        }
        let coordinator = SyncCoordinator(
            accountManager: accounts,
            libraryRepository: library ?? LibraryRepository(coreDataStack: stack),
            playlistRepository: playlists ?? PlaylistRepository(coreDataStack: stack),
            syncCursorRepository: cursors,
            artworkDownloadManager: artwork, networkMonitor: network,
            serverHealthChecker: ServerHealthChecker(accountManager: accounts, networkMonitor: network),
            libraryChanges: libraryChanges
        )
        coordinator.healthCheckRunnerForTesting = { _, _ in ServerHealthChecker.CheckSummary(checkedCount: 0, skippedCount: 0) }
        return coordinator
    }

    @discardableResult
    private func value<Value: Sendable>(
        of task: Task<Value, Never>, file: StaticString = #filePath, line: UInt = #line
    ) async -> Value? {
        let value: Value? = await withCheckedContinuation { continuation in
            let bounded = BoundedContinuation<Value?>(continuation, valueAfterLimit: nil)
            Task { bounded.resume(returning: await task.value) }
        }
        if value == nil {
            task.cancel()
            XCTFail("The task did not finish within \(asyncWaitLimit)", file: file, line: line)
        }
        return value
    }

    private func recordPreviousSync(stack: CoreDataStack, source: MusicSourceIdentifier) async throws {
        let repository = LibraryRepository(coreDataStack: stack)
        _ = try await repository.upsertMusicSource(
            compositeKey: source.compositeKey, type: source.type.rawValue,
            accountId: source.accountId, serverId: source.serverId, libraryId: source.libraryId,
            displayName: "Music", accountName: "Test"
        )
        try await repository.updateMusicSourceSyncTimestamp(compositeKey: source.compositeKey)
    }

    private nonisolated func albumInputs(thumb: String) -> [AlbumUpsertInput] {
        ["album-old", "album-new"].map { id in
            AlbumUpsertInput(
                ratingKey: id, key: "/library/metadata/\(id)", title: id,
                artistName: nil, albumArtist: nil, artistRatingKey: nil, summary: nil,
                thumbPath: id == "album-old" ? thumb : nil, artPath: nil, year: nil,
                trackCount: nil, dateAdded: nil, dateModified: Date(timeIntervalSince1970: 1000), rating: nil
            )
        }
    }

    private nonisolated func trackInput(album: String) -> TrackUpsertInput {
        TrackUpsertInput(
            ratingKey: "track", key: "/library/metadata/track", title: "Track",
            artistName: nil, albumName: album, albumRatingKey: album, trackNumber: nil,
            discNumber: nil, duration: nil, thumbPath: nil, streamKey: nil,
            dateAdded: nil, dateModified: nil, lastPlayed: nil, rating: nil, playCount: nil
        )
    }

    @discardableResult
    private nonisolated func playlistHeader(path: String, modified: TimeInterval) -> PlaylistUpsertInput {
        PlaylistUpsertInput(
            ratingKey: "playlist-1", key: "/playlists/playlist-1", title: "Playlist", summary: nil, compositePath: path,
            isSmart: false, duration: nil, trackCount: 0, dateAdded: nil, dateModified: Date(timeIntervalSince1970: modified),
            lastPlayed: nil
        )
    }

    @discardableResult
    private func upsertPlaylist(in repository: PlaylistRepositoryProtocol, source: MusicSourceIdentifier, path: String, modified: TimeInterval) async throws -> CDPlaylist {
        try await repository.upsertPlaylist(playlistHeader(path: path, modified: modified), sourceCompositeKey: MediaSourceIdentity.serverSourceKey(for: source))
    }
}
