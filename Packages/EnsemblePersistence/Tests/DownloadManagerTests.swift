import CoreData
import XCTest
@testable import EnsemblePersistence

final class DownloadManagerTests: XCTestCase {
    private let sourceA = "plex:accountA:serverA:libraryA"
    private let sourceB = "plex:accountA:serverA:libraryB"
    private let sourceC = "plex:accountA:serverA:libraryC"

    func testRegenerableMediaDirectoriesAreExcludedFromBackup() throws {
        for directory in [DownloadManager.downloadsDirectory, ArtworkDownloadManager.artworkDirectory] {
            let values = try directory.resourceValues(forKeys: [.isExcludedFromBackupKey])
            XCTAssertEqual(values.isExcludedFromBackup, true, directory.lastPathComponent)
        }
    }

    func testCreateAndFetchDownloadsAreSourceAware() async throws {
        let stack = CoreDataStack.inMemory()
        let libraryRepository = LibraryRepository(coreDataStack: stack)
        let downloadManager = DownloadManager(coreDataStack: stack)

        try await seedTrack(ratingKey: "42", sourceCompositeKey: sourceA, repository: libraryRepository)
        try await seedTrack(ratingKey: "42", sourceCompositeKey: sourceB, repository: libraryRepository)

        _ = try await downloadManager.createDownload(
            forTrackRatingKey: "42",
            sourceCompositeKey: sourceA,
            quality: "high"
        )
        _ = try await downloadManager.createDownload(
            forTrackRatingKey: "42",
            sourceCompositeKey: sourceB,
            quality: "medium"
        )

        let downloadA = try await downloadManager.fetchDownload(
            forTrackRatingKey: "42",
            sourceCompositeKey: sourceA
        )
        let downloadB = try await downloadManager.fetchDownload(
            forTrackRatingKey: "42",
            sourceCompositeKey: sourceB
        )

        XCTAssertEqual(downloadA?.quality, "high")
        XCTAssertEqual(downloadB?.quality, "medium")
        XCTAssertNotEqual(downloadA?.track?.sourceCompositeKey, downloadB?.track?.sourceCompositeKey)
    }

    func testReconciliationPreservesExistingQualityAndReplacementIsExplicit() async throws {
        let stack = CoreDataStack.inMemory()
        let repository = LibraryRepository(coreDataStack: stack)
        let manager = DownloadManager(coreDataStack: stack)
        try await seedTrack(ratingKey: "quality", sourceCompositeKey: sourceA, repository: repository)
        let row = try await manager.createDownload(forTrackRatingKey: "quality", sourceCompositeKey: sourceA, quality: "high")
        try await manager.completeDownload(row.objectID, filePath: "quality_high.mp3", fileSize: 42, quality: "high")
        for desired in ["original", "low"] {
            _ = try await manager.createDownload(forTrackRatingKey: "quality", sourceCompositeKey: sourceA, quality: desired)
            let added = try await manager.batchCreateDownloads(references: [.init(trackRatingKey: "quality", trackSourceCompositeKey: sourceA)], quality: desired)
            XCTAssertEqual(added, 0)
            let reconciled = try await savedDownload(row.objectID, in: stack)
            XCTAssertEqual(reconciled.status, .completed)
            XCTAssertEqual(reconciled.quality, "high")
        }
        try await manager.requeueDownload(row.objectID, quality: "original")
        let requeued = try await savedDownload(row.objectID, in: stack)
        XCTAssertTrue(requeued.hasStoredFile)
        XCTAssertEqual(requeued.status, .pending)
        let size = try await manager.getTotalDownloadSize()
        XCTAssertEqual(size, 42)
        _ = try await manager.batchCreateDownloads(references: [.init(trackRatingKey: "quality", trackSourceCompositeKey: sourceA)], quality: "low")
        let unchanged = try await savedDownload(row.objectID, in: stack)
        XCTAssertEqual(unchanged.quality, "original")
    }

