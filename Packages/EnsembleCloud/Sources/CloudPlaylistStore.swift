import CloudKit
import Foundation

/// A Shared Playlist as saved on this device.
public struct CloudPlaylistSnapshot: Equatable, Sendable {
    public struct Item: Equatable, Sendable {
        public let recordName: String
        /// Nil for a placeholder.
        public let value: CloudPlaylistItem?
        /// "newer", "malformed" or "failed" when the record has a problem.
        public let problem: String?
    }

    public let zoneName: String
    public let title: String?
    public let items: [Item]
    public let readOnlyReason: String?
    public let isEditable: Bool
    public let hasChangeCursor: Bool
}

public struct CloudPlaylistFetchSummary: Equatable, Sendable {
    public var databasePages = 0
    /// Playlist zones the database feed listed as changed or deleted.
    public var zonesListed = 0
    public var zonesRead = 0
    public var recordsRead = 0
    public var deletionsRead = 0
    public var stuckZones: [String] = []
}

public struct CloudPlaylistAddResult: Equatable, Sendable {
    public var saved: [String] = []
    public var failed = 0
    /// The response was lost and a reread could not tell; ask before adding again.
    public var unknown = 0
}

public enum CloudPlaylistStoreError: Error, Equatable {
    /// The iCloud account isn't settled, or is signed out for edits.
    case accountNotSettled
    /// The account changed while the work waited or ran; its result was dropped.
    case accountChanged
    case notEditable
    /// The zone or root is gone; a refetch is queued. Never recreated.
    case playlistMissing
    case createNotFinishable(String)
    case unexpectedResponse
}

