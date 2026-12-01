import Foundation
import os

// Pure rules for Shared Playlists' local files, persisted by `CloudPlaylistFiles` and
// driven by `CloudPlaylistStore`. Design section 4.1 and 4.3.
//
// Deletion safety: only an explicit deletion removes saved data: an item deleted in the
// zone's feed, a zone deleted with reason `.deleted` or `.purged`, a Delete confirmed
// here, or an item missing from a complete nil-token read with a valid root. A failed,
// partial or unreadable read keeps everything.

/// What a zone read returned for one record ID.
enum CloudPlaylistFetched: Equatable {
    case decoded(CloudPlaylistDecoded, systemFields: Data)
    /// The record's own result was an error.
    case failed
}

/// The pages of one `recordZoneChanges` read, held in memory until every page arrived.
struct CloudPlaylistZoneRead: Equatable {
    var records: [String: CloudPlaylistFetched] = [:]
    var deletions: Set<String> = []
    var token: Data?
    /// True once a page reported no more changes.
    var isComplete = false
    /// The read started without a cursor, so it is a full inventory.
    var fromScratch = false

    /// Later pages win: a modification undoes an earlier deletion and the reverse.
    mutating func append(
        records page: [String: CloudPlaylistFetched],
        deletions pageDeletions: Set<String>,
        token pageToken: Data,
        moreComing: Bool
    ) {
        for (id, record) in page {
            records[id] = record
            deletions.remove(id)
        }
        for id in pageDeletions {
            records[id] = nil
            deletions.insert(id)
        }
        token = pageToken
        isComplete = !moreComing
    }
}

/// One playlist's local file: its records as last read, problem markers, server
/// bookkeeping and this device's catalog matches.
struct CloudPlaylistFile: Codable, Equatable {
    enum Problem: Codable, Equatable {
        /// Newer or malformed; reread by ID once per launch.
        case unreadable(CloudPlaylistUnreadable)
        /// The record's result was an error; reread by ID on every fetch.
        case failed
    }

    enum ReadOnlyReason: String, Codable, Equatable {
        case noLongerInICloud
        case rootDeleted
        case encryptedDataReset
    }

    struct Entry<Value: Codable & Equatable>: Codable, Equatable {
        /// The last readable copy; nil for a placeholder.
        var value: Value?
        /// `CKRecord.encodeSystemFields` archive of the last record seen.
        var systemFields: Data?
        var problem: Problem?
    }

    var zoneName: String
    var ownerName: String
    var databaseScope: String
    /// Nil means the next read starts from scratch.
    var zoneToken: Data?
    var root: Entry<CloudPlaylistRoot>?
    var items: [String: Entry<CloudPlaylistItem>] = [:]
    var readOnlyReason: ReadOnlyReason?
    /// Item record name to Apple Music catalog ID. Never sent to CloudKit.
    var catalogMatches: [String: String] = [:]

    init(zoneName: String, ownerName: String, databaseScope: String = "private") {
        self.zoneName = zoneName
        self.ownerName = ownerName
        self.databaseScope = databaseScope
    }

    /// Edits are allowed only on a readable root with no read-only reason.
    var isEditable: Bool {
        readOnlyReason == nil && root?.value != nil && root?.problem == nil
    }

    /// Items by `addedAt`, then record name; placeholders last.
    var orderedItems: [(name: String, entry: Entry<CloudPlaylistItem>)] {
        items.map { (name: $0.key, entry: $0.value) }.sorted { lhs, rhs in
            switch (lhs.entry.value?.addedAt, rhs.entry.value?.addedAt) {
            case let (left?, right?) where left != right: return left < right
            case (_?, nil): return true
            case (nil, _?): return false
            default: return lhs.name < rhs.name
            }
        }
    }

    /// Record IDs to reread by ID: failed ones on every fetch, unreadable ones unless
    /// `rereadAlready` says this launch already did.
    func rereadIDs(skipping rereadAlready: (String) -> Bool) -> [String] {
        var problems = items.mapValues(\.problem)
        problems[CloudPlaylistRecord.rootName] = root?.problem
        return problems.compactMap { name, problem in
            switch problem {
            case .failed?: name
            case .unreadable?: rereadAlready(name) ? nil : name
            case nil: nil
            }
        }.sorted()
    }

