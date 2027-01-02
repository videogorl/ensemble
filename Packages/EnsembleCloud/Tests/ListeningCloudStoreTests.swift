import CloudKit
import XCTest

@testable import EnsembleCloud

final class ListeningCloudStoreTests: XCTestCase {
    private static let deviceID = "dev-1"
    private static let day = "2026-12-01"
    private static let dayID = CKRecord.ID(
        recordName: ListeningCloudRecord.recordName(deviceID: deviceID, day: day),
        zoneID: ListeningCloudStore.zoneID
    )

    private actor Uploads {
        private(set) var replacesServerCopy: [Bool] = []

        func record(_ upload: ListeningCloudStore.DayUpload) {
            guard case .save(let record, _) = upload else { return }
            replacesServerCopy.append(record.parent != nil)
        }
    }

    func testAnUploadReplacesTheServersDayOnlyAfterItsPlaysAreInTheLog() async throws {
        for merges in [true, false] {
            let store = try makeStore()
            let uploads = Uploads()
            await configure(
                store,
                incoming: { _ in
                    await uploads.record(await store.dayUpload(Self.dayID))
                    return merges
                })
            await store.markDirty(days: [Self.day])

            await store.fetched(modifications: [Self.serverDay()], deletions: [])
            await uploads.record(await store.dayUpload(Self.dayID))

            let replaces = await uploads.replacesServerCopy
            XCTAssertEqual(replaces, [false, merges], "merge succeeds: \(merges)")
        }
    }

    func testADayReadBeforeAMergeCannotReplaceWhatTheMergeBrought() async throws {
        let store = try makeStore()
        let uploads = Uploads()
        await configure(
            store,
            payload: { _ in
                await store.fetched(modifications: [Self.serverDay()], deletions: [])
                return Data("read before the merge".utf8)
            })
        await store.markDirty(days: [Self.day])

        await uploads.record(await store.dayUpload(Self.dayID))
        await uploads.record(await store.dayUpload(Self.dayID))

        let replaces = await uploads.replacesServerCopy
        XCTAssertEqual(replaces, [false, true])
    }

    func testAnEmptiedDayStillUploadsWhileTheServersCopyIsUnmerged() async throws {
        let store = try makeStore()
        await configure(store, payload: { _ in nil }, incoming: { _ in false })
        await store.fetched(modifications: [Self.serverDay()], deletions: [])
        await store.markDirty(days: [Self.day])

        guard case .save = await store.dayUpload(Self.dayID) else { return XCTFail("the emptied day was dropped") }
    }

    private static func serverDay() -> CKRecord {
        let record = CKRecord(recordType: ListeningCloudRecord.recordType, recordID: dayID)
        record.parent = CKRecord.Reference(
            recordID: CKRecord.ID(recordName: "server-copy", zoneID: dayID.zoneID), action: .none)
        record["deviceID"] = deviceID
        record["day"] = day
        record["payload"] = Data("server".utf8)
        return record
    }

    private func configure(
        _ store: ListeningCloudStore,
        payload: @escaping ListeningCloudStore.PayloadProvider = { _ in Data("local".utf8) },
        incoming: @escaping ListeningCloudStore.IncomingHandler = { _ in true }
    ) async {
        await store.configure(
            payload: payload, incoming: incoming, marker: { _ in true }, emptyPayload: Data("empty".utf8), reset: {}
        )
    }

    private func makeStore() throws -> ListeningCloudStore {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return ListeningCloudStore(
            deviceID: Self.deviceID,
            host: SettingsCloudStore(directory: directory, isEnabled: false),
            directory: directory,
            accountVerified: true
        )
    }
}
