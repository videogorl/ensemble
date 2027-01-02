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
            let store = makeStore()
            let uploads = Uploads()
            await configure(
                store,
                incoming: { _ in
                    await uploads.record(await store.dayUpload(Self.dayID))
                    return merges ? .applied(unreadable: []) : .failed
                })
            await store.markDirty(days: [Self.day])

            await store.fetched(modifications: [Self.serverDay()], deletions: [])
            await uploads.record(await store.dayUpload(Self.dayID))

            let replaces = await uploads.replacesServerCopy
            XCTAssertEqual(replaces, [false, merges], "merge succeeds: \(merges)")
        }
    }

    func testADayReadBeforeAMergeCannotReplaceWhatTheMergeBrought() async throws {
        let store = makeStore()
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
        let store = makeStore()
        await configure(store, payload: { _ in nil }, incoming: { _ in .failed })
        await store.fetched(modifications: [Self.serverDay()], deletions: [])
        await store.markDirty(days: [Self.day])

        guard case .save = await store.dayUpload(Self.dayID) else { return XCTFail("the emptied day was dropped") }
    }

    func testADayTheServerRefusesWaitsForAnEditOrTheNextStart() async throws {
        let directory = makeDirectory()
        let store = makeStore(in: directory)
        await configure(store)
        for editedDuringTheSave in [false, true] {
            await store.markDirty(days: [Self.day])
            guard case .save(let refused, _) = await store.dayUpload(Self.dayID) else { return XCTFail("not queued") }
            if editedDuringTheSave { await store.markDirty(days: [Self.day]) }
            _ = await store.handleFailedSave(refused, error: CKError(.quotaExceeded))

            let sendsAgainNow = if case .save = await store.dayUpload(Self.dayID) { true } else { false }
            XCTAssertEqual(sendsAgainNow, editedDuringTheSave, "a refused save must not loop")
        }
        guard case .save(let refused, _) = await store.dayUpload(Self.dayID) else {
            return XCTFail("the edit was lost")
        }
        _ = await store.handleFailedSave(refused, error: CKError(.quotaExceeded))
        await store.markDirty(days: ["2026-12-02"])

        let relaunched = makeStore(in: directory)
        await configure(relaunched)
        guard case .save = await relaunched.dayUpload(Self.dayID) else { return XCTFail("the refused day was dropped") }
        await store.markDirty(days: [Self.day])
        guard case .save = await store.dayUpload(Self.dayID) else { return XCTFail("an edit did not queue it again") }
    }

    func testADayThisBuildCannotReadIsKeptUntilAVersionThatCanMergesIt() async throws {
        let laterSchema = Self.serverDay()
        laterSchema["schemaVersion"] = ListeningCloudRecord.schemaVersion + 1
        let laterPayload = Self.serverDay()
        let cannotRead: ListeningCloudStore.IncomingHandler = { .applied(unreadable: Set($0.map(\.recordName))) }
        for (name, server) in [("schema", laterSchema), ("payload", laterPayload)] {
            for fetchedFirst in [true, false] {
                let directory = makeDirectory()
                let store = makeStore(in: directory)
                let uploads = Uploads()
                await configure(store, incoming: cannotRead)
                if fetchedFirst { await store.fetched(modifications: [server], deletions: []) }
                await store.markDirty(days: [Self.day])
                let upload = await store.dayUpload(Self.dayID)
                await uploads.record(upload)
                guard case .save(let ours, _) = upload else { return XCTFail("not queued") }
                let conflict = CKError(.serverRecordChanged, userInfo: [CKRecordChangedErrorServerRecordKey: server])
                _ = await store.handleFailedSave(ours, error: conflict)
                if case .save = await store.dayUpload(Self.dayID) { XCTFail("\(name): sent again over an unread day") }
                await store.markDirty(days: ["2026-12-02"])

                let updated = makeStore(in: directory)
                await configure(updated)
                await updated.fetched(modifications: [Self.serverDay()], deletions: [])
                await uploads.record(await updated.dayUpload(Self.dayID))
                let replaces = await uploads.replacesServerCopy
                XCTAssertEqual(replaces, [false, true], "\(name), fetched first: \(fetchedFirst)")
            }
        }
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
        incoming: @escaping ListeningCloudStore.IncomingHandler = { _ in .applied(unreadable: []) }
    ) async {
        await store.configure(
            payload: payload, incoming: incoming, marker: { _ in true }, emptyPayload: Data("empty".utf8), reset: {}
        )
    }

    private func makeDirectory() -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return directory
    }

    private func makeStore() -> ListeningCloudStore { makeStore(in: makeDirectory()) }

    private func makeStore(in directory: URL) -> ListeningCloudStore {
        ListeningCloudStore(
            deviceID: Self.deviceID,
            host: SettingsCloudStore(directory: directory, isEnabled: false),
            directory: directory,
            accountVerified: true
        )
    }
}
