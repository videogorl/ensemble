import CloudKit
import Foundation

public struct CloudPlaylistSummary: Codable, Equatable, Sendable {
    public let id: CloudPlaylistID
    public let title: String?
    public let itemCount: Int
    public let isNewerSchema: Bool
    let share: CloudPlaylistShareInfo?

    /// The owner for a private playlist. For a joined one, as the share reports it for this
    /// user, and view-only until a read has found the share.
    public var access: CloudPlaylistAccess { id.isOwned ? .owner : share?.access ?? .view }
    /// Other accepted participants.
    public var sharedWith: Int { share?.sharedWith ?? 0 }
    public var ownerName: String? { share?.ownerName }

    init(id: CloudPlaylistID, title: String?, itemCount: Int, isNewerSchema: Bool, share: CloudPlaylistShareInfo?) {
        self.id = id
        self.title = title
        self.itemCount = itemCount
        self.isNewerSchema = isNewerSchema
        self.share = share
    }

    // Stage 1 wrote `zoneName` and no owner or share; those files still decode.
    private enum CodingKeys: String, CodingKey { case zoneName, owner, title, itemCount, isNewerSchema, share }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let zoneName = try values.decode(String.self, forKey: .zoneName)
        guard let uuid = CloudPlaylistRecord.playlistID(ofZone: zoneName) else {
            throw DecodingError.dataCorruptedError(forKey: .zoneName, in: values, debugDescription: "Not a playlist zone")
        }
        id = CloudPlaylistID(uuid: uuid, owner: try values.decodeIfPresent(String.self, forKey: .owner))
        title = try values.decodeIfPresent(String.self, forKey: .title)
        itemCount = try values.decode(Int.self, forKey: .itemCount)
        isNewerSchema = try values.decode(Bool.self, forKey: .isNewerSchema)
        share = try values.decodeIfPresent(CloudPlaylistShareInfo.self, forKey: .share)
    }

    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(id.zoneName, forKey: .zoneName)
        try values.encodeIfPresent(id.owner, forKey: .owner)
        try values.encodeIfPresent(title, forKey: .title)
        try values.encode(itemCount, forKey: .itemCount)
        try values.encode(isNewerSchema, forKey: .isNewerSchema)
        try values.encodeIfPresent(share, forKey: .share)
    }
}

public struct CloudPlaylistSnapshot: Equatable, Sendable {
    public struct Item: Equatable, Sendable {
        public let recordName: String
        public let value: CloudPlaylistItem
    }

    public let summary: CloudPlaylistSummary
    public let items: [Item]
}

public struct CloudPlaylistRead<Value: Sendable>: Sendable {
    public let generation: Int
    public let isSignedOut: Bool
    public let value: Value
}

public enum CloudPlaylistAccountEvent: Equatable, Sendable {
    case hidden(generation: Int)
    case settled(generation: Int)
}

public struct CloudPlaylistFetchSummary: Equatable, Sendable {
    public var databasePages = 0
    public var zonesListed = 0
    public var zonesRead = 0
    public var recordsRead = 0
    public var deletionsRead = 0
    public var stuckZones = 0
}

public enum CloudPlaylistCreateResult: Equatable, Sendable {
    case saved(CloudPlaylistID)
    case rejected
    case unknown
}

public struct CloudPlaylistAddResult: Equatable, Sendable {
    public var saved: [String] = []
    public var deletedElsewhere = 0
    public var failed = 0
    public var unknown = 0
}

public struct CloudPlaylistRemoveResult: Equatable, Sendable {
    public var removed: [String] = []
    public var failed = 0
    public var unknown = 0
}

public enum CloudPlaylistStoreError: Error, Equatable {
    case syncUnavailable, accountNotSettled, accountChanged, notAPlaylistZone, notEditable, viewOnly, playlistMissing, unexpectedResponse
}

