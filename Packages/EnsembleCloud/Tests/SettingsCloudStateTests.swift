import CloudKit
import EnsembleDomain
import os
import XCTest
@testable import EnsembleCloud
@testable import EnsembleRules

final class SettingsCloudStateTests: XCTestCase {
    private let fields = Data("system".utf8)
    private let old = Date(timeIntervalSince1970: 1_000)
    private let new = Date(timeIntervalSince1970: 2_000)

    func testServerSideLossNeverClearsLocalValues() {
        let pins = EnsembleKVSKey.pins
        let losses: [(String, (inout SettingsCloudState) -> Void)] = [
            ("record deleted", { $0.forgetServerRecord(pins) }),
            ("zone deleted", { $0.forgetServerState(dropPending: false) }),
            ("account switched", { $0.forgetServerState(dropPending: true) }),
        ]
        for (label, loss) in losses {
            var state = SettingsCloudState()
            _ = state.receive(.setting(payload: "[]", modifiedAt: old), isNewerSchema: false, systemFields: fields, for: pins)
            XCTAssertTrue(state.hasRecord(pins), label)
            loss(&state)
            XCTAssertEqual(state.value(for: pins), .setting(payload: "[]", modifiedAt: old), label)
            XCTAssertFalse(state.hasRecord(pins), "\(label): reads as missing so it is seeded again")
        }

        // An unreadable record keeps the last good value.
        var state = SettingsCloudState()
        _ = state.receive(.setting(payload: "blue", modifiedAt: old), isNewerSchema: false, systemFields: fields, for: EnsembleKVSKey.accentColor)
        XCTAssertFalse(state.receive(nil, isNewerSchema: false, systemFields: fields, for: EnsembleKVSKey.accentColor))
        XCTAssertEqual(state.value(for: EnsembleKVSKey.accentColor), .setting(payload: "blue", modifiedAt: old))
    }

    func testConflictsMergeLibraryFlagsPerEntryAndOtherwiseNewestWins() throws {
        func flags(_ entries: [EnsembleLibraryFlagEntry]) throws -> String {
            try XCTUnwrap(SettingsCloudMerge.encodedLibraryFlags(Dictionary(uniqueKeysWithValues: entries.map { ($0.key, $0) })))
        }
        let localFlags = try flags([
            EnsembleLibraryFlagEntry(key: "a", isEnabled: false, updatedAt: 20),
            EnsembleLibraryFlagEntry(key: "b", isEnabled: true, updatedAt: 10),
        ])
        let serverFlags = try flags([
            EnsembleLibraryFlagEntry(key: "a", isEnabled: true, updatedAt: 10),
            EnsembleLibraryFlagEntry(key: "b", isEnabled: false, updatedAt: 20),
        ])
        let mergedFlags = try flags([
            EnsembleLibraryFlagEntry(key: "a", isEnabled: false, updatedAt: 20),
            EnsembleLibraryFlagEntry(key: "b", isEnabled: false, updatedAt: 20),
        ])

        let cases: [(name: String, local: SettingsCloudValue, server: SettingsCloudValue, expected: SettingsCloudValue, staysPending: Bool)] = [
            (EnsembleKVSKey.libraryFlags, .setting(payload: localFlags, modifiedAt: new), .setting(payload: serverFlags, modifiedAt: old),
             .setting(payload: mergedFlags, modifiedAt: new), true),
            (EnsembleKVSKey.accentColor, .setting(payload: "red", modifiedAt: new), .setting(payload: "blue", modifiedAt: old),
             .setting(payload: "red", modifiedAt: new), true),
            (EnsembleKVSKey.accentColor, .setting(payload: "red", modifiedAt: old), .setting(payload: "blue", modifiedAt: new),
             .setting(payload: "blue", modifiedAt: new), false),
            (SettingsCloudRecord.profileName, .profile(displayName: "Me", lastModified: old, hasImage: false),
             .profile(displayName: "Them", lastModified: new, hasImage: true),
             .profile(displayName: "Them", lastModified: new, hasImage: true), false),
        ]
        for testCase in cases {
            var state = SettingsCloudState()
            XCTAssertTrue(state.saveLocal(testCase.local, for: testCase.name))
            _ = state.receive(testCase.server, isNewerSchema: false, systemFields: fields, for: testCase.name)
            XCTAssertEqual(state.value(for: testCase.name), testCase.expected, testCase.name)
            XCTAssertEqual(state.pending.contains(testCase.name), testCase.staysPending, testCase.name)
        }

        let identity = HiddenMediaIdentity(kind: .album, itemID: "1", sourceCompositeKey: "plex:a:s:1")
        let other = HiddenMediaIdentity(kind: .track, itemID: "2", sourceCompositeKey: "plex:a:s:1")
        var state = SettingsCloudState()
        _ = state.saveLocal(.hiddenMedia([HiddenMediaMutation(identity: identity, isHidden: true, modifiedAt: new)]), for: SettingsCloudRecord.hiddenMediaName)
        _ = state.receive(
            .hiddenMedia([HiddenMediaMutation(identity: other, isHidden: true, modifiedAt: old)]),
            isNewerSchema: false, systemFields: fields, for: SettingsCloudRecord.hiddenMediaName
        )
        guard case let .hiddenMedia(merged) = state.value(for: SettingsCloudRecord.hiddenMediaName) else {
            return XCTFail("hidden media missing")
        }
        XCTAssertEqual(Set(merged.map(\.identity)), [identity, other])
    }

