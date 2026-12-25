import Combine
import Foundation
import XCTest
@testable import EnsembleCore
import EnsembleAPI
import EnsemblePersistence

@MainActor
final class OfflineDownloadServicePolicyTests: XCTestCase {

    private enum MockError: Error {
        case unimplemented
    }

    private final class MockDownloadManager: DownloadManagerProtocol, @unchecked Sendable {
        let statusUpdatesPublisher = PassthroughSubject<([CDDownload.Status], CDDownload.Status), Never>()
        private let lock = NSLock()
        private var _statusUpdates: [([CDDownload.Status], CDDownload.Status)] = []
        private var _fetchDownloadsCount = 0
        private var _fetchCompletedDownloadsCount = 0
        private var _deletedReferences: [OfflineTrackReference] = []
        private var _deleteBatches: [[OfflineTrackReference]] = []
        private var _removeOrphanedDownloadFilesCallCount = 0
        private var _pendingCount = 0
        var pendingDownloads: [CDDownload] = []
        private var _nextPendingDelayNanoseconds: UInt64 = 0
        private var _statusUpdateDelayNanoseconds: UInt64 = 0

        var statusUpdates: [([CDDownload.Status], CDDownload.Status)] {
            lock.withLock { _statusUpdates }
        }

        var fetchDownloadsCount: Int {
            lock.withLock { _fetchDownloadsCount }
        }

        var fetchCompletedDownloadsCount: Int {
            lock.withLock { _fetchCompletedDownloadsCount }
        }

        var deletedReferences: [OfflineTrackReference] {
            lock.withLock { _deletedReferences }
        }

        var deleteBatches: [[OfflineTrackReference]] {
            lock.withLock { _deleteBatches }
        }

        var removeOrphanedDownloadFilesCallCount: Int {
            lock.withLock { _removeOrphanedDownloadFilesCallCount }
        }

        var pendingCount: Int {
            get { lock.withLock { _pendingCount } }
            set { lock.withLock { _pendingCount = newValue } }
        }

        var nextPendingDelayNanoseconds: UInt64 {
            get { lock.withLock { _nextPendingDelayNanoseconds } }
            set { lock.withLock { _nextPendingDelayNanoseconds = newValue } }
        }

        var statusUpdateDelayNanoseconds: UInt64 {
            get { lock.withLock { _statusUpdateDelayNanoseconds } }
            set { lock.withLock { _statusUpdateDelayNanoseconds = newValue } }
        }

        func resetStatusUpdates() {
            lock.withLock {
                _statusUpdates.removeAll()
            }
        }

        func fetchDownloads() async throws -> [CDDownload] {
            lock.withLock { _fetchDownloadsCount += 1 }
            return []
        }
        func fetchPendingDownloads() async throws -> [CDDownload] { pendingDownloads }
        func countPendingDownloads() async throws -> Int { pendingCount }
        func fetchNextPendingDownload(excluding downloadIDs: Set<NSManagedObjectID>) async throws -> CDDownload? {
            try? await Task.sleep(nanoseconds: nextPendingDelayNanoseconds)
            return nil
        }
        func fetchCompletedDownloads() async throws -> [CDDownload] {
            lock.withLock { _fetchCompletedDownloadsCount += 1 }
            return []
        }
        func fetchDownload(forTrackRatingKey trackRatingKey: String, sourceCompositeKey: String) async throws -> CDDownload? { nil }
        func fetchDownloadsBatch(forReferences references: [OfflineTrackReference]) async throws -> [String: CDDownload] { [:] }
        func fetchDownloads(forSourceCompositeKey sourceCompositeKey: String) async throws -> [CDDownload] { [] }
        func createDownload(forTrackRatingKey trackRatingKey: String, sourceCompositeKey: String, quality: String) async throws -> CDDownload { throw MockError.unimplemented }
        func batchCreateDownloads(references: [OfflineTrackReference], quality: String) async throws -> Int { 0 }
        func updateDownloadProgress(_ downloadId: NSManagedObjectID, progress: Float) async throws {}
        func updateDownloadStatus(_ downloadId: NSManagedObjectID, status: CDDownload.Status, quality: String?) async throws {}
        func updateDownloads(withStatuses statuses: [CDDownload.Status], to status: CDDownload.Status) async throws {
            try? await Task.sleep(nanoseconds: statusUpdateDelayNanoseconds)
            lock.withLock {
                _statusUpdates.append((statuses, status))
            }
            statusUpdatesPublisher.send((statuses, status))
        }
        func completeDownload(_ downloadId: NSManagedObjectID, filePath: String, fileSize: Int64, quality: String?) async throws {}
        func failDownload(_ downloadId: NSManagedObjectID, error: String) async throws {}
        func deleteDownload(forTrackRatingKey trackRatingKey: String, sourceCompositeKey: String) async throws {
            lock.withLock {
                _deletedReferences.append(
                    OfflineTrackReference(
                        trackRatingKey: trackRatingKey,
                        trackSourceCompositeKey: sourceCompositeKey
                    )
                )
            }
        }
        func deleteDownloads(forReferences references: [OfflineTrackReference]) async throws {
            lock.withLock {
                _deleteBatches.append(references)
                _deletedReferences.append(contentsOf: references)
            }
        }
        func getLocalFilePath(forTrackRatingKey trackRatingKey: String, sourceCompositeKey: String) async throws -> String? { nil }
        func getTotalDownloadSize() async throws -> Int64 { 0 }
        func downloadUsageBySource() async throws -> [String: DownloadUsage] { [:] }
        func deleteDownloads(forSourceCompositeKey sourceCompositeKey: String) async throws {}
        func deleteAllDownloads() async throws {}
        func removeOrphanedDownloadFiles() async throws -> Int {
            lock.withLock { _removeOrphanedDownloadFilesCallCount += 1 }
            return 0
        }
    }