/// Requests and cache writes share a lane. Cached reads run directly on the actor.
/// One store reads the private database (playlists this account owns) and the shared
/// database (playlists others shared with it) behind one account gate and one lane.
public actor CloudPlaylistStore {
    private typealias Ticket = CloudPlaylistAccountGate.Ticket
    private let gate: CloudPlaylistAccountGate
    private let files: CloudPlaylistFiles
    private let privateTransport: CloudPlaylistTransport
    private let sharedTransport: CloudPlaylistTransport
    private let isSyncAllowed: @Sendable () async -> Bool
    /// Single consumer. Each transition carries the generation to publish on the UI actor.
    public nonisolated let accountEvents: AsyncStream<CloudPlaylistAccountEvent>
    private var lane: Task<Void, Never>?
    private var fetchInFlight: (generation: Int, task: Task<CloudPlaylistFetchSummary, Error>)?
    /// A failed index write can only be retried in memory until the filesystem recovers.
    private var repairs: [String: [CloudPlaylistID: CloudPlaylistIndex.Work]] = [:]

    public init(container: CKContainer, directory: URL? = nil, isSyncAllowed: @escaping @Sendable () async -> Bool = { true }) {
        self.init(container: container, directory: directory ?? CloudPlaylistFiles.defaultRoot, isSyncAllowed: isSyncAllowed, session: ())
    }

    #if DEBUG
    /// A disposable cache for route tests.
    public init(container: CKContainer, debugSession: UUID, isSyncAllowed: @escaping @Sendable () async -> Bool) {
        self.init(container: container, directory: CloudPlaylistFiles.defaultRoot.appendingPathComponent("Debug-" + debugSession.uuidString),
                  isSyncAllowed: isSyncAllowed, session: ())
    }
    #endif

    private init(container: CKContainer, directory: URL, isSyncAllowed: @escaping @Sendable () async -> Bool, session: Void) {
        self.init(
            transport: CloudPlaylistTransport(container: container, database: container.privateCloudDatabase),
            sharedTransport: CloudPlaylistTransport(container: container, database: container.sharedCloudDatabase),
            directory: directory, isSyncAllowed: isSyncAllowed
        )
    }

    init(
        transport: CloudPlaylistTransport, sharedTransport: CloudPlaylistTransport, directory: URL,
        isSyncAllowed: @escaping @Sendable () async -> Bool = { true }
    ) {
        privateTransport = transport
        self.sharedTransport = sharedTransport
        self.isSyncAllowed = isSyncAllowed
        files = CloudPlaylistFiles(root: directory)
        let (stream, continuation) = AsyncStream.makeStream(of: CloudPlaylistAccountEvent.self)
        accountEvents = stream
        gate = CloudPlaylistAccountGate(files: files, events: continuation)
    }

    private func transport(_ database: CloudPlaylistDatabase) -> CloudPlaylistTransport {
        database == .private ? privateTransport : sharedTransport
    }

    public nonisolated var accountGeneration: Int { gate.ticket().generation }

    public nonisolated func isCurrent(generation: Int) -> Bool { gate.isCurrent(generation) }

    private func enqueue<T: Sendable>(
        _ work: @escaping @Sendable (isolated CloudPlaylistStore) async throws -> T
    ) -> Task<T, Error> {
        let previous = lane
        let task = Task {
            await previous?.value
            return try await work(self)
        }
        lane = Task { _ = try? await task.value }
        return task
    }

    private func requireCurrent(_ generation: Int) throws {
        guard isCurrent(generation: generation) else { throw CloudPlaylistStoreError.accountChanged }
    }

    private func requireSync() async throws {
        guard await isSyncAllowed() else { throw CloudPlaylistStoreError.syncUnavailable }
    }

    private func cloud<T>(_ generation: Int, _ request: () async throws -> T) async throws -> T {
        try requireCurrent(generation)
        do {
            let result = try await request()
            try requireCurrent(generation)
            return result
        } catch {
            try requireCurrent(generation)
            throw error
        }
    }

    // MARK: - Account and cached reads

    public nonisolated func accountDidChange() {
        let generation = gate.hide()
        do { try gate.savePending(generation) }
        catch CloudPlaylistStoreError.accountChanged { return }
        catch { EnsembleCloudLogger.error("Shared playlists: could not persist pending account check") }
    }

    @discardableResult
    public func checkAccount(generation: Int? = nil) async throws -> Bool {
        try await enqueue { store in
            try await store.requireSync()
            return try await store.probeAccount(generation ?? store.accountGeneration)
        }.value
    }

    private func probeAccount(_ generation: Int) async throws -> Bool {
        try? gate.savePending(generation)
        switch try await cloud(generation, privateTransport.accountStatus) {
        case .available:
            try await requireSync()
            let user = try await cloud(generation, privateTransport.userName)
            return try gate.settle(user: user, signedOut: false, generation: generation)
        case .noAccount:
            return try gate.settle(user: nil, signedOut: true, generation: generation)
        case .temporarilyUnavailable:
            throw CKError(.accountTemporarilyUnavailable)
        case .restricted:
            throw CKError(.permissionFailure)
        default:
            throw CloudPlaylistStoreError.accountNotSettled
        }
    }

    private func confirmAccount(_ ticket: Ticket) async throws -> String {
        try requireCurrent(ticket.generation)
        guard let folder = ticket.folder, !ticket.isSignedOut else { throw CloudPlaylistStoreError.accountNotSettled }
        let user = try await cloud(ticket.generation, privateTransport.userName)
        guard user == folder else {
            accountDidChange()
            throw CloudPlaylistStoreError.accountChanged
        }
        return folder
    }

    /// Owned and joined playlists together.
    public func summaries() async -> CloudPlaylistRead<[CloudPlaylistSummary]> {
        let ticket = gate.ticket()
        let rows = ticket.folder.map { folder in
            CloudPlaylistDatabase.allCases.flatMap { loadIndex(folder, $0).zones.values.map(\.summary) }
                .sorted { ($0.id.zoneName, $0.id.owner ?? "") < ($1.id.zoneName, $1.id.owner ?? "") }
        } ?? []
        return read(rows, fallback: [], ticket: ticket)
    }

    public func playlist(id: CloudPlaylistID) async -> CloudPlaylistRead<CloudPlaylistSnapshot?> {
        let ticket = gate.ticket()
        guard let folder = ticket.folder, loadIndex(folder, id.database).zones[id.key] != nil
        else { return read(nil, fallback: nil, ticket: ticket) }
        guard let file = files.loadFile(id, folder: folder), let summary = file.summary else {
            _ = enqueue { store in
                guard store.isCurrent(generation: ticket.generation), store.loadIndex(folder, id.database).zones[id.key] != nil,
                      store.files.loadFile(id, folder: folder)?.summary == nil else { return }
                store.queueRepair(id, folder: folder, ticket: ticket)
            }
            return read(nil, fallback: nil, ticket: ticket)
        }
        let items = file.items.sorted {
            $0.value.addedAt == $1.value.addedAt ? $0.key < $1.key : $0.value.addedAt < $1.value.addedAt
        }.map { CloudPlaylistSnapshot.Item(recordName: $0.key, value: $0.value) }
        return read(CloudPlaylistSnapshot(summary: summary, items: items), fallback: nil, ticket: ticket)
    }

    private func read<T: Sendable>(_ value: T, fallback: T, ticket: Ticket) -> CloudPlaylistRead<T> {
        CloudPlaylistRead(generation: ticket.generation, isSignedOut: ticket.isSignedOut,
                          value: isCurrent(generation: ticket.generation) ? value : fallback)
    }

    // MARK: - Fetch

    /// One pass reads the private database, then the shared one.
    @discardableResult
    public func fetch() async throws -> CloudPlaylistFetchSummary {
        let ticket = gate.ticket()
        if let fetchInFlight, fetchInFlight.generation == ticket.generation { return try await fetchInFlight.task.value }
        let task = enqueue { try await $0.performFetch(ticket) }
        fetchInFlight = (ticket.generation, task)
        defer {
            if fetchInFlight?.generation == ticket.generation { fetchInFlight = nil }
        }
        return try await task.value
    }

    private func performFetch(_ ticket: Ticket) async throws -> CloudPlaylistFetchSummary {
        try await requireSync()
        let folder = try await confirmAccount(ticket)
        try await requireSync()
        var summary = CloudPlaylistFetchSummary()
        for database in CloudPlaylistDatabase.allCases {
            try await fetchDatabase(database, folder: folder, ticket: ticket, summary: &summary)
        }
        try requireCurrent(ticket.generation)
        return summary
    }

    /// Deletion evidence is per database: a listing or deletion here never touches the other's cache.
    private func fetchDatabase(
        _ database: CloudPlaylistDatabase, folder: String, ticket: Ticket, summary: inout CloudPlaylistFetchSummary
    ) async throws {
        var index = loadIndex(folder, database)
        do { try await readDatabase(&index, database: database, folder: folder, ticket: ticket, summary: &summary) }
        catch { throw Self.serviceError(error) ?? error }
        for (key, work) in index.work.sorted(by: { $0.key < $1.key }) {
            guard let id = CloudPlaylistID(key: key) else { continue }
            do {
                switch work {
                case .delete:
                    try removeFile(id, folder: folder, ticket: ticket)
                    index.zones[key] = nil
                case .fetch:
                    index.zones[key] = try await readZone(id, token: index.zones[key]?.token, folder: folder,
                                                          ticket: ticket, summary: &summary)
                }
                index.work[key] = nil
            } catch {
                try requireCurrent(ticket.generation)
                if let service = Self.serviceError(error, includeZoneBusy: false) { throw service }
                if work == .fetch, Self.isMissingZone(error) {
                    _ = try await confirmAccount(ticket)
                    index.databaseToken = nil
                }
                index.invalidate(id)
                summary.stuckZones += 1
                EnsembleCloudLogger.error("Shared playlists: zone work failed; will retry: \(Self.describe(error))")
            }
            try writeIndex(index, folder: folder, database: database, ticket: ticket)
        }
        if database == .shared, index.subscriptionSaved != true {
            do {
                try await cloud(ticket.generation) { try await sharedTransport.saveSubscription() }
                index.subscriptionSaved = true
                try writeIndex(index, folder: folder, database: database, ticket: ticket)
            } catch {
                try requireCurrent(ticket.generation)
                EnsembleCloudLogger.error("Shared playlists: push subscription not saved; will retry: \(Self.describe(error))")
            }
        }
    }

    private func readDatabase(
        _ index: inout CloudPlaylistIndex, database: CloudPlaylistDatabase, folder: String, ticket: Ticket,
        summary: inout CloudPlaylistFetchSummary
    ) async throws {
        let transport = transport(database)
        func collect(from start: Data?) async throws -> (work: [String: CloudPlaylistIndex.Work], token: Data) {
            var cursor = start
            var work: [String: CloudPlaylistIndex.Work] = [:]
            while true {
                let page = try await cloud(ticket.generation) { try await transport.databaseChanges(cursor) }
                summary.databasePages += 1
                for zone in page.changed { if let id = CloudPlaylistID(zoneID: zone, database: database) { work[id.key] = .fetch } }
                for zone in page.deleted { if let id = CloudPlaylistID(zoneID: zone, database: database) { work[id.key] = .delete } }
                if !page.moreComing { return (work, page.token) }
                cursor = page.token
            }
        }

        var start = index.databaseToken
        var listing: (work: [String: CloudPlaylistIndex.Work], token: Data)
        do {
            listing = try await collect(from: start)
        } catch let error as CKError where start != nil && Self.serviceError(error) == nil {
            start = nil
            listing = try await collect(from: nil)
        }
        if start == nil {
            let local = files.idsWithFiles(folder: folder, database: database).union(index.ids)
            for id in local where listing.work[id.key] == nil { listing.work[id.key] = .delete }
        }
        // Both a complete inventory and explicit deletions can unlink cached files.
        if start == nil || listing.work.values.contains(.delete) { _ = try await confirmAccount(ticket) }
        summary.zonesListed += listing.work.count
        index.work.merge(listing.work) { _, latest in latest }
        index.databaseToken = listing.token
        try writeIndex(index, folder: folder, database: database, ticket: ticket)
    }

    private func readZone(
        _ id: CloudPlaylistID, token: Data?, folder: String, ticket: Ticket, summary: inout CloudPlaylistFetchSummary
    ) async throws -> CloudPlaylistIndex.Zone? {
        func collect(into file: inout CloudPlaylistFile, from start: Data?) async throws -> Data {
            try await zonePages(id, from: start, ticket: ticket) { page in
                let records = page.records.filter { Self.isPlaylistRecordName($0.key.recordName) }
                // A failed record invalidates the whole zone read, even if it was on the final page.
                let errors = records.values.compactMap { result -> Error? in
                    if case let .failure(error) = result { return error }
                    return nil
                }
                if let error = errors.lazy.compactMap({ Self.serviceError($0, includeZoneBusy: false) }).first { throw error }
                if let error = errors.first { throw error }
                for (recordID, result) in records { Self.apply(try result.get(), name: recordID.recordName, to: &file) }
                for recordID in page.deleted {
                    if recordID.recordName == CKRecordNameZoneWideShare { file.share = nil }
                    file.apply(nil, name: recordID.recordName)
                }
                // A token read returns the share only when it changed, so keep the cached one otherwise.
                if let share = page.share { file.share = share }
                summary.recordsRead += records.count
                summary.deletionsRead += page.deleted.lazy.filter { Self.isPlaylistRecordName($0.recordName) }.count
            }
        }

        let empty = CloudPlaylistFile(id)
        var file = token.flatMap { _ in files.loadFile(id, folder: folder) } ?? empty
        var start = file.root == nil ? nil : token
        let end: Data
        do {
            end = try await collect(into: &file, from: start)
        } catch let error as CKError where error.code == .changeTokenExpired && start != nil {
            start = nil
            file = empty
            end = try await collect(into: &file, from: nil)
        }
        if start == nil || file.root == nil { _ = try await confirmAccount(ticket) }
        try requireCurrent(ticket.generation)
        let cached = file.summary
        if cached != nil { try files.saveFile(file, folder: folder) }
        else { try removeFile(id, folder: folder, ticket: ticket) }
        summary.zonesRead += 1
        return cached.map { .init(summary: $0, token: end) }
    }

    private func zonePages(
        _ id: CloudPlaylistID, from start: Data?, ticket: Ticket, apply: (CloudPlaylistTransport.ZonePage) throws -> Void
    ) async throws -> Data {
        let transport = transport(id.database)
        var cursor = start
        while true {
            let page = try await cloud(ticket.generation) { try await transport.zoneChanges(id.zoneID, cursor) }
            try apply(page)
            if !page.moreComing { return page.token }
            cursor = page.token
        }
    }

    // MARK: - Edits

    /// `writing` refuses a view-only playlist from the cache, before any request.
    private func edit<T: Sendable>(
        _ id: CloudPlaylistID? = nil, writing: Bool = false, generation: Int,
        _ perform: @escaping @Sendable (isolated CloudPlaylistStore, Ticket, String) async throws -> T
    ) async throws -> T {
        let ticket = gate.ticket()
        guard ticket.generation == generation else { throw CloudPlaylistStoreError.accountChanged }
        return try await enqueue { store in
            try await store.requireSync()
            if writing, let id { try store.requireWritable(id, ticket) }
            let folder = try await store.confirmAccount(ticket)
            try await store.requireSync()
            try store.requireCurrent(generation)
            let result = try await perform(store, ticket, folder)
            try store.requireCurrent(generation)
            return result
        }.value
    }

    private func requireWritable(_ id: CloudPlaylistID, _ ticket: Ticket) throws {
        guard let folder = ticket.folder,
              loadIndex(folder, id.database).zones[id.key]?.summary.access == .view else { return }
        throw CloudPlaylistStoreError.viewOnly
    }

    public func create(title: String, generation: Int) async throws -> CloudPlaylistCreateResult {
        try await edit(generation: generation) { store, ticket, folder in
            let id = CloudPlaylistID(uuid: UUID())
            do {
                try await store.cloud(generation) { try await store.privateTransport.saveZone(id.zoneID) }
            } catch {
                try store.requireCurrent(generation)
                if Self.isRejected(error) { return .rejected }
                return .unknown
            }
            let record = CKRecord(recordType: CloudPlaylistRecord.rootType, recordID: id.rootID)
            Self.setFields(CloudPlaylistRecord.fields(of: CloudPlaylistRoot(title: title, createdAt: Date())), on: record)
            let saved: CKRecord
            do {
                saved = try await store.saveRecord(record, in: id, ticket: ticket)
            } catch {
                try store.requireCurrent(generation)
                if Self.isRejected(error) {
                    do {
                        _ = try await store.confirmAccount(ticket)
                        try await store.cloud(generation) { try await store.privateTransport.deleteZone(id.zoneID) }
                    } catch { try store.requireCurrent(generation) }
                    return .rejected
                }
                return .unknown
            }
            var file = CloudPlaylistFile(id)
            Self.apply(saved, name: CloudPlaylistRecord.rootName, to: &file)
            store.cacheEdit(file, folder: folder, ticket: ticket)
            return .saved(id)
        }
    }

    public func rename(id: CloudPlaylistID, title: String, generation: Int) async throws {
        try await edit(id, writing: true, generation: generation) { store, ticket, folder in
            var file = try store.editableFile(id, folder: folder, ticket: ticket)
            guard var value = file.root?.value,
                  let record = file.root?.systemFields.flatMap(Self.record(fromSystemFields:)),
                  record.recordID == id.rootID, record.recordType == CloudPlaylistRecord.rootType
            else { throw CloudPlaylistStoreError.notEditable }
            let saved: CKRecord
            do {
                record[CloudPlaylistRecord.Field.title] = title
                do { saved = try await store.saveRecord(record, in: id, ticket: ticket) }
                catch let error as CKError where error.code == .serverRecordChanged {
                    guard let server = error.serverRecord, server.recordID == record.recordID,
                          case let .root(serverRoot) = Self.decode(server) else { throw CloudPlaylistStoreError.notEditable }
                    value = serverRoot
                    server[CloudPlaylistRecord.Field.title] = title
                    saved = try await store.saveRecord(server, in: id, ticket: ticket)
                }
            } catch {
                // Both change-tag conflicts are definite rejections. Keep the cached title.
                if (error as? CKError)?.code == .serverRecordChanged { throw error }
                try await store.repairMissing(error, id, folder: folder, ticket: ticket)
                throw error
            }
            value.title = title
            file.root = .init(value: value, systemFields: Self.systemFields(of: saved))
            store.cacheEdit(file, folder: folder, ticket: ticket)
        }
    }

    public func add(_ items: [CloudPlaylistItem], to id: CloudPlaylistID, generation: Int) async throws -> CloudPlaylistAddResult {
        try await edit(id, writing: true, generation: generation) { store, ticket, folder in
            try await store.performAdd(items, id: id, folder: folder, ticket: ticket)
        }
    }

    private func performAdd(_ items: [CloudPlaylistItem], id: CloudPlaylistID, folder: String, ticket: Ticket) async throws -> CloudPlaylistAddResult {
        let transport = transport(id.database)
        var file = try editableFile(id, folder: folder, ticket: ticket)
        if items.isEmpty { return CloudPlaylistAddResult() }
        do { try await requireLiveRoot(id, ticket: ticket) }
        catch {
            if Self.serviceError(error) == nil { try await repairMissing(error, id, folder: folder, ticket: ticket) }
            throw error
        }
        let cursor = loadIndex(folder, id.database).zones[id.key]?.token
        var result = CloudPlaylistAddResult()
        var confirmed: [CKRecord] = []
        var needsFetch = false
        var stop = false
        for batch in Self.batches(CloudPlaylistItem.stamped(items, from: Date())) {
            if stop {
                result.failed += batch.count
                continue
            }
            let records = batch.map { item in
                let record = CKRecord(recordType: CloudPlaylistRecord.itemType,
                                      recordID: CKRecord.ID(recordName: UUID().uuidString, zoneID: id.zoneID))
                Self.setFields(CloudPlaylistRecord.fields(of: item), on: record)
                return record
            }
            let responses: CloudPlaylistTransport.Records
            do {
                responses = try await cloud(ticket.generation) { try await transport.modify(records, [], false) }.saveResults
            } catch {
                try requireCurrent(ticket.generation)
                if Self.isRejected(error) {
                    result.failed += records.count
                    stop = true
                    needsFetch = needsFetch || Self.isDenied(error)
                    continue
                }
                stop = Self.isMissingZone(error) || Self.serviceError(error) != nil
                responses = [:]
            }
            var unclear: [CKRecord.ID: CloudPlaylistItem] = [:]
            var saved: [CKRecord.ID: CKRecord] = [:]
            for (record, item) in zip(records, batch) {
                let recordID = record.recordID
                switch responses[recordID] {
                case let .success(server)?: saved[recordID] = server
                case let .failure(error as CKError)? where error.code == .serverRecordChanged:
                    if let server = error.serverRecord, Self.matches(server, item) { saved[recordID] = server }
                    else { unclear[recordID] = item }
                case let .failure(error)? where Self.isRejected(error):
                    result.failed += 1
                    if Self.isDenied(error) { needsFetch = true; stop = true }
                case let .failure(error)?:
                    stop = stop || Self.isMissingZone(error) || Self.serviceError(error) != nil
                    unclear[recordID] = item
                case nil: unclear[recordID] = item
                }
            }
            if !unclear.isEmpty {
                let checked = try await checkSends(unclear, id: id, cursor: cursor, ticket: ticket)
                saved.merge(checked.saved) { first, _ in first }
                result.deletedElsewhere += checked.deleted
                result.unknown += unclear.count - checked.saved.count - checked.deleted
                needsFetch = true
            }
            confirmed += records.compactMap { saved[$0.recordID] }
        }
        result.saved = confirmed.map(\.recordID.recordName)
        if !confirmed.isEmpty {
            do {
                // A device can delete the root between preflight and the add. Keep orphans out of the cache.
                try await requireLiveRoot(id, ticket: ticket)
                for record in confirmed { Self.apply(record, name: record.recordID.recordName, to: &file) }
                cacheEdit(file, folder: folder, ticket: ticket)
            } catch {
                try requireCurrent(ticket.generation)
                needsFetch = true
            }
        }
        if needsFetch { queueRepair(id, folder: folder, ticket: ticket) }
        return result
    }

    private func checkSends(
        _ sent: [CKRecord.ID: CloudPlaylistItem], id: CloudPlaylistID, cursor: Data?, ticket: Ticket
    ) async throws -> (saved: [CKRecord.ID: CKRecord], deleted: Int) {
        var saved: [CKRecord.ID: CKRecord] = [:]
        var deleted: Set<CKRecord.ID> = []
        do {
            _ = try await zonePages(id, from: cursor, ticket: ticket) { page in
                for (recordID, response) in page.records {
                    guard let item = sent[recordID] else { continue }
                    saved[recordID] = (try? response.get()).flatMap { Self.matches($0, item) ? $0 : nil }
                    deleted.remove(recordID)
                }
                for recordID in page.deleted where sent[recordID] != nil {
                    saved[recordID] = nil
                    deleted.insert(recordID)
                }
            }
        } catch { try requireCurrent(ticket.generation) }
        return (saved, deleted.count)
    }

    public func remove(_ recordNames: [String], from id: CloudPlaylistID, generation: Int) async throws -> CloudPlaylistRemoveResult {
        try await edit(id, writing: true, generation: generation) { store, ticket, folder in
            try await store.performRemove(recordNames, id: id, folder: folder, ticket: ticket)
        }
    }

    private func performRemove(
        _ recordNames: [String], id: CloudPlaylistID, folder: String, ticket: Ticket
    ) async throws -> CloudPlaylistRemoveResult {
        let transport = transport(id.database)
        var file = try editableFile(id, folder: folder, ticket: ticket)
        let names = Set(recordNames).filter { CloudPlaylistRecord.isItemName($0) && file.items[$0] != nil }.sorted()
        var result = CloudPlaylistRemoveResult()
        if names.isEmpty { return result }
        do { try await requireLiveRoot(id, ticket: ticket) }
        catch {
            try requireCurrent(ticket.generation)
            if let error = error as? CloudPlaylistStoreError { throw error }
            result.failed = names.count
            if Self.serviceError(error) == nil { queueRepair(id, folder: folder, ticket: ticket) }
            return result
        }
        var stop = false
        for batch in Self.batches(names) {
            if stop {
                result.failed += batch.count
                continue
            }
            let ids = batch.map { CKRecord.ID(recordName: $0, zoneID: id.zoneID) }
            let responses: CloudPlaylistTransport.Modification
            do {
                responses = try await cloud(ticket.generation) { try await transport.modify([], ids, false) }
            } catch {
                try requireCurrent(ticket.generation)
                if Self.isRejected(error) { result.failed += batch.count }
                else { result.unknown += batch.count }
                stop = true
                continue
            }
            var absent: [String] = []
            for recordID in ids {
                switch responses.deleteResults[recordID] {
                case .success?: result.removed.append(recordID.recordName)
                case let .failure(error as CKError)? where error.code == .unknownItem: absent.append(recordID.recordName)
                case let .failure(error)? where Self.isRejected(error):
                    result.failed += 1
                    stop = stop || Self.isDenied(error)
                default:
                    result.unknown += 1
                    stop = true
                }
            }
            if !absent.isEmpty {
                do {
                    _ = try await confirmAccount(ticket)
                    result.removed += absent
                } catch {
                    try requireCurrent(ticket.generation)
                    result.unknown += absent.count
                    stop = true
                }
            }
        }
        if !result.removed.isEmpty {
            for name in result.removed { file.items[name] = nil }
            cacheEdit(file, folder: folder, ticket: ticket)
        }
        if stop { queueRepair(id, folder: folder, ticket: ticket) }
        return result
    }

    /// Owner only: deletes the zone for everyone it is shared with.
    public func delete(id: CloudPlaylistID, generation: Int) async throws {
        guard id.isOwned else { throw CloudPlaylistStoreError.notEditable }
        try await edit(generation: generation) { store, ticket, folder in
            do { try await store.cloud(generation) { try await store.privateTransport.deleteZone(id.zoneID) } }
            catch where Self.isMissingZone(error) {
                _ = try await store.confirmAccount(ticket)
            } catch {
                try store.requireCurrent(generation)
                store.queueRepair(id, folder: folder, ticket: ticket)
                throw error
            }
            store.dropCache(id, folder: folder, ticket: ticket)
        }
    }

    // MARK: - Sharing

    /// Owner only: the zone's share, created invited-only if there is none and renamed to
    /// the playlist's current title if it differs. A save that cannot be confirmed throws
    /// and queues a refresh.
    public func prepareShare(_ id: CloudPlaylistID, generation: Int) async throws -> CKShare {
        guard id.isOwned else { throw CloudPlaylistStoreError.notEditable }
        return try await edit(generation: generation) { store, ticket, folder in
            guard let title = try store.editableFile(id, folder: folder, ticket: ticket).root?.value?.title
            else { throw CloudPlaylistStoreError.notEditable }
            do {
                let share: CKShare
                do {
                    let record = try await store.cloud(generation) { try await store.privateTransport.record(id.shareID) }
                    guard let existing = record as? CKShare else { throw CloudPlaylistStoreError.unexpectedResponse }
                    if existing[CKShare.SystemFieldKey.title] as? String == title { return existing }
                    share = existing
                } catch let error as CKError where error.code == .unknownItem {
                    share = CKShare(recordZoneID: id.zoneID)
                    share.publicPermission = .none
                }
                share[CKShare.SystemFieldKey.title] = title
                guard let saved = try await store.saveRecord(share, in: id, ticket: ticket) as? CKShare
                else { throw CloudPlaylistStoreError.unexpectedResponse }
                return saved
            } catch {
                try await store.repairMissing(error, id, folder: folder, ticket: ticket)
                throw error
            }
        }
    }

    /// Joins the playlist a share link names, then reads the shared database so it is cached.
    public func accept(_ metadata: CKShare.Metadata, generation: Int) async throws -> CloudPlaylistID {
        let transport = privateTransport
        return try await accept(zoneID: metadata.share.recordID.zoneID, role: metadata.participantRole, generation: generation) {
            try await transport.acceptShare(metadata)
        }
    }

    /// `CKShare.Metadata` can't be built offline, so tests drive this with the zone and role.
    /// The owner opening their own link accepts nothing. A zone that is not a playlist zone
    /// is refused before any request.
    func accept(
        zoneID: CKRecordZone.ID, role: CKShare.Participant.Role, generation: Int,
        accepting: @escaping @Sendable () async throws -> Void
    ) async throws -> CloudPlaylistID {
        guard let id = CloudPlaylistID(zoneID: zoneID, database: role == .owner ? .private : .shared)
        else { throw CloudPlaylistStoreError.notAPlaylistZone }
        return try await edit(generation: generation) { store, ticket, folder in
            guard !id.isOwned else { return id }
            try await store.cloud(generation) { try await accepting() }
            var summary = CloudPlaylistFetchSummary()
            try await store.fetchDatabase(.shared, folder: folder, ticket: ticket, summary: &summary)
            guard store.loadIndex(folder, .shared).zones[id.key] != nil else { throw CloudPlaylistStoreError.playlistMissing }
            return id
        }
    }

    /// Participant only: deletes the zone's share record in the shared database, then the cache.
    /// An unclear outcome throws and queues a refresh.
    public func leave(_ id: CloudPlaylistID, generation: Int) async throws {
        guard !id.isOwned else { throw CloudPlaylistStoreError.notEditable }
        try await edit(generation: generation) { store, ticket, folder in
            do {
                let responses = try await store.cloud(generation) { try await store.sharedTransport.modify([], [id.shareID], false) }
                switch responses.deleteResults[id.shareID] {
                case .success?: break
                // Already gone: the same end state as leaving.
                case let .failure(error as CKError)? where error.code == .unknownItem: break
                case let .failure(error)?: throw error
                case nil: throw CloudPlaylistStoreError.unexpectedResponse
                }
                _ = try await store.confirmAccount(ticket)
            } catch where Self.isMissingZone(error) {
                _ = try await store.confirmAccount(ticket)
            } catch {
                try store.requireCurrent(generation)
                store.queueRepair(id, folder: folder, ticket: ticket)
                throw error
            }
            store.dropCache(id, folder: folder, ticket: ticket)
        }
    }

    // MARK: - Cache and requests

    private func loadIndex(_ folder: String, _ database: CloudPlaylistDatabase) -> CloudPlaylistIndex {
        var index = files.loadIndex(folder: folder, database: database) ?? CloudPlaylistIndex()
        for (id, work) in repairs[folder] ?? [:] where id.database == database {
            index.invalidate(id)
            if work == .delete { index.work[id.key] = .delete }
        }
        return index
    }

    private func writeIndex(_ index: CloudPlaylistIndex, folder: String, database: CloudPlaylistDatabase, ticket: Ticket) throws {
        try requireCurrent(ticket.generation)
        try files.saveIndex(index, folder: folder, database: database)
        repairs[folder] = repairs[folder]?.filter { $0.key.database != database }
    }

    private func removeFile(_ id: CloudPlaylistID, folder: String, ticket: Ticket) throws {
        try requireCurrent(ticket.generation)
        try files.removeFile(id, folder: folder)
    }

    private func queueRepair(_ id: CloudPlaylistID, folder: String, ticket: Ticket, work: CloudPlaylistIndex.Work = .fetch) {
        guard isCurrent(generation: ticket.generation) else { return }
        if repairs[folder]?[id] != .delete { repairs[folder, default: [:]][id] = work }
        do { try writeIndex(loadIndex(folder, id.database), folder: folder, database: id.database, ticket: ticket) }
        catch { EnsembleCloudLogger.error("Shared playlists: cache repair could not be saved") }
    }

    private func cacheEdit(_ file: CloudPlaylistFile, folder: String, ticket: Ticket) {
        guard let id = file.id else { return }
        var index = loadIndex(folder, id.database)
        do {
            try requireCurrent(ticket.generation)
            if index.work[id.key] == .delete { return }
            guard let summary = file.summary else { throw CloudPlaylistStoreError.unexpectedResponse }
            try files.saveFile(file, folder: folder)
            index.zones[id.key] = .init(summary: summary, token: index.zones[id.key]?.token)
            if index.zones[id.key]?.token == nil { index.invalidate(id) }
            try writeIndex(index, folder: folder, database: id.database, ticket: ticket)
        } catch { queueRepair(id, folder: folder, ticket: ticket) }
    }

    /// After a confirmed delete or leave.
    private func dropCache(_ id: CloudPlaylistID, folder: String, ticket: Ticket) {
        var index = loadIndex(folder, id.database)
        do {
            try removeFile(id, folder: folder, ticket: ticket)
            index.zones[id.key] = nil
            index.work[id.key] = nil
            try writeIndex(index, folder: folder, database: id.database, ticket: ticket)
        } catch {
            guard isCurrent(generation: ticket.generation) else { return }
            queueRepair(id, folder: folder, ticket: ticket, work: .delete)
        }
    }

    private func editableFile(_ id: CloudPlaylistID, folder: String, ticket: Ticket) throws -> CloudPlaylistFile {
        guard loadIndex(folder, id.database).zones[id.key] != nil else { throw CloudPlaylistStoreError.notEditable }
        guard let file = files.loadFile(id, folder: folder), let root = file.root else {
            queueRepair(id, folder: folder, ticket: ticket)
            throw CloudPlaylistStoreError.notEditable
        }
        guard root.value != nil else { throw CloudPlaylistStoreError.notEditable }
        return file
    }

    private func requireLiveRoot(_ id: CloudPlaylistID, ticket: Ticket) async throws {
        let transport = transport(id.database)
        let record = try await cloud(ticket.generation) { try await transport.record(id.rootID) }
        guard case .root = Self.decode(record) else { throw CloudPlaylistStoreError.notEditable }
    }

    private func repairMissing(_ error: Error, _ id: CloudPlaylistID, folder: String, ticket: Ticket) async throws {
        try requireCurrent(ticket.generation)
        if Self.isMissingZone(error) || (error as? CKError)?.code == .unknownItem {
            _ = try await confirmAccount(ticket)
            queueRepair(id, folder: folder, ticket: ticket)
            throw CloudPlaylistStoreError.playlistMissing
        }
        queueRepair(id, folder: folder, ticket: ticket)
    }

    private func saveRecord(_ record: CKRecord, in id: CloudPlaylistID, ticket: Ticket) async throws -> CKRecord {
        let transport = transport(id.database)
        let response = try await cloud(ticket.generation) { try await transport.modify([record], [], true) }
        guard let result = response.saveResults[record.recordID] else { throw CloudPlaylistStoreError.unexpectedResponse }
        return try result.get()
    }

    private static func batches<T>(_ items: [T]) -> [ArraySlice<T>] {
        stride(from: 0, to: items.count, by: 200).map { items[$0..<min($0 + 200, items.count)] }
    }

    private static func isMissingZone(_ error: Error) -> Bool {
        let code = (error as? CKError)?.code
        return code == .zoneNotFound || code == .userDeletedZone
    }

    private static func isRejected(_ error: Error) -> Bool {
        switch (error as? CKError)?.code {
        case .invalidArguments, .permissionFailure, .quotaExceeded, .limitExceeded: return true
        default: return false
        }
    }

    /// An owner can lower a participant's access between two reads, so this means the cached access is stale.
    private static func isDenied(_ error: Error) -> Bool {
        (error as? CKError)?.code == .permissionFailure
    }

    /// Keep the original CKError, including retryAfterSeconds, for the caller.
    private static func serviceError(_ error: Error, includeZoneBusy: Bool = true) -> CKError? {
        guard let error = error as? CKError else { return nil }
        switch error.code {
        case .networkUnavailable, .networkFailure, .notAuthenticated, .accountTemporarilyUnavailable,
             .serviceUnavailable, .requestRateLimited, .serverResponseLost, .operationCancelled,
             .badContainer, .badDatabase, .missingEntitlement:
            return error
        case .zoneBusy: return includeZoneBusy ? error : nil
        case .partialFailure:
            return error.partialErrorsByItemID?.values.lazy.compactMap { serviceError($0, includeZoneBusy: includeZoneBusy) }.first
        default: return nil
        }
    }

    private static func isPlaylistRecordName(_ name: String) -> Bool {
        name == CloudPlaylistRecord.rootName || CloudPlaylistRecord.isItemName(name)
    }

    private static func decode(_ record: CKRecord) -> CloudPlaylistDecoded {
        CloudPlaylistRecord.decode(name: record.recordID.recordName, type: record.recordType) { record.object(forKey: $0) }
    }

    private static func apply(_ record: CKRecord, name: String, to file: inout CloudPlaylistFile) {
        let fields = name == CloudPlaylistRecord.rootName ? systemFields(of: record) : nil
        file.apply(decode(record), name: name, systemFields: fields)
    }

    private static func matches(_ record: CKRecord, _ item: CloudPlaylistItem) -> Bool {
        guard case let .item(server) = decode(record) else { return false }
        var expected = item
        expected.addedAt = server.addedAt
        return expected == server && (server.addedAt.timeIntervalSince1970 * 1000).rounded()
            == (item.addedAt.timeIntervalSince1970 * 1000).rounded()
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
        if let error = error as? CKError { return "CKError \(error.code.rawValue)" }
        return "error \((error as NSError).code)"
    }
}

