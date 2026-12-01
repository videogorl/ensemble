import CloudKit
import XCTest
@testable import EnsembleCloud

final class CloudPlaylistStoreTests: XCTestCase {
    func testSuspendedRequestCannotSaveOrPublishAcrossAccountChange() async throws {
        enum Request: CaseIterable { case fetch, accountStatus }
        for request in Request.allCases {
            let fixture = try Fixture()
            defer { fixture.remove() }
            let started = expectation(description: "CloudKit request suspended")
            let suspended = SuspendedRequest()
            var transport = fixture.transport
            if request == .fetch {
                transport.databaseChanges = { _ in
                    await suspended.pause(started)
                    return ([], [(fixture.zone, .deleted)], Data([2]), false)
                }
                transport.accountStatus = { .noAccount }
            } else {
                transport.accountStatus = {
                    await suspended.pause(started)
                    return .available
                }
                transport.userName = {
                    XCTFail("A stale account probe started a second request")
                    throw CKError(.internalError)
                }
            }
            let store = fixture.store(transport)
            let visible = await store.playlists()

            let checking = Task {
                switch request {
                case .fetch: _ = try await store.fetch()
                case .accountStatus: _ = try await store.checkAccount()
                }
            }
            await fulfillment(of: [started], timeout: 5)
            store.accountDidChange(shouldProbe: { false })
            let hidden = await store.playlists()
            XCTAssertTrue(hidden.playlists.isEmpty)
            XCTAssertFalse(store.isCurrent(generation: visible.generation))
            XCTAssertTrue(fixture.files.loadAccount()?.checkPending == true)

            await suspended.resume()
            do {
                try await checking.value
                XCTFail("A response from before the account change was accepted")
            } catch {
                XCTAssertEqual(error as? CloudPlaylistStoreError, .accountChanged)
            }
            XCTAssertEqual(fixture.files.loadIndex(folder: Fixture.user), fixture.index)
            XCTAssertEqual(try fixture.files.loadFile(zone: fixture.zone, folder: Fixture.user), fixture.playlist)
            XCTAssertTrue(fixture.files.loadAccount()?.checkPending == true)

            if request == .fetch {
                _ = try await store.checkAccount()
                let signedOut = await store.playlists()
                XCTAssertTrue(signedOut.isSignedOut)
                XCTAssertEqual(signedOut.playlists.map(\.isEditable), [false])
                XCTAssertFalse(store.isCurrent(generation: hidden.generation))
            }
        }
    }

    func testAddReportsOnlyWhatTheWriteOrFeedProves() async throws {
        enum Scenario: CaseIterable { case recordError, laterBatchMissing }
        for scenario in Scenario.allCases {
            let fixture = try Fixture()
            defer { fixture.remove() }
            let writes = AddWrites()
            var transport = fixture.transport
            transport.modify = { records, _, _ in
                let attempt = await writes.record(records.map(\.recordID))
                switch scenario {
                case .recordError:
                    // The server received the item but the response was lost.
                    throw CKError(.networkFailure)
                case .laterBatchMissing where attempt > 1:
                    throw CKError(.zoneNotFound)
                case .laterBatchMissing:
                    return (Dictionary(uniqueKeysWithValues: records.map { ($0.recordID, .success($0)) }), [:])
                }
            }
            transport.zoneChanges = { _, cursor in
                XCTAssertEqual(cursor, fixture.playlist.zoneToken)
                if scenario == .laterBatchMissing { throw CKError(.zoneNotFound) }
                let id = await writes.requestedIDs().first
                let recordID = try XCTUnwrap(id)
                return ([recordID: .failure(CKError(.serviceUnavailable))], [], Data([3]), false)
            }

            let store = fixture.store(transport)
            let item = CloudPlaylistItem(addedAt: Date(), title: "Song")
            let count = scenario == .recordError ? 1 : 201
            let result = try await store.add(Array(repeating: item, count: count), to: fixture.zone)

            XCTAssertEqual(result.saved.count, count - 1)
            XCTAssertEqual(result.unknown, 1)
            XCTAssertEqual(result.failed, 0)
            XCTAssertEqual(result.deletedElsewhere, 0)
            let ids = await writes.requestedIDs()
            XCTAssertEqual(ids.count, count)
            XCTAssertEqual(Set(ids).count, count, "The store must never resend an ID")
            XCTAssertEqual(fixture.files.loadIndex(folder: Fixture.user)?.work[fixture.zone], .fetch)
            XCTAssertEqual(try fixture.files.loadFile(zone: fixture.zone, folder: Fixture.user), fixture.playlist)
        }
    }