    func testDownloadUsageGroupsCompletedDownloadsBySource() async throws {
        let stack = CoreDataStack.inMemory()
        let repository = LibraryRepository(coreDataStack: stack)
        let manager = DownloadManager(coreDataStack: stack)
        for (key, source, size) in [("a1", sourceA, Int64(10)), ("a2", sourceA, 5), ("b1", sourceB, 7)] {
            try await seedTrack(ratingKey: key, sourceCompositeKey: source, repository: repository)
            let row = try await manager.createDownload(forTrackRatingKey: key, sourceCompositeKey: source, quality: "high")
            try await manager.completeDownload(row.objectID, filePath: "\(key).mp3", fileSize: size, quality: "high")
        }
        try await seedTrack(ratingKey: "pending", sourceCompositeKey: sourceA, repository: repository)
        _ = try await manager.createDownload(forTrackRatingKey: "pending", sourceCompositeKey: sourceA, quality: "high")

        let usage = try await manager.downloadUsageBySource()
        XCTAssertEqual(usage, [sourceA: DownloadUsage(size: 15, count: 2), sourceB: DownloadUsage(size: 7, count: 1)])
    }

    func testDeferredDownloadDoesNotBlockTheNextTrack() async throws {
        let stack = CoreDataStack.inMemory()
        let repository = LibraryRepository(coreDataStack: stack)
        let manager = DownloadManager(coreDataStack: stack)
        for key in ["first", "second"] {
            try await seedTrack(ratingKey: key, sourceCompositeKey: sourceA, repository: repository)
        }
        let first = try await manager.createDownload(forTrackRatingKey: "first", sourceCompositeKey: sourceA, quality: "high")
        let second = try await manager.createDownload(forTrackRatingKey: "second", sourceCompositeKey: sourceA, quality: "high")
        let claimed = try await manager.fetchNextPendingDownload(excluding: [first.objectID])
        XCTAssertEqual(claimed?.objectID, second.objectID)
        XCTAssertEqual(first.downloadStatus, .pending)
        let resumed = try await manager.fetchNextPendingDownload(excluding: [])
        XCTAssertEqual(resumed?.objectID, first.objectID)
    }

    func testConcurrentSingleAndBatchCreationLeaveOneDownload() async throws {
        let stack = CoreDataStack.inMemory()
        let libraryRepository = LibraryRepository(coreDataStack: stack)
        let downloadManager = DownloadManager(coreDataStack: stack)
        try await seedTrack(ratingKey: "concurrent", sourceCompositeKey: sourceA, repository: libraryRepository)
        let reference = OfflineTrackReference(
            trackRatingKey: "concurrent",
            trackSourceCompositeKey: sourceA
        )

        try await withThrowingTaskGroup(of: Void.self) { group in
            for index in 0..<20 {
                group.addTask {
                    if index.isMultiple(of: 2) {
                        _ = try await downloadManager.createDownload(
                            forTrackRatingKey: reference.trackRatingKey,
                            sourceCompositeKey: reference.trackSourceCompositeKey,
                            quality: "high"
                        )
                    } else {
                        _ = try await downloadManager.batchCreateDownloads(
                            references: [reference, reference],
                            quality: "high"
                        )
                    }
                }
            }
            try await group.waitForAll()
        }

        let count = try await stack.performViewContext { context in
            try context.count(for: CDDownload.fetchRequest())
        }
        XCTAssertEqual(count, 1)
    }

    func testDeleteDownloadRemovesOnlyMatchingSource() async throws {
        let stack = CoreDataStack.inMemory()
        let libraryRepository = LibraryRepository(coreDataStack: stack)
        let downloadManager = DownloadManager(coreDataStack: stack)

        try await seedTrack(ratingKey: "100", sourceCompositeKey: sourceA, repository: libraryRepository)
        try await seedTrack(ratingKey: "100", sourceCompositeKey: sourceB, repository: libraryRepository)

        _ = try await downloadManager.createDownload(
            forTrackRatingKey: "100",
            sourceCompositeKey: sourceA,
            quality: "original"
        )
        _ = try await downloadManager.createDownload(
            forTrackRatingKey: "100",
            sourceCompositeKey: sourceB,
            quality: "original"
        )

        try await downloadManager.deleteDownload(forTrackRatingKey: "100", sourceCompositeKey: sourceA)

        let remainingA = try await downloadManager.fetchDownload(forTrackRatingKey: "100", sourceCompositeKey: sourceA)
        let remainingB = try await downloadManager.fetchDownload(forTrackRatingKey: "100", sourceCompositeKey: sourceB)

        XCTAssertNil(remainingA)
        XCTAssertNotNil(remainingB)
    }