    /// The names a Remove may send: items of this playlist, including placeholders.
    /// Never the root, a zone share or a name this playlist doesn't hold.
    func removableItems(_ names: [String]) -> [String] {
        Set(names).filter { CloudPlaylistRecord.isItemName($0) && items[$0] != nil }.sorted()
    }

    var hasFailedRecords: Bool {
        root?.problem == .failed || items.values.contains { $0.problem == .failed }
    }

    /// Applies a whole zone read. Returns false, changing nothing, when the read is
    /// incomplete, or is from scratch without a valid root.
    mutating func apply(_ read: CloudPlaylistZoneRead) -> Bool {
        guard read.isComplete, let token = read.token else { return false }
        if read.fromScratch {
            // Only a valid root and a complete inventory replace saved data.
            guard case let .decoded(decoded, _)? = read.records[CloudPlaylistRecord.rootName],
                  decoded.isValidRoot else { return false }
            let inventory = Set(read.records.keys)
            for name in items.keys where !inventory.contains(name) {
                removeItem(name)
            }
        }
        if read.deletions.contains(CloudPlaylistRecord.rootName) {
            readOnlyReason = readOnlyReason ?? .rootDeleted
        }
        for (name, record) in read.records {
            apply(record, to: name)
        }
        for name in read.deletions where name != CloudPlaylistRecord.rootName {
            removeItem(name)
        }
        zoneToken = token
        return true
    }

    /// A record reread by ID. Nil (`unknownItem`) or a failure changes nothing.
    mutating func applyReread(_ record: CloudPlaylistFetched?, for name: String) {
        guard let record, record != .failed else { return }
        apply(record, to: name)
    }

    mutating func removeItem(_ name: String) {
        items[name] = nil
        catalogMatches[name] = nil
    }

    /// Saves a catalog match unless its item is gone.
    mutating func saveCatalogMatch(_ catalogID: String, for name: String) {
        guard items[name] != nil else { return }
        catalogMatches[name] = catalogID
    }

    private mutating func apply(_ record: CloudPlaylistFetched, to name: String) {
        let isRoot = name == CloudPlaylistRecord.rootName
        // A retained copy must never pick up items added after its root was lost.
        guard isRoot || readOnlyReason == nil || items[name] != nil else { return }
        switch record {
        case .decoded(.foreign, _):
            // Not ours: drop only a placeholder an earlier failure made for it.
            if !isRoot, items[name]?.value == nil { items[name] = nil }
        case let .decoded(.root(root), systemFields) where isRoot:
            self.root = Entry(value: root, systemFields: systemFields, problem: nil)
        case let .decoded(.item(item), systemFields) where !isRoot:
            items[name] = Entry(value: item, systemFields: systemFields, problem: nil)
        case let .decoded(decoded, systemFields):
            let problem = Problem.unreadable(decoded.unreadableReason ?? .malformed)
            if isRoot {
                root = Entry(value: root?.value, systemFields: systemFields, problem: problem)
            } else {
                items[name] = Entry(value: items[name]?.value, systemFields: systemFields, problem: problem)
            }
        case .failed:
            if isRoot {
                root = Entry(value: root?.value, systemFields: root?.systemFields, problem: .failed)
            } else {
                let saved = items[name]
                items[name] = Entry(value: saved?.value, systemFields: saved?.systemFields, problem: .failed)
            }
        }
    }
}

extension CloudPlaylistDecoded {
    /// A root this build can read, or one from a newer schema: the playlist exists.
    var isValidRoot: Bool {
        switch self {
        case .root, .unreadable(.newer): return true
        case .item, .unreadable(.malformed), .foreign: return false
        }
    }

    var unreadableReason: CloudPlaylistUnreadable? {
        if case let .unreadable(reason) = self { return reason }
        return nil
    }
}

public enum CloudPlaylistCreateOutcome: Equatable, Sendable {
    case succeeded
    case deleted
    case canFinish
    case uncertain
}