    func testMissingRootEditPreservesTheSavedZoneDeletion() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        var index = fixture.index
        index.work[fixture.zone] = .deleted(.purged)
        try fixture.files.saveIndex(index, folder: Fixture.user)
        var transport = fixture.transport
        transport.record = { _ in throw CKError(.unknownItem) }
        let store = fixture.store(transport)
        do {
            _ = try await store.add([CloudPlaylistItem(addedAt: Date(), title: "Song")], to: fixture.zone)
            XCTFail("The edit should stop at the missing root")
        } catch {
            XCTAssertEqual(error as? CloudPlaylistStoreError, .playlistMissing)
        }
        XCTAssertEqual(fixture.files.loadIndex(folder: Fixture.user), index)
        _ = try await store.fetch()
        XCTAssertNil(try fixture.files.loadFile(zone: fixture.zone, folder: Fixture.user))
        XCTAssertTrue(fixture.files.loadIndex(folder: Fixture.user)?.isDeleted(fixture.zone) == true)
    }

    func testCreateRecoveryKeepsUncertainWorkDiscoverableAndDiscardable() async throws {
        let reasons: [CloudPlaylistIndex.ZoneDeletionReason?] = [nil, .encryptedDataReset, .purged]
        for reason in reasons {
            let fixture = try Fixture()
            defer { fixture.remove() }
            var index = fixture.index
            let root = CloudPlaylistRoot(title: "Mix", createdAt: Date(timeIntervalSince1970: 100))
            index.creates[fixture.zone] = CloudPlaylistPendingCreate(root: root, startToken: Data([1]), step: .zoneSent)
            index.work[fixture.zone] = reason.map(CloudPlaylistIndex.Work.deleted)
            try fixture.files.saveIndex(index, folder: Fixture.user)
            var transport = fixture.transport
            transport.record = { _ in
                switch reason {
                case nil: throw CKError(.serviceUnavailable)
                case .encryptedDataReset: throw CKError(.unknownItem)
                default:
                    XCTFail("A saved deletion should bypass lookup")
                    throw CKError(.unknownItem)
                }
            }
            let store = fixture.store(transport)
            let expected: CloudPlaylistCreateOutcome = reason == .purged ? .deleted : .uncertain
            let resolved = try await store.resolveCreates()
            XCTAssertEqual(resolved, [fixture.zone: expected])
            if expected == .uncertain {
                try await store.discardCreate(zone: fixture.zone)
            }
            XCTAssertTrue(fixture.files.loadIndex(folder: Fixture.user)?.creates.isEmpty == true)
        }
    }
}

private struct Fixture {
    static let user = "_userA"
    let zone = CloudPlaylistRecord.zoneName(for: UUID())
    let files = CloudPlaylistFiles(root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))

    var index: CloudPlaylistIndex {
        var index = CloudPlaylistIndex()
        index.databaseToken = Data([1])
        index.knownZones.insert(zone)
        return index
    }

    var playlist: CloudPlaylistFile {
        var file = CloudPlaylistFile(zoneName: zone, ownerName: CKCurrentUserDefaultName)
        file.zoneToken = Data([4])
        file.root = .init(value: CloudPlaylistRoot(title: "Mix", createdAt: Date(timeIntervalSince1970: 100)), systemFields: nil, problem: nil)
        return file
    }

    init() throws {
        try files.saveAccount(CloudPlaylistAccount(userRecordName: Self.user))
        try files.saveIndex(index, folder: Self.user)
        try files.saveFile(playlist, zone: zone, folder: Self.user)
    }

    func remove() { try? FileManager.default.removeItem(at: files.root) }

    func store(_ transport: CloudPlaylistTransport) -> CloudPlaylistStore {
        CloudPlaylistStore(transport: transport, directory: files.root)
    }

    var transport: CloudPlaylistTransport {
        CloudPlaylistTransport(
            accountStatus: { .available },
            userName: { Self.user },
            databaseChanges: { _ in ([], [], Data([2]), false) },
            zoneChanges: { _, _ in XCTFail("Unexpected zone read"); throw CKError(.internalError) },
            records: { _ in XCTFail("Unexpected record batch"); throw CKError(.internalError) },
            record: { id in
                let record = CKRecord(recordType: CloudPlaylistRecord.rootType, recordID: id)
                record[CloudPlaylistRecord.Field.schemaVersion] = CloudPlaylistRecord.schemaVersion
                record[CloudPlaylistRecord.Field.title] = "Mix"
                record[CloudPlaylistRecord.Field.createdAt] = Date(timeIntervalSince1970: 100)
                return record
            },
            zone: { _ in },
            saveZone: { _ in XCTFail("Unexpected zone save") },
            deleteZone: { _ in XCTFail("Unexpected zone delete") },
            modify: { _, _, _ in XCTFail("Unexpected record write"); throw CKError(.internalError) }
        )
    }
}

private actor SuspendedRequest {
    private var continuation: CheckedContinuation<Void, Never>?
    private var released = false

    func pause(_ started: XCTestExpectation) async {
        if released { return }
        await withCheckedContinuation {
            continuation = $0
            started.fulfill()
        }
    }

    func resume() {
        released = true
        continuation?.resume()
        continuation = nil
    }

}

private actor AddWrites {
    private var batches: [[CKRecord.ID]] = []

    func record(_ ids: [CKRecord.ID]) -> Int {
        batches.append(ids)
        return batches.count
    }

    func requestedIDs() -> [CKRecord.ID] { batches.flatMap { $0 } }
}
