import CloudKit
import EnsemblePersistence
import os
import XCTest
@testable import EnsembleCore

final class CloudSyncServiceTests: XCTestCase {
    func testWithoutTheEntitlementNothingTouchesTheListeningZone() {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let service = CloudSyncService(
            isCloudKitAvailable: false, directory: directory, listeningHistory: ListeningHistoryRepository(coreDataStack: .inMemory())
        )
        XCTAssertNil(service.listeningSync, "no listening sync means no zone handler, zone save, fetch or marker")
    }

    func testUnavailableCloudKitTransportDoesNotAttemptCloudOperations() async {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let service = CloudSyncService(isCloudKitAvailable: false, directory: directory)

        let state = await service.currentProfileTransportState()
        let accountStatus = await service.currentAccountStatus()
        await service.start()
        let fetched = await service.refresh(force: true)
        let profile = await service.pullProfile()
        let hidden = await service.pullHiddenMedia()
        let finalState = await service.currentProfileTransportState()

        XCTAssertEqual(state, .unavailable)
        XCTAssertEqual(accountStatus, .couldNotDetermine)
        XCTAssertFalse(fetched)
        XCTAssertNil(profile)
        XCTAssertNil(hidden, "an unknown zone state must not read as an empty hidden list")
        XCTAssertEqual(finalState, .unavailable)
    }

    func testSettingsReadTogetherShareOneFailedFetch() async {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let attempts = OSAllocatedUnfairLock(initialState: 0)
        let service = CloudSyncService(
            isCloudKitAvailable: true, directory: directory,
            fetchChanges: {
                if attempts.withLock({
                    $0 += 1; return $0
                }) < 3 {
                    throw CKError(.networkUnavailable)
                }
            }
        )

        for key in ["one", "two", "three", "four"] {
            let snapshot = await service.settingSnapshot(for: key)
            XCTAssertFalse(snapshot.fetched)
        }
        XCTAssertEqual(attempts.withLock { $0 }, 1)

        let forced = await service.refresh(force: true)
        XCTAssertFalse(forced)
        XCTAssertEqual(attempts.withLock { $0 }, 2, "a forced refresh must reach CloudKit")

        try? await Task.sleep(for: .seconds(2.1))
        let retried = await service.refresh()
        XCTAssertTrue(retried, "a retry after the reuse window must reach CloudKit")
    }

    /// Seeding and deletion safety: a missing record is seeded, preferring the
    /// key-value copy; a failed fetch neither seeds nor applies, so local values stay.
    func testSettingBootstrapSeedsOnlyMissingRecordsAfterASuccessfulFetch() {
        typealias Action = CloudSyncCoordinator.SettingBootstrapAction
        let cases: [(fetched: Bool, cloud: String?, keyValue: String?, expected: Action)] = [
            (true, "red", "blue", .apply("red")),
            (true, nil, "blue", .seedFromKeyValue("blue")),
            (true, nil, nil, .seedLocal),
            (false, "red", "blue", .wait),
            (false, nil, "blue", .wait),
            (false, nil, nil, .wait),
        ]
        for testCase in cases {
            XCTAssertEqual(
                CloudSyncCoordinator.settingBootstrapAction(
                    fetched: testCase.fetched,
                    cloudPayload: testCase.cloud,
                    keyValuePayload: testCase.keyValue
                ),
                testCase.expected,
                "fetched=\(testCase.fetched) cloud=\(testCase.cloud ?? "nil") kv=\(testCase.keyValue ?? "nil")"
            )
        }
    }
}