/// One database's requests. Tokens are opaque to the store and to tests.
/// `accountStatus`, `userName` and `acceptShare` are container-level; the store uses the private transport's.
struct CloudPlaylistTransport: Sendable {
    typealias Records = [CKRecord.ID: Result<CKRecord, Error>]
    typealias DatabasePage = (changed: [CKRecordZone.ID], deleted: [CKRecordZone.ID], token: Data, moreComing: Bool)
    typealias Modification = (saveResults: Records, deleteResults: [CKRecord.ID: Result<Void, Error>])

    struct ZonePage {
        var records: Records
        var deleted: Set<CKRecord.ID> = []
        var token: Data
        var moreComing = false
        /// The zone's share, when this page carries it.
        var share: CloudPlaylistShareInfo?
    }

    var accountStatus: @Sendable () async throws -> CKAccountStatus
    var userName: @Sendable () async throws -> String
    var databaseChanges: @Sendable (Data?) async throws -> DatabasePage
    var zoneChanges: @Sendable (CKRecordZone.ID, Data?) async throws -> ZonePage
    var record: @Sendable (CKRecord.ID) async throws -> CKRecord
    var saveZone: @Sendable (CKRecordZone.ID) async throws -> Void
    var deleteZone: @Sendable (CKRecordZone.ID) async throws -> Void
    var modify: @Sendable ([CKRecord], [CKRecord.ID], Bool) async throws -> Modification
    var acceptShare: @Sendable (CKShare.Metadata) async throws -> Void
    /// A content-available subscription to this database, with a fixed ID.
    var saveSubscription: @Sendable () async throws -> Void
}