    private final class MockTargetRepository: OfflineDownloadTargetRepositoryProtocol, @unchecked Sendable {
        var referencesByTarget: [String: [OfflineTrackReference]] = [:]
        var membershipCounts: [OfflineTrackReference: Int] = [:]
        var deletedTargetKeys: [String] = []
        var targets: [CDOfflineDownloadTarget] = []
        var reconciledKeys: [String] = []
        var firstReconcileGate: AsyncStream<Void>?
        var failingTargetKeys: Set<String> = []

        func fetchTargets() async throws -> [CDOfflineDownloadTarget] { targets }
        func fetchTarget(key: String) async throws -> CDOfflineDownloadTarget? { nil }
        func upsertTarget(
            key: String, kind: CDOfflineDownloadTarget.Kind, ratingKey: String?, sourceCompositeKey: String?,
            displayName: String?, cloudAccount: String?
        ) async throws -> CDOfflineDownloadTarget { throw MockError.unimplemented }
        func updateTarget(key: String, status: CDOfflineDownloadTarget.Status, totalTrackCount: Int, completedTrackCount: Int, progress: Float, lastError: String?) async throws {}
        func deleteTarget(key: String) async throws {
            deletedTargetKeys.append(key)
            for reference in referencesByTarget[key] ?? [] {
                membershipCounts[reference] = max(0, (membershipCounts[reference] ?? 0) - 1)
            }
        }
        func deleteTargets(forSourceCompositeKey sourceKey: String) async throws {}
        func deleteAllTargets() async throws {}
        func fetchMemberships(targetKey: String) async throws -> [CDOfflineDownloadMembership] { [] }
        func fetchTrackReferences(targetKey: String) async throws -> [OfflineTrackReference] {
            reconciledKeys.append(targetKey)
            if let gate = firstReconcileGate {
                firstReconcileGate = nil
                for await _ in gate {}
            }
            if failingTargetKeys.contains(targetKey) { throw CocoaError(.coreData) }
            return referencesByTarget[targetKey] ?? []
        }
        func replaceMemberships(targetKey: String, trackReferences: [OfflineTrackReference]) async throws {}
        func fetchKeyedTrackReferences(targetKey: String) async throws -> [String: OfflineTrackReference] { [:] }
        func replaceMemberships(targetKey: String, keyedReferences: [String: OfflineTrackReference]) async throws {}
        func cloudAccount(ofTarget key: String) async throws -> String? { nil }
        func hasAnyMembership(for reference: OfflineTrackReference) async throws -> Bool { false }
        func membershipCount(for reference: OfflineTrackReference) async throws -> Int {
            membershipCounts[reference] ?? 0
        }
        func fetchTargetKeys(containing reference: OfflineTrackReference) async throws -> [String] { [] }
        func totalTrackDurationMs() async throws -> Int64 { 0 }
    }

    private final class MockBackgroundExecutionCoordinator: OfflineDownloadBackgroundCoordinating {
        var onExecutionRequested: (() -> Void)?
        var onExpiration: (() -> Void)?
        var onBackgroundURLSessionEvents: ((_ identifier: String, _ completion: @escaping () -> Void) -> Void)?
        var onSystemWillSleep: (() -> Void)?
        var onSystemDidWake: (() -> Void)?
        var continuedProcessingRequests: [Int] = []

        func register() {}
        func requestContinuedProcessingIfAvailable(pendingTrackCount: Int) {
            continuedProcessingRequests.append(pendingTrackCount)
        }
        func setProgress(completedUnitCount: Int, totalUnitCount: Int) {}
        var finishCount = 0
        func finishCurrentTask(success: Bool) { finishCount += 1 }
        func handleBackgroundURLSessionEvents(identifier: String, completionHandler: @escaping () -> Void) {
            onBackgroundURLSessionEvents?(identifier, completionHandler)
        }
        func completeBackgroundURLSessionEvents(identifier: String) {}
        func handleSystemWillSleep() {
            onSystemWillSleep?()
        }
        func handleSystemDidWake() {
            onSystemDidWake?()
        }
    }

    private func makeService(
        downloadManager: DownloadManagerProtocol = MockDownloadManager(),
        targetRepository: OfflineDownloadTargetRepositoryProtocol = MockTargetRepository(),
        backgroundCoordinator: OfflineDownloadBackgroundCoordinating? = nil,
        networkMonitor suppliedNetworkMonitor: NetworkMonitor? = nil,
        onSyncCoordinator: (SyncCoordinator) -> Void = { _ in },
        launchRecoveryStartedAt: Date = Date()
    ) async -> OfflineDownloadService {
        let accountManager = AccountManager(keychain: TestKeychain())
        let libraryRepository = EmptyLibraryRepository()
        let playlistRepository = EmptyPlaylistRepository()
        let networkMonitor = suppliedNetworkMonitor ?? NetworkMonitor(
                defaults: .isolated(),
            debounceNanoseconds: 1_000,
            monitorQueue: DispatchQueue(label: "test.network.monitor"),
            monitorFactory: { SystemNetworkPathMonitor() }
        )
        networkMonitor.injectNetworkStateForTesting(.online(.wifi), debounced: false)
        let serverHealthChecker = ServerHealthChecker(accountManager: accountManager, networkMonitor: networkMonitor)
        let syncCoordinator = SyncCoordinator(
            accountManager: accountManager,
            libraryRepository: libraryRepository,
            playlistRepository: playlistRepository,
            artworkDownloadManager: EmptyArtworkDownloadManager(),
            networkMonitor: networkMonitor,
            serverHealthChecker: serverHealthChecker
        )
        onSyncCoordinator(syncCoordinator)

        let service = OfflineDownloadService(
            downloadManager: downloadManager,
            targetRepository: targetRepository,
            libraryRepository: libraryRepository,
            playlistRepository: playlistRepository,
            syncCoordinator: syncCoordinator,
            networkMonitor: networkMonitor,
            backgroundExecutionCoordinator: backgroundCoordinator ?? MockBackgroundExecutionCoordinator(),
            artworkDownloadManager: EmptyArtworkDownloadManager(),
            toastCenter: ToastCenter(),
            lyricsService: LyricsService(syncCoordinator: syncCoordinator),
            launchRecoveryStartedAt: launchRecoveryStartedAt,
            backgroundDownloads: BackgroundDownload(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString), configuration: .ephemeral)
        )

