import CloudKit
import EnsembleDomain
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
            case delete, deleteMissing, deleteWrongAccount, deleteNewerRoot, staleEdit, accountChangeDuringModify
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
                if scenario == .deleteMissing { throw CKError(.userDeletedZone) }
            }
            transport.record = { _ in
                if [.addOffline, .removeOffline].contains(scenario) { throw CKError(.networkUnavailable) }
                if await calls.count("root") == 2, scenario == .addLosesRoot { throw CKError(.unknownItem) }
                let root = Fixture.root(zone)
                if scenario == .deleteNewerRoot {
                    root[CloudPlaylistRecord.Field.schemaVersion] = CloudPlaylistRecord.schemaVersion + 1
                }
                return root
            }
            transport.modify = { saves, deletes, _ in
                let attempt = await calls.count("modify")
                switch scenario {
                case .createRejected, .addRejected: throw CKError(.quotaExceeded)
                case .createUnknown: throw CKError(.networkFailure)
                case .addUnknown, .addRecovered:
                    // A song is saved under its playlist record, which is what sharing shares.
                    XCTAssertEqual(saves.first?.parent?.recordID, Fixture.root(zone).recordID)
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
                    try await store.editDetails(
                        id: zone, PlaylistDetailsEdit(title: "Renamed"), generation: generation)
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
            case .delete, .deleteMissing, .deleteWrongAccount, .deleteNewerRoot:
                let expected: CloudPlaylistStoreError? = scenario == .deleteWrongAccount ? .accountChanged
                    : scenario == .deleteNewerRoot ? .notEditable : nil
                do {
                    try await store.delete(id: zone, generation: generation)
                    XCTAssertNil(expected)
                } catch {
                    XCTAssertNotNil(expected)
                    XCTAssertEqual(error as? CloudPlaylistStoreError, expected)
                }
                let deletes = await calls.total("deleteZone")
                XCTAssertEqual(deletes, expected == nil ? 1 : 0)
                XCTAssertEqual(fixture.file(zone) == nil, expected == nil)
                XCTAssertEqual(fixture.index.zones[zone.key] == nil, expected == nil)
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
                let edit = Task {
                    try await store.editDetails(
                        id: zone, PlaylistDetailsEdit(title: "New"), generation: generation)
                }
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
    /// Two playlists shared by one person, and the first one's UUID shared by another.
    static let sharedA = CloudPlaylistID(uuid: UUID(uuidString: "00000000-0000-0000-0000-000000000011")!, owner: "_ownerB")
    static let sharedB = CloudPlaylistID(uuid: UUID(uuidString: "00000000-0000-0000-0000-000000000012")!, owner: "_ownerB")
    let files = CloudPlaylistFiles(root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))

    var index: CloudPlaylistIndex { files.loadIndex(folder: Self.user, database: .private) ?? CloudPlaylistIndex() }
    var sharedIndex: CloudPlaylistIndex { files.loadIndex(folder: Self.user, database: .shared) ?? CloudPlaylistIndex() }

    init(itemCount: Int = 0) throws {
        var index = CloudPlaylistIndex()
        index.databaseToken = Self.databaseToken
        for id in [zone, other] {
            var file = CloudPlaylistFile(id)
            file.root = .init(value: CloudPlaylistRoot(title: "Cached", createdAt: Date(timeIntervalSince1970: 100)))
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

    /// A playlist joined through the shared database, cached with its own token.
    func cacheShared(_ id: CloudPlaylistID, share: CloudPlaylistShareInfo? = nil, databaseToken: Data? = Fixture.databaseToken) throws {
        var file = CloudPlaylistFile(id)
        file.root = .init(value: CloudPlaylistRoot(title: "Cached", createdAt: Date(timeIntervalSince1970: 100)))
        file.share = share
        var index = sharedIndex
        index.databaseToken = databaseToken
        index.zones[id.key] = .init(summary: try XCTUnwrap(file.summary), token: Self.zoneToken)
        try files.saveFile(file, folder: Self.user)
        try files.saveIndex(index, folder: Self.user, database: .shared)
    }

    func clearDatabaseToken(_ database: CloudPlaylistDatabase) throws {
        var index = database == .private ? index : sharedIndex
        index.databaseToken = nil
        try files.saveIndex(index, folder: Self.user, database: database)
    }

    /// Every playlist with a cache file, in either database.
    var cached: Set<CloudPlaylistID> {
        Set(CloudPlaylistDatabase.allCases.flatMap { files.idsWithFiles(folder: Self.user, database: $0) })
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
        var page = CloudPlaylistTransport.ZonePage(
            records: Dictionary(uniqueKeysWithValues: records.map { ($0.recordID, .success($0)) }),
            token: token, moreComing: more
        )
        if var info = share, let root = records.first(where: { $0.recordType == CloudPlaylistRecord.rootType }) {
            let shareID = CKRecord.ID(recordName: info.recordName ?? "Share-Test", zoneID: root.recordID.zoneID)
            let record = CKShare(rootRecord: root, shareID: shareID)
            info.recordName = shareID.recordName
            page.records[shareID] = .success(record)
            page.shares[shareID] = info
        }
        return page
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

private actor Saves {
    private(set) var values: [[String?]] = []

    func append(_ value: [String?]) -> Int {
        values.append(value)
        return values.count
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

// MARK: - Sharing: one store, two databases

extension CloudPlaylistStoreTests {
    private static let sharedA = Fixture.sharedA

    func testOnePassReadsBothDatabasesAndEachListingJudgesOnlyItsOwnCache() async throws {
        struct Row {
            var name: String
            var privateToken = true
            var sharedToken = true
            var privateListing: [CloudPlaylistID] = []
            var sharedListing: [CloudPlaylistID] = []
            var sharedDeleted: [CloudPlaylistID] = []
            /// The caches left after one pass, and after a second if the first left work.
            var survivors: Set<CloudPlaylistID>
            var afterRetry: Set<CloudPlaylistID>?
            var sharedZoneError: CKError?
            var sharedListingError: CKError?
        }
        let fixture0 = try Fixture()
        let (zone, other, a, b) = (fixture0.zone, fixture0.other, Self.sharedA, Fixture.sharedB)
        fixture0.remove()
        let all: Set = [zone, other, a, b]
        let rows = [
            Row(name: "both databases read", privateListing: [zone], sharedListing: [a], survivors: all),
            Row(name: "a shared nil-token listing omits a zone", sharedToken: false, sharedListing: [a], survivors: all.subtracting([b])),
            Row(name: "a private nil-token listing omits a zone", privateToken: false, privateListing: [zone], survivors: all.subtracting([other])),
            Row(name: "a shared deletion", sharedDeleted: [b], survivors: all.subtracting([b])),
            Row(name: "a missing shared zone waits for the listing", sharedListing: [a], survivors: all, afterRetry: [zone, other],
                sharedZoneError: CKError(.zoneNotFound)),
            Row(name: "an unreachable shared database", survivors: all, sharedListingError: CKError(.networkFailure)),
        ]
        for row in rows {
            let fixture = try Fixture()
            defer { fixture.remove() }
            try fixture.cacheShared(a)
            try fixture.cacheShared(b)
            if !row.privateToken { try fixture.clearDatabaseToken(.private) }
            if !row.sharedToken { try fixture.clearDatabaseToken(.shared) }
            let calls = Calls()
            var privateTransport = fixture.transport
            var sharedTransport = fixture.transport
            privateTransport.databaseChanges = { _ in (row.privateListing.map(\.zoneID), [], Data([2]), false) }
            privateTransport.zoneChanges = { id, _ in
                await calls.count("private:" + id.zoneName)
                return Fixture.page([Fixture.root(zone, title: "Fresh")], token: Data([8]))
            }
            sharedTransport.databaseChanges = { cursor in
                if let error = row.sharedListingError { throw error }
                // The retry after a missing zone starts at nil and finds the zones gone.
                if cursor == nil, row.sharedZoneError != nil, await calls.count("restart") > 0 { return ([], [], Data([3]), false) }
                return (row.sharedListing.map(\.zoneID), row.sharedDeleted.map(\.zoneID), Data([2]), false)
            }
            sharedTransport.zoneChanges = { id, _ in
                await calls.count("shared:" + id.ownerName + "/" + id.zoneName)
                if let error = row.sharedZoneError { throw error }
                return Fixture.page([Fixture.root(a, title: "Fresh")], token: Data([8]))
            }
            sharedTransport.saveSubscription = { await calls.count("subscription") }
            let store = fixture.store(privateTransport, shared: sharedTransport)

            do {
                _ = try await store.fetch()
                XCTAssertNil(row.sharedListingError, row.name)
            } catch {
                XCTAssertEqual((error as? CKError)?.code, row.sharedListingError?.code, row.name)
            }
            XCTAssertEqual(fixture.cached, row.survivors, row.name)
            let summaries = await store.summaries().value
            XCTAssertEqual(Set(summaries.map(\.id)), row.survivors, row.name)

            switch row.name {
            case "both databases read":
                let reads = await [calls.total("private:" + zone.zoneName), calls.total("shared:_ownerB/" + a.zoneName)]
                XCTAssertEqual(reads, [1, 1])
                let fresh = await store.playlist(id: a).value?.summary.title
                XCTAssertEqual(fresh, "Fresh")
                XCTAssertEqual(fixture.sharedIndex.subscriptionSaved, true)
                _ = try await store.fetch()
                let saves = await calls.total("subscription")
                XCTAssertEqual(saves, 1, "The subscription is saved once per account")
            case "a missing shared zone waits for the listing":
                XCTAssertNil(fixture.sharedIndex.databaseToken)
                XCTAssertNil(fixture.sharedIndex.zones[a.key]?.token)
                // The private database was not touched by the shared failure.
                XCTAssertEqual(fixture.index.zones[zone.key]?.token, Data([4]))
                _ = try await store.fetch()
            case "an unreachable shared database":
                XCTAssertEqual(fixture.index.databaseToken, Data([2]), "The private pass finished before the shared one failed")
                let saves = await calls.total("subscription")
                XCTAssertEqual(saves, 0)
            default: break
            }
            if let afterRetry = row.afterRetry { XCTAssertEqual(fixture.cached, afterRetry, row.name) }
        }
    }

    func testTheSameZoneNameUnderTwoOwnersStaysTwoPlaylists() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let uuid = fixture.zone.uuid
        let ids = [fixture.zone, CloudPlaylistID(uuid: uuid, owner: "_ownerB"), CloudPlaylistID(uuid: uuid, owner: "_ownerC")]
        var shared = fixture.transport
        shared.databaseChanges = { _ in (ids.dropFirst().map(\.zoneID), [], Data([2]), false) }
        shared.zoneChanges = { id, _ in
            let owner = ids.first { $0.zoneID == id }
            return Fixture.page([Fixture.root(try XCTUnwrap(owner), title: "Owned by \(id.ownerName)")], token: Data([8]))
        }
        let store = fixture.store(fixture.transport, shared: shared)
        _ = try await store.fetch()
        let rows = await store.summaries().value
        XCTAssertEqual(Set(rows.map(\.id)), Set(ids).union([fixture.other]))
        XCTAssertEqual(rows.filter { $0.id.zoneName == fixture.zone.zoneName }.count, 3)
        for id in ids.dropFirst() {
            let title = await store.playlist(id: id).value?.summary.title
            XCTAssertEqual(title, "Owned by \(id.owner ?? "")")
            XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.fileURL(id).path))
        }
        let own = await store.playlist(id: fixture.zone).value?.summary.title
        XCTAssertEqual(own, "Cached")
    }

    func testAccessComesFromTheShareAndAViewOnlyPlaylistIsNeverWritten() async throws {
        let rows: [(name: String, owned: Bool, share: CloudPlaylistShareInfo?, access: CloudPlaylistAccess, writable: Bool)] = [
            ("an owner with participants", true, .init(access: .owner, sharedWith: 2, ownerName: "Me"), .owner, true),
            ("an editor, such as one who joined by link", false, .init(access: .edit, sharedWith: 1, ownerName: "Alex"), .edit, true),
            ("a viewer", false, .init(access: .view, ownerName: "Alex"), .view, false),
            ("a joined zone before any read found its share", false, nil, .view, false),
        ]
        for row in rows {
            let fixture = try Fixture()
            defer { fixture.remove() }
            let id = row.owned ? fixture.zone : Self.sharedA
            var privateTransport = fixture.transport
            var sharedTransport = fixture.transport
            let (token, zoneIDs) = (Data([2]), [id.zoneID])
            if row.owned { privateTransport.databaseChanges = { _ in (zoneIDs, [], token, false) } }
            else { sharedTransport.databaseChanges = { _ in (zoneIDs, [], token, false) } }
            let reading: @Sendable (CKRecordZone.ID, Data?) async throws -> CloudPlaylistTransport.ZonePage = { _, _ in
                Fixture.page([Fixture.root(id)], token: Data([8]), share: row.share)
            }
            privateTransport.zoneChanges = reading
            sharedTransport.zoneChanges = reading
            let store = fixture.store(privateTransport, shared: sharedTransport)
            _ = try await store.fetch()
            let read = await store.playlist(id: id).value
            let summary = try XCTUnwrap(read?.summary)
            XCTAssertEqual(summary.access, row.access, row.name)
            XCTAssertEqual(summary.sharedWith, row.share?.sharedWith ?? 0, row.name)
            XCTAssertEqual(summary.ownerName, row.share?.ownerName, row.name)
            // The share is cached, so a relaunch shows the same access without a read.
            let relaunched = fixture.store(privateTransport, shared: sharedTransport)
            let cachedAccess = await relaunched.summaries().value.first { $0.id == id }?.access
            XCTAssertEqual(cachedAccess, row.access, row.name)
        }

        // Edits: a view-only playlist is refused before any request; an editable joined one writes to the shared database.
        for writable in [false, true] {
            let fixture = try Fixture()
            defer { fixture.remove() }
            let id = Self.sharedA
            try fixture.cacheShared(id, share: .init(access: writable ? .edit : .view))
            let calls = Calls()
            var privateTransport = fixture.transport
            privateTransport.userName = { await calls.count("account"); return Fixture.user }
            privateTransport.record = { _ in await calls.count("record"); return Fixture.root(id) }
            var sharedTransport = fixture.transport
            sharedTransport.record = { _ in await calls.count("record"); return Fixture.root(id) }
            sharedTransport.modify = { saves, deletes, _ in
                await calls.count("modify")
                return (Dictionary(uniqueKeysWithValues: saves.map { ($0.recordID, .success($0)) }),
                        Dictionary(uniqueKeysWithValues: deletes.map { ($0, .success(())) }))
            }
            let store = fixture.store(privateTransport, shared: sharedTransport)
            let generation = await store.summaries().generation
            let edits: [() async throws -> Void] = [
                { _ = try await store.add([CloudPlaylistItem(addedAt: Date(), title: "Song")], to: id, generation: generation) },
                {
                    try await store.editDetails(
                        id: id, PlaylistDetailsEdit(title: "New"), generation: generation)
                },
                { _ = try await store.remove(["00000000-0000-0000-0000-0000000000AA"], from: id, generation: generation) },
            ]
            if writable {
                try await edits[1]()
                let title = await store.playlist(id: id).value?.summary.title
                let modifies = await calls.total("modify")
                XCTAssertEqual(title, "New")
                XCTAssertEqual(modifies, 1)
            } else {
                for edit in edits {
                    do {
                        try await edit()
                        XCTFail("A view-only edit was accepted")
                    } catch { XCTAssertEqual(error as? CloudPlaylistStoreError, .viewOnly) }
                }
                let requests = await [calls.total("account"), calls.total("record"), calls.total("modify")]
                XCTAssertEqual(requests, [0, 0, 0], "A refused edit sends nothing")
            }
        }
    }

    func testEditDetailsWritesOnlyChangedFieldsOnTheLiveRootAndOnAConflictRetry() async throws {
        func root(_ id: CloudPlaylistID, title: String, summary: String) -> CKRecord {
            let record = Fixture.root(id, title: title)
            record[CloudPlaylistRecord.Field.summary] = summary
            return record
        }
        let cases: [(PlaylistDetailsEdit, title: String, summary: String, hasCover: Bool)] = [
            (PlaylistDetailsEdit(cover: .set(Data("cover".utf8))), "Owner renamed", "Owner newer", true),
            (PlaylistDetailsEdit(summary: "Mine"), "Owner renamed", "Mine", false),
        ]
        for (edit, title, summary, hasCover) in cases {
            let id = Self.sharedA
            let fixture = try Fixture()
            defer { fixture.remove() }
            try fixture.cacheShared(id, share: .init(access: .edit))
            let saves = Saves()
            var shared = fixture.transport
            shared.record = { _ in root(id, title: "Owner title", summary: "Owner note") }
            shared.modify = { records, _, _ in
                let record = records[0]
                let attempt = await saves.append(
                    [
                        record[CloudPlaylistRecord.Field.title] as? String,
                        record[CloudPlaylistRecord.Field.summary] as? String,
                    ])
                if attempt == 1 {
                    throw CKError(
                        .serverRecordChanged,
                        userInfo: [
                            CKRecordChangedErrorServerRecordKey: root(
                                id, title: "Owner renamed", summary: "Owner newer")
                        ])
                }
                return ([record.recordID: .success(record)], [:])
            }
            let store = fixture.store(fixture.transport, shared: shared)
            try await store.editDetails(id: id, edit, generation: await store.summaries().generation)
            let written = await saves.values
            XCTAssertEqual(
                written.first, ["Owner title", edit.summary ?? "Owner note"], "The live read keeps untouched fields")
            XCTAssertEqual(written.last, [title, summary], "The retry keeps the newer untouched fields")
            let saved = await store.playlist(id: id).value?.summary
            XCTAssertEqual(saved?.title, title)
            XCTAssertEqual(saved?.summary, summary)
            XCTAssertEqual(saved?.coverURL != nil, hasCover)
        }
    }

    func testPermissionFailureAfterADowngradeIsRejectedAndQueuesARefresh() async throws {
        enum Edit: CaseIterable { case addBatch, addRecord, removeRecord, rename }
        for edit in Edit.allCases {
            let id = Self.sharedA
            let fixture = try Fixture()
            defer { fixture.remove() }
            try fixture.cacheShared(id, share: .init(access: .edit, ownerName: "Alex"))
            let itemName = UUID().uuidString
            var cached = try XCTUnwrap(fixture.file(id))
            cached.items[itemName] = CloudPlaylistItem(addedAt: Date(), title: "Song")
            try fixture.files.saveFile(cached, folder: Fixture.user)
            var shared = fixture.transport
            shared.record = { _ in Fixture.root(id) }
            shared.modify = { saves, deletes, _ in
                switch edit {
                case .addBatch, .rename: throw CKError(.permissionFailure)
                case .addRecord:
                    return (Dictionary(uniqueKeysWithValues: saves.map { ($0.recordID, .failure(CKError(.permissionFailure))) }), [:])
                case .removeRecord:
                    return ([:], Dictionary(uniqueKeysWithValues: deletes.map { ($0, .failure(CKError(.permissionFailure))) }))
                }
            }
            // The refresh finds the downgrade.
            shared.databaseChanges = { _ in ([], [], Data([2]), false) }
            shared.zoneChanges = { _, cursor in
                XCTAssertNil(cursor, "The refresh rereads the zone from nil")
                let song = Fixture.item(id)
                let shareID = CKRecord.ID(recordName: UUID().uuidString, zoneID: id.zoneID)
                var page = Fixture.page([Fixture.root(id), song], token: Data([8]),
                                        share: .init(access: .edit, recordName: shareID.recordName))
                page.records[shareID] = .failure(CKError(.networkFailure))
                return page
            }
            let store = fixture.store(fixture.transport, shared: shared)
            let generation = await store.summaries().generation
            switch edit {
            case .addBatch, .addRecord:
                let result = try await store.add([CloudPlaylistItem(addedAt: Date(), title: "New")], to: id, generation: generation)
                XCTAssertEqual([result.failed, result.unknown, result.saved.count], [1, 0, 0], "\(edit)")
                XCTAssertTrue(result.accessDenied, "\(edit)")
            case .removeRecord:
                let result = try await store.remove([itemName], from: id, generation: generation)
                XCTAssertEqual([result.failed, result.unknown, result.removed.count], [1, 0, 0], "\(edit)")
            case .rename:
                do {
                    try await store.editDetails(
                        id: id, PlaylistDetailsEdit(title: "New"), generation: generation);
                    XCTFail("Rename accepted")
                }
                catch { XCTAssertEqual((error as? CKError)?.code, .permissionFailure) }
            }
            XCTAssertEqual(fixture.sharedIndex.work[id.key], .fetch, "\(edit)")
            XCTAssertNil(fixture.sharedIndex.zones[id.key]?.token, "\(edit)")
            let title = await store.playlist(id: id).value?.summary.title
            XCTAssertEqual(title, "Cached", "A rejected edit keeps the cache")
            _ = try await store.fetch()
            let after = await store.playlist(id: id).value
            XCTAssertEqual(after?.summary.access, .view, "\(edit)")
            XCTAssertEqual(after?.items.count, 1, "A failed share read keeps songs visible")
            XCTAssertEqual(fixture.sharedIndex.work[id.key], .fetch, "The share read can recover")
        }
    }

    func testAcceptAndLeaveOutcomes() async throws {
        let id = Self.sharedA
        enum Case: CaseIterable {
            case pending, alreadyAccepted, removed, rejected, notAPlaylistZone, notTheRoot
            case incrementalEmpty, authoritativeAbsence, acceptedLoading, acceptedZoneBusy, alreadyAcceptedOffline
            case owner, wrongOwner, accountChangesWhileAccepting
        }
        for scenario in Case.allCases {
            let fixture = try Fixture()
            defer { fixture.remove() }
            let calls = Calls()
            if scenario == .incrementalEmpty {
                var index = CloudPlaylistIndex()
                index.databaseToken = Fixture.databaseToken
                try fixture.files.saveIndex(index, folder: Fixture.user, database: .shared)
            }
            var privateTransport = fixture.transport
            privateTransport.userName = {
                if scenario == .accountChangesWhileAccepting, await calls.total("accept") > 0 { return "_other" }
                return Fixture.user
            }
            var shared = fixture.transport
            let isOffline = scenario == .acceptedLoading || scenario == .alreadyAcceptedOffline
            shared.record = { recordID in
                XCTAssertEqual(recordID, id.rootID)
                if isOffline { throw CKError(.networkFailure) }
                if scenario == .authoritativeAbsence { throw CKError(.zoneNotFound) }
                if scenario != .alreadyAccepted {
                    let accepts = await calls.total("accept")
                    XCTAssertEqual(accepts, 1, "The join established membership")
                }
                return Fixture.root(id)
            }
            shared.databaseChanges = { cursor in
                if isOffline { throw CKError(.networkFailure) }
                if scenario == .incrementalEmpty {
                    XCTAssertNotNil(cursor)
                    return ([], [], Data([2]), false)
                }
                return (scenario == .authoritativeAbsence ? [] : [id.zoneID], [], Data([2]), false)
            }
            shared.zoneChanges = { _, _ in
                if scenario == .acceptedZoneBusy { throw CKError(.zoneBusy) }
                return Fixture.page([Fixture.root(id)], token: Data([8]), share: .init(access: .edit))
            }
            let store = fixture.store(privateTransport, shared: shared)
            let generation = store.accountGeneration
            let ownerLink = scenario == .owner || scenario == .wrongOwner
            let invitedRoot: CKRecord.ID = switch scenario {
            case .owner, .wrongOwner: fixture.zone.rootID
            case .notTheRoot: CKRecord.ID(recordName: UUID().uuidString, zoneID: id.zoneID)
            case .notAPlaylistZone: CKRecord.ID(recordName: CloudPlaylistRecord.rootName, zoneID: .init(zoneName: "Settings", ownerName: "_ownerB"))
            default: id.rootID
            }
            let status: CKShare.ParticipantAcceptanceStatus = switch scenario {
            case .removed: .removed
            case .owner, .wrongOwner, .alreadyAccepted, .alreadyAcceptedOffline: .accepted
            default: .pending
            }
            let expectedError: CloudPlaylistStoreError? = switch scenario {
            case .removed, .authoritativeAbsence: .playlistMissing
            case .notAPlaylistZone, .notTheRoot: .notAPlaylistZone
            case .wrongOwner, .accountChangesWhileAccepting: .accountChanged
            default: nil
            }
            let expectedCloudError: CKError.Code? = switch scenario {
            case .alreadyAcceptedOffline: .networkFailure
            case .rejected: .unknownItem
            default: nil
            }
            do {
                let joined = try await store.accept(
                    root: invitedRoot, role: ownerLink ? .owner : .privateUser, status: status,
                    owner: scenario == .owner ? Fixture.user : "_ownerB", generation: generation
                ) {
                    await calls.count("accept")
                    if scenario == .rejected { throw CKError(.unknownItem) }
                }
                XCTAssertNil(expectedError, "\(scenario)")
                XCTAssertNil(expectedCloudError, "\(scenario)")
                XCTAssertEqual(joined, ownerLink ? fixture.zone : id)
                let detail = await store.playlist(id: joined).value
                if scenario == .acceptedLoading || scenario == .acceptedZoneBusy {
                    XCTAssertNil(detail)
                    XCTAssertEqual(fixture.sharedIndex.work[id.key], .fetch)
                } else {
                    XCTAssertEqual(detail?.summary.access, ownerLink ? .owner : .edit)
                }
            } catch {
                XCTAssertTrue(expectedError != nil || expectedCloudError != nil, "\(scenario)")
                XCTAssertEqual(error as? CloudPlaylistStoreError, expectedError, "\(scenario)")
                XCTAssertEqual((error as? CKError)?.code, expectedCloudError, "\(scenario)")
            }
            let accepts = await calls.total("accept")
            let shouldAccept = status == .pending && scenario != .notAPlaylistZone && scenario != .notTheRoot
            XCTAssertEqual(accepts, shouldAccept ? 1 : 0, "\(scenario)")
        }

        enum LeaveCase: CaseIterable { case left, replaced, replacedDuringDelete, goneInFeed, unclear, wrongAccount, owner, deleteJoined }
        for scenario in LeaveCase.allCases {
            let fixture = try Fixture()
            defer { fixture.remove() }
            let old = CKShare(rootRecord: Fixture.root(id))
            let root = Fixture.root(id)
            let current = CKShare(rootRecord: root)
            try fixture.cacheShared(id, share: .init(access: .view, recordName: old.recordID.recordName))
            let calls = Calls()
            var privateTransport = fixture.transport
            privateTransport.userName = {
                if scenario == .wrongAccount, await calls.total("modify") > 0 { return "_other" }
                return Fixture.user
            }
            var shared = fixture.transport
            shared.record = { _ in
                if scenario == .goneInFeed { throw CKError(.zoneNotFound) }
                return root
            }
            shared.modify = { _, deletes, _ in
                await calls.count("modify")
                XCTAssertEqual(deletes, [current.recordID], "Leave resolves the root's current share")
                switch scenario {
                case .replacedDuringDelete: return ([:], [current.recordID: .failure(CKError(.unknownItem))])
                case .unclear: throw CKError(.networkFailure)
                default: return ([:], [current.recordID: .success(())])
                }
            }
            shared.databaseChanges = { _ in ([], scenario == .goneInFeed ? [id.zoneID] : [], Data([2]), false) }
            shared.zoneChanges = { _, _ in
                // The zone's inventory can contain more than one share. The root names the only one that counts.
                let live = Fixture.root(id)
                var page = Fixture.page([live], token: Data([8]), share: .init(access: .edit, recordName: "Share-Replacement"))
                page.records[current.recordID] = .success(current)
                page.shares[current.recordID] = .init(access: .view, recordName: current.recordID.recordName)
                return page
            }
            let store = fixture.store(privateTransport, shared: shared)
            let generation = store.accountGeneration
            do {
                switch scenario {
                case .owner: try await store.leave(fixture.zone, generation: generation)
                case .deleteJoined: try await store.delete(id: id, generation: generation)
                default: try await store.leave(id, generation: generation)
                }
                XCTAssertTrue([.left, .replaced, .goneInFeed].contains(scenario))
            } catch {
                switch scenario {
                case .replacedDuringDelete: XCTAssertEqual(error as? CloudPlaylistStoreError, .unexpectedResponse)
                case .unclear: XCTAssertEqual((error as? CKError)?.code, .networkFailure)
                case .wrongAccount: XCTAssertEqual(error as? CloudPlaylistStoreError, .accountChanged)
                case .owner, .deleteJoined: XCTAssertEqual(error as? CloudPlaylistStoreError, .notEditable)
                default: XCTFail("Leave failed: \(scenario)")
                }
            }
            let leavesCache = ![.left, .replaced, .goneInFeed].contains(scenario)
            XCTAssertEqual(fixture.file(id) != nil, leavesCache, "\(scenario)")
            XCTAssertEqual(fixture.sharedIndex.zones[id.key] != nil, leavesCache, "\(scenario)")
            if scenario == .replacedDuringDelete {
                XCTAssertEqual(fixture.file(id)?.share?.recordName, "Share-Replacement")
                XCTAssertEqual(fixture.file(id)?.summary?.access, .edit)
            }
        }
    }

    func testSharedRenameChecksTheLiveAccountBeforeBothSavesAndCachePublication() async throws {
        enum ChangePoint: CaseIterable { case rootRead, conflict, saved }
        for change in ChangePoint.allCases {
            let fixture = try Fixture()
            defer { fixture.remove() }
            let id = Self.sharedA
            try fixture.cacheShared(id, share: .init(access: .edit))
            let calls = Calls()
            var account = fixture.transport
            account.userName = {
                await calls.total("switched") > 0 ? "_other" : Fixture.user
            }
            var shared = fixture.transport
            shared.record = { _ in
                if change == .rootRead { await calls.count("switched") }
                return Fixture.root(id)
            }
            shared.modify = { saves, _, _ in
                await calls.count("modify")
                await calls.count("switched")
                if change == .conflict {
                    throw CKError(.serverRecordChanged, userInfo: [CKRecordChangedErrorServerRecordKey: Fixture.root(id)])
                }
                return ([id.rootID: .success(saves[0])], [:])
            }
            let store = fixture.store(account, shared: shared)
            do {
                try await store.editDetails(
                    id: id, PlaylistDetailsEdit(title: "New"), generation: store.accountGeneration)
                XCTFail("Rename succeeded under a different account")
            } catch {
                XCTAssertEqual(error as? CloudPlaylistStoreError, .accountChanged)
            }
            let saves = await calls.total("modify")
            XCTAssertEqual(saves, change == .rootRead ? 0 : 1)
            XCTAssertEqual(fixture.file(id)?.summary?.title, "Cached")
        }
    }

    func testAnAccountChangeAcrossASuspendedSharedRequestNeverCrossesAccounts() async throws {
        for suspendsListing in [true, false] {
            let fixture = try Fixture()
            defer { fixture.remove() }
            let a = Self.sharedA
            try fixture.cacheShared(a)
            let request = SuspendedRequest()
            let started = expectation(description: "Shared request suspended")
            let calls = Calls()
            var shared = fixture.transport
            shared.databaseChanges = { _ in
                if suspendsListing { await request.pause(started) }
                return ([a.zoneID], [], Data([2]), false)
            }
            shared.zoneChanges = { _, _ in
                await request.pause(started)
                return Fixture.page([Fixture.root(a, title: "From the previous account")], token: Data([8]))
            }
            shared.saveSubscription = { await calls.count("subscription") }
            let store = fixture.store(fixture.transport, shared: shared)
            let sharedBefore = fixture.sharedIndex
            let file = fixture.file(a)
            let fetching = Task { try await store.fetch() }
            await fulfillment(of: [started], timeout: 5)
            store.accountDidChange()
            await request.resume()
            do {
                _ = try await fetching.value
                XCTFail("A response from the previous account was accepted: \(suspendsListing)")
            } catch { XCTAssertEqual(error as? CloudPlaylistStoreError, .accountChanged) }
            XCTAssertEqual(fixture.file(a), file)
            // A listing finished before the change is the old account's own, committed with its work; the zone is not.
            XCTAssertEqual(fixture.sharedIndex.databaseToken, suspendsListing ? sharedBefore.databaseToken : Data([2]))
            XCTAssertEqual(fixture.sharedIndex.zones, sharedBefore.zones)
            let saves = await calls.total("subscription")
            XCTAssertEqual(saves, 0, "No subscription for an account that was left")
            let hidden = await store.summaries().value
            XCTAssertTrue(hidden.isEmpty)
        }
    }

    func testAStageOneCacheFolderIsStillReadAndReplayedInFullOnce() async throws {
        let fixture = try Fixture()
        fixture.remove()
        defer { fixture.remove() }
        // Stage 1 wrote no owner, share or subscription key anywhere.
        let id = fixture.zone
        let user = fixture.files.root.appendingPathComponent(Fixture.user)
        try FileManager.default.createDirectory(at: user, withIntermediateDirectories: true)
        let item = "00000000-0000-0000-0000-0000000000AA"
        try Data(#"{"userRecordName":"_userA","checkPending":false,"isSignedOut":false}"#.utf8)
            .write(to: fixture.files.root.appendingPathComponent("account.json"))
        try Data(#"""
        {"databaseToken":"AQ==","work":{},"zones":{"\#(id.zoneName)":{"token":"BA==",
        "summary":{"zoneName":"\#(id.zoneName)","title":"Old","itemCount":1,"isNewerSchema":false}}}}
        """#.utf8).write(to: user.appendingPathComponent("index.json"))
        try Data(#"""
        {"zoneName":"\#(id.zoneName)","root":{"value":{"title":"Old","createdAt":100}},
        "items":{"\#(item)":{"addedAt":200,"title":"Song"}}}
        """#.utf8).write(to: user.appendingPathComponent(id.zoneName + ".json"))

        let calls = Calls()
        var transport = fixture.transport
        transport.zoneChanges = { _, cursor in
            XCTAssertNil(cursor, "An upgraded cache reads each playlist again in full")
            if await calls.count("zone") == 1 { throw CKError(.networkFailure) }
            let root = Fixture.root(id, title: "Old")
            root[CloudPlaylistRecord.Field.summary] = "Notes"
            let song = CKRecord(
                recordType: CloudPlaylistRecord.itemType, recordID: CKRecord.ID(recordName: item, zoneID: id.zoneID))
            song[CloudPlaylistRecord.Field.schemaVersion] = CloudPlaylistRecord.schemaVersion
            song[CloudPlaylistRecord.Field.title] = "Song"
            song[CloudPlaylistRecord.Field.addedAt] = Date(timeIntervalSince1970: 200)
            song[CloudPlaylistRecord.Field.position] = 1.0
            return Fixture.page([root, song], token: Data([5]))
        }
        let store = fixture.store(transport)
        let summaries = await store.summaries().value
        XCTAssertEqual(summaries.map(\.id), [id])
        XCTAssertEqual(summaries.first?.access, .owner)
        let detail = await store.playlist(id: id).value
        XCTAssertEqual(detail?.items.map(\.recordName), [item])

        do { _ = try await store.fetch(); XCTFail("The replay's failure was hidden") } catch {}
        let kept = await store.playlist(id: id).value
        XCTAssertEqual(kept?.summary.title, "Old", "The old copy stays until the replay succeeds")
        XCTAssertEqual(kept?.isComplete, false)
        XCTAssertEqual(fixture.index.format, CloudPlaylistIndex.currentFormat)

        _ = try await store.fetch()
        let replayed = await store.playlist(id: id).value
        XCTAssertEqual(replayed?.summary.summary, "Notes")
        XCTAssertEqual(replayed?.items.first?.value.position, 1)
        XCTAssertEqual(replayed?.isComplete, true)
        XCTAssertEqual(fixture.index.zones[id.key]?.token, Data([5]))
        _ = try await store.fetch()
        let zoneReads = await calls.total("zone")
        XCTAssertEqual(zoneReads, 2, "The replay happens once")
    }

    func testAnUnreadableRecordNeverDropsWhatIsCachedAndLeavesTheCopyIncomplete() async throws {
        let fixture = try Fixture(itemCount: 1)
        defer { fixture.remove() }
        let id = fixture.zone
        let cachedSong = try XCTUnwrap(fixture.file(id)?.items.keys.first)
        let newer = UUID().uuidString
        let calls = Calls()
        var transport = fixture.transport
        transport.databaseChanges = { _ in ([id.zoneID], [], Data([2]), false) }
        transport.zoneChanges = { _, cursor in
            let read = await calls.count("zone")
            XCTAssertEqual(cursor, read == 1 ? Fixture.zoneToken : Data([5]))
            let root = Fixture.root(id)
            let song = Fixture.item(id)
            let sameSong = CKRecord(
                recordType: CloudPlaylistRecord.itemType,
                recordID: CKRecord.ID(recordName: cachedSong, zoneID: id.zoneID))
            let newerSong = CKRecord(
                recordType: CloudPlaylistRecord.itemType, recordID: CKRecord.ID(recordName: newer, zoneID: id.zoneID))
            newerSong[CloudPlaylistRecord.Field.schemaVersion] = CloudPlaylistRecord.schemaVersion + 1
            if read == 1 {
                root[CloudPlaylistRecord.Field.title] = nil
                return Fixture.page([root, sameSong, newerSong], token: Data([5]))
            }
            for field in [
                CloudPlaylistRecord.Field.schemaVersion, CloudPlaylistRecord.Field.title,
                CloudPlaylistRecord.Field.addedAt,
            ] {
                sameSong[field] = song[field]
            }
            return Fixture.page([root, sameSong], token: Data([6]))
        }
        let store = fixture.store(transport)
        _ = try await store.fetch()

        let read = await store.playlist(id: id).value
        let unreadable = try XCTUnwrap(read)
        XCTAssertEqual(unreadable.summary.title, "Cached", "A malformed root keeps the cached playlist")
        XCTAssertEqual(
            unreadable.items.map(\.recordName), [cachedSong], "A malformed song keeps its last readable value")
        XCTAssertEqual(unreadable.unreadableItems, [newer])
        XCTAssertFalse(unreadable.isComplete)

        _ = try await store.fetch()
        let readable = await store.playlist(id: id).value
        XCTAssertEqual(readable?.unreadableItems, [newer], "Only a newer read of that record clears it")
        XCTAssertEqual(readable?.isComplete, false)
        XCTAssertEqual(readable?.items.map(\.recordName), [cachedSong])
    }

    func testAFullReplayKeepsWhatItCannotReadAndDropsOnlyWhatIsGone() async throws {
        let fixture = try Fixture(itemCount: 2)
        defer { fixture.remove() }
        let id = fixture.zone
        var cached = try XCTUnwrap(fixture.file(id))
        let kept = try XCTUnwrap(cached.items.keys.sorted().first)
        let cover = id.zoneName + "-cached.jpg"
        let coverURL = fixture.files.coverURL(cover, id, folder: Fixture.user)
        try Data("cover".utf8).write(to: coverURL)
        cached.cover = cover
        try fixture.files.saveFile(cached, folder: Fixture.user)
        let missing = fixture.files.root.appendingPathComponent("missing.jpg")
        var transport = fixture.transport
        transport.databaseChanges = { _ in ([id.zoneID], [], Data([2]), false) }
        transport.zoneChanges = { _, cursor in
            if cursor != nil { throw CKError(.changeTokenExpired) }
            let root = Fixture.root(id)
            root[CloudPlaylistRecord.Field.cover] = CKAsset(fileURL: missing)
            let malformed = CKRecord(
                recordType: CloudPlaylistRecord.itemType, recordID: CKRecord.ID(recordName: kept, zoneID: id.zoneID))
            return Fixture.page([root, malformed], token: Data([5]))
        }
        let store = fixture.store(transport)

        for replay in 1...2 {
            _ = try await store.fetch()
            let read = await store.playlist(id: id).value
            let snapshot = try XCTUnwrap(read)
            XCTAssertEqual(
                snapshot.items.map(\.recordName), [kept], "Replay \(replay) drops only the song it no longer lists")
            XCTAssertEqual(snapshot.items.first?.value.title, "Song", "An unreadable song keeps its cached details")
            XCTAssertFalse(snapshot.isComplete)
            XCTAssertEqual(fixture.file(id)?.cover, cover, "A missing asset keeps the last cover")
            XCTAssertTrue(FileManager.default.fileExists(atPath: coverURL.path))
            XCTAssertNil(fixture.index.zones[id.key]?.token, "and the playlist is read again")
        }
    }

    func testAReorderFromAStaleCopyUsesTheLiveOrderAndWritesAtomically() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cloud = CloudPlaylistMemoryCloud(user: "_a")
        let server = cloud.transport(shared: false)
        let calls = Calls()
        var transport = server
        transport.modify = { saves, deletes, atomic in
            await calls.count(atomic ? "atomic" : "separate")
            return try await server.modify(saves, deletes, atomic)
        }
        let store = CloudPlaylistStore(
            transport: transport, sharedTransport: cloud.transport(shared: true), directory: directory)
        let id = await cloud.seed(
            user: "_a", title: "Mix", items: (0..<5).map { CloudPlaylistItem(addedAt: Date(), title: "\($0)") })
        _ = try await store.checkAccount()
        _ = try await store.fetch()
        let generation = await store.summaries().generation
        let seeded = await store.playlist(id: id).value?.items.map(\.recordName) ?? []
        let (a, b, c, d, e) = (seeded[0], seeded[1], seeded[2], seeded[3], seeded[4])
        try await store.reorder(seeded, in: id, generation: generation)

        let moved = try await server.record(CKRecord.ID(recordName: d, zoneID: id.zoneID))
        moved[CloudPlaylistRecord.Field.position] = 1.5
        _ = try await server.modify([moved], [], false)
        try await store.reorder([a, e, b, c, d], in: id, generation: generation)
        _ = try await store.fetch()

        let read = await store.playlist(id: id).value
        let positions = read?.items.compactMap(\.value.position) ?? []
        XCTAssertEqual(read?.items.map(\.recordName), [a, e, b, c, d])
        XCTAssertEqual(Set(positions).count, 5, "No two songs share a position")
        let separate = await calls.total("separate")
        XCTAssertEqual(separate, 0)
    }

    func testACoverIsKeptOnlyFromACommittedReadAndSurvivesAMissingAsset() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let id = fixture.zone
        let asset = fixture.files.root.appendingPathComponent("upload.jpg")
        try Data("cover".utf8).write(to: asset)
        let missing = fixture.files.root.appendingPathComponent("missing.jpg")
        let calls = Calls()
        var transport = fixture.transport
        transport.databaseChanges = { _ in ([id.zoneID], [], Data([2]), false) }
        transport.zoneChanges = { _, _ in
            let root = Fixture.root(id)
            switch await calls.count("zone") {
            case 1:
                root[CloudPlaylistRecord.Field.cover] = CKAsset(fileURL: asset)
                return Fixture.page([root], token: Data([5]), more: true)
            case 2: throw CKError(.internalError)
            case 3:
                root[CloudPlaylistRecord.Field.cover] = CKAsset(fileURL: asset)
                return Fixture.page([root], token: Data([6]))
            default:
                root[CloudPlaylistRecord.Field.cover] = CKAsset(fileURL: missing)
                return Fixture.page([root], token: Data([7]))
            }
        }
        let folder = fixture.fileURL(id).deletingLastPathComponent()
        func covers() throws -> [String] {
            try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasSuffix(".jpg") }
        }
        let store = fixture.store(transport)

        _ = try await store.fetch()
        XCTAssertEqual(try covers(), [], "A failed read leaves no cover behind")

        _ = try await store.fetch()
        let cover = try XCTUnwrap(fixture.file(id)?.cover)
        XCTAssertEqual(try covers(), [cover])

        _ = try await store.fetch()
        XCTAssertEqual(fixture.file(id)?.cover, cover, "An asset without its data keeps the last cover")
        XCTAssertEqual(try covers(), [cover])
        XCTAssertNil(fixture.index.zones[id.key]?.token, "and the playlist is read again")
    }

    func testAThreeThousandSongZoneReadsEveryMoreComingPage() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let id = Self.sharedA
        let calls = Calls()
        var shared = fixture.transport
        shared.databaseChanges = { _ in ([id.zoneID], [], Data([2]), false) }
        shared.zoneChanges = { _, cursor in
            let page = await calls.count("page")
            XCTAssertEqual(cursor, page == 1 ? nil : Data([UInt8(page)]), "Each page continues from the previous token")
            let records = (0..<1000).map { Fixture.item(id, at: Double(page * 1000 + $0)) } + (page == 1 ? [Fixture.root(id)] : [])
            return Fixture.page(records, token: Data([UInt8(page + 1)]), more: page < 3, share: page == 1 ? .init(access: .edit) : nil)
        }
        let store = fixture.store(fixture.transport, shared: shared)
        _ = try await store.fetch()
        let read = await store.playlist(id: id).value
        let detail = try XCTUnwrap(read)
        XCTAssertEqual(detail.items.count, 3000)
        XCTAssertEqual(detail.summary.itemCount, 3000)
        XCTAssertEqual(detail.summary.access, .edit, "The share on the first page survives the later ones")
        XCTAssertEqual(detail.items.map(\.value.addedAt), detail.items.map(\.value.addedAt).sorted())
        XCTAssertEqual(fixture.sharedIndex.zones[id.key]?.token, Data([4]))
    }

    func testPrepareShareSharesTheRootAndItsSongsAndReusesItsShare() async throws {
        enum Existing { case none, sameTitle, otherTitle }
        for existing in [Existing.none, .sameTitle, .otherTitle] {
            let fixture = try Fixture()
            defer { fixture.remove() }
            let id = fixture.zone
            let calls = Calls()
            let root = Fixture.root(id)
            let orphan = Fixture.item(id)
            let parented = Fixture.item(id)
            parented.setParent(id.rootID)
            let existingShare = CKShare(rootRecord: root)
            existingShare[CKShare.SystemFieldKey.title] = existing == .sameTitle ? "Cached" : "Old name"
            var transport = fixture.transport
            transport.record = { recordID in
                if recordID == id.rootID { return existing == .none ? Fixture.root(id) : root }
                XCTAssertEqual(recordID, existingShare.recordID)
                return existingShare
            }
            transport.zoneChanges = { _, _ in Fixture.page([Fixture.root(id), orphan, parented], token: Data([5])) }
            transport.modify = { saves, _, atomic in
                if let share = saves.first as? CKShare {
                    await calls.count("share")
                    XCTAssertEqual(share[CKShare.SystemFieldKey.title] as? String, "Cached")
                    if existing == .none {
                        XCTAssertTrue(atomic)
                        XCTAssertEqual(saves.map(\.recordID), [share.recordID, id.rootID], "The share and the root save together")
                        XCTAssertEqual(share.publicPermission, CKShare.ParticipantPermission.none, "A new share is invited-only")
                        XCTAssertEqual(share.recordID.zoneID, id.zoneID)
                    }
                } else {
                    await calls.count("parents")
                    XCTAssertEqual(saves.map(\.recordID), [orphan.recordID], "Only songs without a parent are given one")
                    XCTAssertEqual(saves.first?.parent?.recordID, id.rootID)
                }
                return (Dictionary(uniqueKeysWithValues: saves.map { ($0.recordID, .success($0)) }), [:])
            }
            let store = fixture.store(transport)
            let generation = await store.summaries().generation
            let share = try await store.prepareShare(id, generation: generation)
            XCTAssertEqual(share[CKShare.SystemFieldKey.title] as? String, "Cached")
            let saved = await [calls.total("parents"), calls.total("share")]
            XCTAssertEqual(saved, existing == .none ? [1, 1] : [0, existing == .sameTitle ? 0 : 1], "\(existing)")
        }
        let fixture = try Fixture()
        defer { fixture.remove() }
        let store = fixture.store(fixture.transport)
        let generation = await store.summaries().generation
        do { _ = try await store.prepareShare(Self.sharedA, generation: generation); XCTFail("A participant prepared a share") }
        catch { XCTAssertEqual(error as? CloudPlaylistStoreError, .notEditable) }
    }

    func testFirstShareRequiresACompleteSongInventoryAndEveryReparentSave() async throws {
        enum Case: CaseIterable { case failedRead, missingSave, unrelatedUUID }
        for scenario in Case.allCases {
            let fixture = try Fixture()
            defer { fixture.remove() }
            let id = fixture.zone
            let song = Fixture.item(id)
            let unrelated = CKRecord(recordType: "Other", recordID: .init(recordName: UUID().uuidString, zoneID: id.zoneID))
            let calls = Calls()
            var transport = fixture.transport
            transport.record = { _ in Fixture.root(id) }
            transport.zoneChanges = { _, _ in
                var page = Fixture.page([song, unrelated], token: Data([8]))
                if scenario == .failedRead { page.records[song.recordID] = .failure(CKError(.networkFailure)) }
                return page
            }
            transport.modify = { saves, _, atomic in
                if atomic { await calls.count("share") }
                else {
                    XCTAssertEqual(saves.map(\.recordID), [song.recordID], "Only songs are parented")
                    if scenario == .missingSave { return ([:], [:]) }
                }
                return (Dictionary(uniqueKeysWithValues: saves.map { ($0.recordID, .success($0)) }), [:])
            }
            let store = fixture.store(transport)
            do {
                _ = try await store.prepareShare(id, generation: store.accountGeneration)
                XCTAssertEqual(scenario, .unrelatedUUID)
            } catch {
                switch scenario {
                case .failedRead: XCTAssertEqual((error as? CKError)?.code, .networkFailure)
                case .missingSave: XCTAssertEqual(error as? CloudPlaylistStoreError, .unexpectedResponse)
                case .unrelatedUUID: XCTFail("Unrelated record prevented sharing")
                }
            }
            let shareSaves = await calls.total("share")
            XCTAssertEqual(shareSaves, scenario == .unrelatedUUID ? 1 : 0)
        }
    }

    func testAtomicShareConflictOnRootRetriesOrReusesTheWinningShare() async throws {
        for partial in [false, true] {
            let fixture = try Fixture()
            defer { fixture.remove() }
            let id = fixture.zone
            let calls = Calls()
            let winningRoot = Fixture.root(id)
            let winningShare = CKShare(rootRecord: winningRoot)
            winningShare[CKShare.SystemFieldKey.title] = "Cached"
            var transport = fixture.transport
            transport.record = { recordID in
                if recordID == winningShare.recordID { return winningShare }
                let attempts = await calls.total("atomic")
                return partial && attempts == 1 ? winningRoot : Fixture.root(id)
            }
            transport.zoneChanges = { _, _ in Fixture.page([], token: Data([8])) }
            transport.modify = { saves, _, atomic in
                XCTAssertTrue(atomic)
                let shareID = saves[0].recordID
                if await calls.count("atomic") == 1 {
                    let rootError = CKError(.serverRecordChanged)
                    let shareError = CKError(.batchRequestFailed)
                    if partial {
                        let errors = [id.rootID: rootError, shareID: shareError]
                        throw CKError(.partialFailure, userInfo: [CKPartialErrorsByItemIDKey: errors])
                    }
                    return ([id.rootID: .failure(rootError), shareID: .failure(shareError)], [:])
                }
                return (Dictionary(uniqueKeysWithValues: saves.map { ($0.recordID, .success($0)) }), [:])
            }
            let store = fixture.store(transport)
            let share = try await store.prepareShare(id, generation: store.accountGeneration)
            let attempts = await calls.total("atomic")
            XCTAssertEqual(attempts, partial ? 1 : 2)
            if partial { XCTAssertEqual(share.recordID, winningShare.recordID) }
        }
    }

    /// The cache never serves a recorded deletion, and one database failing never stops the other's pass.
    func testARecordedDeletionIsNeverServedAndOneDatabaseFailureDoesNotBlockTheOther() async throws {
        let a = Self.sharedA
        let b = CloudPlaylistID(uuid: Fixture.sharedB.uuid, owner: "_ownerC")
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.cacheShared(a)
        try fixture.cacheShared(b)
        // The cleanup of a's file fails: the folder is read-only.
        let folder = fixture.fileURL(a).deletingLastPathComponent()
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path) }
        var privateTransport = fixture.transport
        privateTransport.databaseChanges = { _ in throw CKError(.serviceUnavailable) }
        var shared = fixture.transport
        let calls = Calls()
        shared.databaseChanges = { _ in await calls.count("shared"); return ([b.zoneID], [a.zoneID], Data([9]), false) }
        shared.zoneChanges = { _, _ in Fixture.page([Fixture.root(b, title: "Fresh")], token: Data([8])) }
        let store = fixture.store(privateTransport, shared: shared)
        let before = await store.summaries().value.count
        XCTAssertEqual(before, 4)
        do { _ = try await store.fetch(); XCTFail("The private failure was not reported") }
        catch { XCTAssertEqual((error as? CKError)?.code, .serviceUnavailable) }
        let ran = await calls.total("shared")
        XCTAssertEqual(ran, 1, "The shared pass ran after the private one failed")
        let rows = await store.summaries().value
        XCTAssertFalse(rows.contains { $0.id == a }, "A recorded deletion is not served while its cleanup is retried")
        let detail = await store.playlist(id: a).value
        XCTAssertNil(detail)
        XCTAssertEqual(rows.first { $0.id == b }?.title, "Fresh")
        XCTAssertEqual(fixture.sharedIndex.work[a.key], .delete, "The cleanup is retried")
    }

    /// A zone in a feed as both changed and deleted (left, then joined again) is read, and a zone that really
    /// went appears only in the deleted list. A live account check precedes committing shared data.
    func testAZoneInBothListsIsReadAndASharedCommitChecksTheLiveAccount() async throws {
        let a = Self.sharedA
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.cacheShared(a)
        var shared = fixture.transport
        shared.databaseChanges = { _ in ([a.zoneID], [a.zoneID], Data([9]), false) }
        shared.zoneChanges = { _, _ in Fixture.page([Fixture.root(a, title: "Rejoined")], token: Data([8])) }
        let store = fixture.store(fixture.transport, shared: shared)
        _ = try await store.fetch()
        let title = await store.playlist(id: a).value?.summary.title
        XCTAssertEqual(title, "Rejoined")

        // The account differs on the live check although no change notification arrived.
        let other = try Fixture()
        defer { other.remove() }
        try other.cacheShared(a)
        let calls = Calls()
        var privateTransport = other.transport
        privateTransport.userName = { await calls.count("probe") > 1 ? "_other" : Fixture.user }
        let guarded = other.store(privateTransport, shared: shared)
        do { _ = try await guarded.fetch(); XCTFail("Shared data was committed for another account") }
        catch { XCTAssertEqual(error as? CloudPlaylistStoreError, .accountChanged) }
        XCTAssertEqual(other.file(a)?.root?.value?.title, "Cached")
    }
}

#if DEBUG
extension CloudPlaylistStoreTests {
    func testDetailsReachAParticipantAndATitleOnlySaveKeepsThem() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cloud = CloudPlaylistMemoryCloud(user: "_a")
        let store = cloud.makeStore(directory: directory) { true }
        func open(as user: String) async throws -> CloudPlaylistSummary? {
            await cloud.switchUser(user)
            _ = try await store.checkAccount()
            _ = try await store.fetch()
            return await store.summaries().value.first
        }
        let cover = Data("cover".utf8)

        let id = await cloud.seed(
            user: "_a", title: "Mix", items: [CloudPlaylistItem(addedAt: Date(), title: "Song")])
        await cloud.share(title: "Mix", with: "_b", access: .edit)
        _ = try await open(as: "_a")
        try await store.editDetails(
            id: id, PlaylistDetailsEdit(summary: "For the road", cover: .set(cover)),
            generation: await store.summaries().generation
        )

        let joinedSummary = try await open(as: "_b")
        let joined = try XCTUnwrap(joinedSummary)
        XCTAssertEqual(joined.summary, "For the road")
        XCTAssertEqual(try joined.coverURL.map { try Data(contentsOf: $0) }, cover)

        let shared = cloud.transport(shared: true)
        let live = try await shared.record(joined.id.rootID)
        live[CloudPlaylistRecord.Field.title] = "Older build rename"
        _ = try await shared.modify([live], [], true)
        let renamedSummary = try await open(as: "_b")
        let renamed = try XCTUnwrap(renamedSummary)
        XCTAssertEqual(renamed.title, "Older build rename")
        XCTAssertEqual(renamed.summary, "For the road")
        XCTAssertEqual(try renamed.coverURL.map { try Data(contentsOf: $0) }, cover)

        try await store.editDetails(
            id: joined.id, PlaylistDetailsEdit(summary: "", cover: .remove),
            generation: await store.summaries().generation
        )
        let clearedSummary = await store.summaries().value.first
        let cleared = try XCTUnwrap(clearedSummary)
        XCTAssertNil(cleared.summary)
        XCTAssertNil(cleared.coverURL)
        XCTAssertFalse(FileManager.default.fileExists(atPath: try XCTUnwrap(renamed.coverURL).path))
    }

    /// The Debug stand-in for two people: one store, switching users like an account change.
    func testTheMemoryCloudSharesAPlaylistBetweenTwoUsers() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cloud = CloudPlaylistMemoryCloud(user: "_a")
        let store = cloud.makeStore(directory: directory) { true }
        let song = CloudPlaylistItem(addedAt: Date(), title: "Song")
        func open(as user: String) async throws -> [CloudPlaylistSummary] {
            await cloud.switchUser(user)
            _ = try await store.checkAccount()
            _ = try await store.fetch()
            return await store.summaries().value
        }

        await cloud.seed(user: "_a", title: "Mix", items: [song])
        await cloud.share(title: "Mix", with: "_b", access: .edit)
        await cloud.share(title: "Mix", with: "_c", access: .view)
        _ = try await open(as: "_a")
        let joined = try await open(as: "_b")
        let id = try XCTUnwrap(joined.first?.id)
        XCTAssertEqual(joined.count, 1)
        XCTAssertEqual(joined.first?.access, .edit)
        XCTAssertEqual(joined.first?.sharedWith, 1)
        XCTAssertEqual(id.owner, "_a")
        let generation = await store.summaries().generation
        _ = try await store.add([song], to: id, generation: generation)
        let shared = cloud.transport(shared: true)
        let wrongParent = Fixture.item(id)
        wrongParent.setParent(Fixture.item(id).recordID)
        let rejected = try await shared.modify([wrongParent], [], false)
        do { _ = try rejected.saveResults[wrongParent.recordID]?.get(); XCTFail("A song escaped the shared hierarchy") }
        catch { XCTAssertEqual((error as? CKError)?.code, .permissionFailure) }

        do { try await cloud.add(user: "_c", to: "Mix", items: [song]); XCTFail("A viewer wrote") }
        catch { XCTAssertEqual((error as? CKError)?.code, .permissionFailure) }

        let owned = try await open(as: "_a")
        XCTAssertEqual(owned.first?.itemCount, 2, "The owner sees the participant's song")
        XCTAssertEqual(owned.first?.sharedWith, 2)
        await cloud.unshare(title: "Mix", with: "_b")
        let afterRemoval = try await open(as: "_b")
        XCTAssertTrue(afterRemoval.isEmpty, "A removed participant loses the cache")
        let stillShared = try await open(as: "_c")
        XCTAssertEqual(stillShared.count, 1)

        // Added back after the removal, the playlist is read again, not dropped by the old deletion.
        await cloud.switchUser("_a")
        await cloud.share(title: "Mix", with: "_b", access: .edit)
        let rejoined = try await open(as: "_b")
        XCTAssertEqual(rejoined.count, 1)
        XCTAssertEqual(rejoined.first?.itemCount, 2)

        // A song saved under the root moves the root's change tag. A rename still saves, from a fresh read.
        try await cloud.add(user: "_a", to: "Mix", items: [song])
        let joinedID = try XCTUnwrap(rejoined.first).id
        try await store.editDetails(
            id: joinedID, PlaylistDetailsEdit(title: "Renamed"),
            generation: await store.summaries().generation)
        let renamed = await store.playlist(id: joinedID).value?.summary.title
        XCTAssertEqual(renamed, "Renamed")

        let empty = await cloud.seed(user: "_a", title: "Empty", items: [])
        await cloud.switchUser("_a")
        let privateDB = cloud.transport(shared: false)
        let stale = try await privateDB.record(empty.rootID)
        try await cloud.add(user: "_a", to: "Empty", items: [song])
        let candidate = CKShare(rootRecord: stale)
        let conflicting = try await privateDB.modify([candidate, stale], [], true)
        let expectedErrors = [(stale.recordID, CKError.Code.serverRecordChanged), (candidate.recordID, .batchRequestFailed)]
        for (recordID, expected) in expectedErrors {
            let response = try XCTUnwrap(conflicting.saveResults[recordID])
            do { _ = try response.get(); XCTFail("The failed batch saved a record") }
            catch { XCTAssertEqual((error as? CKError)?.code, expected) }
        }
        let live = try await privateDB.record(empty.rootID)
        XCTAssertNil(live.share)
        do { _ = try await privateDB.record(candidate.recordID); XCTFail("A failed batch left a share") }
        catch { XCTAssertEqual((error as? CKError)?.code, .unknownItem) }
        try await cloud.removeFirstSong(user: "_a", from: "Empty")
        await cloud.share(title: "Empty", with: "_b", access: .edit)
        await cloud.share(title: "Empty", with: "_c", access: .view)
        for member in ["_b", "_c"] {
            for (title, expected) in [("Renamed", CKError.Code.referenceViolation), ("Empty", .permissionFailure)] {
                do { try await cloud.deletePlaylistRecord(user: member, titled: title); XCTFail("A participant deleted the root") }
                catch { XCTAssertEqual((error as? CKError)?.code, expected) }
            }
        }
    }
}
#endif
