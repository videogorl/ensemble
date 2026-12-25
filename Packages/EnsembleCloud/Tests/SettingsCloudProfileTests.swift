import XCTest

@testable import EnsembleCloud
@testable import EnsembleRules

final class SettingsCloudProfileTests: XCTestCase {
    func testClearingAnAlreadyMissingImageStillQueuesTheProfile() async {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = SettingsCloudStore(directory: directory, isEnabled: false)
        let lastModified = Date()

        await store.saveProfile(displayName: "New name", lastModified: lastModified, imageData: nil, clearsImage: true)

        let queuedProfile = await store.value(for: SettingsCloudRecord.profileName)
        XCTAssertEqual(queuedProfile, .profile(displayName: "New name", lastModified: lastModified, hasImage: false))
    }

    func testAnImageWriteFailureDoesNotQueueAProfileWithoutAnImage() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = SettingsCloudStore(directory: directory, isEnabled: false)
        let imageURL = directory.appendingPathComponent("settings-cloud-profile.jpg")
        try FileManager.default.createDirectory(at: imageURL, withIntermediateDirectories: false)

        await store.saveProfile(displayName: "New name", lastModified: Date(), imageData: Data([1]), clearsImage: false)

        let queuedProfile = await store.value(for: SettingsCloudRecord.profileName)
        XCTAssertNil(queuedProfile)
    }
}