    func testBatchCreateDownloadsKeepsSameRatingKeyAcrossSourcesSeparate() async throws {
        let stack = CoreDataStack.inMemory()
        let libraryRepository = LibraryRepository(coreDataStack: stack)
        let downloadManager = DownloadManager(coreDataStack: stack)

        try await seedTrack(ratingKey: "7551", sourceCompositeKey: sourceA, repository: libraryRepository)
        try await seedTrack(ratingKey: "7551", sourceCompositeKey: sourceB, repository: libraryRepository)

        let created = try await downloadManager.batchCreateDownloads(
            references: [
                OfflineTrackReference(trackRatingKey: "7551", trackSourceCompositeKey: sourceA),
                OfflineTrackReference(trackRatingKey: "7551", trackSourceCompositeKey: sourceB)
            ],
            quality: "low"
        )
        let duplicateCreateCount = try await downloadManager.batchCreateDownloads(
            references: [
                OfflineTrackReference(trackRatingKey: "7551", trackSourceCompositeKey: sourceA),
                OfflineTrackReference(trackRatingKey: "7551", trackSourceCompositeKey: sourceB)
            ],
            quality: "low"
        )

        let downloadA = try await downloadManager.fetchDownload(forTrackRatingKey: "7551", sourceCompositeKey: sourceA)
        let downloadB = try await downloadManager.fetchDownload(forTrackRatingKey: "7551", sourceCompositeKey: sourceB)

        XCTAssertEqual(created, 2)
        XCTAssertEqual(duplicateCreateCount, 0)
        XCTAssertEqual(downloadA?.track?.sourceCompositeKey, sourceA)
        XCTAssertEqual(downloadB?.track?.sourceCompositeKey, sourceB)
        XCTAssertNotEqual(downloadA?.objectID, downloadB?.objectID)
    }

    func testFetchDownloadsBatchKeepsSameRatingKeyAcrossSourcesSeparate() async throws {
        let stack = CoreDataStack.inMemory()
        let libraryRepository = LibraryRepository(coreDataStack: stack)
        let downloadManager = DownloadManager(coreDataStack: stack)

        try await seedTrack(ratingKey: "7551", sourceCompositeKey: sourceA, repository: libraryRepository)
        try await seedTrack(ratingKey: "7551", sourceCompositeKey: sourceB, repository: libraryRepository)
        try await seedTrack(ratingKey: "7551", sourceCompositeKey: sourceC, repository: libraryRepository)

        _ = try await downloadManager.createDownload(
            forTrackRatingKey: "7551",
            sourceCompositeKey: sourceA,
            quality: "high"
        )
        _ = try await downloadManager.createDownload(
            forTrackRatingKey: "7551",
            sourceCompositeKey: sourceB,
            quality: "medium"
        )
        _ = try await downloadManager.createDownload(
            forTrackRatingKey: "7551",
            sourceCompositeKey: sourceC,
            quality: "low"
        )

        let downloadsByKey = try await downloadManager.fetchDownloadsBatch(
            forReferences: [
                OfflineTrackReference(trackRatingKey: "7551", trackSourceCompositeKey: sourceA),
                OfflineTrackReference(trackRatingKey: "7551", trackSourceCompositeKey: sourceB),
                OfflineTrackReference(trackRatingKey: "missing", trackSourceCompositeKey: sourceA)
            ]
        )

        XCTAssertEqual(downloadsByKey.count, 2)
        XCTAssertEqual(downloadsByKey["\(sourceA)|7551"]?.quality, "high")
        XCTAssertEqual(downloadsByKey["\(sourceB)|7551"]?.quality, "medium")
        XCTAssertNil(downloadsByKey["\(sourceC)|7551"])
        XCTAssertNil(downloadsByKey["\(sourceA)|missing"])
    }

