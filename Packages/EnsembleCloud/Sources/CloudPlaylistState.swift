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

    /// Record IDs to reread by ID: failed ones on every fetch, unreadable ones once per launch.
    func rereadIDs(includingUnreadable: Bool) -> [String] {
        var ids: [String] = []
        if let problem = root?.problem, problem == .failed || includingUnreadable {
            ids.append(CloudPlaylistRecord.rootName)
        }
        for (name, entry) in items {
            guard let problem = entry.problem else { continue }
            if problem == .failed || includingUnreadable { ids.append(name) }
        }
        return ids.sorted()
    }

    var hasFailedRecords: Bool {
        root?.problem == .failed || items.values.contains { $0.problem == .failed }
    }

    /// Applies a whole zone read. Returns true when the zone keeps its work entry.
    mutating func apply(_ read: CloudPlaylistZoneRead) -> Bool {
        guard read.isComplete, let token = read.token else { return true }
        if zoneToken == nil {
            // From scratch: only a valid root and a complete inventory replace saved data.
            guard case let .decoded(decoded, _)? = read.records[CloudPlaylistRecord.rootName],
                  decoded.isValidRoot else { return true }
            let inventory = Set(read.records.keys)
            for name in items.keys where !inventory.contains(name) {
                removeItem(name)
            }
        }
        for (name, record) in read.records {
            apply(record, to: name)
        }
        for name in read.deletions {
            if name == CloudPlaylistRecord.rootName {
                readOnlyReason = readOnlyReason ?? .rootDeleted
            } else {
                removeItem(name)
            }
        }
        zoneToken = token
        return hasFailedRecords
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

/// A Create whose response may have been lost. Saved before each request.
struct CloudPlaylistPendingCreate: Codable, Equatable {
    enum Step: String, Codable, Equatable {
        case zoneSent
        case rootSent
    }

    enum Outcome: Equatable {
        case succeeded
        case deleted
        /// The zone exists without a root that was never sent; finish with the same IDs.
        case canFinish
        /// Stop and ask: creating again uses new IDs.
        case uncertain
    }

    var root: CloudPlaylistRoot
    /// The database token before the zone was sent.
    var startToken: Data?
    var step: Step

    /// Read-only resolution after finishing the database feed from `startToken`.
    func resolve(wasDeleted: Bool, zoneExists: Bool, foundRoot: CloudPlaylistRoot?) -> Outcome {
        if wasDeleted { return .deleted }
        guard zoneExists else { return .uncertain }
        if let foundRoot { return foundRoot.createdAt == root.createdAt ? .succeeded : .uncertain }
        return step == .zoneSent ? .canFinish : .uncertain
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

    /// A known zone whose file is lost rereads from nil.
    mutating func queueMissingFile(_ zone: String) {
        if work[zone] == nil { work[zone] = .fetch }
    }

    /// Applies a zone deletion to the zone's file. Save the file (or remove it when
    /// it becomes nil) before saving the index.
    mutating func applyDeletion(_ reason: ZoneDeletionReason, of zone: String, file: inout CloudPlaylistFile?) {
        switch reason {
        case .deleted, .purged:
            file = nil
            knownZones.remove(zone)
            deletedZones.insert(zone)
        case .encryptedDataReset:
            file?.readOnlyReason = .encryptedDataReset
        }
        work[zone] = nil
    }

    /// A zone read reported `zoneNotFound` or `userDeletedZone`, or the reset flag.
    /// Keep the playlist read-only; never upload it again automatically.
    mutating func zoneUnavailable(_ zone: String, encryptedDataReset: Bool, file: inout CloudPlaylistFile?) {
        file?.readOnlyReason = encryptedDataReset ? .encryptedDataReset : .noLongerInICloud
        if file == nil { knownZones.remove(zone) }
        work[zone] = nil
    }

    /// A Delete confirmed here (including `zoneNotFound` without the reset flag).
    mutating func confirmDeleted(_ zone: String, file: inout CloudPlaylistFile?) {
        applyDeletion(.deleted, of: zone, file: &file)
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

    /// Settles a pending check. Returns true when the folder changed.
    mutating func settle(_ status: Status) -> Bool {
        switch status {
        case let .available(name):
            let changed = name != userRecordName
            userRecordName = name
            isSignedOut = false
            checkPending = false
            return changed
        case .noAccount:
            isSignedOut = true
            checkPending = false
            return false
        case .undetermined:
            return false
        }
    }
}

/// The account generation, advanced immediately by the account-change handler,
/// outside the store's serial lane. Work captures a ticket when queued and drops its
/// result when the ticket is old.
public final class CloudPlaylistAccountGate: Sendable {
    struct Ticket: Equatable, Sendable {
        let generation: Int
        let folder: String?
    }

    private let generation = OSAllocatedUnfairLock(initialState: 0)

    public init() {}

    @discardableResult
    public func advance() -> Int {
        generation.withLock { value in
            value += 1
            return value
        }
    }

    func ticket(folder: String?) -> Ticket {
        Ticket(generation: generation.withLock { $0 }, folder: folder)
    }

    func isCurrent(_ ticket: Ticket) -> Bool {
        generation.withLock { $0 } == ticket.generation
    }
}
