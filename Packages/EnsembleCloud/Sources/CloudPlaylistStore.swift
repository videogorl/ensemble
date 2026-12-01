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
    public var stuckZones = 0
}

public struct CloudPlaylistAddResult: Equatable, Sendable {
    /// Confirmed record names, returned even when the local copy couldn't be saved.
    public var saved: [String] = []
    /// Proven not saved.
    public var failed = 0
    /// Saved, then deleted elsewhere; never sent again.
    public var deletedElsewhere = 0
    /// No evidence either way; ask before adding again, as adding uses new IDs.
    public var unknown = 0
}

public enum CloudPlaylistStoreError: Error, Equatable {
    /// The iCloud account isn't settled, or is signed out for edits.
    case accountNotSettled
    /// The account changed while the work waited or ran; its result was dropped.
    case accountChanged
    /// Not a `CloudPlaylist-<UUID>` zone. Nothing was sent.
    case notAPlaylistZone
    case notEditable
    /// The zone or root is gone; a refetch is queued. Never recreated.
    case playlistMissing
    /// An earlier create is unresolved; resolve it or let the user discard it first.
    case unresolvedCreate
    case createNotFinishable(String)
    case unexpectedResponse
}

/// Shared Playlists' CloudKit transport: plain calls on one database, a database
/// change cursor and per-zone cursors, and local files. Every fetch, edit, account
/// check and file write runs in one serial lane, because an actor alone lets other
/// work run during an `await`. Work captures the account generation and folder when
/// queued; the generation is checked before and after every request and before every
/// save, and a stale result is dropped. Design section 4.
public actor CloudPlaylistStore {
    private typealias Ticket = CloudPlaylistAccountGate.Ticket

    private let gate: CloudPlaylistAccountGate
    private let container: CKContainer
    private let database: CKDatabase
    private let files: CloudPlaylistFiles
    private var account: CloudPlaylistAccount
    private var lane: Task<Void, Never>?
    private var fetchInFlight: Task<CloudPlaylistFetchSummary, Error>?
    /// `folder/zone/record` keys of unreadable records reread this launch.
    private var rereadThisLaunch: Set<String> = []
    /// Account folders whose files were checked this launch.
    private var scannedFolders: Set<String> = []

    /// - Parameter database: defaults to the container's private database.
    public init(container: CKContainer, database: CKDatabase? = nil, directory: URL? = nil) {
        self.container = container
        self.database = database ?? container.privateCloudDatabase
        files = CloudPlaylistFiles(root: directory ?? CloudPlaylistFiles.defaultRoot)
        let account = files.loadAccount() ?? CloudPlaylistAccount()
        self.account = account
        gate = CloudPlaylistAccountGate(hidden: account.checkPending)
    }

    /// Throws before any work unless `zone` is a `CloudPlaylist-<UUID>` zone.
    public static func requirePlaylistZone(_ zone: String) throws {
        guard CloudPlaylistRecord.playlistID(ofZone: zone) != nil else { throw CloudPlaylistStoreError.notAPlaylistZone }
    }

    // MARK: - Lane and guards

    private func inLane<T: Sendable>(_ work: @escaping @Sendable () async throws -> T) async throws -> T {
        let previous = lane
        let task = Task<T, Error> {
            await previous?.value
            return try await work()
        }
        lane = Task { _ = try? await task.value }
        return try await task.value
    }

    private func ensureCurrent(_ ticket: Ticket) throws {
        guard gate.isCurrent(ticket) else { throw CloudPlaylistStoreError.accountChanged }
    }

    /// One CloudKit request, with the generation checked before and after, error or not.
    private func cloud<T>(_ ticket: Ticket, _ request: () async throws -> T) async throws -> T {
        try ensureCurrent(ticket)
        do {
            let result = try await request()
            try ensureCurrent(ticket)
            return result
        } catch {
            try ensureCurrent(ticket)
            throw error
        }
    }

    private func folder(_ ticket: Ticket) throws -> String {
        guard let folder = ticket.folder else { throw CloudPlaylistStoreError.accountNotSettled }
        return folder
    }

    private func write(_ file: CloudPlaylistFile, _ ticket: Ticket) throws {
        try ensureCurrent(ticket)
        try files.saveFile(file, folder: folder(ticket))
    }

    private func write(_ index: CloudPlaylistIndex, _ ticket: Ticket) throws {
        try ensureCurrent(ticket)
        try files.saveIndex(index, folder: folder(ticket))
    }

    /// Only for an authorized deletion.
    private func removeFile(_ zone: String, _ ticket: Ticket) throws {
        try ensureCurrent(ticket)
        try files.removeFile(zone: zone, folder: folder(ticket))
    }

    /// Nil when absent or unreadable; an unreadable file is never removed, and the
    /// launch scan queues it for a full read.
    private func load(_ zone: String, _ folder: String) -> CloudPlaylistFile? {
        do {
            return try files.loadFile(zone: zone, folder: folder)
        } catch {
            EnsembleCloudLogger.error("Shared playlists: a playlist file is unreadable; it will be reread")
            return nil
        }
    }

    // MARK: - Account

    /// Call from the `CKAccountChanged` handler. Hides playlists and makes queued work
    /// stale at once, outside the lane, then saves the pending check before probing.
    public nonisolated func accountDidChange() {
        gate.hide()
        Task { await self.noteAccountChange() }
    }

    private func noteAccountChange() async {
        account.accountChanged()
        do {
            try files.saveAccount(account)
        } catch {
            EnsembleCloudLogger.error("Shared playlists: could not save the pending account check")
        }
        EnsembleCloudLogger.info("Shared playlists: account changed; hiding playlists until it is checked")
        _ = try? await checkAccount()
    }

    /// Settles the account with `accountStatus()` and `userRecordID()`. Returns true
    /// when playlists may show.
    @discardableResult
    public func checkAccount() async throws -> Bool {
        try await inLane { try await self.performAccountCheck() }
    }

    private func performAccountCheck() async throws -> Bool {
        let generation = gate.generation
        let status: CloudPlaylistAccount.Status
        switch try? await container.accountStatus() {
        case .available?:
            let name = try? await container.userRecordID().recordName
            status = name.map { .available(userRecordName: $0) } ?? .undetermined
        case .noAccount?:
            status = .noAccount
        default:
            status = .undetermined
        }
        // A newer account change arrived during the probe; its own check settles.
        guard gate.generation == generation else { return false }
        account.settle(status)
        try files.saveAccount(account)
        if !account.checkPending { gate.reveal(ifStill: generation) }
        let visible = gate.ticket(folder: account.visibleFolder).folder != nil
        EnsembleCloudLogger.info(
            "Shared playlists: account check settled=\(!account.checkPending) signedOut=\(account.isSignedOut) visible=\(visible)"
        )
        return visible
    }

    /// Compares the live user with the work's folder; a different one starts an account change.
    private func confirmAccount(_ ticket: Ticket) async throws -> String {
        let folder = try folder(ticket)
        let user = try await cloud(ticket) { try await container.userRecordID().recordName }
        guard user == folder else {
            accountDidChange()
            throw CloudPlaylistStoreError.accountChanged
        }
        return folder
    }

    private func visibleTicket() -> Ticket { gate.ticket(folder: account.visibleFolder) }
    private func editTicket() -> Ticket { gate.ticket(folder: account.editableFolder) }

    // MARK: - Reads

    /// Saved playlists of the visible account, or none while it is hidden.
    public func playlists() -> [CloudPlaylistSnapshot] {
        guard let folder = visibleTicket().folder else { return [] }
        return files.zonesWithFiles(folder: folder).sorted().compactMap { zone in
            load(zone, folder).map(Self.snapshot)
        }
    }

    /// Index bookkeeping counts for the Debug route.
    public func indexDescription() -> String {
        guard let folder = visibleTicket().folder else { return "hidden (account not settled)" }
        let index = loadIndex(folder: folder)
        let deletions = index.work.values.filter { $0 != .fetch }.count
        return "dbCursor=\(index.databaseToken != nil) known=\(index.knownZones.count) "
            + "fetchWork=\(index.work.count - deletions) deletionWork=\(deletions) "
            + "deleted=\(index.deletedZones.count) creates=\(index.creates.count)"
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
        let ticket = visibleTicket()
        let task = Task { try await self.inLane { try await self.performFetch(ticket) } }
        fetchInFlight = task
        defer { fetchInFlight = nil }
        return try await task.value
    }

    private func performFetch(_ ticket: Ticket) async throws -> CloudPlaylistFetchSummary {
        let folder = try await confirmAccount(ticket)
        var summary = CloudPlaylistFetchSummary()
        var index = loadIndex(folder: folder)
        try await readDatabaseChanges(&index, ticket: ticket, summary: &summary)
        if !scannedFolders.contains(folder) {
            try await scanFiles(&index, folder: folder, ticket: ticket)
            scannedFolders.insert(folder)
        }
        for (zone, work) in index.work.sorted(by: { $0.key < $1.key }) {
            switch work {
            case let .deleted(reason):
                var file = load(zone, folder)
                if index.applyDeletion(reason, of: zone, file: &file) {
                    try removeFile(zone, ticket)
                } else if let file {
                    try write(file, ticket)
                }
                try write(index, ticket)
                EnsembleCloudLogger.info("Shared playlists: applied a zone deletion, reason=\(reason.rawValue)")
            case .fetch:
                try await readZone(zone, index: &index, folder: folder, ticket: ticket, summary: &summary)
            }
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
            index.queueFetch(zone)
        }
        return index
    }

    /// Once per account per launch: queue a full read for unreadable files, and reread
    /// unreadable records of the others.
    private func scanFiles(_ index: inout CloudPlaylistIndex, folder: String, ticket: Ticket) async throws {
        for zone in files.zonesWithFiles(folder: folder).sorted() {
            let file: CloudPlaylistFile?
            do {
                file = try files.loadFile(zone: zone, folder: folder)
            } catch {
                EnsembleCloudLogger.error("Shared playlists: an unreadable playlist file is queued for a full read")
                index.queueFetch(zone)
                try write(index, ticket)
                continue
            }
            guard var file, index.work[zone] == nil else { continue }
            let original = file
            try await reread(zone: zone, folder: folder, into: &file, ticket: ticket)
            if file != original { try write(file, ticket) }
        }
    }

    /// Each page's changes, deletions and cursor are saved in one write.
    private func readDatabaseChanges(
        _ index: inout CloudPlaylistIndex,
        ticket: Ticket,
        summary: inout CloudPlaylistFetchSummary
    ) async throws {
        var restarted = false
        while true {
            do {
                let page = try await cloud(ticket) {
                    try await database.databaseChanges(since: index.databaseToken.flatMap(Self.token))
                }
                let changed = page.modifications.map(\.zoneID.zoneName)
                let deleted = page.deletions.map { (zone: $0.zoneID.zoneName, reason: Self.reason($0.reason)) }
                index.applyDatabasePage(changed: changed, deleted: deleted, token: try Self.data(page.changeToken))
                try write(index, ticket)
                summary.databasePages += 1
                summary.zonesListed += (changed + deleted.map(\.zone))
                    .filter { CloudPlaylistRecord.playlistID(ofZone: $0) != nil }.count
                if !page.moreComing { return }
            } catch let error as CKError where error.code == .changeTokenExpired && !restarted {
                restarted = true
                index.databaseTokenExpired()
                try write(index, ticket)
                EnsembleCloudLogger.info("Shared playlists: database cursor expired; rereading from scratch")
            }
        }
    }

    private func readZone(
        _ zone: String,
        index: inout CloudPlaylistIndex,
        folder: String,
        ticket: Ticket,
        summary: inout CloudPlaylistFetchSummary
    ) async throws {
        let original = load(zone, folder)
        var file = original ?? CloudPlaylistFile(zoneName: zone, ownerName: CKCurrentUserDefaultName)
        var read: CloudPlaylistZoneRead
        do {
            read = try await readZoneChanges(zone, from: file.zoneToken.flatMap(Self.token), ticket: ticket)
        } catch let error as CKError where error.code == .zoneNotFound || error.code == .userDeletedZone {
            var kept = original
            index.zoneUnavailable(zone, encryptedDataReset: Self.isEncryptedDataReset(error), file: &kept)
            if let kept { try write(kept, ticket) }
            try write(index, ticket)
            EnsembleCloudLogger.info("Shared playlists: a zone is no longer in iCloud; kept read-only=\(kept != nil)")
            return
        } catch let error as CloudPlaylistStoreError {
            throw error
        } catch {
            // One stuck zone keeps its work entry without holding up the others.
            summary.stuckZones += 1
            EnsembleCloudLogger.error("Shared playlists: a zone read failed: \(Self.describe(error)); will retry")
            return
        }
        // A read that fails validation changes nothing, including the saved cursor.
        let applied = file.apply(read)
        summary.zonesRead += 1
        summary.recordsRead += read.records.count
        summary.deletionsRead += read.deletions.count
        try await reread(zone: zone, folder: folder, into: &file, ticket: ticket)
        if file != original, applied || original != nil {
            try write(file, ticket)
        }
        if applied, !file.hasFailedRecords {
            index.work[zone] = nil
            index.knownZones.insert(zone)
            try write(index, ticket)
        }
    }

    /// Every page of a zone's changes since `cursor`, restarting once from scratch on expiry.
    private func readZoneChanges(_ zone: String, from start: CKServerChangeToken?, ticket: Ticket) async throws -> CloudPlaylistZoneRead {
        var cursor = start
        var read = CloudPlaylistZoneRead(fromScratch: cursor == nil)
        var restarted = false
        while !read.isComplete {
            do {
                let page = try await cloud(ticket) {
                    try await database.recordZoneChanges(inZoneWith: Self.zoneID(zone), since: cursor)
                }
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
                restarted = true
                cursor = nil
                read = CloudPlaylistZoneRead(fromScratch: true)
                EnsembleCloudLogger.info("Shared playlists: a zone cursor expired; rereading from scratch")
            }
        }
        return read
    }

    /// Rereads failed records, and unreadable ones once per launch, in batches of 200.
    /// `unknownItem` or a failed lookup changes nothing.
    private func reread(zone: String, folder: String, into file: inout CloudPlaylistFile, ticket: Ticket) async throws {
        let key = { (name: String) in "\(folder)/\(zone)/\(name)" }
        let done = rereadThisLaunch
        let names = file.rereadIDs { done.contains(key($0)) }
        for batch in Self.batches(names) {
            let results: [CKRecord.ID: Result<CKRecord, Error>]
            do {
                results = try await cloud(ticket) {
                    try await database.records(for: batch.map { CKRecord.ID(recordName: $0, zoneID: Self.zoneID(zone)) })
                }
            } catch let error as CloudPlaylistStoreError {
                throw error
            } catch {
                continue
            }
            for (id, result) in results {
                file.applyReread((try? result.get()).map(Self.fetched), for: id.recordName)
            }
            rereadThisLaunch.formUnion(batch.map(key))
        }
    }

    // MARK: - Create

    /// Creates a playlist. Its IDs and step are saved before each request, so a lost
    /// response can be resolved with `resolveCreates()`. Refuses while an earlier
    /// create is unresolved. Returns the zone name.
    public func create(title: String) async throws -> String {
        let ticket = editTicket()
        return try await inLane { try await self.performCreate(title: title, ticket: ticket) }
    }

    private func performCreate(title: String, ticket: Ticket) async throws -> String {
        let folder = try await confirmAccount(ticket)
        var index = loadIndex(folder: folder)
        guard index.creates.isEmpty else { throw CloudPlaylistStoreError.unresolvedCreate }
        let zone = CloudPlaylistRecord.zoneName(for: UUID())
        var create = CloudPlaylistPendingCreate(
            root: CloudPlaylistRoot(title: title, createdAt: Self.wholeMilliseconds(Date())),
            startToken: index.databaseToken,
            step: .zoneSent
        )
        index.creates[zone] = create
        try write(index, ticket)
        _ = try await cloud(ticket) { try await database.save(CKRecordZone(zoneID: Self.zoneID(zone))) }
        try await sendRoot(&create, zone: zone, index: &index, folder: folder, ticket: ticket)
        EnsembleCloudLogger.info("Shared playlists: created a playlist")
        return zone
    }

    /// Saves the step, sends the root, then saves the file and clears the create.
    private func sendRoot(
        _ create: inout CloudPlaylistPendingCreate,
        zone: String,
        index: inout CloudPlaylistIndex,
        folder: String,
        ticket: Ticket
    ) async throws {
        create.step = .rootSent
        index.creates[zone] = create
        try write(index, ticket)
        let record = CKRecord(recordType: CloudPlaylistRecord.rootType, recordID: Self.rootID(zone))
        Self.setFields(CloudPlaylistRecord.fields(of: create.root), on: record)
        let saved = try await saveRecord(record, ticket: ticket)
        try adoptCreatedRoot(saved, zone: zone, index: &index, folder: folder, ticket: ticket)
    }

    private func adoptCreatedRoot(
        _ record: CKRecord,
        zone: String,
        index: inout CloudPlaylistIndex,
        folder: String,
        ticket: Ticket
    ) throws {
        var file = load(zone, folder) ?? CloudPlaylistFile(zoneName: zone, ownerName: CKCurrentUserDefaultName)
        file.applyReread(Self.fetched(record), for: CloudPlaylistRecord.rootName)
        try write(file, ticket)
        index.knownZones.insert(zone)
        index.creates[zone] = nil
        try write(index, ticket)
    }

    /// Resolves unfinished creates by reading only: a matching root is adopted, a
    /// deletion clears it; anything else stays for the user. Returns the outcome counts.
    public func resolveCreates() async throws -> [String: Int] {
        let ticket = visibleTicket()
        return try await inLane { try await self.performResolveCreates(ticket: ticket) }
    }

    private func performResolveCreates(ticket: Ticket) async throws -> [String: Int] {
        let folder = try await confirmAccount(ticket)
        var index = loadIndex(folder: folder)
        var outcomes: [String: Int] = [:]
        for zone in index.creates.keys.sorted() {
            let (outcome, root) = try await resolve(zone, index: index, ticket: ticket)
            outcomes["\(outcome)", default: 0] += 1
            switch outcome {
            case .succeeded:
                if let root { try adoptCreatedRoot(root, zone: zone, index: &index, folder: folder, ticket: ticket) }
            case .deleted:
                index.creates[zone] = nil
                index.deletedZones.insert(zone)
                try write(index, ticket)
            case .canFinish, .uncertain:
                break
            }
        }
        EnsembleCloudLogger.info("Shared playlists: resolved creates \(outcomes.sorted { $0.key < $1.key })")
        return outcomes
    }

    /// Finishes a create whose zone is confirmed present and whose root, never sent,
    /// is confirmed absent, with the same IDs.
    public func finishCreate(zone: String) async throws {
        try Self.requirePlaylistZone(zone)
        let ticket = editTicket()
        try await inLane {
            let folder = try await self.confirmAccount(ticket)
            try await self.performFinishCreate(zone: zone, folder: folder, ticket: ticket)
        }
    }

    private func performFinishCreate(zone: String, folder: String, ticket: Ticket) async throws {
        var index = loadIndex(folder: folder)
        guard var create = index.creates[zone] else { throw CloudPlaylistStoreError.createNotFinishable("none") }
        let (outcome, _) = try await resolve(zone, index: index, ticket: ticket)
        guard outcome == .canFinish else { throw CloudPlaylistStoreError.createNotFinishable("\(outcome)") }
        try await sendRoot(&create, zone: zone, index: &index, folder: folder, ticket: ticket)
    }

    /// Forgets an unresolved create after the user decided. Never touches CloudKit.
    public func discardCreate(zone: String) async throws {
        try Self.requirePlaylistZone(zone)
        let ticket = visibleTicket()
        try await inLane { try await self.updateIndex(ticket) { $0.creates[zone] = nil } }
    }

    /// Finishes the database feed from the create's start without saving its cursor,
    /// then looks the zone and root up directly.
    private func resolve(_ zone: String, index: CloudPlaylistIndex, ticket: Ticket) async throws -> (CloudPlaylistPendingCreate.Outcome, CKRecord?) {
        guard let create = index.creates[zone] else { return (.uncertain, nil) }
        var wasDeleted = index.isDeleted(zone)
        var feedComplete = false
        var cursor = create.startToken.flatMap(Self.token)
        if create.startToken == nil || cursor != nil {
            do {
                while !feedComplete {
                    let page = try await cloud(ticket) { try await database.databaseChanges(since: cursor) }
                    wasDeleted = wasDeleted || page.deletions.contains { $0.zoneID.zoneName == zone }
                    cursor = page.changeToken
                    feedComplete = !page.moreComing
                }
            } catch let error as CloudPlaylistStoreError {
                throw error
            } catch {
                // An expired or failed feed leaves the answer uncertain.
            }
        }
        var lookup = CloudPlaylistPendingCreate.RootLookup.unknown
        var rootRecord: CKRecord?
        do {
            _ = try await cloud(ticket) { try await database.recordZone(for: Self.zoneID(zone)) }
            do {
                let record = try await cloud(ticket) { try await database.record(for: Self.rootID(zone)) }
                if case let .decoded(.root(value), _) = Self.fetched(record) {
                    lookup = .found(value)
                    rootRecord = record
                }
            } catch let error as CKError where error.code == .unknownItem {
                lookup = .absent
            }
        } catch let error as CKError where error.code == .zoneNotFound || error.code == .userDeletedZone {}
        return (create.resolve(wasDeleted: wasDeleted, feedComplete: feedComplete, root: lookup), rootRecord)
    }

    // MARK: - Edits

    /// Renames from the saved server record; on a conflict, puts the title on the
    /// server's record and retries once.
    public func rename(zone: String, title: String) async throws {
        try Self.requirePlaylistZone(zone)
        let ticket = editTicket()
        try await inLane {
            let folder = try await self.confirmAccount(ticket)
            try await self.performRename(zone: zone, title: title, folder: folder, ticket: ticket)
        }
    }

    private func performRename(zone: String, title: String, folder: String, ticket: Ticket) async throws {
        guard let file = load(zone, folder), file.isEditable,
              let record = file.root?.systemFields.flatMap(Self.record(fromSystemFields:))
        else { throw CloudPlaylistStoreError.notEditable }
        record[CloudPlaylistRecord.Field.title] = title
        let saved: CKRecord
        do {
            saved = try await saveRecord(record, ticket: ticket)
        } catch let error as CKError where error.code == .serverRecordChanged {
            guard let server = error.serverRecord,
                  case .decoded(.root, _) = Self.fetched(server) else { throw CloudPlaylistStoreError.notEditable }
            server[CloudPlaylistRecord.Field.title] = title
            saved = try await saveRecord(server, ticket: ticket)
        } catch let error as CKError where Self.isMissing(error) || error.code == .unknownItem {
            try await missing(zone, ticket: ticket)
        }
        // The saved record may hold only the changed field, so keep the rest of the saved root.
        try updateFile(zone, ticket: ticket) { file in
            guard var root = file.root?.value else { return }
            root.title = title
            file.root = .init(value: root, systemFields: Self.systemFields(of: saved), problem: nil)
        }
        EnsembleCloudLogger.info("Shared playlists: renamed a playlist")
    }

    /// Adds songs in batches of up to 200, each with a new record name. A missing or
    /// unclear result is checked against the zone's feed and never resent.
    public func add(_ items: [CloudPlaylistItem], to zone: String) async throws -> CloudPlaylistAddResult {
        try Self.requirePlaylistZone(zone)
        let ticket = editTicket()
        return try await inLane {
            let folder = try await self.confirmAccount(ticket)
            return try await self.performAdd(items, zone: zone, folder: folder, ticket: ticket)
        }
    }

    private func performAdd(
        _ items: [CloudPlaylistItem],
        zone: String,
        folder: String,
        ticket: Ticket
    ) async throws -> CloudPlaylistAddResult {
        guard let file = load(zone, folder), file.isEditable else { throw CloudPlaylistStoreError.notEditable }
        try await requireLiveRoot(zone, ticket: ticket)
        let cursor = file.zoneToken
        let stamped = CloudPlaylistItem.stamped(items, from: Self.wholeMilliseconds(Date()))
        var result = CloudPlaylistAddResult()
        for batch in Self.batches(stamped) {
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
            var unclear: [CKRecord.ID] = []
            do {
                let response = try await cloud(ticket) {
                    try await database.modifyRecords(
                        saving: records, deleting: [], savePolicy: .ifServerRecordUnchanged, atomically: false
                    )
                }
                for record in records {
                    switch response.saveResults[record.recordID] {
                    case let .success(saved)?:
                        confirmed.append(saved)
                    case let .failure(error as CKError)? where error.code == .serverRecordChanged:
                        // An earlier attempt may have saved it; accept only a matching record.
                        if let server = error.serverRecord, let item = sent[record.recordID], Self.matches(server, item) {
                            confirmed.append(server)
                        } else {
                            result.failed += 1
                        }
                    case let .failure(error as CKError)? where Self.isMissing(error):
                        try await missing(zone, ticket: ticket)
                    default:
                        // A missing or failed result may still have been saved.
                        unclear.append(record.recordID)
                    }
                }
            } catch let error as CKError where Self.isMissing(error) {
                try await missing(zone, ticket: ticket)
            } catch let error as CloudPlaylistStoreError {
                throw error
            } catch {
                EnsembleCloudLogger.error("Shared playlists: add response unclear after \(Self.describe(error))")
                unclear = records.map(\.recordID)
            }
            if !unclear.isEmpty {
                let checked = try await checkSends(unclear, sent: sent, zone: zone, cursor: cursor, ticket: ticket)
                for (check, record) in checked {
                    switch check {
                    case .saved: if let record { confirmed.append(record) }
                    case .deletedElsewhere: result.deletedElsewhere += 1
                    case .notSaved: result.failed += 1
                    case .unknown: result.unknown += 1
                    }
                }
            }
            result.saved += confirmed.map(\.recordID.recordName)
            do {
                try updateFile(zone, ticket: ticket) { file in
                    for record in confirmed {
                        file.applyReread(Self.fetched(record), for: record.recordID.recordName)
                    }
                }
            } catch let error as CloudPlaylistStoreError {
                throw error
            } catch {
                // The cloud add stands; the next fetch brings the records in.
                EnsembleCloudLogger.error("Shared playlists: added songs but could not save the local copy")
            }
        }
        EnsembleCloudLogger.info(
            "Shared playlists: add saved=\(result.saved.count) failed=\(result.failed) "
                + "deletedElsewhere=\(result.deletedElsewhere) unknown=\(result.unknown)"
        )
        return result
    }

    /// Reads the zone's feed from the cursor saved before the add, without saving it,
    /// and classifies each unclear record.
    private func checkSends(
        _ ids: [CKRecord.ID],
        sent: [CKRecord.ID: CloudPlaylistItem],
        zone: String,
        cursor: Data?,
        ticket: Ticket
    ) async throws -> [(CloudPlaylistSendCheck, CKRecord?)] {
        let start = cursor.flatMap(Self.token)
        var found: [CKRecord.ID: CKRecord] = [:]
        var deleted: Set<CKRecord.ID> = []
        var complete = false
        do {
            var position = start
            while !complete {
                let page = try await cloud(ticket) {
                    try await database.recordZoneChanges(inZoneWith: Self.zoneID(zone), since: position)
                }
                for case let (id, .success(change)) in page.modificationResultsByID {
                    guard let item = sent[id], Self.matches(change.record, item) else { continue }
                    found[id] = change.record
                    deleted.remove(id)
                }
                for deletion in page.deletions where sent[deletion.recordID] != nil {
                    found[deletion.recordID] = nil
                    deleted.insert(deletion.recordID)
                }
                position = page.changeToken
                complete = !page.moreComing
            }
        } catch let error as CloudPlaylistStoreError {
            throw error
        } catch {
            // Without a complete feed, nothing is proven.
        }
        return ids.map { id in
            let check = CloudPlaylistSendCheck.classify(
                found: found[id] != nil, deleted: deleted.contains(id), feedComplete: complete, fromCursor: start != nil
            )
            return (check, found[id])
        }
    }

    /// Removes items by record name in non-atomic batches of 200; `unknownItem` counts
    /// as removed. Only UUID-named items of this playlist are sent. Returns the removed names.
    @discardableResult
    public func remove(_ recordNames: [String], from zone: String) async throws -> [String] {
        try Self.requirePlaylistZone(zone)
        let ticket = editTicket()
        return try await inLane {
            let folder = try await self.confirmAccount(ticket)
            return try await self.performRemove(recordNames, zone: zone, folder: folder, ticket: ticket)
        }
    }

    private func performRemove(_ recordNames: [String], zone: String, folder: String, ticket: Ticket) async throws -> [String] {
        guard let file = load(zone, folder), file.isEditable else { throw CloudPlaylistStoreError.notEditable }
        let names = file.removableItems(recordNames)
        guard !names.isEmpty else { return [] }
        try await requireLiveRoot(zone, ticket: ticket)
        var removed: [String] = []
        for batch in Self.batches(names) {
            let ids = batch.map { CKRecord.ID(recordName: $0, zoneID: Self.zoneID(zone)) }
            let response: (saveResults: [CKRecord.ID: Result<CKRecord, Error>], deleteResults: [CKRecord.ID: Result<Void, Error>])
            do {
                response = try await cloud(ticket) {
                    try await database.modifyRecords(saving: [], deleting: ids, savePolicy: .ifServerRecordUnchanged, atomically: false)
                }
            } catch let error as CKError where Self.isMissing(error) {
                try await missing(zone, ticket: ticket)
            }
            for (id, outcome) in response.deleteResults {
                switch outcome {
                case .success: removed.append(id.recordName)
                case let .failure(error as CKError) where error.code == .unknownItem: removed.append(id.recordName)
                case let .failure(error as CKError) where Self.isMissing(error): try await missing(zone, ticket: ticket)
                case .failure: break
                }
            }
        }
        try updateFile(zone, ticket: ticket) { file in
            for name in removed { file.removeItem(name) }
        }
        EnsembleCloudLogger.info("Shared playlists: removed \(removed.count) of \(names.count)")
        return removed.sorted()
    }

    /// Deletes the playlist's zone. Call only after the user confirmed.
    public func delete(zone: String) async throws {
        try Self.requirePlaylistZone(zone)
        let ticket = editTicket()
        try await inLane {
            let folder = try await self.confirmAccount(ticket)
            try await self.performDelete(zone: zone, folder: folder, ticket: ticket)
        }
    }

    private func performDelete(zone: String, folder: String, ticket: Ticket) async throws {
        var resetFlag = false
        do {
            _ = try await cloud(ticket) { try await database.deleteRecordZone(withID: Self.zoneID(zone)) }
        } catch let error as CKError where error.code == .zoneNotFound {
            resetFlag = Self.isEncryptedDataReset(error)
        }
        var index = loadIndex(folder: folder)
        if resetFlag {
            var file = load(zone, folder)
            index.zoneUnavailable(zone, encryptedDataReset: true, file: &file)
            if let file { try write(file, ticket) }
        } else {
            index.confirmDeleted(zone)
            try removeFile(zone, ticket)
        }
        try write(index, ticket)
        EnsembleCloudLogger.info("Shared playlists: deleted a playlist keptReadOnly=\(resetFlag)")
    }

    /// Saves a catalog match for an item; dropped when the item is gone.
    public func saveCatalogMatch(_ catalogID: String, for recordName: String, in zone: String) async throws {
        try Self.requirePlaylistZone(zone)
        let ticket = visibleTicket()
        try await inLane {
            try await self.updateFile(zone, ticket: ticket) { $0.saveCatalogMatch(catalogID, for: recordName) }
        }
    }

    // MARK: - Helpers

    /// Item edits need the live root; a deleted root or zone queues a refetch instead.
    private func requireLiveRoot(_ zone: String, ticket: Ticket) async throws {
        do {
            let record = try await cloud(ticket) { try await database.record(for: Self.rootID(zone)) }
            guard case .decoded(.root, _) = Self.fetched(record) else { throw CloudPlaylistStoreError.notEditable }
        } catch let error as CKError where Self.isMissing(error) || error.code == .unknownItem {
            try await missing(zone, ticket: ticket)
        }
    }

    /// A missing zone or root fails the edit and queues a refetch, keeping any saved
    /// deletion; it is never recreated.
    private func missing(_ zone: String, ticket: Ticket) async throws -> Never {
        try updateIndex(ticket) { $0.queueFetch(zone) }
        throw CloudPlaylistStoreError.playlistMissing
    }

    /// Loads the current file, changes it and saves it. A missing or unreadable file is left alone.
    private func updateFile(_ zone: String, ticket: Ticket, _ change: (inout CloudPlaylistFile) -> Void) throws {
        guard var file = try load(zone, folder(ticket)) else { return }
        change(&file)
        try write(file, ticket)
    }

    private func updateIndex(_ ticket: Ticket, _ change: (inout CloudPlaylistIndex) -> Void) throws {
        var index = try loadIndex(folder: folder(ticket))
        change(&index)
        try write(index, ticket)
    }

    private func saveRecord(_ record: CKRecord, ticket: Ticket) async throws -> CKRecord {
        let response = try await cloud(ticket) {
            try await database.modifyRecords(saving: [record], deleting: [], savePolicy: .ifServerRecordUnchanged, atomically: true)
        }
        guard let outcome = response.saveResults[record.recordID] else { throw CloudPlaylistStoreError.unexpectedResponse }
        return try outcome.get()
    }

    /// Requests stay within CloudKit's per-request record limit.
    private static func batches<T>(_ items: [T]) -> [ArraySlice<T>] {
        stride(from: 0, to: items.count, by: 200).map { items[$0..<min($0 + 200, items.count)] }
    }

    private static func isMissing(_ error: CKError) -> Bool {
        error.code == .zoneNotFound || error.code == .userDeletedZone
    }

    private static func zoneID(_ zone: String) -> CKRecordZone.ID {
        CKRecordZone.ID(zoneName: zone, ownerName: CKCurrentUserDefaultName)
    }

    private static func rootID(_ zone: String) -> CKRecord.ID {
        CKRecord.ID(recordName: CloudPlaylistRecord.rootName, zoneID: zoneID(zone))
    }

    private static func fetched(_ record: CKRecord) -> CloudPlaylistFetched {
        .decoded(
            CloudPlaylistRecord.decode(name: record.recordID.recordName, type: record.recordType) { record.object(forKey: $0) },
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
            default: EnsembleCloudLogger.error("Shared playlists: skipped a field of an unsupported type")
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