    func testNewerSchemaIsNeitherAppliedNorOverwritten() {
        var state = SettingsCloudState()
        _ = state.saveLocal(.setting(payload: "blue", modifiedAt: old), for: EnsembleKVSKey.accentColor)
        XCTAssertFalse(state.receive(nil, isNewerSchema: true, systemFields: fields, for: EnsembleKVSKey.accentColor))
        XCTAssertEqual(state.value(for: EnsembleKVSKey.accentColor), .setting(payload: "blue", modifiedAt: old))
        XCTAssertTrue(state.hasRecord(EnsembleKVSKey.accentColor))
        XCTAssertFalse(state.pending.contains(EnsembleKVSKey.accentColor))
        XCTAssertFalse(state.saveLocal(.setting(payload: "red", modifiedAt: new), for: EnsembleKVSKey.accentColor))
    }

    func testSaveIsConfirmedOnlyWhenNoEditFollowedIt() {
        var state = SettingsCloudState()
        let first = SettingsCloudValue.setting(payload: "red", modifiedAt: old)
        _ = state.saveLocal(first, for: EnsembleKVSKey.accentColor)
        _ = state.saveLocal(.setting(payload: "green", modifiedAt: new), for: EnsembleKVSKey.accentColor)
        state.confirmSaved(first, systemFields: fields, for: EnsembleKVSKey.accentColor)
        XCTAssertTrue(state.pending.contains(EnsembleKVSKey.accentColor))
        state.confirmSaved(.setting(payload: "green", modifiedAt: new), systemFields: fields, for: EnsembleKVSKey.accentColor)
        XCTAssertFalse(state.pending.contains(EnsembleKVSKey.accentColor))
    }

    func testSharedPlaylistPersonalEntriesMergeInAnyOrderAndLeaveWithTheAccount() throws {
        typealias Entry = SharedPlaylistPersonalEntry
        let name = SettingsCloudRecord.sharedPlaylistPersonalName
        let later = Date(timeIntervalSince1970: 3_000)
        let local: [String: Entry] = [
            "a": Entry(rating: 10, ratedAt: new, lastPlayed: old),
            "b": Entry(lastPlayed: later),
        ]
        let server: [String: Entry] = [
            "a": Entry(rating: 2, ratedAt: old, lastPlayed: later),
            "c": Entry(rating: 0, ratedAt: later),
        ]
        let expected: [String: Entry] = [
            "a": Entry(rating: 10, ratedAt: new, lastPlayed: later),
            "b": Entry(lastPlayed: later),
            "c": Entry(rating: 0, ratedAt: later),
        ]
        XCTAssertEqual(Entry.merged(local, server), expected)
        XCTAssertEqual(Entry.merged(server, local), expected)
        XCTAssertEqual(Entry.merged(expected, local), expected)
        XCTAssertEqual(
            Entry(rating: 10, ratedAt: old).merged(with: Entry(rating: 2, ratedAt: old)),
            Entry(rating: 2, ratedAt: old).merged(with: Entry(rating: 10, ratedAt: old)))
        XCTAssertEqual(
            Entry(rating: 4).merged(with: Entry(rating: 4, ratedAt: .distantPast)),
            Entry(rating: 4, ratedAt: .distantPast).merged(with: Entry(rating: 4)))

        var state = SettingsCloudState()
        let localPayload = try XCTUnwrap(Entry.payload(local))
        XCTAssertTrue(state.saveLocal(.setting(payload: localPayload, modifiedAt: old), for: name))
        _ = state.receive(
            .setting(payload: try XCTUnwrap(Entry.payload(server)), modifiedAt: new),
            isNewerSchema: false, systemFields: fields, for: name)
        guard case let .setting(payload, _)? = state.value(for: name) else { return XCTFail("no value") }
        XCTAssertEqual(Entry.decoded(from: payload), expected)
        XCTAssertTrue(state.pending.contains(name), "the merge still has to reach the server")

        XCTAssertTrue(state.forgetAccountValues())
        XCTAssertNil(state.value(for: name))
        XCTAssertFalse(state.pending.contains(name), "nothing of one account is sent to the next")
    }

