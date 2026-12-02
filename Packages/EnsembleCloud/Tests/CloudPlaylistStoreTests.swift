import CloudKit
import XCTest
@testable import EnsembleCloud

final class CloudPlaylistStoreTests: XCTestCase {
    func testFetchUsesAuthoritativeReadsAndKeepsFailedWork() async throws {
        enum Scenario: CaseIterable {
            case paged, expiredZone, expiredDatabase, invalidDatabaseToken, failedRecord, failedPage, throttled, busyZone, missingZone
            case deleted, rootless, rootTombstone, newerRoot, corruptDetail, corruptIndex, anotherAccount, zoneWrongAccount
        }
        for scenario in Scenario.allCases {
            let fixture = try Fixture(itemCount: scenario == .expiredZone ? 1 : 0)
            defer { fixture.remove() }
            let calls = Calls()
            var transport = fixture.transport
            let zone = fixture.zone
            let other = fixture.other
            let newer = Fixture.root(zone)
            newer[CloudPlaylistRecord.Field.schemaVersion] = Int64(9)
            if scenario == .corruptDetail { try Data([0]).write(to: fixture.fileURL(zone)) }
            if scenario == .corruptIndex {
                try Data([0]).write(to: fixture.fileURL(zone).deletingLastPathComponent().appendingPathComponent("index.json"))
            }
            transport.databaseChanges = { cursor in
                if [.expiredDatabase, .invalidDatabaseToken, .anotherAccount, .corruptIndex].contains(scenario) {
                    if cursor == Fixture.databaseToken {
                        throw CKError(scenario == .invalidDatabaseToken ? .invalidArguments : .changeTokenExpired)
                    }
                    XCTAssertNil(cursor)
                    return ([other.zoneID], [], Data([2]), false)
                }
                switch scenario {
                case .deleted: return ([], [zone.zoneID], Data([2]), false)
                case .missingZone where cursor == nil: return ([other.zoneID], [], Data([2]), false)
                case .failedRecord, .throttled, .busyZone, .missingZone: return ([zone.zoneID, other.zoneID], [], Data([2]), false)
                case .rootless: return ([Fixture.emptyZone.zoneID], [], Data([2]), false)
                default: return ([zone.zoneID], [], Data([2]), false)
                }
            }
            if [.anotherAccount, .zoneWrongAccount].contains(scenario) {
                transport.userName = { await calls.count("user") == 1 ? Fixture.user : "_otherAccount" }
            }
            transport.zoneChanges = { id, cursor in
                await calls.count(id.zoneName)
                if id.zoneName == other.zoneName { return Fixture.page([Fixture.root(other)], token: Data([8])) }
                switch scenario {
                case .paged:
                    if cursor == Fixture.zoneToken {
                        let share = CKRecord.ID(recordName: "cloudkit.zoneshare", zoneID: id)
                        var page = Fixture.page([Fixture.root(zone, title: "Page one")], token: Data([6]), more: true)
                        page.records[share] = .failure(CKError(.serviceUnavailable))
                        return page
                    }
                    XCTAssertEqual(cursor, Data([6]))
                    let newerItem = Fixture.item(zone)
                    newerItem[CloudPlaylistRecord.Field.schemaVersion] = Int64(9)
                    return Fixture.page([Fixture.root(zone, title: "Page two"), Fixture.item(zone), newerItem], token: Data([7]))
                case .expiredZone, .corruptDetail:
                    if scenario == .expiredZone, cursor == Fixture.zoneToken { throw CKError(.changeTokenExpired) }
                    XCTAssertNil(cursor)
                    return Fixture.page([Fixture.root(zone, title: "From scratch")], token: Data([7]))
                case .failedRecord:
                    let id = Fixture.item(zone).recordID
                    return .init(records: [id: .failure(CKError(.unknownItem))], token: Data([7]))
                case .failedPage:
                    if cursor == Fixture.zoneToken {
                        return Fixture.page([Fixture.root(zone, title: "Uncommitted page")], token: Data([6]), more: true)
                    }
                    throw CKError(.unknownItem)
                case .throttled:
                    throw CKError(.requestRateLimited, userInfo: [CKErrorRetryAfterKey: 27.0])
                case .busyZone: throw CKError(.zoneBusy)
                case .missingZone, .zoneWrongAccount: throw CKError(.zoneNotFound)
                case .rootless:
                    XCTAssertNil(cursor)
                    return Fixture.page([Fixture.item(Fixture.emptyZone)], token: Data([7]))
                case .rootTombstone:
                    return .init(records: [:], deleted: [Fixture.root(zone).recordID], token: Data([7]))
                case .newerRoot:
                    return Fixture.page([newer, Fixture.item(zone)], token: Data([7]))
                case .deleted, .anotherAccount, .expiredDatabase, .invalidDatabaseToken, .corruptIndex:
                    XCTFail("An absent zone was read")
                    throw CKError(.internalError)
                }
            }

            let store = fixture.store(transport)
            if scenario == .corruptDetail {
                let detail = await store.playlist(id: zone)
                let summaries = await store.summaries()
                XCTAssertNil(detail.value)
                XCTAssertTrue(summaries.value.contains { $0.id == zone })
                // The read enqueued repair but did not wait for it.
                _ = try await store.checkAccount()
                XCTAssertNil(fixture.index.zones[zone.key]?.token)
                XCTAssertEqual(try Data(contentsOf: fixture.fileURL(zone)), Data([0]))
            }
            do {
                _ = try await store.fetch()
                XCTAssertFalse([.throttled, .anotherAccount, .zoneWrongAccount].contains(scenario), "\(scenario)")
            } catch {
                switch scenario {
                case .throttled:
                    XCTAssertEqual((error as? CKError)?.code, .requestRateLimited)
                    XCTAssertEqual((error as? CKError)?.retryAfterSeconds, 27)
                case .anotherAccount, .zoneWrongAccount:
                    XCTAssertEqual(error as? CloudPlaylistStoreError, .accountChanged)
                default:
                    XCTFail("Unexpected fetch error for \(scenario): \(error)")
                }
            }
            let detail = await store.playlist(id: zone).value
            let saved = fixture.index
            switch scenario {
            case .paged:
                XCTAssertEqual(detail?.summary.title, "Page two")
                XCTAssertEqual(detail?.items.count, 1)
                XCTAssertEqual(saved.zones[zone.key]?.token, Data([7]))
            case .expiredZone, .corruptDetail:
                XCTAssertEqual(detail?.summary.title, "From scratch")
                XCTAssertEqual(detail?.items.count, 0)
                XCTAssertEqual(saved.zones[zone.key]?.token, Data([7]))
            case .failedRecord, .failedPage, .throttled, .busyZone, .missingZone:
                XCTAssertEqual(detail?.summary.title, "Cached")
                XCTAssertEqual(saved.work[zone.key], .fetch)
                XCTAssertEqual(saved.zones[zone.key]?.token, scenario == .throttled ? Fixture.zoneToken : nil)
                let otherReads = await calls.total(other.zoneName)
                XCTAssertEqual(otherReads, [.failedRecord, .busyZone, .missingZone].contains(scenario) ? 1 : 0)
                if scenario == .missingZone {
                    XCTAssertNil(saved.databaseToken)
                    _ = try await store.fetch()
                    XCTAssertNil(fixture.file(zone))
                    XCTAssertNil(fixture.index.work[zone.key])
                    let missingReads = await calls.total(zone.zoneName)
                    XCTAssertEqual(missingReads, 1)
                }
            case .deleted, .expiredDatabase, .invalidDatabaseToken, .corruptIndex:
                XCTAssertNil(detail)
                XCTAssertNil(saved.zones[zone.key])
                XCTAssertNil(saved.work[zone.key])
                XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.fileURL(zone).path))
                if scenario == .deleted {
                    let generation = await store.summaries().generation
                    do {
                        _ = try await store.add([CloudPlaylistItem(addedAt: Date(), title: "Song")], to: zone, generation: generation)
                        XCTFail("An old sheet targeted an already deleted playlist")
                    } catch { XCTAssertEqual(error as? CloudPlaylistStoreError, .notEditable) }
                    XCTAssertNil(fixture.index.work[zone.key])
                }
            case .rootless, .rootTombstone:
                let rootless = scenario == .rootless ? Fixture.emptyZone : zone
                XCTAssertNil(saved.zones[rootless.key])
                XCTAssertNil(saved.work[rootless.key])
                XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.fileURL(rootless).path))
            case .newerRoot:
                XCTAssertEqual(detail?.summary.isNewerSchema, true)
                XCTAssertEqual(detail?.items.count, 1)
                XCTAssertEqual(saved.zones[zone.key]?.token, Data([7]))
            case .anotherAccount, .zoneWrongAccount:
                XCTAssertNil(detail)
                XCTAssertEqual(saved.databaseToken, scenario == .anotherAccount ? Fixture.databaseToken : Data([2]))
                XCTAssertEqual(saved.zones[zone.key]?.token, Fixture.zoneToken)
                XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.fileURL(zone).path))
            }
        }
    }

    func testEditsReturnRemoteOutcomesAndRepairLocalState() async throws {
        enum Scenario: CaseIterable {
            case createSaved, createRejected, createUnknown, createZoneUnknown
            case addRejected, addUnknown, addRecovered, addLosesRoot, addOffline
            case renameConflict, renameConflictRejected, renameConflictMissing, renameSaveFails, removePartial, removeOffline
            case delete, deleteMissing, deleteWrongAccount, staleEdit, accountChangeDuringModify
        }
        for scenario in Scenario.allCases {
            let fixture = try Fixture(itemCount: scenario == .removePartial ? 201 : scenario == .removeOffline ? 1 : 0)
            defer { fixture.remove() }
            let zone = fixture.zone
            let calls = Calls()
            let request = SuspendedRequest()
            let modifying = XCTestExpectation(description: "CloudKit modify suspended")
            var transport = fixture.transport
            if [.deleteWrongAccount, .staleEdit].contains(scenario) {
                transport.userName = {
                    if scenario == .staleEdit { return "_otherAccount" }
                    return await calls.count("user") == 1 ? Fixture.user : "_otherAccount"
                }
            }
            transport.saveZone = { id in
                XCTAssertTrue([.createSaved, .createUnknown, .createZoneUnknown, .createRejected].contains(scenario))
                await calls.rememberZone(id)
                await calls.count("saveZone")
                if scenario == .createZoneUnknown { throw CKError(.networkFailure) }
            }
            transport.deleteZone = { id in
                if scenario == .createRejected {
                    let created = await calls.createdZone
                    XCTAssertEqual(id, created)
                } else {
                    XCTAssertEqual(id, zone.zoneID)
                }
                await calls.count("deleteZone")
                if scenario == .deleteWrongAccount { throw CKError(.zoneNotFound) }
                if scenario == .deleteMissing { throw CKError(.userDeletedZone) }
            }
            transport.record = { _ in
                if [.addOffline, .removeOffline].contains(scenario) { throw CKError(.networkUnavailable) }
                if await calls.count("root") == 2, scenario == .addLosesRoot { throw CKError(.unknownItem) }
                return Fixture.root(zone)
            }
            transport.modify = { saves, deletes, _ in
                let attempt = await calls.count("modify")
                switch scenario {
                case .createRejected, .addRejected: throw CKError(.quotaExceeded)
                case .createUnknown: throw CKError(.networkFailure)
                case .addUnknown, .addRecovered:
                    await calls.remember(saves.first)
                    throw CKError(.networkFailure)
                case .renameConflict, .renameConflictRejected, .renameConflictMissing:
                    if attempt == 1 || scenario == .renameConflictRejected {
                        throw CKError(.serverRecordChanged, userInfo: [CKRecordChangedErrorServerRecordKey: Fixture.root(zone)])
                    }
                    if scenario == .renameConflictMissing { throw CKError(.zoneNotFound) }
                case .renameSaveFails:
                    try FileManager.default.removeItem(at: fixture.fileURL(zone))
                    try FileManager.default.createDirectory(at: fixture.fileURL(zone), withIntermediateDirectories: true)
                    try Data([1]).write(to: fixture.fileURL(zone).appendingPathComponent("existing"))
                case .accountChangeDuringModify:
                    await request.pause(modifying)
                case .removePartial:
                    if attempt == 2 { throw CKError(.networkFailure) }
                    XCTAssertEqual(deletes.count, 200)
                default: break
                }
                return (Dictionary(uniqueKeysWithValues: saves.map { ($0.recordID, .success($0)) }),
                        Dictionary(uniqueKeysWithValues: deletes.map { ($0, .success(())) }))
            }
            transport.zoneChanges = { _, cursor in
                XCTAssertTrue([.addUnknown, .addRecovered].contains(scenario))
                XCTAssertEqual(cursor, Fixture.zoneToken)
                let saved = await calls.lastRecord
                let record = try XCTUnwrap(saved)
                if scenario == .addRecovered { return Fixture.page([record], token: Data([7])) }
                return .init(records: [record.recordID: .failure(CKError(.unknownItem))], token: Data([7]))
            }

            let store = fixture.store(transport)
            let generation = await store.summaries().generation
            switch scenario {
            case .createSaved, .createUnknown, .createZoneUnknown, .createRejected:
                let result = try await store.create(title: "New", generation: generation)
                let deletes = await calls.total("deleteZone")
                switch scenario {
                case .createSaved:
                    guard case let .saved(created) = result else { XCTFail("Expected saved create"); continue }
                    let detail = await store.playlist(id: created)
                    XCTAssertEqual(detail.value?.summary.title, "New")
                    XCTAssertEqual(deletes, 0)
                case .createUnknown, .createZoneUnknown:
                    XCTAssertEqual(result, .unknown)
                    XCTAssertTrue(fixture.index.work.isEmpty)
                    XCTAssertEqual(fixture.index.databaseToken, Fixture.databaseToken)
                    XCTAssertEqual(deletes, 0)
                default:
                    XCTAssertEqual(result, .rejected)
                    XCTAssertEqual(deletes, 1)
                }
            case .addRejected, .addUnknown, .addRecovered, .addLosesRoot:
                let result = try await store.add([CloudPlaylistItem(addedAt: Date(), title: "Song")], to: zone, generation: generation)
                XCTAssertEqual(result.failed, scenario == .addRejected ? 1 : 0)
                XCTAssertEqual(result.unknown, scenario == .addUnknown ? 1 : 0)
                XCTAssertEqual(result.saved.count, [.addLosesRoot, .addRecovered].contains(scenario) ? 1 : 0)
                XCTAssertEqual(fixture.file(zone)?.items.count, scenario == .addRecovered ? 1 : 0)
                let writes = await calls.total("modify")
                XCTAssertEqual(writes, 1)
                if scenario != .addRejected { XCTAssertEqual(fixture.index.work[zone.key], .fetch) }
            case .addOffline, .removeOffline:
                if scenario == .addOffline {
                    do {
                        _ = try await store.add([CloudPlaylistItem(addedAt: Date(), title: "Song")], to: zone, generation: generation)
                        XCTFail("Offline preflight passed")
                    } catch { XCTAssertEqual((error as? CKError)?.code, .networkUnavailable) }
                } else {
                    let names = try XCTUnwrap(fixture.file(zone)?.items.keys)
                    let result = try await store.remove(Array(names), from: zone, generation: generation)
                    XCTAssertEqual(result.failed, 1)
                }
                let writes = await calls.total("modify")
                XCTAssertEqual(writes, 0)
                XCTAssertTrue(fixture.index.work.isEmpty)
                XCTAssertEqual(fixture.index.zones[zone.key]?.token, Fixture.zoneToken)
            case .renameConflict, .renameConflictRejected, .renameConflictMissing, .renameSaveFails:
                do {
                    try await store.rename(id: zone, title: "Renamed", generation: generation)
                    XCTAssertFalse([.renameConflictMissing, .renameConflictRejected].contains(scenario))
                } catch {
                    if scenario == .renameConflictRejected {
                        XCTAssertEqual((error as? CKError)?.code, .serverRecordChanged)
                    } else {
                        XCTAssertEqual(scenario, .renameConflictMissing)
                        XCTAssertEqual(error as? CloudPlaylistStoreError, .playlistMissing)
                    }
                }
                if scenario == .renameConflict {
                    XCTAssertEqual(fixture.file(zone)?.root?.value?.title, "Renamed")
                } else if scenario == .renameConflictRejected {
                    let attempts = await calls.total("modify")
                    XCTAssertEqual(attempts, 2)
                    XCTAssertEqual(fixture.file(zone)?.root?.value?.title, "Cached")
                    XCTAssertTrue(fixture.index.work.isEmpty)
                } else {
                    XCTAssertEqual(fixture.index.work[zone.key], .fetch)
                    XCTAssertNil(fixture.index.zones[zone.key]?.token)
                }
            case .removePartial:
                let names = try XCTUnwrap(fixture.file(zone)?.items.keys)
                let result = try await store.remove(Array(names), from: zone, generation: generation)
                XCTAssertEqual(result.removed.count, 200)
                XCTAssertEqual(result.unknown, 1)
                XCTAssertEqual(result.failed, 0)
                XCTAssertEqual(fixture.file(zone)?.items.count, 1)
                XCTAssertEqual(fixture.index.work[zone.key], .fetch)
            case .delete, .deleteMissing, .deleteWrongAccount:
                do {
                    try await store.delete(id: zone, generation: generation)
                    XCTAssertNotEqual(scenario, .deleteWrongAccount)
                } catch {
                    XCTAssertEqual(scenario, .deleteWrongAccount)
                    XCTAssertEqual(error as? CloudPlaylistStoreError, .accountChanged)
                }
                XCTAssertEqual(fixture.file(zone) == nil, scenario != .deleteWrongAccount)
                XCTAssertEqual(fixture.index.zones[zone.key] == nil, scenario != .deleteWrongAccount)
            case .staleEdit:
                store.accountDidChange()
                _ = try await store.checkAccount()
                do {
                    _ = try await store.create(title: "Old sheet", generation: generation)
                    XCTFail("Expected old generation to be refused")
                } catch {
                    XCTAssertEqual(error as? CloudPlaylistStoreError, .accountChanged)
                }
                let writes = await calls.total("saveZone")
                XCTAssertEqual(writes, 0)
            case .accountChangeDuringModify:
                let file = fixture.file(zone)
                let index = fixture.index
                let edit = Task { try await store.rename(id: zone, title: "New", generation: generation) }
                await fulfillment(of: [modifying], timeout: 5)
                store.accountDidChange()
                await request.resume()
                do {
                    try await edit.value
                    XCTFail("Accepted an edit from the previous generation")
                } catch {
                    XCTAssertEqual(error as? CloudPlaylistStoreError, .accountChanged)
                }
                XCTAssertEqual(fixture.file(zone), file)
                XCTAssertEqual(fixture.index, index)
            }
        }
    }

    func testAccountSaveFailureHidesOnceWhileTheCheckRemainsPending() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        var transport = fixture.transport
        transport.userName = { "_otherAccount" }
        let store = fixture.store(transport)
        var events = store.accountEvents.makeAsyncIterator()
        let generation = store.accountGeneration

        // A file at the cache directory's path keeps both account writes failing until restored.
        let root = fixture.files.root
        let backup = root.appendingPathExtension("backup")
        let files = FileManager.default
        try files.moveItem(at: root, to: backup)
        defer { try? files.removeItem(at: backup) }
        try Data().write(to: root)

        for _ in 0..<2 {
            do {
                try await store.checkAccount()
                XCTFail("Expected the account save to fail")
            } catch {
                XCTAssertEqual((error as NSError).domain, NSCocoaErrorDomain)
            }
            let cache = await store.summaries()
            XCTAssertEqual(cache.generation, generation + 1)
            XCTAssertTrue(cache.value.isEmpty)
        }

        try files.removeItem(at: root)
        try files.moveItem(at: backup, to: root)
        let settled = try await store.checkAccount()
        XCTAssertTrue(settled)
        let hidden = await events.next()
        let recovered = await events.next()
        XCTAssertEqual(hidden, .hidden(generation: generation + 1))
        XCTAssertEqual(recovered, .settled(generation: generation + 2))
    }

    func testThrottledAccountProbePreservesRetryDelayAndCache() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let throttle = CKError(.requestRateLimited, userInfo: [CKErrorRetryAfterKey: 27.0])
        for throttlesStatus in [true, false] {
            var transport = fixture.transport
            if throttlesStatus { transport.accountStatus = { throw throttle } }
            transport.userName = {
                if throttlesStatus { XCTFail("User lookup followed a throttled status request") }
                throw throttle
            }
            let store = fixture.store(transport)
            let generation = store.accountGeneration
            do {
                try await store.checkAccount()
                XCTFail("Expected account throttling to reach the caller")
            } catch {
                XCTAssertEqual((error as? CKError)?.code, .requestRateLimited)
                XCTAssertEqual((error as? CKError)?.retryAfterSeconds, 27)
            }
            let cached = await store.summaries()
            XCTAssertEqual(cached.generation, generation)
            XCTAssertEqual(cached.value.count, 2)
        }
    }

    func testAccountEventsAndSuspendedRequests() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let request = SuspendedRequest()
        let started = expectation(description: "CloudKit read suspended")
        var transport = fixture.transport
        transport.accountStatus = { .noAccount }
        transport.databaseChanges = { _ in
            await request.pause(started)
            return ([], [fixture.zone.zoneID], Data([2]), false)
        }
        let store = fixture.store(transport)
        let before = await store.summaries()
        var events = store.accountEvents.makeAsyncIterator()
        let fetching = Task { try await store.fetch() }
        await fulfillment(of: [started], timeout: 5)
        let cached = expectation(description: "Both cached reads return while the request is suspended")
        let reading = Task {
            let list = await store.summaries()
            let detail = await store.playlist(id: fixture.zone)
            XCTAssertEqual(list.value.count, 2)
            XCTAssertEqual(detail.value?.summary.title, "Cached")
            XCTAssertEqual(list.generation, before.generation)
            XCTAssertEqual(detail.generation, before.generation)
            cached.fulfill()
        }
        await fulfillment(of: [cached], timeout: 2)
        store.accountDidChange()
        let hidden = await events.next()
        XCTAssertEqual(hidden, .hidden(generation: before.generation + 1))
        XCTAssertFalse(store.isCurrent(generation: before.generation))
        XCTAssertEqual(fixture.files.loadAccount()?.checkPending, true)
        await request.resume()
        await reading.value
        do {
            _ = try await fetching.value
            XCTFail("Stale response was accepted")
        } catch {
            XCTAssertEqual(error as? CloudPlaylistStoreError, .accountChanged)
        }
        XCTAssertEqual(fixture.index.databaseToken, Fixture.databaseToken)
        XCTAssertNotNil(fixture.file(fixture.zone))

        async let first = store.checkAccount()
        async let second = store.checkAccount()
        let settled = try await (first, second)
        let settledEvent = await events.next()
        XCTAssertEqual(settledEvent, .settled(generation: before.generation + 2))
        XCTAssertTrue(settled.0 && settled.1)
        let signedOut = await store.summaries()
        XCTAssertTrue(signedOut.isSignedOut)
        XCTAssertFalse(signedOut.value.isEmpty)
    }
}

