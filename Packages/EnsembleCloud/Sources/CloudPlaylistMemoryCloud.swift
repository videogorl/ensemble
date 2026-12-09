#if DEBUG
import CloudKit
import Foundation

/// An in-memory stand-in for the private and shared databases, for Debug automation without
/// iCloud. It holds each user's zones and records, who each zone is shared with and how,
/// answers the store's feeds from change tokens, and applies saves and deletes. A shared
/// zone appears in a member's shared database at once, with the share info supplied
/// directly because `CKShare.Participant` can't be built offline. It simulates no network
/// errors or paging.
public actor CloudPlaylistMemoryCloud {
    /// CloudKit moves the root's change tag whenever a song is saved under it, so a root saved from an
    /// older read conflicts. Here the tag is this field on the root, which every read carries.
    private static let tagField = "memoryTag"

    private struct Member {
        var access: CloudPlaylistAccess
        var since: Int
    }

    private struct Zone {
        /// Keyed by the owner's view of each record ID.
        var records: [CKRecord.ID: (record: CKRecord, changed: Int)] = [:]
        var deletedRecords: [CKRecord.ID: Int] = [:]
        var changed = 0
        var shareChanged = 0
        var members: [String: Member] = [:]
    }

    private struct ZoneKey: Hashable {
        let owner: String
        let zone: String
    }

    private struct User {
        var zones: [String: Zone] = [:]
        var deletedZones: [String: Int] = [:]
        /// Zones that left this user's shared database: unshared, removed, left or deleted.
        var sharedGone: [ZoneKey: Int] = [:]
    }

    private var users: [String: User] = [:]
    private let assets = FileManager.default.temporaryDirectory.appendingPathComponent(
        "MemoryCloud-" + UUID().uuidString)
    private var clock = 0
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

    deinit { try? FileManager.default.removeItem(at: assets) }

    /// A store reading and writing this cloud, caching under `directory`.
    public nonisolated func makeStore(directory: URL, isSyncAllowed: @escaping @Sendable () async -> Bool) -> CloudPlaylistStore {
        let store = CloudPlaylistStore(transport: transport(shared: false), sharedTransport: transport(shared: true),
                                       directory: directory, isSyncAllowed: isSyncAllowed)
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

    // MARK: - Scripting

    /// Adds a playlist for `user` without going through the store; the next fetch discovers it.
    @discardableResult
    public func seed(user: String, title: String, items: [CloudPlaylistItem]) -> CloudPlaylistID {
        let id = CloudPlaylistID(uuid: UUID())
        users[user, default: User()].zones[id.zoneName] = Zone(changed: tick())
        let root = CKRecord(recordType: CloudPlaylistRecord.rootType, recordID: Self.recordID(CloudPlaylistRecord.rootName, id.zoneName, owner: user))
        Self.setFields(CloudPlaylistRecord.fields(of: CloudPlaylistRoot(title: title, createdAt: Date())), on: root)
        store(root, owner: user)
        for item in CloudPlaylistItem.stamped(items, from: Date()) {
            let record = CKRecord(recordType: CloudPlaylistRecord.itemType, recordID: Self.recordID(UUID().uuidString, id.zoneName, owner: user))
            Self.setFields(CloudPlaylistRecord.fields(of: item), on: record)
            record.setParent(Self.recordID(CloudPlaylistRecord.rootName, id.zoneName, owner: user))
            store(record, owner: user)
            bumpRootTag(ZoneKey(owner: user, zone: id.zoneName))
        }
        return id
    }

    /// Shares the current user's playlist titled `title` with `user`, who joins at once.
    public func share(title: String, with user: String, access: CloudPlaylistAccess, as owner: String? = nil) {
        let owner = owner ?? current
        guard let key = zone(titled: title, for: owner), key.owner == owner else { return }
        let rootID = Self.recordID(CloudPlaylistRecord.rootName, key.zone, owner: key.owner)
        guard let root = users[key.owner]?.zones[key.zone]?.records[rootID]?.record else { return }
        if root.share == nil {
            let root = root.copy() as! CKRecord
            let share = CKShare(rootRecord: root)
            store(root, owner: key.owner)
            store(share, owner: key.owner)
            bumpRootTag(key)
        }
        let at = tick()
        users[key.owner]?.zones[key.zone]?.members[user] = Member(access: access == .view ? .view : .edit, since: at)
        // Joining again after being removed: the old deletion no longer applies.
        users[user, default: User()].sharedGone[key] = nil
        users[key.owner]?.zones[key.zone]?.changed = at
        users[key.owner]?.zones[key.zone]?.shareChanged = at
    }

    /// Removes `user`, or every participant, from `owner`'s playlist titled `title` (the current user's by default).
    public func unshare(title: String, with user: String? = nil, as owner: String? = nil) {
        let owner = owner ?? current
        guard let key = zone(titled: title, for: owner), key.owner == owner,
              let zone = users[key.owner]?.zones[key.zone],
              let shareID = zone.records[Self.recordID(CloudPlaylistRecord.rootName, key.zone, owner: owner)]?.record.share?.recordID
        else { return }
        if let user {
            guard zone.members[user] != nil else { return }
            _ = apply(saves: [], deletes: [shareID], as: user)
        } else {
            _ = apply(saves: [], deletes: [shareID], as: owner)
        }
    }

    /// Adds songs to the playlist titled `title` as `user`, who can be the owner or a participant.
    public func add(user: String, to title: String, items: [CloudPlaylistItem]) throws {
        guard let key = zone(titled: title, for: user) else { throw CKError(.zoneNotFound) }
        let records = CloudPlaylistItem.stamped(items, from: Date()).map { item -> CKRecord in
            let record = CKRecord(recordType: CloudPlaylistRecord.itemType, recordID: Self.recordID(UUID().uuidString, key.zone, owner: key.owner))
            Self.setFields(CloudPlaylistRecord.fields(of: item), on: record)
            record.setParent(view(Self.recordID(CloudPlaylistRecord.rootName, key.zone, owner: key.owner), of: key, as: user))
            return record
        }
        for result in apply(saves: records, deletes: [], as: user).saveResults.values { _ = try result.get() }
    }

    /// Removes the first song of the playlist titled `title` as `user`.
    public func removeFirstSong(user: String, from title: String) throws {
        guard let key = zone(titled: title, for: user) else { throw CKError(.zoneNotFound) }
        guard let first = users[key.owner]?.zones[key.zone]?.records
            .filter({ CloudPlaylistRecord.isItemName($0.key.recordName) }).min(by: { $0.value.changed < $1.value.changed })?.key
        else { return }
        for result in apply(saves: [], deletes: [first], as: user).deleteResults.values { try result.get() }
    }

    /// Deletes the playlist record titled `title` as `user`: only the owner may.
    public func deletePlaylistRecord(user: String, titled title: String) throws {
        guard let key = zone(titled: title, for: user) else { throw CKError(.zoneNotFound) }
        let id = view(Self.recordID(CloudPlaylistRecord.rootName, key.zone, owner: key.owner), of: key, as: user)
        for result in apply(saves: [], deletes: [id], as: user).deleteResults.values { try result.get() }
    }

    // MARK: - Zones and access

    private func tick() -> Int {
        clock += 1
        return clock
    }

    @discardableResult
    private func bumpRootTag(_ key: ZoneKey) -> Int64 {
        let id = Self.recordID(CloudPlaylistRecord.rootName, key.zone, owner: key.owner)
        guard let entry = users[key.owner]?.zones[key.zone]?.records[id] else { return 0 }
        let record = entry.record.copy() as! CKRecord
        let tag = ((record[Self.tagField] as? Int64) ?? 0) + 1
        record[Self.tagField] = tag
        store(record, owner: key.owner)
        return tag
    }

    private func store(_ record: CKRecord, owner: String) {
        let at = tick()
        let name = record.recordID.zoneID.zoneName
        users[owner]?.zones[name]?.records[record.recordID] = (record.copy() as! CKRecord, at)
        users[owner]?.zones[name]?.changed = at
    }

    private func removeUnreferencedAssets() {
        let referenced = Set(
            users.values.flatMap(\.zones.values).flatMap(\.records.values).flatMap { entry in
                entry.record.allKeys().compactMap { (entry.record[$0] as? CKAsset)?.fileURL?.lastPathComponent }
            })
        let files = (try? FileManager.default.contentsOfDirectory(at: assets, includingPropertiesForKeys: nil)) ?? []
        for file in files where !referenced.contains(file.lastPathComponent) {
            try? FileManager.default.removeItem(at: file)
        }
    }

    /// The owner and zone name a request names, whichever database it came through.
    private func resolve(_ zoneID: CKRecordZone.ID, as viewer: String) -> ZoneKey {
        ZoneKey(owner: zoneID.ownerName == CKCurrentUserDefaultName ? viewer : zoneID.ownerName, zone: zoneID.zoneName)
    }

    private func isMember(_ viewer: String, of key: ZoneKey) -> Bool {
        users[key.owner]?.zones[key.zone]?.members[viewer] != nil
    }

    private func access(_ key: ZoneKey, as viewer: String) -> CloudPlaylistAccess? {
        guard let zone = users[key.owner]?.zones[key.zone] else { return nil }
        return key.owner == viewer ? .owner : zone.members[viewer]?.access
    }

    private func zone(titled title: String, for viewer: String) -> ZoneKey? {
        let owned = Array(users[viewer]?.zones.keys ?? [:].keys).map { ZoneKey(owner: viewer, zone: $0) }
        let joined = users.flatMap { owner, user in
            user.zones.filter { $0.value.members[viewer] != nil }.map { ZoneKey(owner: owner, zone: $0.key) }
        }
        return (owned + joined.sorted { ($0.owner, $0.zone) < ($1.owner, $1.zone) }).first {
            let root = users[$0.owner]?.zones[$0.zone]?.records[Self.recordID(CloudPlaylistRecord.rootName, $0.zone, owner: $0.owner)]?.record
            return root?[CloudPlaylistRecord.Field.title] as? String == title
        }
    }

    /// A record as `viewer` sees it: the zone's owner is `__defaultOwner__` only to the owner.
    private func view(_ record: CKRecord, of key: ZoneKey, as viewer: String) -> CKRecord {
        Self.copy(record, as: view(record.recordID, of: key, as: viewer))
    }

    private func view(_ id: CKRecord.ID, of key: ZoneKey, as viewer: String) -> CKRecord.ID {
        CKRecord.ID(recordName: id.recordName, zoneID: CKRecordZone.ID(
            zoneName: key.zone, ownerName: key.owner == viewer ? CKCurrentUserDefaultName : key.owner))
    }

    private func shareInfo(_ zone: Zone, recordID: CKRecord.ID, key: ZoneKey, as viewer: String) -> CloudPlaylistShareInfo {
        if key.owner == viewer {
            return CloudPlaylistShareInfo(access: .owner, sharedWith: zone.members.count, ownerName: key.owner, recordName: recordID.recordName)
        }
        return CloudPlaylistShareInfo(access: zone.members[viewer]?.access ?? .view, sharedWith: zone.members.count - 1,
                                      ownerName: key.owner, recordName: recordID.recordName)
    }

    // MARK: - Transport

    nonisolated func transport(shared: Bool) -> CloudPlaylistTransport {
        CloudPlaylistTransport(
            accountStatus: { await self.accountStatus() },
            userName: { await self.waitWhileHeld(accountProbe: true); return await self.current },
            databaseChanges: { await self.waitWhileHeld(); return await self.databaseChanges(since: $0, shared: shared) },
            zoneChanges: { await self.waitWhileHeld(); return try await self.zoneChanges($0, since: $1) },
            record: { try await self.record($0) },
            saveZone: { await self.saveZone($0) },
            deleteZone: { try await self.deleteZone($0) },
            modify: { saves, deletes, atomic in await self.apply(saves: saves, deletes: deletes, as: self.current, atomic: atomic) },
            acceptShare: { _ in },
            saveSubscription: {}
        )
    }

    private func accountStatus() async -> CKAccountStatus {
        await waitWhileHeld(accountProbe: true)
        return isSignedOut ? .noAccount : .available
    }

    private func databaseChanges(since token: Data?, shared: Bool) -> CloudPlaylistTransport.DatabasePage {
        let since = Self.clock(token)
        let data = users[current, default: User()]
        func id(_ key: ZoneKey) -> CKRecordZone.ID { CKRecordZone.ID(zoneName: key.zone, ownerName: shared ? key.owner : CKCurrentUserDefaultName) }
        guard shared else {
            let changed = data.zones.filter { $0.value.changed > since }.map { id(ZoneKey(owner: current, zone: $0.key)) }
            let deleted = token == nil ? [] : data.deletedZones.filter { $0.value > since }.map { id(ZoneKey(owner: current, zone: $0.key)) }
            return (changed, deleted, Self.token(clock), false)
        }
        let changed = users.flatMap { owner, user in
            user.zones.filter { $0.value.members[current] != nil && $0.value.changed > since }.map { id(ZoneKey(owner: owner, zone: $0.key)) }
        }
        let deleted = token == nil ? [] : data.sharedGone.filter { $0.value > since && !isMember(current, of: $0.key) }.map { id($0.key) }
        return (changed, deleted, Self.token(clock), false)
    }

    private func zoneChanges(_ id: CKRecordZone.ID, since token: Data?) throws -> CloudPlaylistTransport.ZonePage {
        let key = resolve(id, as: current)
        guard let zone = users[key.owner]?.zones[key.zone], access(key, as: current) != nil else { throw CKError(.zoneNotFound) }
        let since = Self.clock(token)
        let rootID = Self.recordID(CloudPlaylistRecord.rootName, key.zone, owner: key.owner)
        let shareID = zone.records[rootID]?.record.share?.recordID
        let visible = zone.records.filter { id, entry in
            let changed = entry.changed > since || (id == shareID && zone.shareChanged > since)
            return changed && (key.owner == current || id == rootID || id == shareID || entry.record.parent?.recordID == rootID)
        }
        let records = Dictionary(uniqueKeysWithValues: visible.map {
            (view($0.key, of: key, as: current), Result<CKRecord, Error>.success(view($0.value.record, of: key, as: current)))
        })
        let deleted = token == nil ? [] : Set(zone.deletedRecords.filter { $0.value > since }.keys.map { view($0, of: key, as: current) })
        var shares: [CKRecord.ID: CloudPlaylistShareInfo] = [:]
        if let shareID, visible[shareID] != nil {
            shares[view(shareID, of: key, as: current)] = shareInfo(zone, recordID: shareID, key: key, as: current)
        }
        return .init(records: records, deleted: deleted, token: Self.token(clock), shares: shares)
    }

    private func record(_ id: CKRecord.ID) throws -> CKRecord {
        let key = resolve(id.zoneID, as: current)
        guard access(key, as: current) != nil, let zone = users[key.owner]?.zones[key.zone] else { throw CKError(.zoneNotFound) }
        let canonical = Self.recordID(id.recordName, key.zone, owner: key.owner)
        let rootID = Self.recordID(CloudPlaylistRecord.rootName, key.zone, owner: key.owner)
        guard let record = zone.records[canonical]?.record,
              key.owner == current || canonical == rootID || zone.records[rootID]?.record.share?.recordID == canonical ||
              record.parent?.recordID == rootID else { throw CKError(.unknownItem) }
        return view(record, of: key, as: current)
    }

    private func saveZone(_ id: CKRecordZone.ID) {
        users[current, default: User()].zones[id.zoneName] = users[current]?.zones[id.zoneName] ?? Zone(changed: tick())
        users[current]?.deletedZones[id.zoneName] = nil
    }

    private func deleteZone(_ id: CKRecordZone.ID) throws {
        let key = resolve(id, as: current)
        guard key.owner == current else { throw CKError(.permissionFailure) }
        let at = tick()
        for member in Array(users[current]?.zones[id.zoneName]?.members.keys ?? [:].keys) { users[member]?.sharedGone[key] = at }
        users[current, default: User()].deletedZones[id.zoneName] = at
        users[current]?.zones[id.zoneName] = nil
        removeUnreferencedAssets()
    }

    /// Saves and deletes as `viewer`: a view-only participant's writes fail with `permissionFailure`,
    /// a zone they can't see with `zoneNotFound`. A participant deleting the zone's share record leaves.
    private func apply(
        saves: [CKRecord], deletes: [CKRecord.ID], as viewer: String, atomic: Bool = false
    ) -> CloudPlaylistTransport.Modification {
        let previous = atomic ? users : nil
        let previousClock = clock
        var saved: CloudPlaylistTransport.Records = [:]
        var deleted: [CKRecord.ID: Result<Void, Error>] = [:]
        for record in saves {
            let key = resolve(record.recordID.zoneID, as: viewer)
            switch access(key, as: viewer) {
            case nil: saved[record.recordID] = .failure(CKError(.zoneNotFound))
            case .view?: saved[record.recordID] = .failure(CKError(.permissionFailure))
            default:
                let canonical = Self.recordID(record.recordID.recordName, key.zone, owner: key.owner)
                let isRoot = record.recordID.recordName == CloudPlaylistRecord.rootName
                let rootID = Self.recordID(CloudPlaylistRecord.rootName, key.zone, owner: key.owner)
                let parentIsRoot = record.parent?.recordID == view(rootID, of: key, as: viewer)
                if !isRoot, key.owner != viewer, !parentIsRoot {
                    saved[record.recordID] = .failure(CKError(.permissionFailure))
                    continue
                }
                if isRoot, let stored = users[key.owner]?.zones[key.zone]?.records[canonical]?.record,
                   (record[Self.tagField] as? Int64 ?? -1) != (stored[Self.tagField] as? Int64 ?? 0) {
                    saved[record.recordID] = .failure(CKError(.serverRecordChanged, userInfo: [
                        CKRecordChangedErrorServerRecordKey: view(stored, of: key, as: viewer)]))
                    continue
                }
                let stored = Self.copy(record, as: canonical)
                for field in stored.allKeys() {
                    guard let url = (stored[field] as? CKAsset)?.fileURL, !url.path.hasPrefix(assets.path + "/")
                    else { continue }
                    let owned = assets.appendingPathComponent(UUID().uuidString)
                    try? FileManager.default.createDirectory(at: assets, withIntermediateDirectories: true)
                    try? FileManager.default.copyItem(at: url, to: owned)
                    stored[field] = CKAsset(fileURL: owned)
                }
                store(stored, owner: key.owner)
                let savedRecord = record.copy() as! CKRecord
                if isRoot { savedRecord[Self.tagField] = bumpRootTag(key) } else if parentIsRoot { bumpRootTag(key) }
                saved[record.recordID] = .success(savedRecord)
            }
        }
        for id in deletes {
            let key = resolve(id.zoneID, as: viewer)
            guard let level = access(key, as: viewer), var zone = users[key.owner]?.zones[key.zone] else {
                deleted[id] = .failure(CKError(.unknownItem))
                continue
            }
            let canonical = Self.recordID(id.recordName, key.zone, owner: key.owner)
            let rootID = Self.recordID(CloudPlaylistRecord.rootName, key.zone, owner: key.owner)
            let root = zone.records[rootID]?.record
            if root?.share?.recordID == canonical, zone.records[canonical] != nil {
                let at = tick()
                for member in zone.members.keys where level == .owner || member == viewer {
                    zone.members[member] = nil
                    users[member, default: User()].sharedGone[key] = at
                }
                zone.changed = at
                zone.shareChanged = at
                if level == .owner, let root {
                    zone.records[canonical] = nil
                    zone.deletedRecords[canonical] = at
                    zone.records[rootID] = (Self.copy(root, as: rootID, includingShare: false), at)
                }
                users[key.owner]?.zones[key.zone] = zone
                if level == .owner { bumpRootTag(key) }
                deleted[id] = .success(())
                continue
            }
            guard zone.records[canonical] != nil else {
                deleted[id] = .failure(CKError(.unknownItem))
                continue
            }
            if canonical == rootID, level != .owner {
                let hasSongs = zone.records.values.contains {
                    $0.record.recordType == CloudPlaylistRecord.itemType && $0.record.parent?.recordID == rootID
                }
                deleted[id] = .failure(CKError(hasSongs ? .referenceViolation : .permissionFailure))
                continue
            }
            guard level != .view else {
                deleted[id] = .failure(CKError(.permissionFailure))
                continue
            }
            let at = tick()
            zone.records[canonical] = nil
            zone.deletedRecords[canonical] = at
            zone.changed = at
            users[key.owner]?.zones[key.zone] = zone
            deleted[id] = .success(())
        }
        let failed = saved.values.contains { (try? $0.get()) == nil } ||
            deleted.values.contains { (try? $0.get()) == nil }
        if let previous, failed {
            users = previous
            clock = previousClock
            saved = saved.mapValues { $0.flatMap { _ in .failure(CKError(.batchRequestFailed)) } }
            deleted = deleted.mapValues { $0.flatMap { _ in .failure(CKError(.batchRequestFailed)) } }
        }
        removeUnreferencedAssets()
        return (saved, deleted)
    }

    // MARK: - Helpers

    private static func token(_ clock: Int) -> Data { Data(String(clock).utf8) }
    private static func clock(_ token: Data?) -> Int { token.flatMap { Int(String(decoding: $0, as: UTF8.self)) } ?? 0 }

    private static func copy(_ record: CKRecord, as id: CKRecord.ID, includingShare: Bool = true) -> CKRecord {
        if id == record.recordID, includingShare { return record.copy() as! CKRecord }
        let copy: CKRecord
        if let share = record as? CKShare {
            let root = CKRecord(recordType: CloudPlaylistRecord.rootType,
                                recordID: CKRecord.ID(recordName: CloudPlaylistRecord.rootName, zoneID: id.zoneID))
            let mappedShare = CKShare(rootRecord: root, shareID: id)
            mappedShare.publicPermission = share.publicPermission
            copy = mappedShare
        } else {
            copy = CKRecord(recordType: record.recordType, recordID: id)
            if includingShare, let share = record.share {
                _ = CKShare(rootRecord: copy, shareID: CKRecord.ID(recordName: share.recordID.recordName, zoneID: id.zoneID))
            }
        }
        for field in record.allKeys() {
            copy[field] = (record[field] as? CKAsset)?.fileURL.map(CKAsset.init(fileURL:)) ?? record[field]
        }
        if let parent = record.parent { copy.setParent(CKRecord.ID(recordName: parent.recordID.recordName, zoneID: id.zoneID)) }
        return copy
    }

    /// The record ID as stored: the zone named by its owner, whoever is asking.
    private static func recordID(_ name: String, _ zone: String, owner: String) -> CKRecord.ID {
        CKRecord.ID(recordName: name, zoneID: CKRecordZone.ID(zoneName: zone, ownerName: owner))
    }

    private static func setFields(_ fields: [String: any Sendable], on record: CKRecord) {
        for (key, value) in fields {
            switch value {
            case let value as String: record[key] = value
            case let value as Date: record[key] = value
            case let value as Int64: record[key] = value
                case let value as Double: record[key] = value
            default: break
            }
        }
    }
}
#endif