extension CloudPlaylistTransport {
    static let subscriptionID = "CloudPlaylistDatabase"

    init(container: CKContainer, database: CKDatabase) {
        let configuration = CKOperation.Configuration()
        configuration.timeoutIntervalForResource = 20
        accountStatus = { try await container.configuredWith(configuration: configuration) { try await $0.accountStatus() } }
        userName = { try await container.configuredWith(configuration: configuration) { try await $0.userRecordID().recordName } }
        databaseChanges = { cursor in
            try await database.configuredWith(configuration: configuration) { db in
                let page = try await db.databaseChanges(since: Self.token(cursor))
                return (page.modifications.map(\.zoneID), page.deletions.map(\.zoneID),
                        try Self.encode(page.changeToken), page.moreComing)
            }
        }
        zoneChanges = { zone, cursor in
            try await database.configuredWith(configuration: configuration) { db in
                let page = try await db.recordZoneChanges(inZoneWith: zone, since: Self.token(cursor))
                let share = page.modificationResultsByID.values.lazy
                    .compactMap { try? $0.get().record as? CKShare }.first.map(Self.shareInfo)
                return ZonePage(records: page.modificationResultsByID.mapValues { $0.map(\.record) },
                                deleted: Set(page.deletions.map(\.recordID)),
                                token: try Self.encode(page.changeToken), moreComing: page.moreComing, share: share)
            }
        }
        record = { id in try await database.configuredWith(configuration: configuration) { try await $0.record(for: id) } }
        saveZone = { id in
            _ = try await database.configuredWith(configuration: configuration) { try await $0.save(CKRecordZone(zoneID: id)) }
        }
        deleteZone = { id in
            _ = try await database.configuredWith(configuration: configuration) { try await $0.deleteRecordZone(withID: id) }
        }
        modify = { saves, deletes, atomic in
            try await database.configuredWith(configuration: configuration) {
                try await $0.modifyRecords(saving: saves, deleting: deletes, atomically: atomic)
            }
        }
        acceptShare = { metadata in
            _ = try await container.configuredWith(configuration: configuration) { try await $0.accept(metadata) }
        }
        saveSubscription = {
            let subscription = CKDatabaseSubscription(subscriptionID: Self.subscriptionID)
            let info = CKSubscription.NotificationInfo()
            info.shouldSendContentAvailable = true
            subscription.notificationInfo = info
            _ = try await database.configuredWith(configuration: configuration) { try await $0.save(subscription) }
        }
    }

    /// This user's access as the share reports it. A participant who joined by link may have
    /// no participant entry, so the link's permission applies. Anything unclear is view-only.
    static func shareInfo(_ share: CKShare) -> CloudPlaylistShareInfo {
        let me = share.currentUserParticipant
        let access: CloudPlaylistAccess
        if me?.role == .owner {
            access = .owner
        } else {
            access = (me?.permission ?? share.publicPermission) == .readWrite ? .edit : .view
        }
        let others = share.participants.filter {
            $0.role != .owner && $0.acceptanceStatus == .accepted && $0.userIdentity.userRecordID != me?.userIdentity.userRecordID
        }
        let name = share.owner.userIdentity.nameComponents.map { PersonNameComponentsFormatter().string(from: $0) }
        return CloudPlaylistShareInfo(access: access, sharedWith: others.count, ownerName: name?.isEmpty == false ? name : nil)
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
}