private struct Fixture {
    static let user = "_userA"
    static let databaseToken = Data([1])
    static let zoneToken = Data([4])
    static let emptyZone = CloudPlaylistID(uuid: UUID(uuidString: "00000000-0000-0000-0000-000000000003")!)
    let zone = CloudPlaylistID(uuid: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!)
    let other = CloudPlaylistID(uuid: UUID(uuidString: "00000000-0000-0000-0000-000000000002")!)
    let files = CloudPlaylistFiles(root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))

    var index: CloudPlaylistIndex { files.loadIndex(folder: Self.user, database: .private) ?? CloudPlaylistIndex() }
    var sharedIndex: CloudPlaylistIndex { files.loadIndex(folder: Self.user, database: .shared) ?? CloudPlaylistIndex() }

    init(itemCount: Int = 0) throws {
        var index = CloudPlaylistIndex()
        index.databaseToken = Self.databaseToken
        for id in [zone, other] {
            let root = Self.root(id)
            let coder = NSKeyedArchiver(requiringSecureCoding: true)
            root.encodeSystemFields(with: coder)
            coder.finishEncoding()
            var file = CloudPlaylistFile(id)
            file.root = .init(value: CloudPlaylistRoot(title: "Cached", createdAt: Date(timeIntervalSince1970: 100)),
                              systemFields: coder.encodedData)
            if id == zone {
                for _ in 0..<itemCount {
                    file.items[UUID().uuidString] = CloudPlaylistItem(addedAt: Date(), title: "Song")
                }
            }
            index.zones[id.key] = .init(summary: try XCTUnwrap(file.summary), token: Self.zoneToken)
            try files.saveFile(file, folder: Self.user)
        }
        try files.saveAccount(CloudPlaylistAccount(userRecordName: Self.user))
        try files.saveIndex(index, folder: Self.user, database: .private)
    }

    func remove() { try? FileManager.default.removeItem(at: files.root) }
    func file(_ id: CloudPlaylistID) -> CloudPlaylistFile? { files.loadFile(id, folder: Self.user) }
    func fileURL(_ id: CloudPlaylistID) -> URL {
        let user = files.root.appendingPathComponent(Self.user)
        return (id.owner.map { user.appendingPathComponent("Shared").appendingPathComponent($0) } ?? user)
            .appendingPathComponent(id.zoneName + ".json")
    }

    /// `shared` is idle unless a test supplies one.
    func store(_ transport: CloudPlaylistTransport, shared: CloudPlaylistTransport? = nil) -> CloudPlaylistStore {
        CloudPlaylistStore(transport: transport, sharedTransport: shared ?? self.transport, directory: files.root)
    }

    var transport: CloudPlaylistTransport {
        CloudPlaylistTransport(
            accountStatus: { .available }, userName: { Self.user },
            databaseChanges: { _ in ([], [], Data([2]), false) },
            zoneChanges: { _, _ in XCTFail("Unexpected zone fetch"); throw CKError(.internalError) },
            record: { _ in XCTFail("Unexpected record fetch"); throw CKError(.internalError) },
            saveZone: { _ in XCTFail("Unexpected zone save") },
            deleteZone: { _ in XCTFail("Unexpected zone delete") },
            modify: { _, _, _ in XCTFail("Unexpected modify"); throw CKError(.internalError) },
            acceptShare: { _ in XCTFail("Unexpected accept") },
            saveSubscription: {}
        )
    }

    static func root(_ id: CloudPlaylistID, title: String = "Cached") -> CKRecord {
        let record = CKRecord(recordType: CloudPlaylistRecord.rootType, recordID: id.rootID)
        record[CloudPlaylistRecord.Field.schemaVersion] = CloudPlaylistRecord.schemaVersion
        record[CloudPlaylistRecord.Field.title] = title
        record[CloudPlaylistRecord.Field.createdAt] = Date(timeIntervalSince1970: 100)
        return record
    }

    static func item(_ id: CloudPlaylistID, at time: TimeInterval = 200) -> CKRecord {
        let record = CKRecord(recordType: CloudPlaylistRecord.itemType, recordID: CKRecord.ID(recordName: UUID().uuidString, zoneID: id.zoneID))
        record[CloudPlaylistRecord.Field.schemaVersion] = CloudPlaylistRecord.schemaVersion
        record[CloudPlaylistRecord.Field.title] = "Song"
        record[CloudPlaylistRecord.Field.addedAt] = Date(timeIntervalSince1970: time)
        return record
    }

    static func page(_ records: [CKRecord], token: Data, more: Bool = false, share: CloudPlaylistShareInfo? = nil) -> CloudPlaylistTransport.ZonePage {
        .init(records: Dictionary(uniqueKeysWithValues: records.map { ($0.recordID, .success($0)) }), token: token, moreComing: more, share: share)
    }
}

private actor Calls {
    private var counts: [String: Int] = [:]
    private(set) var lastRecord: CKRecord?
    private(set) var createdZone: CKRecordZone.ID?

    @discardableResult
    func count(_ key: String) -> Int {
        counts[key, default: 0] += 1
        return total(key)
    }

    func total(_ key: String) -> Int { counts[key, default: 0] }
    func remember(_ record: CKRecord?) { lastRecord = record }
    func rememberZone(_ zone: CKRecordZone.ID) { createdZone = zone }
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