    func testCountDownloadsSupportsAllSourceScopedAndCompletedCounts() async throws {
        let stack = CoreDataStack.inMemory()
        let libraryRepository = LibraryRepository(coreDataStack: stack)
        let downloadManager = DownloadManager(coreDataStack: stack)

        try await seedTrack(ratingKey: "100", sourceCompositeKey: sourceA, repository: libraryRepository)
        try await seedTrack(ratingKey: "101", sourceCompositeKey: sourceA, repository: libraryRepository)
        try await seedTrack(ratingKey: "100", sourceCompositeKey: sourceB, repository: libraryRepository)

        _ = try await downloadManager.createDownload(
            forTrackRatingKey: "100",
            sourceCompositeKey: sourceA,
            quality: "high"
        )
        _ = try await downloadManager.createDownload(
            forTrackRatingKey: "101",
            sourceCompositeKey: sourceA,
            quality: "high"
        )
        let completedDownload = try await downloadManager.createDownload(
            forTrackRatingKey: "100",
            sourceCompositeKey: sourceB,
            quality: "high"
        )
        try await downloadManager.completeDownload(
            completedDownload.objectID,
            filePath: "completed-count.mp3",
            fileSize: 1,
            quality: "high"
        )

        let allCount = try await downloadManager.countDownloads()
        let sourceACount = try await downloadManager.countDownloads(forSourceCompositeKey: sourceA)
        let sourceBCount = try await downloadManager.countDownloads(forSourceCompositeKey: sourceB)
        let completedCount = try await downloadManager.countCompletedDownloads()

        XCTAssertEqual(allCount, 3)
        XCTAssertEqual(sourceACount, 2)
        XCTAssertEqual(sourceBCount, 1)
        XCTAssertEqual(completedCount, 1)
    }

    func testDeletingCompletedDuplicateSourcePreservesOtherDownloadAndLocalPath() async throws {
        let stack = CoreDataStack.inMemory()
        let libraryRepository = LibraryRepository(coreDataStack: stack)
        let downloadManager = DownloadManager(coreDataStack: stack)
        let suffix = UUID().uuidString
        let filenameA = "duplicate-a-\(suffix).mp3"
        let filenameB = "duplicate-b-\(suffix).mp3"
        let fileURLA = DownloadManager.downloadsDirectory.appendingPathComponent(filenameA)
        let fileURLB = DownloadManager.downloadsDirectory.appendingPathComponent(filenameB)
        defer {
            try? FileManager.default.removeItem(at: fileURLA)
            try? FileManager.default.removeItem(at: fileURLB)
        }

        try Data([0x01]).write(to: fileURLA)
        try Data([0x02]).write(to: fileURLB)
        try await seedTrack(ratingKey: "7551", sourceCompositeKey: sourceA, repository: libraryRepository)
        try await seedTrack(ratingKey: "7551", sourceCompositeKey: sourceB, repository: libraryRepository)
        let downloadA = try await downloadManager.createDownload(
            forTrackRatingKey: "7551",
            sourceCompositeKey: sourceA,
            quality: "low"
        )
        let downloadB = try await downloadManager.createDownload(
            forTrackRatingKey: "7551",
            sourceCompositeKey: sourceB,
            quality: "low"
        )
        try await downloadManager.completeDownload(
            downloadA.objectID,
            filePath: filenameA,
            fileSize: 1,
            quality: "low"
        )
        try await downloadManager.completeDownload(
            downloadB.objectID,
            filePath: filenameB,
            fileSize: 1,
            quality: "low"
        )

        try await downloadManager.deleteDownload(forTrackRatingKey: "7551", sourceCompositeKey: sourceA)

        let removedA = try await downloadManager.fetchDownload(forTrackRatingKey: "7551", sourceCompositeKey: sourceA)
        let remainingB = try await downloadManager.fetchDownload(forTrackRatingKey: "7551", sourceCompositeKey: sourceB)
        let trackB = try await libraryRepository.fetchTrack(ratingKey: "7551", sourceCompositeKey: sourceB)

        XCTAssertNil(removedA)
        XCTAssertEqual(remainingB?.filePath, filenameB)
        XCTAssertEqual(trackB?.localFilePath, filenameB)
        XCTAssertTrue(FileManager.default.fileExists(atPath: fileURLB.path))
    }