/// A Create whose response may have been lost. Saved before each request.
struct CloudPlaylistPendingCreate: Codable, Equatable {
    enum Step: String, Codable, Equatable {
        case zoneSent
        case rootSent
    }

    var root: CloudPlaylistRoot
    /// The database token before the zone was sent.
    var startToken: Data?
    var step: Step
    var sawEncryptedDataReset: Bool?

    /// What a direct lookup of the root found.
    enum RootLookup: Equatable {
        case found(CloudPlaylistRoot)
        /// `unknownItem` from a zone confirmed to exist.
        case absent
        /// Unreadable, newer, a failed lookup or no lookup.
        case unknown
    }

    /// Read-only resolution after finishing the database feed from `startToken`.
    /// Only evidence decides: a matching root, a deletion, or a complete feed with a
    /// confirmed zone and a confirmed absent root that was never sent.
    func resolve(wasDeleted: Bool, feedComplete: Bool, root found: RootLookup) -> CloudPlaylistCreateOutcome {
        if wasDeleted { return .deleted }
        switch found {
        case let .found(value): return value.createdAt == root.createdAt ? .succeeded : .uncertain
        case .absent: return feedComplete && sawEncryptedDataReset != true && step == .zoneSent ? .canFinish : .uncertain
        case .unknown: return .uncertain
        }
    }
}

/// The index file of one account's folder: database token, known zones, unfinished
/// work, deleted zone IDs and unresolved creates.
struct CloudPlaylistIndex: Codable, Equatable {
    enum ZoneDeletionReason: String, Codable, Equatable {
        case deleted
        case purged
        case encryptedDataReset
    }

    enum Work: Codable, Equatable {
        case fetch
        case deleted(ZoneDeletionReason)
    }

    var databaseToken: Data?
    var knownZones: Set<String> = []
    var work: [String: Work] = [:]
    var deletedZones: Set<String> = []
    var creates: [String: CloudPlaylistPendingCreate] = [:]

    /// A lost index: reread the database and every zone that has a file.
    static func rebuilt(zonesWithFiles: Set<String>) -> CloudPlaylistIndex {
        var index = CloudPlaylistIndex()
        index.knownZones = zonesWithFiles
        for zone in zonesWithFiles { index.work[zone] = .fetch }
        return index
    }

    /// One `databaseChanges` page, saved in one write with its token so the token
    /// never passes unsaved work. Other features' zones are ignored.
    mutating func applyDatabasePage(
        changed: [String],
        deleted: [(zone: String, reason: ZoneDeletionReason)],
        token: Data
    ) {
        for zone in changed where CloudPlaylistRecord.playlistID(ofZone: zone) != nil {
            knownZones.insert(zone)
            work[zone] = .fetch
        }
        for (zone, reason) in deleted where CloudPlaylistRecord.playlistID(ofZone: zone) != nil {
            work[zone] = .deleted(reason)
            if reason == .encryptedDataReset { creates[zone]?.sawEncryptedDataReset = true }
        }
        databaseToken = token
    }

    /// Reread from nil and queue every known zone. A zone not listed later is not a deletion.
    mutating func databaseTokenExpired() {
        databaseToken = nil
        for zone in knownZones where work[zone] == nil {
            work[zone] = .fetch
        }
    }

    /// Queues a read of a zone (a lost or unreadable file, or a failed edit). Never
    /// replaces a deletion saved with the database cursor.
    mutating func queueFetch(_ zone: String) {
        if work[zone] == nil { work[zone] = .fetch }
    }

    /// Deleted for good: applied, or saved with the cursor and not yet applied.
    func isDeleted(_ zone: String) -> Bool {
        deletedZones.contains(zone) || work[zone] == .deleted(.deleted) || work[zone] == .deleted(.purged)
    }

    /// Applies a zone deletion to the zone's file. Returns true when the file must be
    /// removed; otherwise save the file, if any. Do either before saving the index.
    mutating func applyDeletion(_ reason: ZoneDeletionReason, of zone: String, file: inout CloudPlaylistFile?) -> Bool {
        work[zone] = nil
        switch reason {
        case .deleted, .purged:
            file = nil
            knownZones.remove(zone)
            deletedZones.insert(zone)
            return true
        case .encryptedDataReset:
            file?.readOnlyReason = .encryptedDataReset
            return false
        }
    }