/// Shared Playlists' CloudKit transport: plain calls on one database, a database
/// change cursor and per-zone cursors, and local files. Every fetch, edit, account
/// check and file write runs in one serial lane, because an actor alone lets other
/// work run during an `await`. Work captures the account generation and folder when
/// queued and drops its result once either is old. Design section 4.
public actor CloudPlaylistStore {
    public nonisolated let gate = CloudPlaylistAccountGate()
    private let container: CKContainer
    private let database: CKDatabase
    private let files: CloudPlaylistFiles
    private var account: CloudPlaylistAccount
    private var lane: Task<Void, Never>?
    private var fetchInFlight: Task<CloudPlaylistFetchSummary, Error>?
    /// Zones whose unreadable records were reread by ID this launch.
    private var rereadThisLaunch: Set<String> = []
    private var checkedAllFilesThisLaunch = false

    /// - Parameter database: defaults to the container's private database.
    public init(container: CKContainer, database: CKDatabase? = nil, directory: URL? = nil) {
        self.container = container
        self.database = database ?? container.privateCloudDatabase
        files = CloudPlaylistFiles(root: directory ?? CloudPlaylistFiles.defaultRoot)
        account = files.loadAccount() ?? CloudPlaylistAccount()
    }

    // MARK: - Lane

    private func inLane<T: Sendable>(_ work: @escaping @Sendable () async throws -> T) async throws -> T {
        let previous = lane
        let task = Task<T, Error> {
            await previous?.value
            return try await work()
        }
        lane = Task { _ = try? await task.value }
        return try await task.value
    }

    private func ensureCurrent(_ ticket: CloudPlaylistAccountGate.Ticket) throws {
        guard gate.isCurrent(ticket) else { throw CloudPlaylistStoreError.accountChanged }
    }

    // MARK: - Account

    /// Call from the `CKAccountChanged` handler. Advances the generation at once,
    /// outside the lane, hides playlists and queues the account check.
    public nonisolated func accountDidChange() {
        gate.advance()
        Task { await self.beginAccountCheck() }
    }

    private func beginAccountCheck() async {
        account.accountChanged()
        EnsembleCloudLogger.info("Shared playlists: account changed; hiding playlists until it is checked")
        _ = try? await checkAccount()
    }

    /// Settles the account with `accountStatus()` and `userRecordID()`. Returns the
    /// folder whose playlists may show, or nil while hidden.
    @discardableResult
    public func checkAccount() async throws -> String? {
        try await inLane { try await self.performAccountCheck() }
    }

    private func performAccountCheck() async throws -> String? {
        let status: CloudPlaylistAccount.Status
        switch try? await container.accountStatus() {
        case .available?:
            if let name = try? await container.userRecordID().recordName {
                status = .available(userRecordName: name)
            } else {
                status = .undetermined
            }
        case .noAccount?:
            status = .noAccount
        default:
            status = .undetermined
        }
        if account.settle(status) {
            gate.advance()
        }
        try files.saveAccount(account)
        EnsembleCloudLogger.info(
            "Shared playlists: account check settled=\(!account.checkPending) signedOut=\(account.isSignedOut) visible=\(account.visibleFolder != nil)"
        )
        return account.visibleFolder
    }

    /// Compares the live user with the work's folder; a different one starts an account change.
    private func confirmAccount(_ ticket: CloudPlaylistAccountGate.Ticket) async throws -> String {
        guard let folder = ticket.folder else { throw CloudPlaylistStoreError.accountNotSettled }
        try ensureCurrent(ticket)
        let user = try await container.userRecordID().recordName
        try ensureCurrent(ticket)
        guard user == folder else {
            accountDidChange()
            throw CloudPlaylistStoreError.accountChanged
        }
        return folder
    }

    // MARK: - Reads

    /// Saved playlists of the visible account, or none while it is hidden.
    public func playlists() -> [CloudPlaylistSnapshot] {
        guard let folder = account.visibleFolder else { return [] }
        return files.zonesWithFiles(folder: folder).sorted().compactMap { zone in
            files.loadFile(zone: zone, folder: folder).map(Self.snapshot)
        }
    }

    /// Index bookkeeping for the Debug route.
    public func indexDescription() -> String {
        guard let folder = account.visibleFolder else { return "hidden (account not settled)" }
        let index = loadIndex(folder: folder)
        let work = index.work.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }
        return "dbCursor=\(index.databaseToken != nil) known=\(index.knownZones.sorted()) work=\(work) "
            + "deleted=\(index.deletedZones.sorted()) creates=\(index.creates.mapValues(\.step.rawValue))"
    }

    private static func snapshot(_ file: CloudPlaylistFile) -> CloudPlaylistSnapshot {
        CloudPlaylistSnapshot(
            zoneName: file.zoneName,
            title: file.root?.value?.title,
            items: file.orderedItems.map { name, entry in
                CloudPlaylistSnapshot.Item(recordName: name, value: entry.value, problem: entry.problem.map(describe))
            },
            readOnlyReason: file.readOnlyReason?.rawValue ?? file.root?.problem.map(describe),
            isEditable: file.isEditable,
            hasChangeCursor: file.zoneToken != nil
        )
    }

    private static func describe(_ problem: CloudPlaylistFile.Problem) -> String {
        switch problem {
        case let .unreadable(reason): reason.rawValue
        case .failed: "failed"
        }
    }

    // MARK: - Fetch

    /// Reads the database feed, then each zone with work. Overlapping calls share one fetch.
    @discardableResult
    public func fetch() async throws -> CloudPlaylistFetchSummary {
        if let fetchInFlight { return try await fetchInFlight.value }
        let ticket = gate.ticket(folder: account.visibleFolder)
        let task = Task { try await self.inLane { try await self.performFetch(ticket) } }
        fetchInFlight = task
        defer { fetchInFlight = nil }
        return try await task.value
    }

    private func performFetch(_ ticket: CloudPlaylistAccountGate.Ticket) async throws -> CloudPlaylistFetchSummary {
        let folder = try await confirmAccount(ticket)
        var summary = CloudPlaylistFetchSummary()
        var index = loadIndex(folder: folder)
        try await readDatabaseChanges(&index, folder: folder, ticket: ticket, summary: &summary)
        for (zone, work) in index.work.sorted(by: { $0.key < $1.key }) {
            switch work {
            case let .deleted(reason):
                var file = files.loadFile(zone: zone, folder: folder)
                index.applyDeletion(reason, of: zone, file: &file)
                try ensureCurrent(ticket)
                try files.saveFile(file, zone: zone, folder: folder)
                try files.saveIndex(index, folder: folder)
                EnsembleCloudLogger.info("Shared playlists: zone \(zone) deleted in iCloud, reason=\(reason.rawValue)")
            case .fetch:
                try await readZone(zone, index: &index, folder: folder, ticket: ticket, summary: &summary)
            }
        }
        if !checkedAllFilesThisLaunch {
            for zone in files.zonesWithFiles(folder: folder).subtracting(rereadThisLaunch) {
                guard var file = files.loadFile(zone: zone, folder: folder),
                      !file.rereadIDs(includingUnreadable: true).isEmpty else { continue }
                let original = file
                await reread(file.rereadIDs(includingUnreadable: true), zone: zone, into: &file)
                rereadThisLaunch.insert(zone)
                try ensureCurrent(ticket)
                if file != original { try files.saveFile(file, zone: zone, folder: folder) }
            }
            checkedAllFilesThisLaunch = true
        }
        EnsembleCloudLogger.info(
            "Shared playlists: fetch done pages=\(summary.databasePages) zonesListed=\(summary.zonesListed) "
                + "zonesRead=\(summary.zonesRead) records=\(summary.recordsRead) deletions=\(summary.deletionsRead) "
                + "stuck=\(summary.stuckZones)"
        )
        return summary
    }

    /// A lost index is rebuilt; a known zone whose file is lost rereads from scratch.
    private func loadIndex(folder: String) -> CloudPlaylistIndex {
        let present = files.zonesWithFiles(folder: folder)
        guard var index = files.loadIndex(folder: folder) else {
            return .rebuilt(zonesWithFiles: present)
        }
        for zone in index.knownZones.subtracting(present) {
            index.queueMissingFile(zone)
        }
        return index
    }

    /// Each page's changes, deletions and cursor are saved in one write.
    private func readDatabaseChanges(
        _ index: inout CloudPlaylistIndex,
        folder: String,
        ticket: CloudPlaylistAccountGate.Ticket,
        summary: inout CloudPlaylistFetchSummary
    ) async throws {
        var restarted = false
        while true {
            do {
                let page = try await database.databaseChanges(since: index.databaseToken.flatMap(Self.token))
                try ensureCurrent(ticket)
                let changed = page.modifications.map(\.zoneID.zoneName)
                let deleted = page.deletions.map { (zone: $0.zoneID.zoneName, reason: Self.reason($0.reason)) }
                index.applyDatabasePage(changed: changed, deleted: deleted, token: try Self.data(page.changeToken))
                try files.saveIndex(index, folder: folder)
                summary.databasePages += 1
                summary.zonesListed += (changed + deleted.map(\.zone))
                    .filter { CloudPlaylistRecord.playlistID(ofZone: $0) != nil }.count
                if !page.moreComing { return }
            } catch let error as CKError where error.code == .changeTokenExpired && !restarted {
                restarted = true
                index.databaseTokenExpired()
                try ensureCurrent(ticket)
                try files.saveIndex(index, folder: folder)
                EnsembleCloudLogger.info("Shared playlists: database cursor expired; rereading from scratch")
            }
        }
    }

    private func readZone(
        _ zone: String,
        index: inout CloudPlaylistIndex,
        folder: String,
        ticket: CloudPlaylistAccountGate.Ticket,
        summary: inout CloudPlaylistFetchSummary
    ) async throws {
        let zoneID = Self.zoneID(zone)
        let original = files.loadFile(zone: zone, folder: folder)
        var file = original ?? CloudPlaylistFile(zoneName: zone, ownerName: CKCurrentUserDefaultName)
        if file.zoneToken.flatMap(Self.token) == nil { file.zoneToken = nil }
        var read = CloudPlaylistZoneRead()
        do {
            var cursor = file.zoneToken.flatMap(Self.token)
            var restarted = false
            while !read.isComplete {
                do {
                    let page = try await database.recordZoneChanges(inZoneWith: zoneID, since: cursor)
                    try ensureCurrent(ticket)
                    var records: [String: CloudPlaylistFetched] = [:]
                    for (id, result) in page.modificationResultsByID {
                        records[id.recordName] = (try? result.get()).map { Self.fetched($0.record) } ?? .failed
                    }
                    read.append(
                        records: records,
                        deletions: Set(page.deletions.filter(Self.isOwnDeletion).map(\.recordID.recordName)),
                        token: try Self.data(page.changeToken),
                        moreComing: page.moreComing
                    )
                    cursor = page.changeToken
                } catch let error as CKError where error.code == .changeTokenExpired && !restarted {
                    // Reread from scratch; until that succeeds nothing changes.
                    restarted = true
                    file.zoneToken = nil
                    cursor = nil
                    read = CloudPlaylistZoneRead()
                    EnsembleCloudLogger.info("Shared playlists: zone \(zone) cursor expired; rereading from scratch")
                }
            }
        } catch let error as CKError where error.code == .zoneNotFound || error.code == .userDeletedZone {
            var kept = original
            index.zoneUnavailable(zone, encryptedDataReset: Self.isEncryptedDataReset(error), file: &kept)
            try ensureCurrent(ticket)
            try files.saveFile(kept, zone: zone, folder: folder)
            try files.saveIndex(index, folder: folder)
            EnsembleCloudLogger.info("Shared playlists: zone \(zone) is no longer in iCloud; kept read-only=\(kept != nil)")
            return
        } catch let error as CloudPlaylistStoreError {
            throw error
        } catch {
            // One stuck zone keeps its work entry without holding up the others.
            summary.stuckZones.append(zone)
            EnsembleCloudLogger.error("Shared playlists: zone \(zone) read failed: \(Self.describe(error)); will retry")
            return
        }

        _ = file.apply(read)
        summary.zonesRead += 1
        summary.recordsRead += read.records.count
        summary.deletionsRead += read.deletions.count
        let includeUnreadable = !rereadThisLaunch.contains(zone)
        let rereads = file.rereadIDs(includingUnreadable: includeUnreadable)
        if !rereads.isEmpty {
            await reread(rereads, zone: zone, into: &file)
        }
        if includeUnreadable { rereadThisLaunch.insert(zone) }
        // A from-scratch read that could not replace anything keeps its work, as does a failed record.
        let keepsWork = file.zoneToken == nil || file.hasFailedRecords
        try ensureCurrent(ticket)
        if file != original, file.root != nil || original != nil {
            try files.saveFile(file, zone: zone, folder: folder)
        }
        if !keepsWork {
            index.work[zone] = nil
            index.knownZones.insert(zone)
            try files.saveIndex(index, folder: folder)
        }
    }

    /// Rereads problem records by ID. `unknownItem` or a failure changes nothing.
    private func reread(_ names: [String], zone: String, into file: inout CloudPlaylistFile) async {
        let ids = names.map { CKRecord.ID(recordName: $0, zoneID: Self.zoneID(zone)) }
        guard let results = try? await database.records(for: ids) else { return }
        for (id, result) in results {
            switch result {
            case let .success(record):
                file.applyReread(Self.fetched(record), for: id.recordName)
            case .failure:
                file.applyReread(nil, for: id.recordName)
            }
        }
    }

    // MARK: - Edits

    /// Creates a playlist. Its IDs and step are saved before each request, so a lost
    /// response can be resolved later with `resolveCreates()`. Returns the zone name.
    public func create(title: String) async throws -> String {
        let ticket = gate.ticket(folder: account.editableFolder)
        return try await inLane { try await self.performCreate(title: title, ticket: ticket) }
    }

    private func performCreate(title: String, ticket: CloudPlaylistAccountGate.Ticket) async throws -> String {
        let folder = try await confirmAccount(ticket)
        var index = loadIndex(folder: folder)
        let zone = CloudPlaylistRecord.zoneName(for: UUID())
        var create = CloudPlaylistPendingCreate(
            root: CloudPlaylistRoot(title: title, createdAt: Self.wholeMilliseconds(Date())),
            startToken: index.databaseToken,
            step: .zoneSent
        )
        index.creates[zone] = create
        try ensureCurrent(ticket)
        try files.saveIndex(index, folder: folder)
        try await saveZone(zone)
        try ensureCurrent(ticket)
        try await sendRoot(&create, zone: zone, index: &index, folder: folder, ticket: ticket)
        EnsembleCloudLogger.info("Shared playlists: created \(zone)")
        return zone
    }

    /// Saves the root, then the file, then clears the create.
    private func sendRoot(
        _ create: inout CloudPlaylistPendingCreate,
        zone: String,
        index: inout CloudPlaylistIndex,
        folder: String,
        ticket: CloudPlaylistAccountGate.Ticket
    ) async throws {
        create.step = .rootSent
        index.creates[zone] = create
        try files.saveIndex(index, folder: folder)
        let record = CKRecord(
            recordType: CloudPlaylistRecord.rootType,
            recordID: CKRecord.ID(recordName: CloudPlaylistRecord.rootName, zoneID: Self.zoneID(zone))
        )
        Self.setFields(CloudPlaylistRecord.fields(of: create.root), on: record)
        let saved = try await saveRecord(record)
        try ensureCurrent(ticket)
        try adoptCreatedRoot(saved, zone: zone, index: &index, folder: folder)
    }

    private func adoptCreatedRoot(_ record: CKRecord, zone: String, index: inout CloudPlaylistIndex, folder: String) throws {
        var file = files.loadFile(zone: zone, folder: folder)
            ?? CloudPlaylistFile(zoneName: zone, ownerName: CKCurrentUserDefaultName)
        file.applyReread(Self.fetched(record), for: CloudPlaylistRecord.rootName)
        try files.saveFile(file, zone: zone, folder: folder)
        index.knownZones.insert(zone)
        index.creates[zone] = nil
        try files.saveIndex(index, folder: folder)
    }

    /// Resolves unfinished creates by reading only. Returns each zone's outcome.
    public func resolveCreates() async throws -> [String: String] {
        let ticket = gate.ticket(folder: account.visibleFolder)
        return try await inLane { try await self.performResolveCreates(ticket: ticket) }
    }

    private func performResolveCreates(ticket: CloudPlaylistAccountGate.Ticket) async throws -> [String: String] {
        let folder = try await confirmAccount(ticket)
        var index = loadIndex(folder: folder)
        var outcomes: [String: String] = [:]
        for zone in index.creates.keys.sorted() {
            let (outcome, root) = try await resolve(zone, index: index, ticket: ticket)
            outcomes[zone] = "\(outcome)"
            switch outcome {
            case .succeeded:
                if let root { try adoptCreatedRoot(root, zone: zone, index: &index, folder: folder) }
            case .deleted:
                index.creates[zone] = nil
                index.deletedZones.insert(zone)
                try files.saveIndex(index, folder: folder)
            case .canFinish, .uncertain:
                break
            }
        }
        EnsembleCloudLogger.info("Shared playlists: resolved creates \(outcomes.sorted { $0.key < $1.key })")
        return outcomes
    }

    /// Finishes a create whose zone exists without a root that was never sent, with the same IDs.
    public func finishCreate(zone: String) async throws {
        let ticket = gate.ticket(folder: account.editableFolder)
        try await inLane {
            let folder = try await self.confirmAccount(ticket)
            try await self.performFinishCreate(zone: zone, folder: folder, ticket: ticket)
        }
    }

    private func performFinishCreate(zone: String, folder: String, ticket: CloudPlaylistAccountGate.Ticket) async throws {
        var index = loadIndex(folder: folder)
        guard var create = index.creates[zone] else { throw CloudPlaylistStoreError.createNotFinishable("none") }
        let (outcome, _) = try await resolve(zone, index: index, ticket: ticket)
        guard outcome == .canFinish else { throw CloudPlaylistStoreError.createNotFinishable("\(outcome)") }
        try await sendRoot(&create, zone: zone, index: &index, folder: folder, ticket: ticket)
    }

    /// Forgets an unresolved create after the user decided. Never touches CloudKit.
    public func discardCreate(zone: String) async throws {
        let ticket = gate.ticket(folder: account.visibleFolder)
        try await inLane {
            try await self.updateIndex(ticket) { $0.creates[zone] = nil }
        }
    }

    private func resolve(
        _ zone: String,
        index: CloudPlaylistIndex,
        ticket: CloudPlaylistAccountGate.Ticket
    ) async throws -> (CloudPlaylistPendingCreate.Outcome, CKRecord?) {
        guard let create = index.creates[zone] else { return (.uncertain, nil) }
        var wasDeleted = index.deletedZones.contains(zone)
        // Finish the feed from the saved start, without saving its cursor.
        if let start = create.startToken.flatMap(Self.token) {
            var cursor: CKServerChangeToken? = start
            while let current = cursor, !wasDeleted {
                guard let page = try? await database.databaseChanges(since: current) else { break }
                wasDeleted = page.deletions.contains { $0.zoneID.zoneName == zone }
                cursor = page.moreComing ? page.changeToken : nil
            }
        }
        try ensureCurrent(ticket)
        let zoneID = Self.zoneID(zone)
        var zoneExists = false
        var root: CKRecord?
        do {
            _ = try await database.recordZone(for: zoneID)
            zoneExists = true
            root = try await database.record(for: CKRecord.ID(recordName: CloudPlaylistRecord.rootName, zoneID: zoneID))
        } catch let error as CKError where [.zoneNotFound, .userDeletedZone, .unknownItem].contains(error.code) {}
        try ensureCurrent(ticket)
        var foundRoot: CloudPlaylistRoot?
        if let root, case let .decoded(.root(value), _) = Self.fetched(root) { foundRoot = value }
        return (create.resolve(wasDeleted: wasDeleted, zoneExists: zoneExists, foundRoot: foundRoot), root)
    }

    /// Renames from the saved server record; on a conflict, puts the title on the server's record and retries once.
    public func rename(zone: String, title: String) async throws {
        let ticket = gate.ticket(folder: account.editableFolder)
        try await inLane {
            let folder = try await self.confirmAccount(ticket)
            try await self.performRename(zone: zone, title: title, folder: folder, ticket: ticket)
        }
    }

    private func performRename(zone: String, title: String, folder: String, ticket: CloudPlaylistAccountGate.Ticket) async throws {
        guard let file = files.loadFile(zone: zone, folder: folder), file.isEditable,
              let record = file.root?.systemFields.flatMap(Self.record(fromSystemFields:))
        else { throw CloudPlaylistStoreError.notEditable }
        record[CloudPlaylistRecord.Field.title] = title
        let saved: CKRecord
        do {
            saved = try await saveRecord(record)
        } catch let error as CKError where error.code == .serverRecordChanged {
            guard let server = error.serverRecord,
                  case .decoded(.root, _) = Self.fetched(server) else { throw CloudPlaylistStoreError.notEditable }
            server[CloudPlaylistRecord.Field.title] = title
            saved = try await saveRecord(server)
        } catch let error as CKError where [.zoneNotFound, .userDeletedZone, .unknownItem].contains(error.code) {
            try await missing(zone, ticket: ticket)
        }
        try ensureCurrent(ticket)
        // The saved record may hold only the changed field, so keep the rest of the saved root.
        try updateFile(zone, folder: folder) { file in
            guard var root = file.root?.value else { return }
            root.title = title
            file.root = .init(value: root, systemFields: Self.systemFields(of: saved), problem: nil)
        }
        EnsembleCloudLogger.info("Shared playlists: renamed \(zone)")
    }

    /// Adds songs in batches of up to 200, each with a new record name. Reports partial adds.
    public func add(_ items: [CloudPlaylistItem], to zone: String) async throws -> CloudPlaylistAddResult {
        let ticket = gate.ticket(folder: account.editableFolder)
        return try await inLane {
            let folder = try await self.confirmAccount(ticket)
            return try await self.performAdd(items, zone: zone, folder: folder, ticket: ticket)
        }
    }

    private func performAdd(
        _ items: [CloudPlaylistItem],
        zone: String,
        folder: String,
        ticket: CloudPlaylistAccountGate.Ticket
    ) async throws -> CloudPlaylistAddResult {
        guard files.loadFile(zone: zone, folder: folder)?.isEditable == true else {
            throw CloudPlaylistStoreError.notEditable
        }
        let stamped = CloudPlaylistItem.stamped(items, from: Self.wholeMilliseconds(Date()))
        var result = CloudPlaylistAddResult()
        for start in stride(from: 0, to: stamped.count, by: 200) {
            let batch = stamped[start..<min(start + 200, stamped.count)]
            var sent: [CKRecord.ID: CloudPlaylistItem] = [:]
            let records = batch.map { item in
                let record = CKRecord(
                    recordType: CloudPlaylistRecord.itemType,
                    recordID: CKRecord.ID(recordName: UUID().uuidString, zoneID: Self.zoneID(zone))
                )
                Self.setFields(CloudPlaylistRecord.fields(of: item), on: record)
                sent[record.recordID] = item
                return record
            }
            var confirmed: [CKRecord] = []
            do {
                let response = try await database.modifyRecords(
                    saving: records, deleting: [], savePolicy: .ifServerRecordUnchanged, atomically: false
                )
                for (id, outcome) in response.saveResults {
                    switch outcome {
                    case let .success(record):
                        confirmed.append(record)
                    case let .failure(error as CKError) where error.code == .serverRecordChanged:
                        // An earlier attempt may have saved it; accept only a matching record.
                        if let server = error.serverRecord, let item = sent[id], Self.matches(server, item) {
                            confirmed.append(server)
                        } else {
                            result.failed += 1
                        }
                    case let .failure(error as CKError) where [.zoneNotFound, .userDeletedZone].contains(error.code):
                        try await missing(zone, ticket: ticket)
                    case .failure:
                        result.failed += 1
                    }
                }
            } catch let error as CKError where [.zoneNotFound, .userDeletedZone].contains(error.code) {
                try await missing(zone, ticket: ticket)
            } catch let error as CloudPlaylistStoreError {
                throw error
            } catch {
                // The response is unclear: read the records first and never resend.
                let reread = (try? await database.records(for: records.map(\.recordID))) ?? [:]
                for record in records {
                    switch reread[record.recordID] {
                    case let .success(server)? where sent[record.recordID].map { Self.matches(server, $0) } == true:
                        confirmed.append(server)
                    case let .failure(error as CKError)? where error.code == .unknownItem:
                        result.failed += 1
                    default:
                        result.unknown += 1
                    }
                }
                EnsembleCloudLogger.error("Shared playlists: add to \(zone) unclear after \(Self.describe(error))")
            }
            try ensureCurrent(ticket)
            try updateFile(zone, folder: folder) { file in
                for record in confirmed {
                    file.applyReread(Self.fetched(record), for: record.recordID.recordName)
                }
            }
            result.saved += confirmed.map(\.recordID.recordName)
        }
        EnsembleCloudLogger.info(
            "Shared playlists: added to \(zone) saved=\(result.saved.count) failed=\(result.failed) unknown=\(result.unknown)"
        )
        return result
    }

    /// Removes items by record name; `unknownItem` counts as removed. Returns the removed names.
    @discardableResult
    public func remove(_ recordNames: [String], from zone: String) async throws -> [String] {
        let ticket = gate.ticket(folder: account.editableFolder)
        return try await inLane {
            let folder = try await self.confirmAccount(ticket)
            guard self.files.loadFile(zone: zone, folder: folder)?.isEditable == true else {
                throw CloudPlaylistStoreError.notEditable
            }
            return try await self.performRemove(recordNames, zone: zone, folder: folder, ticket: ticket)
        }
    }

    private func performRemove(
        _ recordNames: [String],
        zone: String,
        folder: String,
        ticket: CloudPlaylistAccountGate.Ticket
    ) async throws -> [String] {
        let ids = recordNames.map { CKRecord.ID(recordName: $0, zoneID: Self.zoneID(zone)) }
        let response: (saveResults: [CKRecord.ID: Result<CKRecord, Error>], deleteResults: [CKRecord.ID: Result<Void, Error>])
        do {
            response = try await database.modifyRecords(saving: [], deleting: ids)
        } catch let error as CKError where [.zoneNotFound, .userDeletedZone].contains(error.code) {
            try await missing(zone, ticket: ticket)
        }
        let removed = response.deleteResults.compactMap { id, outcome -> String? in
            switch outcome {
            case .success: id.recordName
            case let .failure(error as CKError) where error.code == .unknownItem: id.recordName
            case .failure: nil
            }
        }
        try ensureCurrent(ticket)
        try updateFile(zone, folder: folder) { file in
            for name in removed { file.removeItem(name) }
        }
        EnsembleCloudLogger.info("Shared playlists: removed \(removed.count) of \(ids.count) from \(zone)")
        return removed.sorted()
    }

    /// Deletes the playlist's zone. Call only after the user confirmed.
    public func delete(zone: String) async throws {
        let ticket = gate.ticket(folder: account.editableFolder)
        try await inLane {
            let folder = try await self.confirmAccount(ticket)
            try await self.performDelete(zone: zone, folder: folder, ticket: ticket)
        }
    }

    private func performDelete(zone: String, folder: String, ticket: CloudPlaylistAccountGate.Ticket) async throws {
        var resetFlag = false
        do {
            let response = try await database.modifyRecordZones(saving: [], deleting: [Self.zoneID(zone)])
            guard let outcome = response.deleteResults[Self.zoneID(zone)] else {
                throw CloudPlaylistStoreError.unexpectedResponse
            }
            try outcome.get()
        } catch let error as CKError where error.code == .zoneNotFound {
            resetFlag = Self.isEncryptedDataReset(error)
        }
        try ensureCurrent(ticket)
        var index = loadIndex(folder: folder)
        var file = files.loadFile(zone: zone, folder: folder)
        if resetFlag {
            index.zoneUnavailable(zone, encryptedDataReset: true, file: &file)
        } else {
            index.confirmDeleted(zone, file: &file)
        }
        try files.saveFile(file, zone: zone, folder: folder)
        try files.saveIndex(index, folder: folder)
        EnsembleCloudLogger.info("Shared playlists: deleted \(zone) keptReadOnly=\(resetFlag)")
    }

    /// Saves a catalog match for an item; dropped when the item is gone.
    public func saveCatalogMatch(_ catalogID: String, for recordName: String, in zone: String) async throws {
        let ticket = gate.ticket(folder: account.visibleFolder)
        try await inLane {
            guard let folder = ticket.folder else { throw CloudPlaylistStoreError.accountNotSettled }
            try await self.ensureCurrent(ticket)
            try await self.updateFile(zone, folder: folder) { $0.saveCatalogMatch(catalogID, for: recordName) }
        }
    }

    // MARK: - Helpers

    /// A missing zone or root fails the edit and queues a refetch; it is never recreated.
    private func missing(_ zone: String, ticket: CloudPlaylistAccountGate.Ticket) async throws -> Never {
        try await updateIndex(ticket) { $0.work[zone] = .fetch }
        throw CloudPlaylistStoreError.playlistMissing
    }

    /// Loads the current file, changes it and saves it. A missing file stays missing.
    private func updateFile(_ zone: String, folder: String, _ change: (inout CloudPlaylistFile) -> Void) throws {
        guard var file = files.loadFile(zone: zone, folder: folder) else { return }
        change(&file)
        try files.saveFile(file, zone: zone, folder: folder)
    }

    private func updateIndex(_ ticket: CloudPlaylistAccountGate.Ticket, _ change: (inout CloudPlaylistIndex) -> Void) async throws {
        guard let folder = ticket.folder else { throw CloudPlaylistStoreError.accountNotSettled }
        try ensureCurrent(ticket)
        var index = loadIndex(folder: folder)
        change(&index)
        try files.saveIndex(index, folder: folder)
    }

    private func saveZone(_ zone: String) async throws {
        let response = try await database.modifyRecordZones(saving: [CKRecordZone(zoneID: Self.zoneID(zone))], deleting: [])
        guard let outcome = response.saveResults[Self.zoneID(zone)] else { throw CloudPlaylistStoreError.unexpectedResponse }
        _ = try outcome.get()
    }

    private func saveRecord(_ record: CKRecord) async throws -> CKRecord {
        let response = try await database.modifyRecords(
            saving: [record], deleting: [], savePolicy: .ifServerRecordUnchanged, atomically: true
        )
        guard let outcome = response.saveResults[record.recordID] else { throw CloudPlaylistStoreError.unexpectedResponse }
        return try outcome.get()
    }

    private static func zoneID(_ zone: String) -> CKRecordZone.ID {
        CKRecordZone.ID(zoneName: zone, ownerName: CKCurrentUserDefaultName)
    }

    private static func fetched(_ record: CKRecord) -> CloudPlaylistFetched {
        .decoded(
            CloudPlaylistRecord.decode(type: record.recordType) { record.object(forKey: $0) },
            systemFields: systemFields(of: record)
        )
    }

    /// Deletions of other record types, such as a zone share, are not ours.
    private static func isOwnDeletion(_ deletion: CKDatabase.RecordZoneChange.Deletion) -> Bool {
        deletion.recordType == CloudPlaylistRecord.rootType || deletion.recordType == CloudPlaylistRecord.itemType
    }

    /// A server record matches a sent item when it decodes to the same values.
    private static func matches(_ record: CKRecord, _ item: CloudPlaylistItem) -> Bool {
        guard case let .decoded(.item(server), _) = fetched(record) else { return false }
        var expected = item
        expected.addedAt = server.addedAt
        return expected == server && abs(server.addedAt.timeIntervalSince(item.addedAt)) < 0.001
    }

    private static func setFields(_ fields: [String: any Sendable], on record: CKRecord) {
        for (key, value) in fields {
            switch value {
            case let value as String: record[key] = value
            case let value as Date: record[key] = value
            case let value as Int64: record[key] = value
            default: EnsembleCloudLogger.error("Shared playlists: skipped field \(key) of an unsupported type")
            }
        }
    }

    /// CloudKit keeps dates to the millisecond.
    private static func wholeMilliseconds(_ date: Date) -> Date {
        Date(timeIntervalSince1970: (date.timeIntervalSince1970 * 1000).rounded(.down) / 1000)
    }

    private static func reason(_ reason: CKDatabase.DatabaseChange.Deletion.Reason) -> CloudPlaylistIndex.ZoneDeletionReason {
        switch reason {
        case .deleted: .deleted
        case .purged: .purged
        case .encryptedDataReset: .encryptedDataReset
        // An unknown reason keeps a read-only copy rather than removing anything.
        @unknown default: .encryptedDataReset
        }
    }

    private static func isEncryptedDataReset(_ error: CKError) -> Bool {
        (error.userInfo[CKErrorUserDidResetEncryptedDataKey] as? NSNumber)?.boolValue == true
    }

    private static func data(_ token: CKServerChangeToken) throws -> Data {
        try NSKeyedArchiver.archivedData(withRootObject: token, requiringSecureCoding: true)
    }

    private static func token(_ data: Data) -> CKServerChangeToken? {
        try? NSKeyedUnarchiver.unarchivedObject(ofClass: CKServerChangeToken.self, from: data)
    }

    private static func systemFields(of record: CKRecord) -> Data {
        let coder = NSKeyedArchiver(requiringSecureCoding: true)
        record.encodeSystemFields(with: coder)
        coder.finishEncoding()
        return coder.encodedData
    }

    private static func record(fromSystemFields data: Data) -> CKRecord? {
        guard let coder = try? NSKeyedUnarchiver(forReadingFrom: data) else { return nil }
        coder.requiresSecureCoding = true
        defer { coder.finishDecoding() }
        return CKRecord(coder: coder)
    }

    static func describe(_ error: Error) -> String {
        guard let error = error as? CKError else { return String(describing: type(of: error)) }
        return "CKError \(error.code.rawValue)"
    }
}