    func testDeleteDownloadsForReferencesIsSourceAware() async throws {
        let stack = CoreDataStack.inMemory()
        let libraryRepository = LibraryRepository(coreDataStack: stack)
        let downloadManager = DownloadManager(coreDataStack: stack)
        let suffix = UUID().uuidString
        let filenameA = "batch-a-\(suffix).mp3"
        let filenameB = "batch-b-\(suffix).mp3"
        let fileURLA = DownloadManager.downloadsDirectory.appendingPathComponent(filenameA)
        let fileURLB = DownloadManager.downloadsDirectory.appendingPathComponent(filenameB)
        defer {
            try? FileManager.default.removeItem(at: fileURLA)
            try? FileManager.default.removeItem(at: fileURLB)
        }

        try Data([0x01]).write(to: fileURLA)
        try Data([0x02]).write(to: fileURLB)
        try await seedTrack(ratingKey: "batch-track", sourceCompositeKey: sourceA, repository: libraryRepository)
        try await seedTrack(ratingKey: "batch-track", sourceCompositeKey: sourceB, repository: libraryRepository)
        let downloadA = try await downloadManager.createDownload(
            forTrackRatingKey: "batch-track",
            sourceCompositeKey: sourceA,
            quality: "low"
        )
        let downloadB = try await downloadManager.createDownload(
            forTrackRatingKey: "batch-track",
            sourceCompositeKey: sourceB,
            quality: "low"
        )
        try await downloadManager.completeDownload(
            downloadA.objectID,
            filePath: filenameA,
            fileSize: 1,
            quality: "low"
        )
        try await downloadManager.completeDownload(
            downloadB.objectID,
            filePath: filenameB,
            fileSize: 1,
            quality: "low"
        )

        try await downloadManager.deleteDownloads(
            forReferences: [
                OfflineTrackReference(
                    trackRatingKey: "batch-track",
                    trackSourceCompositeKey: sourceA
                )
            ]
        )

        let removed = try await downloadManager.fetchDownload(
            forTrackRatingKey: "batch-track",
            sourceCompositeKey: sourceA
        )
        let retained = try await downloadManager.fetchDownload(
            forTrackRatingKey: "batch-track",
            sourceCompositeKey: sourceB
        )
        XCTAssertNil(removed)
        XCTAssertNotNil(retained)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fileURLA.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: fileURLB.path))
    }

    func testRequeueDownloadResetsTransientStateButPreservesCompletedFile() async throws {
        let stack = CoreDataStack.inMemory()
        let libraryRepository = LibraryRepository(coreDataStack: stack)
        let downloadManager = DownloadManager(coreDataStack: stack)

        try await seedTrack(ratingKey: "200", sourceCompositeKey: sourceA, repository: libraryRepository)
        let download = try await downloadManager.createDownload(
            forTrackRatingKey: "200",
            sourceCompositeKey: sourceA,
            quality: "high"
        )

        try await downloadManager.completeDownload(
            download.objectID,
            filePath: "old-file.mp3",
            fileSize: 42,
            quality: "high"
        )
        try await downloadManager.failDownload(download.objectID, error: "previous failure")

        try await downloadManager.requeueDownload(download.objectID, quality: "low")

        let fetched = try await downloadManager.fetchDownload(forTrackRatingKey: "200", sourceCompositeKey: sourceA)
        let requeued = try XCTUnwrap(fetched)
        XCTAssertEqual(requeued.downloadStatus, .pending)
        XCTAssertEqual(requeued.quality, "low")
        XCTAssertEqual(requeued.progress, 0)
        XCTAssertNil(requeued.error)
        XCTAssertNil(requeued.completedAt)
        XCTAssertEqual(requeued.filePath, "old-file.mp3")
        XCTAssertEqual(requeued.track?.localFilePath, "old-file.mp3")
    }

    func testCountPendingDownloadsUsesActiveQueueStatuses() async throws {
        let stack = CoreDataStack.inMemory()
        let libraryRepository = LibraryRepository(coreDataStack: stack)
        let downloadManager = DownloadManager(coreDataStack: stack)

        for ratingKey in ["pending", "downloading", "completed", "failed"] {
            try await seedTrack(ratingKey: ratingKey, sourceCompositeKey: sourceA, repository: libraryRepository)
            _ = try await downloadManager.createDownload(
                forTrackRatingKey: ratingKey,
                sourceCompositeKey: sourceA,
                quality: "high"
            )
        }

        let fetchedDownloading = try await downloadManager.fetchDownload(
            forTrackRatingKey: "downloading",
            sourceCompositeKey: sourceA
        )
        let fetchedCompleted = try await downloadManager.fetchDownload(
            forTrackRatingKey: "completed",
            sourceCompositeKey: sourceA
        )
        let fetchedFailed = try await downloadManager.fetchDownload(
            forTrackRatingKey: "failed",
            sourceCompositeKey: sourceA
        )
        let downloading = try XCTUnwrap(fetchedDownloading)
        let completed = try XCTUnwrap(fetchedCompleted)
        let failed = try XCTUnwrap(fetchedFailed)

        try await downloadManager.updateDownloadStatus(downloading.objectID, status: .downloading, quality: nil)
        try await downloadManager.completeDownload(
            completed.objectID,
            filePath: "completed.mp3",
            fileSize: 1,
            quality: "high"
        )
        try await downloadManager.failDownload(failed.objectID, error: "nope")

        let pendingCount = try await downloadManager.countPendingDownloads()
        XCTAssertEqual(pendingCount, 2)
    }

    func testCompleteDownloadRemovesReplacedFileAfterNewFileIsReady() async throws {
        let stack = CoreDataStack.inMemory()
        let libraryRepository = LibraryRepository(coreDataStack: stack)
        let downloadManager = DownloadManager(coreDataStack: stack)
        let suffix = UUID().uuidString
        let oldFilename = "old-\(suffix).mp3"
        let newFilename = "new-\(suffix).mp3"
        let oldURL = DownloadManager.downloadsDirectory.appendingPathComponent(oldFilename)
        let oldFreqURL = DownloadManager.downloadsDirectory.appendingPathComponent(oldFilename + ".freq")
        let newURL = DownloadManager.downloadsDirectory.appendingPathComponent(newFilename)
        defer {
            try? FileManager.default.removeItem(at: oldURL)
            try? FileManager.default.removeItem(at: oldFreqURL)
            try? FileManager.default.removeItem(at: newURL)
        }

        try Data([0x01]).write(to: oldURL)
        try Data([0x03]).write(to: oldFreqURL)
        try Data([0x02]).write(to: newURL)
        try await seedTrack(ratingKey: "201", sourceCompositeKey: sourceA, repository: libraryRepository)
        let download = try await downloadManager.createDownload(
            forTrackRatingKey: "201",
            sourceCompositeKey: sourceA,
            quality: "high"
        )

        try await downloadManager.completeDownload(
            download.objectID,
            filePath: oldFilename,
            fileSize: 1,
            quality: "high"
        )
        XCTAssertTrue(FileManager.default.fileExists(atPath: oldURL.path))

        try await downloadManager.requeueDownload(download.objectID, quality: "low")
        try await downloadManager.completeDownload(
            download.objectID,
            filePath: newFilename,
            fileSize: 1,
            quality: "low"
        )

        let fetched = try await downloadManager.fetchDownload(forTrackRatingKey: "201", sourceCompositeKey: sourceA)
        let completed = try XCTUnwrap(fetched)
        XCTAssertFalse(FileManager.default.fileExists(atPath: oldURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: oldFreqURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: newURL.path))
        XCTAssertEqual(completed.filePath, newFilename)
        XCTAssertEqual(completed.track?.localFilePath, newFilename)
    }

    func testDeleteAllDownloadsRemovesRecordsFilesAndTrackLocalPaths() async throws {
        let stack = CoreDataStack.inMemory()
        let libraryRepository = LibraryRepository(coreDataStack: stack)
        let downloadManager = DownloadManager(coreDataStack: stack)
        let filename = "delete-all-\(UUID().uuidString).mp3"
        let orphanFilename = "delete-all-orphan-\(UUID().uuidString).mp3"
        let fileURL = DownloadManager.downloadsDirectory.appendingPathComponent(filename)
        let orphanURL = DownloadManager.downloadsDirectory.appendingPathComponent(orphanFilename)
        defer {
            try? FileManager.default.removeItem(at: fileURL)
            try? FileManager.default.removeItem(atPath: fileURL.path + ".freq")
            try? FileManager.default.removeItem(at: orphanURL)
        }

        try Data([0x01]).write(to: fileURL)
        try Data([0x02]).write(to: URL(fileURLWithPath: fileURL.path + ".freq"))
        try Data([0x03]).write(to: orphanURL)
        try await seedTrack(ratingKey: "300", sourceCompositeKey: sourceA, repository: libraryRepository)
        try await seedTrack(ratingKey: "301", sourceCompositeKey: sourceA, repository: libraryRepository)
        let completed = try await downloadManager.createDownload(
            forTrackRatingKey: "300",
            sourceCompositeKey: sourceA,
            quality: "high"
        )
        _ = try await downloadManager.createDownload(
            forTrackRatingKey: "301",
            sourceCompositeKey: sourceA,
            quality: "high"
        )
        try await downloadManager.completeDownload(
            completed.objectID,
            filePath: filename,
            fileSize: 1,
            quality: "high"
        )

        let downloadsBeforeDelete = try await downloadManager.fetchDownloads()
        XCTAssertEqual(downloadsBeforeDelete.count, 2)
        XCTAssertTrue(FileManager.default.fileExists(atPath: fileURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: fileURL.path + ".freq"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: orphanURL.path))

        try await downloadManager.deleteAllDownloads()

        let downloadsAfterDelete = try await downloadManager.fetchDownloads()
        XCTAssertTrue(downloadsAfterDelete.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fileURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: fileURL.path + ".freq"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: orphanURL.path))
        let fetchedTrack = try await libraryRepository.fetchTrack(
            ratingKey: "300",
            sourceCompositeKey: sourceA
        )
        let track = try XCTUnwrap(fetchedTrack)
        XCTAssertNil(track.localFilePath)
    }

    /// Old unreferenced files go; an install's staging file and a file installed
    /// moments ago, before its record is completed, stay.
    func testRemoveOrphanedDownloadFilesRemovesOnlySettledUnreferencedFiles() async throws {
        let stack = CoreDataStack.inMemory()
        let libraryRepository = LibraryRepository(coreDataStack: stack)
        let downloadManager = DownloadManager(coreDataStack: stack)
        let suffix = UUID().uuidString
        let referencedFilename = "referenced-\(suffix).mp3"
        let orphanFilename = "orphan-\(suffix).mp3"
        let orphanSidecarFilename = "sidecar-only-\(suffix).mp3.freq"
        let referencedURL = DownloadManager.downloadsDirectory.appendingPathComponent(referencedFilename)
        let referencedSidecarURL = DownloadManager.downloadsDirectory.appendingPathComponent(referencedFilename + ".freq")
        let orphanURL = DownloadManager.downloadsDirectory.appendingPathComponent(orphanFilename)
        let orphanSidecarURL = DownloadManager.downloadsDirectory.appendingPathComponent(orphanSidecarFilename)
        let stagingURL = DownloadManager.downloadsDirectory
            .appendingPathComponent(".staged-\(suffix).mp3.installing-\(UUID().uuidString)")
        let justInstalledURL = DownloadManager.downloadsDirectory.appendingPathComponent("installed-\(suffix).mp3")
        defer {
            try? FileManager.default.removeItem(at: stagingURL)
            try? FileManager.default.removeItem(at: justInstalledURL)
            try? FileManager.default.removeItem(at: referencedURL)
            try? FileManager.default.removeItem(at: referencedSidecarURL)
            try? FileManager.default.removeItem(at: orphanURL)
            try? FileManager.default.removeItem(at: orphanSidecarURL)
        }

        try Data([0x01]).write(to: referencedURL)
        try Data([0x02]).write(to: referencedSidecarURL)
        try Data([0x03]).write(to: orphanURL)
        try Data([0x04]).write(to: orphanSidecarURL)
        try Data([0x05]).write(to: stagingURL)
        try Data([0x06]).write(to: justInstalledURL)
        let settled = Date().addingTimeInterval(-2 * DownloadManager.orphanFileGracePeriod)
        for url in [orphanURL, orphanSidecarURL, stagingURL] {
            try FileManager.default.setAttributes([.modificationDate: settled], ofItemAtPath: url.path)
        }
        try await seedTrack(ratingKey: "302", sourceCompositeKey: sourceA, repository: libraryRepository)
        let download = try await downloadManager.createDownload(
            forTrackRatingKey: "302",
            sourceCompositeKey: sourceA,
            quality: "high"
        )
        try await downloadManager.completeDownload(
            download.objectID,
            filePath: referencedFilename,
            fileSize: 1,
            quality: "high"
        )

        let removedCount = try await downloadManager.removeOrphanedDownloadFiles()

        XCTAssertEqual(removedCount, 2)
        XCTAssertTrue(FileManager.default.fileExists(atPath: referencedURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: referencedSidecarURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: orphanURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: orphanSidecarURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: stagingURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: justInstalledURL.path))
    }

    func testRepairDownloadsHealsMetadataWithoutChangingOrdinaryFetches() async throws {
        let stack = CoreDataStack.inMemory()
        let libraryRepository = LibraryRepository(coreDataStack: stack)
        let downloadManager = DownloadManager(coreDataStack: stack)
        let suffix = UUID().uuidString
        let validFilename = "heal-valid-\(suffix).mp3"
        let missingFilename = "heal-missing-\(suffix).mp3"
        let validURL = DownloadManager.downloadsDirectory.appendingPathComponent(validFilename)
        defer { try? FileManager.default.removeItem(at: validURL) }

        try Data([0xFF, 0xFB, 0x90, 0x00]).write(to: validURL)
        try await seedTrack(ratingKey: "400", sourceCompositeKey: sourceA, repository: libraryRepository)
        try await seedTrack(ratingKey: "401", sourceCompositeKey: sourceA, repository: libraryRepository)
        let validDownload = try await downloadManager.createDownload(
            forTrackRatingKey: "400",
            sourceCompositeKey: sourceA,
            quality: "high"
        )
        let missingDownload = try await downloadManager.createDownload(
            forTrackRatingKey: "401",
            sourceCompositeKey: sourceA,
            quality: "high"
        )

        try await downloadManager.completeDownload(
            validDownload.objectID,
            filePath: validURL.path,
            fileSize: 0,
            quality: "high"
        )
        try await downloadManager.completeDownload(
            missingDownload.objectID,
            filePath: missingFilename,
            fileSize: 1,
            quality: "high"
        )
        try await stack.performViewContext { context in
            let valid = try XCTUnwrap(context.existingObject(with: validDownload.objectID) as? CDDownload)
            valid.filePath = validURL.path
            valid.fileSize = 0
            valid.track?.localFilePath = nil
            if context.hasChanges { try context.save() }
        }

        _ = try await downloadManager.fetchDownloads()
        let unhealedMissing = try await downloadManager.fetchDownload(
            forTrackRatingKey: "401",
            sourceCompositeKey: sourceA
        )
        XCTAssertEqual(unhealedMissing?.downloadStatus, .completed)

        try await downloadManager.repairDownloads()
        let fetchedValid = try await downloadManager.fetchDownload(forTrackRatingKey: "400", sourceCompositeKey: sourceA)
        let fetchedMissing = try await downloadManager.fetchDownload(forTrackRatingKey: "401", sourceCompositeKey: sourceA)
        let healedValid = try XCTUnwrap(fetchedValid)
        let healedMissing = try XCTUnwrap(fetchedMissing)

        XCTAssertEqual(healedValid.downloadStatus, .completed)
        XCTAssertEqual(healedValid.filePath, validFilename)
        XCTAssertEqual(healedValid.fileSize, 4)
        XCTAssertEqual(healedValid.track?.localFilePath, validFilename)
        XCTAssertEqual(healedMissing.downloadStatus, .failed)
        XCTAssertEqual(healedMissing.progress, 0)
        XCTAssertNil(healedMissing.track?.localFilePath)
    }

    private func savedDownload(
        _ objectID: NSManagedObjectID,
        in stack: CoreDataStack
    ) async throws -> (status: CDDownload.Status, quality: String?, hasStoredFile: Bool) {
        try await stack.performBackgroundContext { context in
            let download = try XCTUnwrap(context.existingObject(with: objectID) as? CDDownload)
            return (download.downloadStatus, download.quality, download.hasStoredFile)
        }
    }

    private func seedTrack(
        ratingKey: String,
        sourceCompositeKey: String,
        repository: LibraryRepository
    ) async throws {
        _ = try await repository.upsertTrack(
            ratingKey: ratingKey,
            key: "/library/metadata/\(ratingKey)",
            title: "Track \(ratingKey)",
            artistName: "Artist",
            albumName: "Album",
            albumRatingKey: nil,
            trackNumber: 1,
            discNumber: 1,
            duration: 180_000,
            thumbPath: nil,
            streamKey: "/library/metadata/\(ratingKey)",
            dateAdded: Date(),
            dateModified: Date(),
            lastPlayed: nil,
            rating: nil,
            playCount: 0,
            sourceCompositeKey: sourceCompositeKey
        )
    }
}