    /// A zone read reported `zoneNotFound` or `userDeletedZone`, or the reset flag.
    /// Keep the playlist read-only; never upload it again automatically.
    mutating func zoneUnavailable(_ zone: String, encryptedDataReset: Bool, file: inout CloudPlaylistFile?) {
        file?.readOnlyReason = encryptedDataReset ? .encryptedDataReset : .noLongerInICloud
        if file == nil { knownZones.remove(zone) }
        work[zone] = nil
    }

    /// A Delete confirmed here (including `zoneNotFound` without the reset flag).
    /// The zone's file must be removed.
    mutating func confirmDeleted(_ zone: String) {
        var file: CloudPlaylistFile?
        _ = applyDeletion(.deleted, of: zone, file: &file)
        creates[zone] = nil
    }
}

/// The confirmed iCloud account and whether a change is still being checked.
/// Saved outside the account folders, so a pending check survives a relaunch.
struct CloudPlaylistAccount: Codable, Equatable {
    enum Status: Equatable {
        case available(userRecordName: String)
        case noAccount
        /// Offline, restricted or temporarily unavailable.
        case undetermined
    }

    var userRecordName: String?
    var checkPending = false
    var isSignedOut = false

    /// The account folder whose playlists may show, or nil while hidden.
    var visibleFolder: String? {
        checkPending ? nil : userRecordName
    }

    /// Editing needs a settled, signed-in account.
    var editableFolder: String? {
        isSignedOut ? nil : visibleFolder
    }

    mutating func accountChanged() {
        checkPending = true
    }

    /// Settles a pending check. An undetermined status keeps it pending.
    mutating func settle(_ status: Status) {
        switch status {
        case let .available(name):
            userRecordName = name
            isSignedOut = false
            checkPending = false
        case .noAccount:
            isSignedOut = true
            checkPending = false
        case .undetermined:
            break
        }
    }
}

/// Account visibility and its generation change together outside the store's lane.
final class CloudPlaylistAccountGate: Sendable {
    struct Ticket: Equatable, Sendable {
        let generation: Int
        let folder: String?
        let isSignedOut: Bool
    }

    private let state: OSAllocatedUnfairLock<(generation: Int, account: CloudPlaylistAccount)>

    init(account: CloudPlaylistAccount) {
        state = OSAllocatedUnfairLock(initialState: (0, account))
    }

    @discardableResult
    func hide() -> Int {
        state.withLock {
            $0.generation += 1
            $0.account.accountChanged()
            return $0.generation
        }
    }

    func ticket(forEdit: Bool = false) -> Ticket {
        state.withLock {
            Ticket(
                generation: $0.generation,
                folder: forEdit ? $0.account.editableFolder : $0.account.visibleFolder,
                isSignedOut: $0.account.isSignedOut
            )
        }
    }

    func isCurrent(_ generation: Int) -> Bool {
        state.withLock { $0.generation == generation }
    }

    func savePending(_ generation: Int, save: (CloudPlaylistAccount) throws -> Void) throws {
        try state.withLock {
            guard $0.generation == generation else { throw CloudPlaylistStoreError.accountChanged }
            if $0.account.checkPending { try save($0.account) }
        }
    }

    /// The account file is small. Commit it and publish the account under the same lock.
    func settle(
        _ status: CloudPlaylistAccount.Status, generation: Int, save: (CloudPlaylistAccount) throws -> Void
    ) throws -> Bool {
        try state.withLock {
            guard $0.generation == generation else { throw CloudPlaylistStoreError.accountChanged }
            var next = $0.account
            next.settle(status)
            if next != $0.account {
                $0.generation += 1
                do {
                    try save(next)
                    $0.account = next
                } catch {
                    $0.account.accountChanged()
                    try? save($0.account)
                    throw error
                }
            }
            return next.visibleFolder != nil
        }
    }
}
