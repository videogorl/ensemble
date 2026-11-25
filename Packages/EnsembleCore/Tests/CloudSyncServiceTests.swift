import CloudKit
import XCTest
@testable import EnsembleCore

final class CloudSyncServiceTests: XCTestCase {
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

    /// Seeding and deletion safety: a missing record is seeded, preferring the
    /// key-value copy; a failed fetch never seeds, and nothing ever clears.
    func testSettingBootstrapSeedsOnlyMissingRecordsAfterASuccessfulFetch() {
        typealias Action = CloudSyncCoordinator.SettingBootstrapAction
        let cases: [(fetched: Bool, cloud: String?, keyValue: String?, expected: Action)] = [
            (true, "red", "blue", .apply("red")),
            (true, nil, "blue", .seedFromKeyValue("blue")),
            (true, nil, nil, .seedLocal),
            (false, "red", "blue", .apply("red")),
            (false, nil, "blue", .apply("blue")),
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
