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

public struct CloudPlaylistRead: Equatable, Sendable {
    public let generation: Int
    public let isSignedOut: Bool
    public let playlists: [CloudPlaylistSnapshot]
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
    /// Definitively rejected or prevented from being sent.
    public var failed = 0
    /// Saved, then deleted elsewhere; never sent again.
    public var deletedElsewhere = 0
    /// Could not be confirmed. A refetch is queued.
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

/// The serial lane keeps CloudKit requests and playlist writes ordered across awaits.
public actor CloudPlaylistStore {
    private typealias Ticket = CloudPlaylistAccountGate.Ticket

    private let gate: CloudPlaylistAccountGate
    private let transport: CloudPlaylistTransport
    private let files: CloudPlaylistFiles
    private var lane: Task<Void, Never>?
    private var fetchInFlight: (generation: Int, task: Task<CloudPlaylistFetchSummary, Error>)?
    /// `folder/zone/record` keys of unreadable records reread this launch.
    private var rereadThisLaunch: Set<String> = []
    /// Account folders whose files were checked this launch.
    private var scannedFolders: Set<String> = []

    /// - Parameter database: defaults to the container's private database.
    public init(container: CKContainer, database: CKDatabase? = nil, directory: URL? = nil) {
        self.init(
            transport: CloudPlaylistTransport(container: container, database: database ?? container.privateCloudDatabase),
            directory: directory ?? CloudPlaylistFiles.defaultRoot
        )
    }

    init(transport: CloudPlaylistTransport, directory: URL) {
        self.transport = transport
        files = CloudPlaylistFiles(root: directory)
        gate = CloudPlaylistAccountGate(account: files.loadAccount() ?? CloudPlaylistAccount())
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

    /// Check this on the publishing actor before applying a playlist read.
    public nonisolated func isCurrent(generation: Int) -> Bool { gate.isCurrent(generation) }

    private func ensureCurrent(_ generation: Int) throws {
        guard isCurrent(generation: generation) else { throw CloudPlaylistStoreError.accountChanged }
    }

    private func cloud<T>(_ generation: Int, _ request: () async throws -> T) async throws -> T {
        try ensureCurrent(generation)
        do {
            let result = try await request()
            try ensureCurrent(generation)
            return result
        } catch {
            try ensureCurrent(generation)
            throw error
        }
    }

    private func folder(_ ticket: Ticket) throws -> String {
        guard let folder = ticket.folder else { throw CloudPlaylistStoreError.accountNotSettled }
        return folder
    }

    private func write(_ file: CloudPlaylistFile, zone: String, _ ticket: Ticket) throws {
        try ensureCurrent(ticket.generation)
        try files.saveFile(file, zone: zone, folder: folder(ticket))
    }

    private func write(_ index: CloudPlaylistIndex, _ ticket: Ticket) throws {
        try ensureCurrent(ticket.generation)
        try files.saveIndex(index, folder: folder(ticket))
    }

    /// Only for an authorized deletion.
    private func removeFile(_ zone: String, _ ticket: Ticket) throws {
        try ensureCurrent(ticket.generation)
        try files.removeFile(zone: zone, folder: folder(ticket))
    }

    // MARK: - Account

    /// Invalidates immediately. The pending check is persisted even if probing is disabled.
    public nonisolated func accountDidChange() { accountDidChange(shouldProbe: { true }) }

    public nonisolated func accountDidChange(shouldProbe: @escaping @Sendable () async -> Bool) {
        let generation = gate.hide()
        do {
            try gate.savePending(generation, save: files.saveAccount)
        } catch CloudPlaylistStoreError.accountChanged {
            return
        } catch {
            EnsembleCloudLogger.error("Shared playlists: could not persist the pending account check")
            return
        }
        Task {
            _ = try? await inLane {
                guard await shouldProbe() else { return false }
                return try await self.performAccountCheck(generation)
            }
        }
    }

    @discardableResult
    public func checkAccount() async throws -> Bool {
        let generation = gate.ticket().generation
        return try await inLane { try await self.performAccountCheck(generation) }
    }

    private func performAccountCheck(_ generation: Int) async throws -> Bool {
        try gate.savePending(generation, save: files.saveAccount)
        let status: CloudPlaylistAccount.Status
        do {
            switch try await cloud(generation, transport.accountStatus) {
            case .available:
                status = .available(userRecordName: try await cloud(generation, transport.userName))
            case .noAccount:
                status = .noAccount
            default:
                status = .undetermined
            }
        } catch {
            try ensureCurrent(generation)
            status = .undetermined
        }
        return try gate.settle(status, generation: generation, save: files.saveAccount)
    }

    private func confirmAccount(_ ticket: Ticket) async throws -> String {
        let folder = try folder(ticket)
        let user = try await cloud(ticket.generation, transport.userName)
        guard user == folder else {
            accountDidChange()
            throw CloudPlaylistStoreError.accountChanged
        }
        return folder
    }

    // MARK: - Reads

    /// Returns the generation captured with these rows, including when the account is hidden.
    public func playlists() -> CloudPlaylistRead {
        let ticket = gate.ticket()
        let rows = ticket.folder.map { folder in
            files.zonesWithFiles(folder: folder).sorted().compactMap { zone in
                (try? files.loadFile(zone: zone, folder: folder)).map { Self.snapshot($0, signedOut: ticket.isSignedOut) }
            }
        } ?? []
        return CloudPlaylistRead(
            generation: ticket.generation, isSignedOut: ticket.isSignedOut,
            playlists: isCurrent(generation: ticket.generation) ? rows : []
        )
    }

    /// Index bookkeeping counts for the Debug route.
    public func indexDescription() -> String {
        guard let folder = gate.ticket().folder else { return "hidden (account not settled)" }
        let index = loadIndex(folder: folder)
        let deletions = index.work.values.filter { $0 != .fetch }.count
        return "dbCursor=\(index.databaseToken != nil) known=\(index.knownZones.count) "
            + "fetchWork=\(index.work.count - deletions) deletionWork=\(deletions) "
            + "deleted=\(index.deletedZones.count) creates=\(index.creates.count)"
    }

    private static func snapshot(_ file: CloudPlaylistFile, signedOut: Bool) -> CloudPlaylistSnapshot {
        CloudPlaylistSnapshot(
            zoneName: file.zoneName,
            title: file.root?.value?.title,
            items: file.orderedItems.map { name, entry in
                CloudPlaylistSnapshot.Item(recordName: name, value: entry.value, problem: entry.problem.map(describe))
            },
            readOnlyReason: file.readOnlyReason?.rawValue ?? file.root?.problem.map(describe),
            isEditable: file.isEditable && !signedOut,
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
        let ticket = gate.ticket()
        if let fetchInFlight, fetchInFlight.generation == ticket.generation {
            return try await fetchInFlight.task.value
        }
        let task = Task { try await self.inLane { try await self.performFetch(ticket) } }
        fetchInFlight = (ticket.generation, task)
        defer {
            if fetchInFlight?.generation == ticket.generation { fetchInFlight = nil }
        }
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
            var updated = index
            do {
                switch work {
                case let .deleted(reason):
                    var file = reason == .encryptedDataReset ? try files.loadFile(zone: zone, folder: folder) : nil
                    if updated.applyDeletion(reason, of: zone, file: &file) {
                        try removeFile(zone, ticket)
                    } else if let file {
                        try write(file, zone: zone, ticket)
                    }
                case .fetch:
                    try await readZone(zone, index: &updated, folder: folder, ticket: ticket, summary: &summary)
                }
            } catch {
                try ensureCurrent(ticket.generation)
                summary.stuckZones += 1
                EnsembleCloudLogger.error("Shared playlists: zone work failed; will retry: \(Self.describe(error))")
                continue
            }
            if updated.work[zone] == nil {
                try write(updated, ticket)
                index = updated
            }
        }
        try ensureCurrent(ticket.generation)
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
        var queued = false
        for zone in files.zonesWithFiles(folder: folder).sorted() where index.work[zone] == nil {
            do {
                guard var file = try files.loadFile(zone: zone, folder: folder) else { continue }
                let original = file
                let rereadKeys = try await reread(zone: zone, folder: folder, into: &file, ticket: ticket)
                if file != original { try write(file, zone: zone, ticket) }
                rereadThisLaunch.formUnion(rereadKeys)
            } catch {
                try ensureCurrent(ticket.generation)
                index.queueFetch(zone)
                queued = true
            }
        }
        if queued { try write(index, ticket) }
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
                let page = try await cloud(ticket.generation) {
                    try await transport.databaseChanges(index.databaseToken)
                }
                index.applyDatabasePage(changed: page.changed, deleted: page.deleted, token: page.token)
                try write(index, ticket)
                summary.databasePages += 1
                summary.zonesListed += (page.changed + page.deleted.map(\.zone))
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
        let loaded = Result { try files.loadFile(zone: zone, folder: folder) }
        let original = try? loaded.get()
        var file = original ?? CloudPlaylistFile(zoneName: zone, ownerName: CKCurrentUserDefaultName)
        let read: CloudPlaylistZoneRead
        do {
            read = try await readZoneChanges(zone, from: file.zoneToken, ticket: ticket)
        } catch let error as CKError where Self.isMissing(error) {
            var kept = try loaded.get()
            index.zoneUnavailable(zone, encryptedDataReset: Self.isEncryptedDataReset(error), file: &kept)
            if let kept { try write(kept, zone: zone, ticket) }
            return
        }
        summary.zonesRead += 1
        summary.recordsRead += read.records.count
        summary.deletionsRead += read.deletions.count
        guard file.apply(read) else {
            summary.stuckZones += 1
            return
        }
        let rereadKeys = try await reread(zone: zone, folder: folder, into: &file, ticket: ticket)
        if file != original { try write(file, zone: zone, ticket) }
        rereadThisLaunch.formUnion(rereadKeys)
        if !file.hasFailedRecords {
            index.work[zone] = nil
            index.knownZones.insert(zone)
        }
    }

    private func readZoneChanges(_ zone: String, from start: Data?, ticket: Ticket) async throws -> CloudPlaylistZoneRead {
        func read(from cursor: Data?) async throws -> CloudPlaylistZoneRead {
            var result = CloudPlaylistZoneRead(fromScratch: cursor == nil)
            try await readZonePages(zone, from: cursor, ticket: ticket) { page in
                var records: [String: CloudPlaylistFetched] = [:]
                for (id, record) in page.records {
                    records[id.recordName] = (try? record.get()).map(Self.fetched) ?? .failed
                }
                result.append(records: records, deletions: Set(page.deleted.map(\.recordName)),
                              token: page.token, moreComing: page.moreComing)
            }
            return result
        }
        do {
            return try await read(from: start)
        } catch let error as CKError where error.code == .changeTokenExpired && start != nil {
            return try await read(from: nil)
        }
    }

    /// Neither caller advances its persisted cursor while paging.
    private func readZonePages(
        _ zone: String, from start: Data?, ticket: Ticket, consume: (CloudPlaylistTransport.ZonePage) -> Void
    ) async throws {
        var cursor = start
        while true {
            let page = try await cloud(ticket.generation) { try await transport.zoneChanges(Self.zoneID(zone), cursor) }
            consume(page)
            if !page.moreComing { return }
            cursor = page.token
        }
    }

    private func reread(
        zone: String, folder: String, into file: inout CloudPlaylistFile, ticket: Ticket
    ) async throws -> [String] {
        func key(_ name: String) -> String { "\(folder)/\(zone)/\(name)" }
        let names = file.rereadIDs { rereadThisLaunch.contains(key($0)) }
        var rereadKeys: [String] = []
        for batch in Self.batches(names) {
            do {
                let results = try await cloud(ticket.generation) {
                    try await transport.records(batch.map { CKRecord.ID(recordName: $0, zoneID: Self.zoneID(zone)) })
                }
                for (id, result) in results {
                    file.applyReread((try? result.get()).map(Self.fetched), for: id.recordName)
                }
                rereadKeys += batch.map(key)
            } catch {
                try ensureCurrent(ticket.generation)
                continue
            }
        }
        return rereadKeys
    }

    // MARK: - Create

    /// Creates a playlist. Its IDs and step are saved before each request, so a lost
    /// response can be resolved with `resolveCreates()`. Refuses while an earlier
    /// create is unresolved. Returns the zone name.
    public func create(title: String) async throws -> String {
        let ticket = gate.ticket(forEdit: true)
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
        try await cloud(ticket.generation) { try await transport.saveZone(Self.zoneID(zone)) }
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
        var file = (try? files.loadFile(zone: zone, folder: folder))
            ?? CloudPlaylistFile(zoneName: zone, ownerName: CKCurrentUserDefaultName)
        file.applyReread(Self.fetched(record), for: CloudPlaylistRecord.rootName)
        try write(file, zone: zone, ticket)
        index.knownZones.insert(zone)
        index.creates[zone] = nil
        try write(index, ticket)
    }

    /// Resolves unfinished creates by reading only: a matching root is adopted, a
    /// deletion clears it. Outstanding creates can be addressed by their zone name.
    public func resolveCreates() async throws -> [String: CloudPlaylistCreateOutcome] {
        let ticket = gate.ticket()
        return try await inLane { try await self.performResolveCreates(ticket: ticket) }
    }

    private func performResolveCreates(ticket: Ticket) async throws -> [String: CloudPlaylistCreateOutcome] {
        let folder = try await confirmAccount(ticket)
        var index = loadIndex(folder: folder)
        var outcomes: [String: CloudPlaylistCreateOutcome] = [:]
        for zone in index.creates.keys.sorted() {
            let (outcome, root) = try await resolve(zone, index: index, ticket: ticket)
            outcomes[zone] = outcome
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
        return outcomes
    }

    /// Finishes a create whose zone is confirmed present and whose root, never sent,
    /// is confirmed absent, with the same IDs.
    public func finishCreate(zone: String) async throws {
        try Self.requirePlaylistZone(zone)
        let ticket = gate.ticket(forEdit: true)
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
        let ticket = gate.ticket()
        try await inLane { try await self.updateIndex(ticket) { $0.creates[zone] = nil } }
    }

    /// Finishes the database feed from the create's start without saving its cursor,
    /// then looks the zone and root up directly.
    private func resolve(
        _ zone: String, index: CloudPlaylistIndex, ticket: Ticket
    ) async throws -> (CloudPlaylistCreateOutcome, CKRecord?) {
        guard var create = index.creates[zone] else { return (.uncertain, nil) }
        if index.isDeleted(zone) { return (.deleted, nil) }
        if index.work[zone] == .deleted(.encryptedDataReset) { create.sawEncryptedDataReset = true }

        var feedComplete = false
        var cursor = create.startToken
        do {
            while !feedComplete {
                let page = try await cloud(ticket.generation) { try await transport.databaseChanges(cursor) }
                for deletion in page.deleted where deletion.zone == zone {
                    if deletion.reason != .encryptedDataReset { return (.deleted, nil) }
                    create.sawEncryptedDataReset = true
                }
                cursor = page.token
                feedComplete = !page.moreComing
            }
        } catch {
            try ensureCurrent(ticket.generation)
            // A failed or expired feed cannot authorize finishing.
        }

        let zoneID = Self.zoneID(zone)
        do {
            try await cloud(ticket.generation) { try await transport.zone(zoneID) }
            do {
                let record = try await cloud(ticket.generation) { try await transport.record(Self.rootID(zone)) }
                if case let .decoded(.root(value), _) = Self.fetched(record) {
                    return (create.resolve(wasDeleted: false, feedComplete: feedComplete, root: .found(value)), record)
                }
            } catch let error as CKError where error.code == .unknownItem {
                return (create.resolve(wasDeleted: false, feedComplete: feedComplete, root: .absent), nil)
            }
        } catch {
            try ensureCurrent(ticket.generation)
            // Missing and temporarily unreachable zones both leave the create unresolved.
        }
        return (.uncertain, nil)
    }

    // MARK: - Edits

    /// Renames from the saved server record; on a conflict, puts the title on the
    /// server's record and retries once.
    public func rename(zone: String, title: String) async throws {
        try Self.requirePlaylistZone(zone)
        let ticket = gate.ticket(forEdit: true)
        try await inLane {
            let folder = try await self.confirmAccount(ticket)
            try await self.performRename(zone: zone, title: title, folder: folder, ticket: ticket)
        }
    }

    private func performRename(zone: String, title: String, folder: String, ticket: Ticket) async throws {
        guard let file = try? files.loadFile(zone: zone, folder: folder), file.isEditable,
              let record = file.root?.systemFields.flatMap(Self.record(fromSystemFields:)),
              record.recordID == Self.rootID(zone), record.recordType == CloudPlaylistRecord.rootType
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
            try missing(zone, ticket: ticket)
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
        let ticket = gate.ticket(forEdit: true)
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
        guard let file = try? files.loadFile(zone: zone, folder: folder), file.isEditable else { throw CloudPlaylistStoreError.notEditable }
        try await requireLiveRoot(zone, ticket: ticket)
        let cursor = file.zoneToken
        let stamped = CloudPlaylistItem.stamped(items, from: Self.wholeMilliseconds(Date()))
        var result = CloudPlaylistAddResult()
        var confirmed: [CKRecord] = []
        var needsFetch = false
        var zoneMissing = false
        for batch in Self.batches(stamped) {
            if zoneMissing {
                result.failed += batch.count
                continue
            }
            var sent: [CKRecord.ID: CloudPlaylistItem] = [:]
            let records = batch.map { item in
                let id = CKRecord.ID(recordName: UUID().uuidString, zoneID: Self.zoneID(zone))
                let record = CKRecord(recordType: CloudPlaylistRecord.itemType, recordID: id)
                Self.setFields(CloudPlaylistRecord.fields(of: item), on: record)
                sent[id] = item
                return record
            }
            let responses: CloudPlaylistTransport.Records
            do {
                responses = try await cloud(ticket.generation) { try await transport.modify(records, [], false) }.saveResults
            } catch {
                try ensureCurrent(ticket.generation)
                zoneMissing = (error as? CKError).map(Self.isMissing) ?? false
                responses = [:]
            }
            var batchSaved: [CKRecord.ID: CKRecord] = [:]
            var unclear: [CKRecord.ID: CloudPlaylistItem] = [:]
            for (id, item) in sent {
                switch responses[id] {
                case let .success(record)?:
                    batchSaved[id] = record
                case let .failure(error as CKError)?
                    where error.code == .serverRecordChanged && error.serverRecord.map({ Self.matches($0, item) }) == true:
                    batchSaved[id] = error.serverRecord
                case let .failure(error as CKError)? where Self.isRejected(error):
                    result.failed += 1
                default:
                    if case let .failure(error as CKError)? = responses[id], Self.isMissing(error) { zoneMissing = true }
                    unclear[id] = item
                }
            }
            if !unclear.isEmpty {
                let checked = try await checkSends(unclear, zone: zone, cursor: cursor, ticket: ticket)
                batchSaved.merge(checked.saved) { saved, _ in saved }
                result.deletedElsewhere += checked.deleted
                result.unknown += unclear.count - checked.saved.count - checked.deleted
                needsFetch = true
            }
            confirmed += records.compactMap { batchSaved[$0.recordID] }
        }
        result.saved = confirmed.map(\.recordID.recordName)

        if !confirmed.isEmpty, !zoneMissing {
            do {
                // The root could have been deleted during the add. Never cache orphan items.
                try await readLiveRoot(zone, ticket: ticket)
                try updateFile(zone, ticket: ticket) { file in
                    for record in confirmed { file.applyReread(Self.fetched(record), for: record.recordID.recordName) }
                }
            } catch {
                try ensureCurrent(ticket.generation)
                needsFetch = true
            }
        }
        if needsFetch || zoneMissing {
            do {
                try updateIndex(ticket) { $0.queueFetch(zone) }
            } catch {
                try ensureCurrent(ticket.generation)
                EnsembleCloudLogger.error("Shared playlists: could not queue an add refetch: \(Self.describe(error))")
            }
        }
        try ensureCurrent(ticket.generation)
        return result
    }

    /// Positive evidence is useful even when the cursor expires on a later page.
    private func checkSends(
        _ sent: [CKRecord.ID: CloudPlaylistItem], zone: String, cursor: Data?, ticket: Ticket
    ) async throws -> (saved: [CKRecord.ID: CKRecord], deleted: Int) {
        var found: [CKRecord.ID: CKRecord] = [:]
        var deleted: Set<CKRecord.ID> = []
        do {
            try await readZonePages(zone, from: cursor, ticket: ticket) { page in
                for (id, outcome) in page.records {
                    guard let item = sent[id] else { continue }
                    found[id] = (try? outcome.get()).flatMap { Self.matches($0, item) ? $0 : nil }
                    deleted.remove(id)
                }
                for id in page.deleted where sent[id] != nil {
                    found[id] = nil
                    deleted.insert(id)
                }
            }
        } catch {
            try ensureCurrent(ticket.generation)
            // Anything without affirmative evidence remains unknown.
        }
        return (found, deleted.count)
    }

    private static func isRejected(_ error: CKError) -> Bool {
        switch error.code {
        case .invalidArguments, .permissionFailure, .quotaExceeded, .limitExceeded: return true
        default: return false
        }
    }

    /// Removes items by record name in non-atomic batches of 200; `unknownItem` counts
    /// as removed. Only UUID-named items of this playlist are sent. Returns the removed names.
    @discardableResult
    public func remove(_ recordNames: [String], from zone: String) async throws -> [String] {
        try Self.requirePlaylistZone(zone)
        let ticket = gate.ticket(forEdit: true)
        return try await inLane {
            let folder = try await self.confirmAccount(ticket)
            return try await self.performRemove(recordNames, zone: zone, folder: folder, ticket: ticket)
        }
    }

    private func performRemove(_ recordNames: [String], zone: String, folder: String, ticket: Ticket) async throws -> [String] {
        guard let file = try? files.loadFile(zone: zone, folder: folder), file.isEditable else { throw CloudPlaylistStoreError.notEditable }
        let names = file.removableItems(recordNames)
        guard !names.isEmpty else { return [] }
        try await requireLiveRoot(zone, ticket: ticket)
        var removed: [String] = []
        for batch in Self.batches(names) {
            let ids = batch.map { CKRecord.ID(recordName: $0, zoneID: Self.zoneID(zone)) }
            let response: CloudPlaylistTransport.Modification
            do {
                response = try await cloud(ticket.generation) {
                    try await transport.modify([], ids, false)
                }
            } catch let error as CKError where Self.isMissing(error) {
                try missing(zone, ticket: ticket)
            }
            for (id, outcome) in response.deleteResults {
                switch outcome {
                case .success: removed.append(id.recordName)
                case let .failure(error as CKError) where error.code == .unknownItem: removed.append(id.recordName)
                case let .failure(error as CKError) where Self.isMissing(error): try missing(zone, ticket: ticket)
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
        let ticket = gate.ticket(forEdit: true)
        try await inLane {
            let folder = try await self.confirmAccount(ticket)
            try await self.performDelete(zone: zone, folder: folder, ticket: ticket)
        }
    }

    private func performDelete(zone: String, folder: String, ticket: Ticket) async throws {
        var resetFlag = false
        do {
            try await cloud(ticket.generation) { try await transport.deleteZone(Self.zoneID(zone)) }
        } catch let error as CKError where error.code == .zoneNotFound {
            resetFlag = Self.isEncryptedDataReset(error)
        }
        var index = loadIndex(folder: folder)
        if resetFlag {
            var file = try? files.loadFile(zone: zone, folder: folder)
            index.zoneUnavailable(zone, encryptedDataReset: true, file: &file)
            if let file { try write(file, zone: zone, ticket) }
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
        let ticket = gate.ticket()
        try await inLane {
            try await self.updateFile(zone, ticket: ticket) { $0.saveCatalogMatch(catalogID, for: recordName) }
        }
    }

    // MARK: - Helpers

    /// Item edits need the live root; a deleted root or zone queues a refetch instead.
    private func requireLiveRoot(_ zone: String, ticket: Ticket) async throws {
        do {
            try await readLiveRoot(zone, ticket: ticket)
        } catch let error as CKError where Self.isMissing(error) || error.code == .unknownItem {
            try missing(zone, ticket: ticket)
        }
    }

    private func readLiveRoot(_ zone: String, ticket: Ticket) async throws {
        let record = try await cloud(ticket.generation) { try await transport.record(Self.rootID(zone)) }
        guard case .decoded(.root, _) = Self.fetched(record) else { throw CloudPlaylistStoreError.notEditable }
    }

    /// A missing zone or root fails the edit and queues a refetch, keeping any saved
    /// deletion; it is never recreated.
    private func missing(_ zone: String, ticket: Ticket) throws -> Never {
        try updateIndex(ticket) { $0.queueFetch(zone) }
        throw CloudPlaylistStoreError.playlistMissing
    }

    /// Loads the current file, changes it and saves it. A missing or unreadable file is left alone.
    private func updateFile(_ zone: String, ticket: Ticket, _ change: (inout CloudPlaylistFile) -> Void) throws {
        try ensureCurrent(ticket.generation)
        let folder = try folder(ticket)
        guard var file = try? files.loadFile(zone: zone, folder: folder) else { return }
        change(&file)
        try write(file, zone: zone, ticket)
    }

    private func updateIndex(_ ticket: Ticket, _ change: (inout CloudPlaylistIndex) -> Void) throws {
        var index = try loadIndex(folder: folder(ticket))
        change(&index)
        try write(index, ticket)
    }

    private func saveRecord(_ record: CKRecord, ticket: Ticket) async throws -> CKRecord {
        let response = try await cloud(ticket.generation) {
            try await transport.modify([record], [], true)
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

    private static func isEncryptedDataReset(_ error: CKError) -> Bool {
        (error.userInfo[CKErrorUserDidResetEncryptedDataKey] as? NSNumber)?.boolValue == true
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

    private static func describe(_ error: Error) -> String {
        guard let error = error as? CKError else { return String(describing: type(of: error)) }
        return "CKError \(error.code.rawValue)"
    }
}

/// The requests the store makes. Tokens are opaque to the store and to tests.
struct CloudPlaylistTransport: Sendable {
    typealias Records = [CKRecord.ID: Result<CKRecord, Error>]
    typealias DatabasePage = (
        changed: [String], deleted: [(zone: String, reason: CloudPlaylistIndex.ZoneDeletionReason)],
        token: Data, moreComing: Bool
    )
    typealias ZonePage = (records: Records, deleted: Set<CKRecord.ID>, token: Data, moreComing: Bool)
    typealias Modification = (saveResults: Records, deleteResults: [CKRecord.ID: Result<Void, Error>])

    var accountStatus: @Sendable () async throws -> CKAccountStatus
    var userName: @Sendable () async throws -> String
    var databaseChanges: @Sendable (Data?) async throws -> DatabasePage
    var zoneChanges: @Sendable (CKRecordZone.ID, Data?) async throws -> ZonePage
    var records: @Sendable ([CKRecord.ID]) async throws -> Records
    var record: @Sendable (CKRecord.ID) async throws -> CKRecord
    var zone: @Sendable (CKRecordZone.ID) async throws -> Void
    var saveZone: @Sendable (CKRecordZone.ID) async throws -> Void
    var deleteZone: @Sendable (CKRecordZone.ID) async throws -> Void
    var modify: @Sendable ([CKRecord], [CKRecord.ID], Bool) async throws -> Modification
}

extension CloudPlaylistTransport {
    init(container: CKContainer, database: CKDatabase) {
        accountStatus = { try await container.accountStatus() }
        userName = { try await container.userRecordID().recordName }
        databaseChanges = { cursor in
            let page = try await database.databaseChanges(since: Self.token(cursor))
            return (
                page.modifications.map(\.zoneID.zoneName),
                page.deletions.map { ($0.zoneID.zoneName, Self.reason($0.reason)) },
                try Self.encode(page.changeToken), page.moreComing
            )
        }
        zoneChanges = { zone, cursor in
            let page = try await database.recordZoneChanges(inZoneWith: zone, since: Self.token(cursor))
            let deleted = page.deletions.filter {
                $0.recordType == CloudPlaylistRecord.rootType || $0.recordType == CloudPlaylistRecord.itemType
            }
            return (page.modificationResultsByID.mapValues { $0.map(\.record) },
                    Set(deleted.map(\.recordID)), try Self.encode(page.changeToken), page.moreComing)
        }
        records = { try await database.records(for: $0) }
        record = { try await database.record(for: $0) }
        zone = { _ = try await database.recordZone(for: $0) }
        saveZone = { _ = try await database.save(CKRecordZone(zoneID: $0)) }
        deleteZone = { _ = try await database.deleteRecordZone(withID: $0) }
        modify = { saved, deleted, atomic in
            try await database.modifyRecords(saving: saved, deleting: deleted, atomically: atomic)
        }
    }

    private static func token(_ data: Data?) throws -> CKServerChangeToken? {
        guard let data else { return nil }
        guard let token = try? NSKeyedUnarchiver.unarchivedObject(ofClass: CKServerChangeToken.self, from: data)
        else { throw CKError(.changeTokenExpired) }
        return token
    }

    private static func encode(_ token: CKServerChangeToken) throws -> Data {
        try NSKeyedArchiver.archivedData(withRootObject: token, requiringSecureCoding: true)
    }

    private static func reason(_ reason: CKDatabase.DatabaseChange.Deletion.Reason) -> CloudPlaylistIndex.ZoneDeletionReason {
        switch reason {
        case .deleted: .deleted
        case .purged: .purged
        case .encryptedDataReset: .encryptedDataReset
        @unknown default: .encryptedDataReset
        }
    }
}