        await Task.yield()
        return service
    }

    func testBatchDownloadsFillMissingEligibleSourcesThenRemoveUnavailableEnabledCopies() async throws {
        let targets = OfflineDownloadTargetRepository(coreDataStack: .inMemory())
        let service = await makeService(targetRepository: targets)
        await service.pauseQueue()
        let first = Album(id: "shared", key: "/library/metadata/shared", title: "Album", sourceCompositeKey: "plex:a:server:library")
        let second = Album(id: "shared", key: "/library/metadata/shared", title: "Album", sourceCompositeKey: "plex:b:server:library")
        let apple = Album(id: "apple", key: "apple", title: "Album", sourceCompositeKey: MusicSourceIdentifier.appleMusic.compositeKey)
        await service.setAlbumDownloadEnabled(first, isEnabled: true)

        XCTAssertTrue(service.isAlbumDownloadEnabled(first))
        XCTAssertFalse(service.isAlbumDownloadEnabled(second))
        XCTAssertEqual(service.batchState(for: [first, second, apple]), DownloadBatchState(eligibleCount: 2, enabledCount: 1))

        await service.toggleDownloads(for: [first, second, apple])
        XCTAssertTrue(service.batchState(for: [first, second, apple]).isEnabled)
        let enabledTargets = try await targets.fetchTargets()
        XCTAssertEqual(Set(enabledTargets.compactMap(\.sourceCompositeKey)), [first.sourceCompositeKey!, second.sourceCompositeKey!])

        let unavailableFirst = Album(
            id: first.id, key: first.key, title: first.title, sourceCompositeKey: first.sourceCompositeKey,
            actionCapabilities: MusicItemActionCapabilities([.download: .unavailable(reason: "No longer available")])
        )
        XCTAssertEqual(service.batchState(for: [unavailableFirst, second, apple]), DownloadBatchState(eligibleCount: 2, enabledCount: 2))
        await service.toggleDownloads(for: [unavailableFirst, second, apple])
        let remainingTargets = try await targets.fetchTargets()
        XCTAssertTrue(remainingTargets.isEmpty)
        XCTAssertEqual(service.batchState(for: [unavailableFirst, second, apple]), DownloadBatchState(eligibleCount: 1, enabledCount: 0))
    }

    func testLowDataModePausesActiveDownloads() async {
        let downloadManager = MockDownloadManager()
        let networkMonitor = NetworkMonitor(
            defaults: .isolated(),
            debounceNanoseconds: 0,
            monitorQueue: DispatchQueue(label: "test.network.low-data"),
            monitorFactory: { SystemNetworkPathMonitor() }
        )
        networkMonitor.injectNetworkStateForTesting(.online(.wifi), debounced: false)
        let service = await makeService(
            downloadManager: downloadManager,
            networkMonitor: networkMonitor
        )
        downloadManager.resetStatusUpdates()
        let paused = expectation(description: "network policy persisted the paused state")
        paused.assertForOverFulfill = false
        let subscription = downloadManager.statusUpdatesPublisher.sink { statuses, status in
            if statuses == [.downloading] && status == .paused { paused.fulfill() }
        }
        defer { subscription.cancel() }

        networkMonitor.injectNetworkStateForTesting(
            .online(.wifi),
            isConstrained: true,
            debounced: false
        )
        await fulfillment(of: [paused], timeout: 1)
        await waitUntil { service.queueStatusReason == .lowDataMode }

        XCTAssertTrue(downloadManager.statusUpdates.contains { statuses, status in
            statuses == [.downloading] && status == .paused
        })
    }

    func testCancellingReplacementKeepsPlayableFileAndManualPause() async throws {
        let stack = CoreDataStack.inMemory()
        let manager = DownloadManager(coreDataStack: stack)
        let source = "plex:quality:server:library"
        let track = CDTrack(context: stack.viewContext)
        track.ratingKey = "cancel-quality"
        track.key = "/library/metadata/cancel-quality"
        track.title = "Cancel quality"
        track.sourceCompositeKey = source
        try stack.viewContext.save()
        let filename = UUID().uuidString + "_high.mp3"
        let url = DownloadManager.downloadsDirectory.appendingPathComponent(filename)
        try Data(repeating: 1, count: 42).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let row = try await manager.createDownload(forTrackRatingKey: track.ratingKey, sourceCompositeKey: source, quality: "high")
        try await manager.completeDownload(row.objectID, filePath: filename, fileSize: 42, quality: "high")
        let targets = MockTargetRepository()
        targets.referencesByTarget["quality-target"] = [OfflineTrackReference(trackRatingKey: track.ratingKey, trackSourceCompositeKey: source)]
        let service = await makeService(downloadManager: manager, targetRepository: targets)
        await service.pauseQueue()
        try await manager.requeueDownload(row.objectID, quality: "original")

        await service.cancelDownloadReplacements()

        XCTAssertEqual(row.downloadStatus, .completed)
        XCTAssertEqual(row.quality, "high")
        XCTAssertEqual(try Data(contentsOf: url), Data(repeating: 1, count: 42))
        XCTAssertEqual(service.queueStatusReason, .paused)

        // Healing can restore the old playable file after a failed replacement.
        // A subsequent explicit replacement must compare the installed quality.
        let previousQuality = UserDefaults.standard.object(forKey: AudioQualityPreference.downloadQualityKey)
        defer { UserDefaults.standard.set(previousQuality, forKey: AudioQualityPreference.downloadQualityKey) }
        UserDefaults.standard.set("original", forKey: AudioQualityPreference.downloadQualityKey)
        try await manager.updateDownloadStatus(row.objectID, status: .completed, quality: "original")
        let result = await service.redownloadTargetAtCurrentQuality(key: "quality-target")
        XCTAssertEqual(result.requeuedCount, 1)
        XCTAssertEqual(try Data(contentsOf: url), Data(repeating: 1, count: 42))
    }

    func testManualPauseStateRemainsSetUntilResume() async {
        let service = await makeService()

        await service.pauseQueue()
        XCTAssertEqual(service.queueStatusReason, .paused)

        await service.resumeQueue()
        XCTAssertEqual(service.queueStatusReason, .idle)
    }

    func testBackgroundingPausedOrOfflineQueueDoesNotRequestExecution() async {
        for offline in [false, true] {
            let manager = MockDownloadManager()
            manager.pendingCount = 3
            let background = MockBackgroundExecutionCoordinator()
            let network = NetworkMonitor(
                defaults: .isolated(),
                debounceNanoseconds: 0,
                monitorQueue: DispatchQueue(label: "grant-policy"),
                monitorFactory: { SystemNetworkPathMonitor() }
            )
            let service = await makeService(downloadManager: manager, backgroundCoordinator: background, networkMonitor: network)
            if offline { network.simulateOffline(true) } else { await service.pauseQueue() }
            await service.handleAppDidEnterBackground()
            XCTAssertTrue(background.continuedProcessingRequests.isEmpty)
        }
    }

    func testManualResumeRequestsBackgroundExecutionBeforeBackgrounding() async {
        let manager = MockDownloadManager()
        let background = MockBackgroundExecutionCoordinator()
        let service = await makeService(downloadManager: manager, backgroundCoordinator: background)
        await service.pauseQueue()
        manager.pendingCount = 3
        let stack = CoreDataStack.inMemory()
        manager.pendingDownloads = (0..<3).map { _ in CDDownload(context: stack.viewContext) }

        await service.resumeQueue()

        XCTAssertEqual(background.continuedProcessingRequests.last, 3)
        await service.pauseQueue()
    }

    func testExplicitRemovalFinishesBackgroundExecution() async {
        let background = MockBackgroundExecutionCoordinator()
        let service = await makeService(backgroundCoordinator: background)
        // Settle the startup worker before measuring the explicit removal's completion.
        await service.pauseQueue()
        let completedBeforeRemoval = background.finishCount
        await service.removeAllDownloads()
        XCTAssertEqual(background.finishCount, completedBeforeRemoval + 1)
    }

    func testPlaybackBufferRecoveryPreservesTheUsersQueuePreference() async {
        for userPaused in [false, true] {
            let manager = MockDownloadManager()
            let background = MockBackgroundExecutionCoordinator()
            let service = await makeService(downloadManager: manager, backgroundCoordinator: background)
            if userPaused { await service.pauseQueue() }
            let finishCount = background.finishCount
            await service.setPlaybackBufferLow(true)
            XCTAssertEqual(background.finishCount, finishCount)
            XCTAssertEqual(service.queueStatusReason, .paused)
            manager.resetStatusUpdates()
            await service.setPlaybackBufferLow(false)
            XCTAssertEqual(service.queueStatusReason, userPaused ? .paused : .idle)
            XCTAssertEqual(manager.statusUpdates.contains { $0.0 == [.paused] && $0.1 == .pending }, !userPaused)
        }
    }

    func testResumeTemporarilyOverridesLowDataModeAndExpires() async {
        let downloadManager = MockDownloadManager()
        let networkMonitor = NetworkMonitor(
            defaults: .isolated(),
            debounceNanoseconds: 0,
            monitorQueue: DispatchQueue(label: "test.network.low-data-override"),
            monitorFactory: { SystemNetworkPathMonitor() }
        )
        let service = await makeService(
            downloadManager: downloadManager,
            networkMonitor: networkMonitor
        )
        service.networkPolicyOverrideDuration = 0.02
        networkMonitor.injectNetworkStateForTesting(
            .online(.wifi),
            isConstrained: true,
            debounced: false
        )
        await Task.yield()
        await Task.yield()
        await service.reevaluateQueuePolicy()
        downloadManager.resetStatusUpdates()

        XCTAssertNil(service.effectiveDownloadNetworkPolicy)
        await service.resumeQueue()

        XCTAssertEqual(service.effectiveDownloadNetworkPolicy?.allowsConstrainedNetworkAccess, true)
        XCTAssertEqual(service.temporaryResumeQueueReason, .lowDataMode)
        XCTAssertEqual(service.queueStatusReason, .idle)
        XCTAssertTrue(downloadManager.statusUpdates.contains { statuses, status in
            statuses == [.paused] && status == .pending
        })

        try? await Task.sleep(nanoseconds: 80_000_000)

        XCTAssertNil(service.effectiveDownloadNetworkPolicy)
        XCTAssertEqual(service.queueStatusReason, .lowDataMode)
        XCTAssertTrue(downloadManager.statusUpdates.contains { statuses, status in
            statuses == [.downloading] && status == .paused
        })
    }

    func testResumeTemporarilyOverridesDisabledCellularDownloads() async {
        let defaults = UserDefaults.standard
        let key = DownloadSettingsPreference.allowCellularDownloadsKey
        let previousValue = defaults.object(forKey: key)
        defer {
            if let previousValue {
                defaults.set(previousValue, forKey: key)
            } else {
                defaults.removeObject(forKey: key)
            }
        }
        defaults.set(false, forKey: key)

        let downloadManager = MockDownloadManager()
        let networkMonitor = NetworkMonitor(
            defaults: .isolated(),
            debounceNanoseconds: 0,
            monitorQueue: DispatchQueue(label: "test.network.cellular-override"),
            monitorFactory: { SystemNetworkPathMonitor() }
        )
        let service = await makeService(
            downloadManager: downloadManager,
            networkMonitor: networkMonitor
        )
        networkMonitor.injectNetworkStateForTesting(.online(.cellular), debounced: false)
        await Task.yield()
        await Task.yield()
        await service.reevaluateQueuePolicy()
        downloadManager.resetStatusUpdates()

        XCTAssertNil(service.effectiveDownloadNetworkPolicy)
        await service.resumeQueue()

        XCTAssertEqual(service.effectiveDownloadNetworkPolicy?.allowsCellularAccess, true)
        XCTAssertEqual(service.temporaryResumeQueueReason, .waitingForWiFi)
        XCTAssertEqual(service.queueStatusReason, .idle)
        XCTAssertTrue(downloadManager.statusUpdates.contains { statuses, status in
            statuses == [.paused] && status == .pending
        })
        // A valid exception also applies to requests begun on Wi-Fi before a path change.
        networkMonitor.injectNetworkStateForTesting(.online(.wifi), debounced: false)
        XCTAssertEqual(service.effectiveDownloadNetworkPolicy?.allowsCellularAccess, true)

    }

    func testResumeDoesNotOverrideOfflinePolicy() async {
        let downloadManager = MockDownloadManager()
        let networkMonitor = NetworkMonitor(
            defaults: .isolated(),
            debounceNanoseconds: 0,
            monitorQueue: DispatchQueue(label: "test.network.offline-override"),
            monitorFactory: { SystemNetworkPathMonitor() }
        )
        let service = await makeService(
            downloadManager: downloadManager,
            networkMonitor: networkMonitor
        )
        networkMonitor.injectNetworkStateForTesting(.offline, debounced: false)
        await Task.yield()
        await Task.yield()
        await service.reevaluateQueuePolicy()
        downloadManager.resetStatusUpdates()

        await service.resumeQueue()

        XCTAssertNil(service.effectiveDownloadNetworkPolicy)
        XCTAssertNil(service.temporaryResumeQueueReason)
        XCTAssertEqual(service.queueStatusReason, .offline)
        XCTAssertFalse(downloadManager.statusUpdates.contains { statuses, status in
            statuses == [.paused] && status == .pending
        })
    }

    func testRemovingTargetClearsLyricsOnlyForLastReferencedDownload() async throws {
        let sourceKey = "plex:test-account:test-server:test-library"
        let orphaned = OfflineTrackReference(
            trackRatingKey: "orphaned-\(UUID().uuidString)",
            trackSourceCompositeKey: sourceKey
        )
        let shared = OfflineTrackReference(
            trackRatingKey: "shared-\(UUID().uuidString)",
            trackSourceCompositeKey: sourceKey
        )
        let targetKey = "offline:test-target"
        let targetRepository = MockTargetRepository()
        targetRepository.referencesByTarget[targetKey] = [orphaned, shared]
        targetRepository.membershipCounts[orphaned] = 1
        targetRepository.membershipCounts[shared] = 2

        let cacheDirectory = try XCTUnwrap(
            FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        ).appendingPathComponent("Ensemble/LyricsCache", isDirectory: true)
        try FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
        let orphanedCacheURL = cacheDirectory.appendingPathComponent(
            lyricsCacheFilenamePrefix(for: orphaned) + "lyrics_test.json"
        )
        let sharedCacheURL = cacheDirectory.appendingPathComponent(
            lyricsCacheFilenamePrefix(for: shared) + "lyrics_test.json"
        )
        try Data([0x01]).write(to: orphanedCacheURL)
        try Data([0x02]).write(to: sharedCacheURL)
        defer {
            try? FileManager.default.removeItem(at: orphanedCacheURL)
            try? FileManager.default.removeItem(at: sharedCacheURL)
        }

        let downloadManager = MockDownloadManager()
        let service = await makeService(
            downloadManager: downloadManager,
            targetRepository: targetRepository
        )
        var snapshots = service.snapshots().makeAsyncIterator()

        await service.removeTarget(key: targetKey)

        // Every snapshot is buffered in order; read until the removal entry clears.
        var progressUpdates: [RemovalProgress] = []
        while let snapshot = await snapshots.next() {
            if let progress = snapshot.removalInProgress[targetKey] {
                progressUpdates.append(progress)
            } else if !progressUpdates.isEmpty {
                break
            }
        }

        XCTAssertEqual(targetRepository.deletedTargetKeys, [targetKey])
        XCTAssertEqual(downloadManager.deletedReferences, [orphaned])
        XCTAssertEqual(downloadManager.deleteBatches, [[orphaned]])
        XCTAssertEqual(progressUpdates.map(\.completed), [0, 2])
        XCTAssertFalse(FileManager.default.fileExists(atPath: orphanedCacheURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: sharedCacheURL.path))
    }

    func testLibraryTrackRemovalCleansOrphanedFilesAndSourceScopedLyrics() async throws {
        let downloadManager = MockDownloadManager()
        let service = await makeService(downloadManager: downloadManager)
        let source = MusicSourceIdentifier(
            type: .plex,
            accountId: "account",
            serverId: "server",
            libraryId: "library"
        )
        let removedReference = OfflineTrackReference(
            trackRatingKey: "removed-\(UUID().uuidString)",
            trackSourceCompositeKey: source.compositeKey
        )
        let retainedReference = OfflineTrackReference(
            trackRatingKey: "retained-\(UUID().uuidString)",
            trackSourceCompositeKey: source.compositeKey
        )
        let cacheDirectory = try XCTUnwrap(
            FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        ).appendingPathComponent("Ensemble/LyricsCache", isDirectory: true)
        try FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
        let removedCacheURL = cacheDirectory.appendingPathComponent(
            lyricsCacheFilenamePrefix(for: removedReference) + "lyrics_test.json"
        )
        let retainedCacheURL = cacheDirectory.appendingPathComponent(
            lyricsCacheFilenamePrefix(for: retainedReference) + "lyrics_test.json"
        )
        try Data([0x01]).write(to: removedCacheURL)
        try Data([0x02]).write(to: retainedCacheURL)
        defer {
            try? FileManager.default.removeItem(at: removedCacheURL)
            try? FileManager.default.removeItem(at: retainedCacheURL)
        }

        await service.handleContentChange(
            SyncContentChange(
                source: source,
                libraryResult: LibrarySyncResult(changedTracks: 1),
                syncedAt: Date()
            )
        )
        XCTAssertEqual(downloadManager.removeOrphanedDownloadFilesCallCount, 0)

        await service.handleContentChange(
            SyncContentChange(
                source: source,
                libraryResult: LibrarySyncResult(
                    removedTracks: 1,
                    removedTrackRatingKeys: [removedReference.trackRatingKey]
                ),
                syncedAt: Date()
            )
        )
        XCTAssertEqual(downloadManager.removeOrphanedDownloadFilesCallCount, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: removedCacheURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: retainedCacheURL.path))
    }

    func testSyncEventsDuringAReconcileShareOneFollowUpPass() async throws {
        let stack = CoreDataStack.inMemory()
        let repository = MockTargetRepository()
        repository.targets = ["one", "two"].map { server in
            let target = CDOfflineDownloadTarget(context: stack.viewContext)
            target.key = server
            target.kind = CDOfflineDownloadTarget.Kind.playlist.rawValue
            target.ratingKey = "playlist"
            target.sourceCompositeKey = "plex:account:\(server)"
            return target
        }
        let (gate, release) = AsyncStream<Void>.makeStream()
        repository.firstReconcileGate = gate
        var coordinator: SyncCoordinator?
        let service = await makeService(targetRepository: repository, onSyncCoordinator: { coordinator = $0 })
        let syncCoordinator = try XCTUnwrap(coordinator)

        syncCoordinator.emit(.playlistsRefreshed(serverSourceKey: "plex:account:one"))
        await waitUntil(timeout: 5) { repository.reconciledKeys == ["one"] }
        for server in ["one", "one", "one", "two"] {
            syncCoordinator.emit(.playlistsRefreshed(serverSourceKey: "plex:account:\(server)"))
        }
        try await Task.sleep(for: .milliseconds(200))
        release.finish()
        await waitUntil(timeout: 5) { repository.reconciledKeys.contains("two") }

        XCTAssertEqual(repository.reconciledKeys, ["one", "one", "two"])
        withExtendedLifetime(service) {}
    }

    func testOneFailedTargetDoesNotSkipTheRestOfThePass() async {
        let stack = CoreDataStack.inMemory()
        let repository = MockTargetRepository()
        repository.targets = ["one", "two"].map { server in
            let target = CDOfflineDownloadTarget(context: stack.viewContext)
            target.key = server
            target.kind = CDOfflineDownloadTarget.Kind.playlist.rawValue
            target.ratingKey = "playlist"
            target.sourceCompositeKey = "plex:account:\(server)"
            return target
        }
        repository.failingTargetKeys = ["one"]
        let service = await makeService(targetRepository: repository)

        let succeeded = await service.reconcileAfterRefresh(
            librarySourceKeys: [], playlistServerSourceKeys: ["plex:account:one", "plex:account:two"]
        )

        XCTAssertFalse(succeeded)
        XCTAssertEqual(repository.reconciledKeys, ["one", "two"])
    }

    func testDownloadedPlaylistPollingScopesToDistinctPlexServers() {
        let snapshots = [
            OfflineDownloadTargetSnapshot(
                id: "playlist-1",
                key: "target-1",
                kind: .playlist,
                ratingKey: "playlist-1",
                sourceCompositeKey: "plex:account:server",
                displayName: "Plex Playlist",
                status: .completed,
                totalTrackCount: 1,
                completedTrackCount: 1,
                downloadedBytes: 1,
                progress: 1,
                failedTrackCount: 0
            ),
            OfflineDownloadTargetSnapshot(
                id: "playlist-2",
                key: "target-2",
                kind: .playlist,
                ratingKey: "playlist-2",
                sourceCompositeKey: "plex:account:server",
                displayName: "Same Plex Server",
                status: .completed,
                totalTrackCount: 1,
                completedTrackCount: 1,
                downloadedBytes: 1,
                progress: 1,
                failedTrackCount: 0
            ),
            OfflineDownloadTargetSnapshot(
                id: "library",
                key: "target-3",
                kind: .library,
                ratingKey: nil,
                sourceCompositeKey: "plex:account:other-server:library",
                displayName: "Library",
                status: .completed,
                totalTrackCount: 1,
                completedTrackCount: 1,
                downloadedBytes: 1,
                progress: 1,
                failedTrackCount: 0
            ),
            OfflineDownloadTargetSnapshot(
                id: "apple-playlist",
                key: "target-4",
                kind: .playlist,
                ratingKey: "apple-playlist",
                sourceCompositeKey: "appleMusic:device:local",
                displayName: "Apple Playlist",
                status: .completed,
                totalTrackCount: 1,
                completedTrackCount: 1,
                downloadedBytes: 1,
                progress: 1,
                failedTrackCount: 0
            )
        ]

        XCTAssertEqual(
            OfflineDownloadService.downloadedPlexPlaylistServerSourceKeys(in: snapshots),
            ["plex:account:server"]
        )
    }

    private func lyricsCacheFilenamePrefix(for reference: OfflineTrackReference) -> String {
        "\(reference.trackRatingKey):\(reference.trackSourceCompositeKey):"
            .replacingOccurrences(
                of: "[^a-zA-Z0-9_-]",
                with: "_",
                options: .regularExpression
            )
    }

    func testPlaybackStateSwitchesWorkMode() async {
        let service = await makeService()
        let (snapshots, playback) = AsyncStream.makeStream(of: PlaybackSnapshot.self)
        service.observePlayback(snapshots)
        playback.yield(PlaybackSnapshot(playbackState: .stopped))

        XCTAssertEqual(service.currentDownloadWorkMode, .foregroundIdle)

        playback.yield(PlaybackSnapshot(playbackState: .playing))
        await waitUntil { service.currentDownloadWorkMode == .interactivePlayback }

        playback.yield(PlaybackSnapshot(playbackState: .paused))
        await waitUntil { service.currentDownloadWorkMode == .foregroundIdle }
    }

    func testVerifiedDownloadRequiresMatchingSizeModificationTimeAndAppBuild() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let directory = root.appendingPathComponent("Downloads")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = directory.appendingPathComponent("track.m4a")
        let store = root.appendingPathComponent("verification.plist")
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        func write(_ size: Int, modified: Date) throws {
            try Data(repeating: 1, count: size).write(to: url)
            try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: url.path)
        }

        try write(4, modified: date)
        let cache = DownloadVerificationCache(url: store, build: "1")
        let first = try await cache.inspect(in: directory)
        XCTAssertTrue(first.verified.isEmpty)
        _ = await cache.recordInstall(url, duration: 30_000)
        await cache.save()

        let restored = DownloadVerificationCache(url: store, build: "1")
        let hit = try await restored.inspect(in: directory)
        XCTAssertEqual(hit.verified[url.lastPathComponent]?.duration, 30_000)
        XCTAssertFalse(hit.recentlyHealed)
        await restored.finish(hit)
        let repeated = try await restored.inspect(in: directory)
        XCTAssertTrue(repeated.recentlyHealed)
        let updated = try await DownloadVerificationCache(url: store, build: "2").inspect(in: directory)
        XCTAssertTrue(updated.verified.isEmpty)

        try write(5, modified: date)
        let resized = try await restored.inspect(in: directory)
        XCTAssertTrue(resized.verified.isEmpty)
        XCTAssertFalse(resized.recentlyHealed)
        _ = await restored.recordInstall(url, duration: 30_000)
        try write(5, modified: date.addingTimeInterval(1))
        let touched = try await restored.inspect(in: directory)
        XCTAssertTrue(touched.verified.isEmpty)
        _ = await restored.recordInstall(url, duration: 30_000)
        try FileManager.default.removeItem(at: url)
        let deleted = try await restored.inspect(in: directory)
        XCTAssertTrue(deleted.verified.isEmpty)
        await restored.save()
        try write(4, modified: date)
        let reloaded = try await DownloadVerificationCache(url: store, build: "1").inspect(in: directory)
        XCTAssertTrue(reloaded.verified.isEmpty)
    }

    func testRemovingArtworkOrLyricStateOnlyInvalidatesArtifactVerification() async throws {
        let id = UUID().uuidString
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(id)
        let directory = root.appendingPathComponent("Downloads")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let audio = directory.appendingPathComponent("song.mp3")
        try Data([1]).write(to: audio)
        let source = "plex:test"
        let reference = OfflineTrackReference(trackRatingKey: id, trackSourceCompositeKey: source)
        let artwork = ArtworkDownloadManager.artworkDirectory.appendingPathComponent(
            ArtworkDownloadManager.cacheFilename(ratingKey: id, type: .track, sourceCompositeKey: source)
        )
        let lyrics = URL.applicationSupportDirectory.appendingPathComponent("Ensemble/LyricsCache")
            .appendingPathComponent(lyricsCacheFilenamePrefix(for: reference) + "artifact-state.json")
        try FileManager.default.createDirectory(
            at: lyrics.deletingLastPathComponent(), withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: lyrics)
            try? FileManager.default.removeItem(at: artwork)
        }
        try Data([2]).write(to: artwork)
        try Data([3]).write(to: lyrics)
        let store = root.appendingPathComponent("verification.plist")
        let cache = DownloadVerificationCache(url: store)
        let name = audio.lastPathComponent
        let identity = DownloadVerificationCache.Artifacts(
            source: source, track: id, modified: nil, trackThumb: "art", album: nil, albumThumb: nil
        )
        let stamp = try DownloadFileStamp(at: audio)
        await cache.recordAudio(name, stamp: stamp, duration: 30_000)
        await cache.recordArtifacts(identity, for: name, stamp: stamp)
        await cache.save()
        for file in [lyrics, artwork] {
            let restored = DownloadVerificationCache(url: store)
            let hit = try await restored.inspect(in: directory)
            XCTAssertEqual(hit.verified[name]?.artifacts, identity)
            await restored.finish(hit)
            try FileManager.default.removeItem(at: file)
            let miss = try await restored.inspect(in: directory)
            XCTAssertEqual(miss.verified[name]?.stamp, stamp)
            XCTAssertNil(miss.verified[name]?.artifacts)
            XCTAssertFalse(miss.recentlyHealed)
            try Data([1]).write(to: file)
        }
    }

    func testLaunchRecoveryDoesNotRunHeavyDownloadHealingBeforeFirstInteraction() async {
        let downloadManager = MockDownloadManager()
        let service = await makeService(downloadManager: downloadManager)

        await Task.yield()
        await service.handleAppWillEnterForeground()
        await Task.yield()

        XCTAssertEqual(downloadManager.fetchDownloadsCount, 0)
        XCTAssertEqual(downloadManager.fetchCompletedDownloadsCount, 0)
        XCTAssertTrue(
            downloadManager.statusUpdates.contains { $0.0 == [.downloading] },
            "Launch should still recover interrupted .downloading records without scanning every completed file."
        )
    }

    func testForegroundRecoveryDefersHeavyDownloadHealingAfterLaunchGrace() async {
        let downloadManager = MockDownloadManager()
        let service = await makeService(
            downloadManager: downloadManager,
            launchRecoveryStartedAt: Date().addingTimeInterval(-60)
        )

        await Task.yield()
        await service.handleAppWillEnterForeground()
        await Task.yield()

        XCTAssertEqual(downloadManager.fetchDownloadsCount, 0)
        XCTAssertEqual(downloadManager.fetchCompletedDownloadsCount, 0)
        XCTAssertTrue(
            downloadManager.statusUpdates.contains { $0.0 == [.downloading] },
            "Foreground recovery should repair interrupted .downloading records without scanning every completed file."
        )
    }

    func testBackgroundLaunchSeedMatchesBackgroundedAppUntilForeground() async {
        let service = await makeService()
        XCTAssertEqual(service.currentDownloadWorkMode, .foregroundIdle)

        service.beginInBackground()
        XCTAssertEqual(service.currentDownloadWorkMode, .background)

        await service.handleAppWillEnterForeground()
        XCTAssertEqual(service.currentDownloadWorkMode, .foregroundIdle)
    }

    func testBackgroundLifecycleOverridesPlaybackWorkMode() async {
        let service = await makeService()
        let (snapshots, playback) = AsyncStream.makeStream(of: PlaybackSnapshot.self)
        service.observePlayback(snapshots)
        playback.yield(PlaybackSnapshot(playbackState: .playing))
        await waitUntil { service.currentDownloadWorkMode == .interactivePlayback }

        await service.handleAppDidEnterBackground()
        XCTAssertEqual(service.currentDownloadWorkMode, .background)

        await service.handleAppWillEnterForeground()
        XCTAssertEqual(service.currentDownloadWorkMode, .interactivePlayback)
    }

    func testBackgroundLifecycleDoesNotPauseDownloadingRecordsImmediately() async {
        let downloadManager = MockDownloadManager()
        let backgroundCoordinator = MockBackgroundExecutionCoordinator()
        let service = await makeService(
            downloadManager: downloadManager,
            backgroundCoordinator: backgroundCoordinator
        )
        try? await Task.sleep(nanoseconds: 30_000_000)
        downloadManager.resetStatusUpdates()

        await service.handleAppDidEnterBackground()

        XCTAssertEqual(service.currentDownloadWorkMode, .background)
        XCTAssertFalse(
            downloadManager.statusUpdates.contains { $0.0 == [.downloading] && $0.1 == .paused },
            "Backgrounding must leave active native downloads running without submitting another continued task."
        )
        XCTAssertTrue(backgroundCoordinator.continuedProcessingRequests.isEmpty)
    }

    func testDerivedArtifactQueueWaitsWhileBackgroundSuspended() async {
        let queue = DownloadArtifactQueue()
        var executionCount = 0

        await queue.suspend()
        await queue.enqueue(key: "track") {
            executionCount += 1
        }
        try? await Task.sleep(nanoseconds: 20_000_000)
        XCTAssertEqual(executionCount, 0)

        await queue.resume()
        try? await Task.sleep(nanoseconds: 20_000_000)
        XCTAssertEqual(executionCount, 1)
    }

    func testForegroundRecoveryRunsAfterBackgroundExpirationRecovery() async {
        let downloadManager = MockDownloadManager()
        let backgroundCoordinator = MockBackgroundExecutionCoordinator()
        let service = await makeService(
            downloadManager: downloadManager,
            backgroundCoordinator: backgroundCoordinator,
            launchRecoveryStartedAt: Date().addingTimeInterval(-60)
        )
        try? await Task.sleep(nanoseconds: 30_000_000)
        await service.handleAppDidEnterBackground()
        downloadManager.resetStatusUpdates()
        downloadManager.statusUpdateDelayNanoseconds = 100_000_000

        backgroundCoordinator.onExpiration?()
        try? await Task.sleep(nanoseconds: 10_000_000)
        await service.handleAppWillEnterForeground()
        try? await Task.sleep(nanoseconds: 250_000_000)

        XCTAssertTrue(downloadManager.statusUpdates.contains { $0.0 == [.downloading] && $0.1 == .pending })
        XCTAssertEqual(downloadManager.statusUpdates.last?.1, .pending)
    }

    func testForegroundRecoveryDoesNotRequeueRecordsOwnedByLiveQueue() async {
        let downloadManager = MockDownloadManager()
        let service = await makeService(
            downloadManager: downloadManager,
            launchRecoveryStartedAt: Date().addingTimeInterval(-60)
        )
        try? await Task.sleep(nanoseconds: 30_000_000)
        downloadManager.pendingCount = 1
        downloadManager.nextPendingDelayNanoseconds = 250_000_000
        await service.resumeQueue()
        try? await Task.sleep(nanoseconds: 20_000_000)
        downloadManager.resetStatusUpdates()

        await service.handleAppWillEnterForeground()

        XCTAssertFalse(
            downloadManager.statusUpdates.contains { $0.0 == [.downloading] },
            "Foreground recovery must not make a live worker's claimed record pending again."
        )
    }

    func testSystemSleepMarksDownloadingRecordsPaused() async {
        let downloadManager = MockDownloadManager()
        let service = await makeService(downloadManager: downloadManager)
        try? await Task.sleep(nanoseconds: 30_000_000)
        downloadManager.resetStatusUpdates()

        await service.handleSystemWillSleep()

        XCTAssertTrue(
            downloadManager.statusUpdates.contains { $0.0 == [.downloading] && $0.1 == .paused }
        )
    }

    func testBackgroundURLSessionWakeRunsRecoveryBeforeCompletion() async {
        let downloadManager = MockDownloadManager()
        let backgroundCoordinator = OfflineBackgroundExecutionCoordinator()
        let service = await makeService(
            downloadManager: downloadManager,
            backgroundCoordinator: backgroundCoordinator
        )
        _ = service
        try? await Task.sleep(nanoseconds: 30_000_000)
        downloadManager.resetStatusUpdates()
        var didComplete = false

        backgroundCoordinator.handleBackgroundURLSessionEvents(identifier: "com.test.downloads") {
            didComplete = true
        }

        try? await Task.sleep(nanoseconds: 30_000_000)

        XCTAssertTrue(didComplete)
        XCTAssertTrue(
            downloadManager.statusUpdates.contains { $0.0 == [.downloading] }
        )
    }
}
