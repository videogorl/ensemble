#if DEBUG
import CloudKit
import Foundation

/// An in-memory stand-in for the private database, for Debug automation without iCloud.
/// It holds each user's zones and records, answers the store's feeds from change tokens,
/// and applies saves and deletes. It simulates no errors, conflicts or paging.
public actor CloudPlaylistMemoryCloud {
    private struct Zone {
        var records: [CKRecord.ID: (record: CKRecord, changed: Int)] = [:]
        var deletedRecords: [CKRecord.ID: Int] = [:]
        var changed = 0
    }

    private struct User {
        var clock = 0
        var zones: [String: Zone] = [:]
        var deletedZones: [String: Int] = [:]

        mutating func tick() -> Int {
            clock += 1
            return clock
        }
    }

    private var users: [String: User] = [:]
    private var current: String
    private var isSignedOut = false
    private enum Hold { case none, feeds, accountAndFeeds }
    private var hold: Hold
    private var held: [CheckedContinuation<Void, Never>] = []
    /// Set once by `makeStore` before any use.
    private nonisolated(unsafe) weak var store: CloudPlaylistStore?

    public init(user: String, startsHeld: Bool = false) {
        current = user
        hold = startsHeld ? .accountAndFeeds : .none
    }

    /// A store reading and writing this cloud, caching under `directory`.
    public nonisolated func makeStore(directory: URL, isSyncAllowed: @escaping @Sendable () async -> Bool) -> CloudPlaylistStore {
        let store = CloudPlaylistStore(transport: transport, directory: directory, isSyncAllowed: isSyncAllowed)
        self.store = store
        return store
    }

    /// Changes the signed-in user the way an iCloud account change does: the store hides
    /// its rows, then probes the account.
    public func switchUser(_ user: String?) {
        isSignedOut = user == nil
        if let user { current = user }
        store?.accountDidChange()
    }

    /// Hold the probe and feeds, or just the feeds to inspect the cache after the probe.
    public func setHeld(_ on: Bool, includingAccount: Bool = true) {
        hold = on ? (includingAccount ? .accountAndFeeds : .feeds) : .none
        held.forEach { $0.resume() }
        held = []
    }

    private func waitWhileHeld(accountProbe: Bool = false) async {
        while hold == .accountAndFeeds || (!accountProbe && hold == .feeds) {
            await withCheckedContinuation { held.append($0) }
        }
    }

    /// Adds a playlist for `user` without going through the store; the next fetch discovers it.
    @discardableResult
    public func seed(user: String, title: String, items: [CloudPlaylistItem]) -> String {
        let zone = CloudPlaylistRecord.zoneName(for: UUID())
        var data = users[user, default: User()]
        let at = data.tick()
        data.zones[zone] = Zone(changed: at)
        users[user] = data
        let root = CKRecord(recordType: CloudPlaylistRecord.rootType, recordID: Self.id(CloudPlaylistRecord.rootName, zone))
        Self.setFields(CloudPlaylistRecord.fields(of: CloudPlaylistRoot(title: title, createdAt: Date())), on: root)
        store(root, user: user)
        for item in CloudPlaylistItem.stamped(items, from: Date()) {
            let record = CKRecord(recordType: CloudPlaylistRecord.itemType, recordID: Self.id(UUID().uuidString, zone))
            Self.setFields(CloudPlaylistRecord.fields(of: item), on: record)
            store(record, user: user)
        }
        return zone
    }

    private func store(_ record: CKRecord, user: String) {
        var data = users[user, default: User()]
        let at = data.tick()
        data.zones[record.recordID.zoneID.zoneName]?.records[record.recordID] = (record.copy() as! CKRecord, at)
        data.zones[record.recordID.zoneID.zoneName]?.changed = at
        users[user] = data
    }

    // MARK: - Transport

    private nonisolated var transport: CloudPlaylistTransport {
        CloudPlaylistTransport(
            accountStatus: { await self.accountStatus() },
            userName: { await self.waitWhileHeld(accountProbe: true); return await self.current },
            databaseChanges: { await self.waitWhileHeld(); return await self.databaseChanges(since: $0) },
            zoneChanges: { await self.waitWhileHeld(); return try await self.zoneChanges($0, since: $1) },
            record: { try await self.record($0) },
            saveZone: { await self.saveZone($0) },
            deleteZone: { await self.deleteZone($0) },
            modify: { saves, deletes, _ in await self.modify(saves, deletes) }
        )
    }

    private func accountStatus() async -> CKAccountStatus {
        await waitWhileHeld(accountProbe: true)
        return isSignedOut ? .noAccount : .available
    }

    private func databaseChanges(since token: Data?) -> CloudPlaylistTransport.DatabasePage {
        let data = users[current, default: User()]
        let since = Self.clock(token)
        let changed = data.zones.filter { $0.value.changed > since }.map(\.key)
        let deleted = token == nil ? [] : data.deletedZones.filter { $0.value > since }.map(\.key)
        return (changed, deleted, Self.token(data.clock), false)
    }

    private func zoneChanges(_ id: CKRecordZone.ID, since token: Data?) throws -> CloudPlaylistTransport.ZonePage {
        let data = users[current, default: User()]
        guard let zone = data.zones[id.zoneName] else { throw CKError(.zoneNotFound) }
        let since = Self.clock(token)
        let records = zone.records.filter { $0.value.changed > since }.mapValues { Result<CKRecord, Error>.success($0.record.copy() as! CKRecord) }
        let deleted = token == nil ? [] : Set(zone.deletedRecords.filter { $0.value > since }.keys)
        return (records, deleted, Self.token(data.clock), false)
    }

    private func record(_ id: CKRecord.ID) throws -> CKRecord {
        guard let zone = users[current]?.zones[id.zoneID.zoneName] else { throw CKError(.zoneNotFound) }
        guard let record = zone.records[id]?.record else { throw CKError(.unknownItem) }
        return record.copy() as! CKRecord
    }

    private func saveZone(_ id: CKRecordZone.ID) {
        var data = users[current, default: User()]
        let at = data.tick()
        data.zones[id.zoneName] = data.zones[id.zoneName] ?? Zone(changed: at)
        data.deletedZones[id.zoneName] = nil
        users[current] = data
    }

    private func deleteZone(_ id: CKRecordZone.ID) {
        var data = users[current, default: User()]
        data.deletedZones[id.zoneName] = data.tick()
        data.zones[id.zoneName] = nil
        users[current] = data
    }

    private func modify(_ saves: [CKRecord], _ deletes: [CKRecord.ID]) -> CloudPlaylistTransport.Modification {
        var saved: CloudPlaylistTransport.Records = [:]
        var deleted: [CKRecord.ID: Result<Void, Error>] = [:]
        for record in saves {
            if users[current]?.zones[record.recordID.zoneID.zoneName] == nil {
                saved[record.recordID] = .failure(CKError(.zoneNotFound))
            } else {
                store(record, user: current)
                saved[record.recordID] = .success(record)
            }
        }
        for id in deletes {
            guard var data = users[current], var zone = data.zones[id.zoneID.zoneName], zone.records[id] != nil else {
                deleted[id] = .failure(CKError(.unknownItem))
                continue
            }
            let at = data.tick()
            zone.records[id] = nil
            zone.deletedRecords[id] = at
            zone.changed = at
            data.zones[id.zoneID.zoneName] = zone
            users[current] = data
            deleted[id] = .success(())
        }
        return (saved, deleted)
    }

    // MARK: - Helpers

    private static func token(_ clock: Int) -> Data { Data(String(clock).utf8) }
    private static func clock(_ token: Data?) -> Int { token.flatMap { Int(String(decoding: $0, as: UTF8.self)) } ?? 0 }

    private static func id(_ name: String, _ zone: String) -> CKRecord.ID {
        CKRecord.ID(recordName: name, zoneID: CKRecordZone.ID(zoneName: zone, ownerName: CKCurrentUserDefaultName))
    }

    private static func setFields(_ fields: [String: any Sendable], on record: CKRecord) {
        for (key, value) in fields {
            switch value {
            case let value as String: record[key] = value
            case let value as Date: record[key] = value
            case let value as Int64: record[key] = value
            default: break
            }
        }
    }
}
#endif