    func testUnreadablePersonalRecordKeepsTheLastGoodValue() throws {
        let name = SettingsCloudRecord.sharedPlaylistPersonalName
        let good = SettingsCloudValue.setting(
            payload: try XCTUnwrap(SharedPlaylistPersonalEntry.payload(["a": .init(rating: 8, ratedAt: old)])),
            modifiedAt: old)
        let unreadable: [SettingsCloudValue] = [
            .setting(payload: #"{"a":{"rating":"#, modifiedAt: new),
            .profile(displayName: nil, lastModified: new, hasImage: false),
        ]
        let rejectedFields = Data("rejected".utf8)
        for value in unreadable {
            var state = SettingsCloudState()
            _ = state.receive(good, isNewerSchema: false, systemFields: fields, for: name)
            XCTAssertFalse(state.receive(value, isNewerSchema: false, systemFields: rejectedFields, for: name))
            XCTAssertEqual(state.value(for: name), good)

            let edit = SettingsCloudValue.setting(
                payload: try XCTUnwrap(
                    SharedPlaylistPersonalEntry.payload([
                        "a": .init(rating: 8, ratedAt: old), "b": .init(lastPlayed: old),
                    ])),
                modifiedAt: old)
            XCTAssertTrue(state.saveLocal(edit, for: name))
            XCTAssertFalse(state.receive(value, isNewerSchema: false, systemFields: rejectedFields, for: name))
            XCTAssertEqual(state.value(for: name), edit)
            XCTAssertTrue(state.pending.contains(name))
            XCTAssertEqual(state.entries[name]?.systemFields, fields, "a rejected record's change tag is never adopted")
            XCTAssertNil(state.valueToSend(name), "nothing overwrites a record this device could not read")

            let readable = SettingsCloudValue.setting(
                payload: try XCTUnwrap(SharedPlaylistPersonalEntry.payload(["c": .init(rating: 2, ratedAt: new)])),
                modifiedAt: new)
            _ = state.receive(readable, isNewerSchema: false, systemFields: rejectedFields, for: name)
            XCTAssertEqual(state.entries[name]?.systemFields, rejectedFields)
            guard case let .setting(payload, _)? = state.valueToSend(name) else { return XCTFail("edit was dropped") }
            XCTAssertEqual(SharedPlaylistPersonalEntry.decoded(from: payload)?.keys.sorted(), ["a", "b", "c"])
        }
    }

    func testPersonalValuesNeverPassToAnotherAccount() {
        let name = SettingsCloudRecord.sharedPlaylistPersonalName
        let value = SettingsCloudValue.setting(payload: "{}", modifiedAt: old)
        var state = SettingsCloudState()
        XCTAssertTrue(state.saveLocal(value, for: name))

        XCTAssertTrue(state.adoptPersonalOwner("A"), "values without a known owner are never claimed")
        XCTAssertNil(state.value(for: name))
        XCTAssertTrue(state.saveLocal(value, for: name))
        XCTAssertFalse(state.adoptPersonalOwner("A"))
        XCTAssertEqual(state.value(for: name), value)

        XCTAssertTrue(state.adoptPersonalOwner("B"))
        XCTAssertNil(state.value(for: name))
        XCTAssertFalse(state.pending.contains(name))
        XCTAssertEqual(state.personalOwner, "B")
    }

    func testSourceInventoryConflictsAndOwnerChangesKeepTombstonesScoped() throws {
        let name = EnsembleSourceInventory.recordName
        func value(_ accounts: [EnsembleSourceInventory.Account], at date: Date) throws -> SettingsCloudValue {
            let payload = try XCTUnwrap(EnsembleSourceInventory(accounts: accounts).payload())
            return .setting(payload: payload, modifiedAt: date)
        }
        let tombstone = try value(
            [
                .init(provider: .plex, accountID: "plex", displayName: "Plex Account", updatedAt: 20, removedAt: 20)
            ], at: old)
        let staleRefresh = try value(
            [
                .init(provider: .plex, accountID: "plex", displayName: "Robin", addedAt: 10, updatedAt: 30)
            ], at: new)
        var state = SettingsCloudState()
        _ = state.adoptPersonalOwner("A")
        XCTAssertTrue(state.saveLocal(tombstone, for: name))
        _ = state.receive(staleRefresh, isNewerSchema: false, systemFields: fields, for: name)
        guard case let .setting(merged, _)? = state.valueToSend(name) else { return XCTFail("Missing merged removal") }
        XCTAssertEqual(EnsembleSourceInventory.decoded(from: merged)?.accounts.first?.isRemoved, true)
        let future = SettingsCloudValue.setting(payload: #"{"version":2,"accounts":[]}"#, modifiedAt: new)
        XCTAssertFalse(state.receive(future, isNewerSchema: false, systemFields: fields, for: name))
        guard case let .setting(retained, _)? = state.value(for: name) else {
            return XCTFail("Missing retained removal")
        }
        XCTAssertEqual(retained, merged)
        XCTAssertNil(state.valueToSend(name))
        XCTAssertTrue(state.adoptPersonalOwner("B"))
        XCTAssertNil(state.value(for: name))
        XCTAssertFalse(state.pending.contains(name))
    }

    func testLegacyInventoryIsDiscardedEvenWhenPersonalOwnerAlreadyMatches() async throws {
        let name = EnsembleSourceInventory.recordName
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let inventory = EnsembleSourceInventory(accounts: [
            .init(provider: .plex, accountID: "person-A", displayName: "Person A")
        ])
        var legacy = SettingsCloudState()
        legacy.personalOwner = "person-B"
        XCTAssertTrue(
            legacy.saveLocal(.setting(payload: try XCTUnwrap(inventory.payload()), modifiedAt: old), for: name))
        try JSONEncoder().encode(legacy).write(to: directory.appendingPathComponent("settings-cloud.json"))
        let store = SettingsCloudStore(directory: directory, isEnabled: false)
        await store.adoptAccount("person-B")
        let payload = await store.settingPayload(for: name)
        let hasRecord = await store.hasRecord(name)
        XCTAssertNil(payload)
        XCTAssertFalse(hasRecord)
    }

    func testQueuedSourceInventoryEditsBindAndRebaseAgainstConflicts() throws {
        let name = EnsembleSourceInventory.recordName
        func account(_ time: Double, removal: Bool) -> EnsembleSourceInventory.Account {
            .init(
                provider: .plex, accountID: "plex", displayName: "Robin", addedAt: removal ? 0 : time,
                updatedAt: time, removedAt: removal ? time : nil)
        }
        func remote(_ account: EnsembleSourceInventory.Account) throws -> SettingsCloudValue {
            .setting(payload: try XCTUnwrap(EnsembleSourceInventory(accounts: [account]).payload()), modifiedAt: new)
        }
        func materialized(_ state: SettingsCloudState) throws -> EnsembleSourceInventory.Account {
            guard case let .setting(payload, _)? = state.sourceInventoryToSend() else {
                throw CocoaError(.coderValueNotFound)
            }
            return try XCTUnwrap(EnsembleSourceInventory.decoded(from: payload)?.accounts.first)
        }
        var state = SettingsCloudState()
        let signIn = account(990, removal: false)
        state.queueSourceInventoryEdit(signIn)
        state = try JSONDecoder().decode(SettingsCloudState.self, from: JSONEncoder().encode(state))
        XCTAssertNil(state.sourceInventoryToSend())
        _ = state.adoptPersonalOwner("A")
        _ = state.receive(
            try remote(account(1000, removal: true)), isNewerSchema: false, systemFields: fields, for: name)
        XCTAssertGreaterThan(try materialized(state).addedAt, 1000)
        _ = state.receive(
            try remote(account(1200, removal: true)), isNewerSchema: false, systemFields: fields, for: name)
        XCTAssertGreaterThan(try materialized(state).addedAt, 1200)
        let sent = try XCTUnwrap(state.sourceInventoryEdits)
        state.queueSourceInventoryEdit(account(995, removal: true))
        state.confirmSourceInventoryEdits(sent)
        _ = state.receive(
            try remote(account(1300, removal: false)), isNewerSchema: false, systemFields: fields, for: name)
        let removal = try materialized(state)
        XCTAssertGreaterThan(try XCTUnwrap(removal.removedAt), 1300)
        XCTAssertTrue(removal.isRemoved)
        _ = state.adoptPersonalOwner("B")
        XCTAssertNil(state.sourceInventoryToSend())
    }

    func testSourceInventoryEditsAfterSignOutOnlyFollowLastOwner() throws {
        var state = SettingsCloudState()
        _ = state.adoptPersonalOwner("A")
        _ = state.adoptPersonalOwner(nil)
        state.queueSourceInventoryEdit(.init(provider: .plex, accountID: "plex", displayName: "Robin", addedAt: 1000))
        let onDisk = try JSONEncoder().encode(state)

        var returningOwner = try JSONDecoder().decode(SettingsCloudState.self, from: onDisk)
        XCTAssertNil(returningOwner.sourceInventoryToSend())
        _ = returningOwner.adoptPersonalOwner("A")
        XCTAssertNotNil(returningOwner.sourceInventoryToSend())

        var differentOwner = try JSONDecoder().decode(SettingsCloudState.self, from: onDisk)
        _ = differentOwner.adoptPersonalOwner("B")
        XCTAssertNil(differentOwner.sourceInventoryEdits)
        XCTAssertNil(differentOwner.sourceInventoryToSend())
    }

    func testLatePersonalResponseNeverRegressesAConfirmedEdit() throws {
        let name = SettingsCloudRecord.sharedPlaylistPersonalName
        func value(_ rating: Int, at date: Date) throws -> SettingsCloudValue {
            .setting(
                payload: try XCTUnwrap(
                    SharedPlaylistPersonalEntry.payload(["a": .init(rating: rating, ratedAt: date)])),
                modifiedAt: date)
        }
        var state = SettingsCloudState()
        _ = state.receive(try value(8, at: old), isNewerSchema: false, systemFields: fields, for: name)
        XCTAssertTrue(state.saveLocal(try value(10, at: new), for: name))
        state.confirmSaved(try value(10, at: new), systemFields: fields, for: name)
        XCTAssertFalse(state.pending.contains(name))

        XCTAssertFalse(state.receive(try value(8, at: old), isNewerSchema: false, systemFields: fields, for: name))
        XCTAssertEqual(state.value(for: name), try value(10, at: new))
        XCTAssertFalse(state.pending.contains(name))
    }
}

final class SettingsCloudStoreTests: XCTestCase {
    func testLocalSavesMergeLibraryFlagsAndSeedsNeverReplaceARecord() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = SettingsCloudStore(directory: directory, isEnabled: false)
        let key = EnsembleKVSKey.libraryFlags
        func payload(_ entries: [EnsembleLibraryFlagEntry]) throws -> String {
            try XCTUnwrap(SettingsCloudMerge.encodedLibraryFlags(Dictionary(uniqueKeysWithValues: entries.map { ($0.key, $0) })))
        }

        await store.saveSetting(try payload([EnsembleLibraryFlagEntry(key: "a", isEnabled: true, updatedAt: 10)]), for: key)
        // A device that knows only library b must not drop a.
        await store.saveSetting(try payload([EnsembleLibraryFlagEntry(key: "b", isEnabled: false, updatedAt: 20)]), for: key)
        let savedPayload = await store.settingPayload(for: key)
        let saved = try XCTUnwrap(savedPayload)
        XCTAssertEqual(EnsembleLibraryFlagPolicy.decodedEntries(from: Data(saved.utf8)).map { Set($0.keys) }, ["a", "b"])

        let before = await store.value(for: key)
        let seeded = await store.seed(.setting(payload: "[]", modifiedAt: .distantPast), for: key)
        XCTAssertEqual(seeded, before, "a seed never replaces a record")

        // The snapshot survives a relaunch.
        let reopened = SettingsCloudStore(directory: directory, isEnabled: false)
        let reopenedPayload = await reopened.settingPayload(for: key)
        let reopenedHasRecord = await reopened.hasRecord(key)
        let reopenedHasServerRecord = await reopened.hasServerRecord(key)
        XCTAssertEqual(reopenedPayload, saved)
        XCTAssertTrue(reopenedHasRecord)
        XCTAssertFalse(reopenedHasServerRecord, "a queued edit is not a migrated record")
    }

    func testPersonalValuesAreReadAndWrittenOnlyWhenBothStoresConfirmTheSameAccount() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let name = SettingsCloudRecord.sharedPlaylistPersonalName
        let rating = ["a": SharedPlaylistPersonalEntry(rating: 10, ratedAt: Date(timeIntervalSince1970: 2_000))]
        let playlistAccount = OSAllocatedUnfairLock<String?>(initialState: "B")
        let store = SettingsCloudStore(directory: directory, isEnabled: false)
        await store.setPlaylistAccount { playlistAccount.withLock { $0 } }

        await store.adoptAccount("A")
        for account in ["A", "B"] {
            let read = await store.sharedPlaylistPersonal(for: account)
            let wrote = await store.mergeSharedPlaylistPersonal(rating, for: account)
            XCTAssertNil(read, account)
            XCTAssertFalse(wrote, account)
        }
        let unwritten = await store.value(for: name)
        XCTAssertNil(unwritten)

        playlistAccount.withLock { $0 = "A" }
        let wrote = await store.mergeSharedPlaylistPersonal(rating, for: "A")
        let read = await store.sharedPlaylistPersonal(for: "A")
        XCTAssertTrue(wrote)
        XCTAssertEqual(read, rating)

        let relaunched = SettingsCloudStore(directory: directory, isEnabled: false)
        await relaunched.setPlaylistAccount { "A" }
        let beforeCheck = await relaunched.sharedPlaylistPersonal(for: "A")
        XCTAssertNil(beforeCheck, "an owner read from disk is unconfirmed until this launch's check")
        await relaunched.adoptAccount("A")
        let afterCheck = await relaunched.sharedPlaylistPersonal(for: "A")
        XCTAssertEqual(afterCheck, rating)
    }
    func testAnEngineDeliveryThatSpansAnAccountChangeNeverMergesThePreviousAccountsValues() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let name = SettingsCloudRecord.sharedPlaylistPersonalName
        let account = OSAllocatedUnfairLock<String?>(initialState: "A")
        let store = SettingsCloudStore(directory: directory, isEnabled: false)
        await store.setPlaylistAccount { account.withLock { $0 } }
        await store.adoptAccount("A")
        await store.setSyncFilter { [store] _ in
            await store.accountMayHaveChanged()
            account.withLock { $0 = "B" }
            await store.adoptAccount("B")
            return true
        }

        let record = CKRecord(
            recordType: SettingsCloudRecord.settingRecordType,
            recordID: CKRecord.ID(recordName: name, zoneID: SettingsCloudStore.zoneID))
        record["payload"] = try XCTUnwrap(
            SharedPlaylistPersonalEntry.payload(
                ["a": SharedPlaylistPersonalEntry(rating: 10, ratedAt: Date(timeIntervalSince1970: 2_000))]))
        record["schemaVersion"] = SettingsCloudRecord.schemaVersion
        await store.receiveFetched(modifications: [record], deletions: [])

        let read = await store.sharedPlaylistPersonal(for: "B")
        XCTAssertEqual(read, [:], "A's rating must not appear under B")
    }
}
