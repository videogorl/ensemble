import CloudKit
import Foundation

public struct CloudPlaylistSummary: Codable, Equatable, Sendable {
    public let zoneName: String
    public let title: String?
    public let itemCount: Int
    public let isNewerSchema: Bool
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
    case saved(zone: String)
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
    case syncUnavailable, accountNotSettled, accountChanged, notAPlaylistZone, notEditable, playlistMissing, unexpectedResponse
}

/// Requests and cache writes share a lane. Cached reads run directly on the actor.
public actor CloudPlaylistStore {
    private typealias Ticket = CloudPlaylistAccountGate.Ticket
    private let gate: CloudPlaylistAccountGate
    private let files: CloudPlaylistFiles
    private let transport: CloudPlaylistTransport
    private let isSyncAllowed: @Sendable () async -> Bool
    /// Single consumer. Each transition carries the generation to publish on the UI actor.
    public nonisolated let accountEvents: AsyncStream<CloudPlaylistAccountEvent>
    private var lane: Task<Void, Never>?
    private var fetchInFlight: (generation: Int, task: Task<CloudPlaylistFetchSummary, Error>)?
    /// A failed index write can only be retried in memory until the filesystem recovers.
    private var repairs: [String: [String: CloudPlaylistIndex.Work]] = [:]

    public init(
        container: CKContainer, database: CKDatabase? = nil, directory: URL? = nil,
        isSyncAllowed: @escaping @Sendable () async -> Bool = { true }
    ) {
        self.init(transport: CloudPlaylistTransport(container: container, database: database ?? container.privateCloudDatabase),
                  directory: directory ?? CloudPlaylistFiles.defaultRoot, isSyncAllowed: isSyncAllowed)
    }

    #if DEBUG
    /// A disposable cache for route tests.
    public init(container: CKContainer, debugSession: UUID, isSyncAllowed: @escaping @Sendable () async -> Bool) {
        self.init(
            transport: CloudPlaylistTransport(container: container, database: container.privateCloudDatabase),
            directory: CloudPlaylistFiles.defaultRoot.appendingPathComponent("Debug-" + debugSession.uuidString),
            isSyncAllowed: isSyncAllowed
        )
    }
    #endif

    init(
        transport: CloudPlaylistTransport, directory: URL, isSyncAllowed: @escaping @Sendable () async -> Bool = { true }
    ) {
        self.transport = transport
        self.isSyncAllowed = isSyncAllowed
        files = CloudPlaylistFiles(root: directory)
        let (stream, continuation) = AsyncStream.makeStream(of: CloudPlaylistAccountEvent.self)
        accountEvents = stream
        gate = CloudPlaylistAccountGate(files: files, events: continuation)
    }

    public static func requirePlaylistZone(_ zone: String) throws {
        guard CloudPlaylistRecord.playlistID(ofZone: zone) != nil else { throw CloudPlaylistStoreError.notAPlaylistZone }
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
        switch try await cloud(generation, transport.accountStatus) {
        case .available:
            try await requireSync()
            let user = try await cloud(generation, transport.userName)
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
        let user = try await cloud(ticket.generation, transport.userName)
        guard user == folder else {
            accountDidChange()
            throw CloudPlaylistStoreError.accountChanged
        }
        return folder
    }

    public func summaries() async -> CloudPlaylistRead<[CloudPlaylistSummary]> {
        let ticket = gate.ticket()
        let rows = ticket.folder.map { loadIndex($0).zones.values.map(\.summary).sorted { $0.zoneName < $1.zoneName } } ?? []
        return read(rows, fallback: [], ticket: ticket)
    }

    public func playlist(zone: String) async -> CloudPlaylistRead<CloudPlaylistSnapshot?> {
        let ticket = gate.ticket()
        guard let folder = ticket.folder, CloudPlaylistRecord.playlistID(ofZone: zone) != nil,
              loadIndex(folder).zones[zone] != nil else { return read(nil, fallback: nil, ticket: ticket) }
        guard let file = files.loadFile(zone: zone, folder: folder), let summary = file.summary else {
            _ = enqueue { store in
                guard store.isCurrent(generation: ticket.generation), store.loadIndex(folder).zones[zone] != nil,
                      store.files.loadFile(zone: zone, folder: folder)?.summary == nil else { return }
                store.queueRepair(zone, folder: folder, ticket: ticket)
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
        var index = loadIndex(folder)
        var summary = CloudPlaylistFetchSummary()
        do { try await readDatabase(&index, folder: folder, ticket: ticket, summary: &summary) }
        catch { throw Self.serviceError(error) ?? error }
        for (zone, work) in index.work.sorted(by: { $0.key < $1.key }) {
            do {
                switch work {
                case .delete:
                    try removeFile(zone, folder: folder, ticket: ticket)
                    index.zones[zone] = nil
                case .fetch:
                    index.zones[zone] = try await readZone(zone, token: index.zones[zone]?.token, folder: folder,
                                                           ticket: ticket, summary: &summary)
                }
                index.work[zone] = nil
            } catch {
                try requireCurrent(ticket.generation)
                if let service = Self.serviceError(error, includeZoneBusy: false) { throw service }
                if work == .fetch, Self.isMissingZone(error) {
                    _ = try await confirmAccount(ticket)
                    index.databaseToken = nil
                }
                index.invalidate(zone)
                summary.stuckZones += 1
                EnsembleCloudLogger.error("Shared playlists: zone work failed; will retry: \(Self.describe(error))")
            }
            try writeIndex(index, folder: folder, ticket: ticket)
        }
        try requireCurrent(ticket.generation)
        return summary
    }

    private func readDatabase(
        _ index: inout CloudPlaylistIndex, folder: String, ticket: Ticket, summary: inout CloudPlaylistFetchSummary
    ) async throws {
        func collect(from start: Data?) async throws -> (work: [String: CloudPlaylistIndex.Work], token: Data) {
            var cursor = start
            var work: [String: CloudPlaylistIndex.Work] = [:]
            while true {
                let page = try await cloud(ticket.generation) { try await transport.databaseChanges(cursor) }
                summary.databasePages += 1
                for zone in page.changed where CloudPlaylistRecord.playlistID(ofZone: zone) != nil { work[zone] = .fetch }
                for zone in page.deleted where CloudPlaylistRecord.playlistID(ofZone: zone) != nil { work[zone] = .delete }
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
            let local = files.zonesWithFiles(folder: folder).union(index.zones.keys).union(index.work.keys)
            for zone in local where listing.work[zone] == nil { listing.work[zone] = .delete }
        }
        // Both a complete inventory and explicit deletions can unlink cached files.
        if start == nil || listing.work.values.contains(.delete) { _ = try await confirmAccount(ticket) }
        summary.zonesListed = listing.work.count
        index.work.merge(listing.work) { _, latest in latest }
        index.databaseToken = listing.token
        try writeIndex(index, folder: folder, ticket: ticket)
    }

    private func readZone(
        _ zone: String, token: Data?, folder: String, ticket: Ticket, summary: inout CloudPlaylistFetchSummary
    ) async throws -> CloudPlaylistIndex.Zone? {
        func collect(into file: inout CloudPlaylistFile, from start: Data?) async throws -> Data {
            try await zonePages(zone, from: start, ticket: ticket) { page in
                let records = page.records.filter { Self.isPlaylistRecordName($0.key.recordName) }
                // A failed record invalidates the whole zone read, even if it was on the final page.
                let errors = records.values.compactMap { result -> Error? in
                    if case let .failure(error) = result { return error }
                    return nil
                }
                if let error = errors.lazy.compactMap({ Self.serviceError($0, includeZoneBusy: false) }).first { throw error }
                if let error = errors.first { throw error }
                for (id, result) in records { Self.apply(try result.get(), name: id.recordName, to: &file) }
                for id in page.deleted { file.apply(nil, name: id.recordName) }
                summary.recordsRead += records.count
                summary.deletionsRead += page.deleted.lazy.filter { Self.isPlaylistRecordName($0.recordName) }.count
            }
        }

        let empty = CloudPlaylistFile(zoneName: zone)
        var file = token.flatMap { _ in files.loadFile(zone: zone, folder: folder) } ?? empty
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
        if cached != nil { try files.saveFile(file, zone: zone, folder: folder) }
        else { try removeFile(zone, folder: folder, ticket: ticket) }
        summary.zonesRead += 1
        return cached.map { .init(summary: $0, token: end) }
    }

    private func zonePages(
        _ zone: String, from start: Data?, ticket: Ticket, apply: (CloudPlaylistTransport.ZonePage) throws -> Void
    ) async throws -> Data {
        var cursor = start
        while true {
            let page = try await cloud(ticket.generation) { try await transport.zoneChanges(Self.zoneID(zone), cursor) }
            try apply(page)
            if !page.moreComing { return page.token }
            cursor = page.token
        }
    }

    // MARK: - Edits

    private func edit<T: Sendable>(
        zone: String? = nil, generation: Int,
        _ perform: @escaping @Sendable (isolated CloudPlaylistStore, Ticket, String) async throws -> T
    ) async throws -> T {
        if let zone { try Self.requirePlaylistZone(zone) }
        let ticket = gate.ticket()
        guard ticket.generation == generation else { throw CloudPlaylistStoreError.accountChanged }
        return try await enqueue { store in
            try await store.requireSync()
            let folder = try await store.confirmAccount(ticket)
            try await store.requireSync()
            try store.requireCurrent(generation)
            let result = try await perform(store, ticket, folder)
            try store.requireCurrent(generation)
            return result
        }.value
    }

    public func create(title: String, generation: Int) async throws -> CloudPlaylistCreateResult {
        try await edit(generation: generation) { store, ticket, folder in
            let zone = CloudPlaylistRecord.zoneName(for: UUID())
            let id = Self.zoneID(zone)
            do {
                try await store.cloud(generation) { try await store.transport.saveZone(id) }
            } catch {
                try store.requireCurrent(generation)
                if Self.isRejected(error) { return .rejected }
                return .unknown
            }
            let record = CKRecord(recordType: CloudPlaylistRecord.rootType, recordID: Self.rootID(zone))
            Self.setFields(CloudPlaylistRecord.fields(of: CloudPlaylistRoot(title: title, createdAt: Date())), on: record)
            let saved: CKRecord
            do {
                saved = try await store.saveRecord(record, ticket: ticket)
            } catch {
                try store.requireCurrent(generation)
                if Self.isRejected(error) {
                    do {
                        _ = try await store.confirmAccount(ticket)
                        try await store.cloud(generation) { try await store.transport.deleteZone(id) }
                    } catch { try store.requireCurrent(generation) }
                    return .rejected
                }
                return .unknown
            }
            var file = CloudPlaylistFile(zoneName: zone)
            Self.apply(saved, name: CloudPlaylistRecord.rootName, to: &file)
            store.cacheEdit(file, folder: folder, ticket: ticket)
            return .saved(zone: zone)
        }
    }

    public func rename(zone: String, title: String, generation: Int) async throws {
        try await edit(zone: zone, generation: generation) { store, ticket, folder in
            var file = try store.editableFile(zone, folder: folder, ticket: ticket)
            guard var value = file.root?.value,
                  let record = file.root?.systemFields.flatMap(Self.record(fromSystemFields:)),
                  record.recordID == Self.rootID(zone), record.recordType == CloudPlaylistRecord.rootType
            else { throw CloudPlaylistStoreError.notEditable }
            let saved: CKRecord
            do {
                record[CloudPlaylistRecord.Field.title] = title
                do { saved = try await store.saveRecord(record, ticket: ticket) }
                catch let error as CKError where error.code == .serverRecordChanged {
                    guard let server = error.serverRecord, server.recordID == record.recordID,
                          case let .root(serverRoot) = Self.decode(server) else { throw CloudPlaylistStoreError.notEditable }
                    value = serverRoot
                    server[CloudPlaylistRecord.Field.title] = title
                    saved = try await store.saveRecord(server, ticket: ticket)
                }
            } catch {
                // Both change-tag conflicts are definite rejections. Keep the cached title.
                if (error as? CKError)?.code == .serverRecordChanged { throw error }
                try await store.repairMissing(error, zone: zone, folder: folder, ticket: ticket)
                throw error
            }
            value.title = title
            file.root = .init(value: value, systemFields: Self.systemFields(of: saved))
            store.cacheEdit(file, folder: folder, ticket: ticket)
        }
    }

    public func add(_ items: [CloudPlaylistItem], to zone: String, generation: Int) async throws -> CloudPlaylistAddResult {
        try await edit(zone: zone, generation: generation) { store, ticket, folder in
            try await store.performAdd(items, zone: zone, folder: folder, ticket: ticket)
        }
    }

    private func performAdd(_ items: [CloudPlaylistItem], zone: String, folder: String, ticket: Ticket) async throws -> CloudPlaylistAddResult {
        var file = try editableFile(zone, folder: folder, ticket: ticket)
        if items.isEmpty { return CloudPlaylistAddResult() }
        do { try await requireLiveRoot(zone, ticket: ticket) }
        catch {
            if Self.serviceError(error) == nil { try await repairMissing(error, zone: zone, folder: folder, ticket: ticket) }
            throw error
        }
        let cursor = loadIndex(folder).zones[zone]?.token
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
                                      recordID: CKRecord.ID(recordName: UUID().uuidString, zoneID: Self.zoneID(zone)))
                Self.setFields(CloudPlaylistRecord.fields(of: item), on: record)
                // Each song hangs off the playlist record, so sharing that record shares its songs.
                record.setParent(CKRecord.ID(recordName: CloudPlaylistRecord.rootName, zoneID: Self.zoneID(zone)))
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
                    continue
                }
                stop = Self.isMissingZone(error) || Self.serviceError(error) != nil
                responses = [:]
            }
            var unclear: [CKRecord.ID: CloudPlaylistItem] = [:]
            var saved: [CKRecord.ID: CKRecord] = [:]
            for (record, item) in zip(records, batch) {
                let id = record.recordID
                switch responses[id] {
                case let .success(server)?: saved[id] = server
                case let .failure(error as CKError)? where error.code == .serverRecordChanged:
                    if let server = error.serverRecord, Self.matches(server, item) { saved[id] = server }
                    else { unclear[id] = item }
                case let .failure(error)? where Self.isRejected(error): result.failed += 1
                case let .failure(error)?:
                    stop = stop || Self.isMissingZone(error) || Self.serviceError(error) != nil
                    unclear[id] = item
                case nil: unclear[id] = item
                }
            }
            if !unclear.isEmpty {
                let checked = try await checkSends(unclear, zone: zone, cursor: cursor, ticket: ticket)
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
                try await requireLiveRoot(zone, ticket: ticket)
                for record in confirmed { Self.apply(record, name: record.recordID.recordName, to: &file) }
                cacheEdit(file, folder: folder, ticket: ticket)
            } catch {
                try requireCurrent(ticket.generation)
                needsFetch = true
            }
        }
        if needsFetch { queueRepair(zone, folder: folder, ticket: ticket) }
        return result
    }

    private func checkSends(
        _ sent: [CKRecord.ID: CloudPlaylistItem], zone: String, cursor: Data?, ticket: Ticket
    ) async throws -> (saved: [CKRecord.ID: CKRecord], deleted: Int) {
        var saved: [CKRecord.ID: CKRecord] = [:]
        var deleted: Set<CKRecord.ID> = []
        do {
            _ = try await zonePages(zone, from: cursor, ticket: ticket) { page in
                for (id, response) in page.records {
                    guard let item = sent[id] else { continue }
                    saved[id] = (try? response.get()).flatMap { Self.matches($0, item) ? $0 : nil }
                    deleted.remove(id)
                }
                for id in page.deleted where sent[id] != nil {
                    saved[id] = nil
                    deleted.insert(id)
                }
            }
        } catch { try requireCurrent(ticket.generation) }
        return (saved, deleted.count)
    }

    public func remove(_ recordNames: [String], from zone: String, generation: Int) async throws -> CloudPlaylistRemoveResult {
        try await edit(zone: zone, generation: generation) { store, ticket, folder in
            try await store.performRemove(recordNames, zone: zone, folder: folder, ticket: ticket)
        }
    }

    private func performRemove(
        _ recordNames: [String], zone: String, folder: String, ticket: Ticket
    ) async throws -> CloudPlaylistRemoveResult {
        var file = try editableFile(zone, folder: folder, ticket: ticket)
        let names = Set(recordNames).filter { CloudPlaylistRecord.isItemName($0) && file.items[$0] != nil }.sorted()
        var result = CloudPlaylistRemoveResult()
        if names.isEmpty { return result }
        do { try await requireLiveRoot(zone, ticket: ticket) }
        catch {
            try requireCurrent(ticket.generation)
            if let error = error as? CloudPlaylistStoreError { throw error }
            result.failed = names.count
            if Self.serviceError(error) == nil { queueRepair(zone, folder: folder, ticket: ticket) }
            return result
        }
        var stop = false
        for batch in Self.batches(names) {
            if stop {
                result.failed += batch.count
                continue
            }
            let ids = batch.map { CKRecord.ID(recordName: $0, zoneID: Self.zoneID(zone)) }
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
            for id in ids {
                switch responses.deleteResults[id] {
                case .success?: result.removed.append(id.recordName)
                case let .failure(error as CKError)? where error.code == .unknownItem: absent.append(id.recordName)
                case let .failure(error)? where Self.isRejected(error): result.failed += 1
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
        if stop { queueRepair(zone, folder: folder, ticket: ticket) }
        return result
    }

    public func delete(zone: String, generation: Int) async throws {
        try await edit(zone: zone, generation: generation) { store, ticket, folder in
            do { try await store.cloud(generation) { try await store.transport.deleteZone(Self.zoneID(zone)) } }
            catch where Self.isMissingZone(error) {
                _ = try await store.confirmAccount(ticket)
            } catch {
                try store.requireCurrent(generation)
                store.queueRepair(zone, folder: folder, ticket: ticket)
                throw error
            }
            var index = store.loadIndex(folder)
            do {
                try store.removeFile(zone, folder: folder, ticket: ticket)
                index.zones[zone] = nil
                index.work[zone] = nil
                try store.writeIndex(index, folder: folder, ticket: ticket)
            } catch {
                try store.requireCurrent(generation)
                store.queueRepair(zone, folder: folder, ticket: ticket, work: .delete)
            }
        }
    }

    // MARK: - Cache and requests

    private func loadIndex(_ folder: String) -> CloudPlaylistIndex {
        var index = files.loadIndex(folder: folder) ?? CloudPlaylistIndex()
        for (zone, work) in repairs[folder] ?? [:] {
            index.invalidate(zone)
            if work == .delete { index.work[zone] = .delete }
        }
        return index
    }

    private func writeIndex(_ index: CloudPlaylistIndex, folder: String, ticket: Ticket) throws {
        try requireCurrent(ticket.generation)
        try files.saveIndex(index, folder: folder)
        repairs[folder] = nil
    }

    private func removeFile(_ zone: String, folder: String, ticket: Ticket) throws {
        try requireCurrent(ticket.generation)
        try files.removeFile(zone: zone, folder: folder)
    }

    private func queueRepair(_ zone: String, folder: String, ticket: Ticket, work: CloudPlaylistIndex.Work = .fetch) {
        guard isCurrent(generation: ticket.generation) else { return }
        if repairs[folder]?[zone] != .delete { repairs[folder, default: [:]][zone] = work }
        do { try writeIndex(loadIndex(folder), folder: folder, ticket: ticket) }
        catch { EnsembleCloudLogger.error("Shared playlists: cache repair could not be saved") }
    }

    private func cacheEdit(_ file: CloudPlaylistFile, folder: String, ticket: Ticket) {
        let zone = file.zoneName
        var index = loadIndex(folder)
        do {
            try requireCurrent(ticket.generation)
            if index.work[zone] == .delete { return }
            guard let summary = file.summary else { throw CloudPlaylistStoreError.unexpectedResponse }
            try files.saveFile(file, zone: zone, folder: folder)
            index.zones[zone] = .init(summary: summary, token: index.zones[zone]?.token)
            if index.zones[zone]?.token == nil { index.invalidate(zone) }
            try writeIndex(index, folder: folder, ticket: ticket)
        } catch { queueRepair(zone, folder: folder, ticket: ticket) }
    }

    private func editableFile(_ zone: String, folder: String, ticket: Ticket) throws -> CloudPlaylistFile {
        guard loadIndex(folder).zones[zone] != nil else { throw CloudPlaylistStoreError.notEditable }
        guard let file = files.loadFile(zone: zone, folder: folder), let root = file.root else {
            queueRepair(zone, folder: folder, ticket: ticket)
            throw CloudPlaylistStoreError.notEditable
        }
        guard root.value != nil else { throw CloudPlaylistStoreError.notEditable }
        return file
    }

    private func requireLiveRoot(_ zone: String, ticket: Ticket) async throws {
        let record = try await cloud(ticket.generation) { try await transport.record(Self.rootID(zone)) }
        guard case .root = Self.decode(record) else { throw CloudPlaylistStoreError.notEditable }
    }

    private func repairMissing(_ error: Error, zone: String, folder: String, ticket: Ticket) async throws {
        try requireCurrent(ticket.generation)
        if Self.isMissingZone(error) || (error as? CKError)?.code == .unknownItem {
            _ = try await confirmAccount(ticket)
            queueRepair(zone, folder: folder, ticket: ticket)
            throw CloudPlaylistStoreError.playlistMissing
        }
        queueRepair(zone, folder: folder, ticket: ticket)
    }

    private func saveRecord(_ record: CKRecord, ticket: Ticket) async throws -> CKRecord {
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

    private static func zoneID(_ zone: String) -> CKRecordZone.ID {
        CKRecordZone.ID(zoneName: zone, ownerName: CKCurrentUserDefaultName)
    }

    private static func rootID(_ zone: String) -> CKRecord.ID {
        CKRecord.ID(recordName: CloudPlaylistRecord.rootName, zoneID: zoneID(zone))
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

/// Tokens are opaque to the store and to tests.
struct CloudPlaylistTransport: Sendable {
    typealias Records = [CKRecord.ID: Result<CKRecord, Error>]
    typealias DatabasePage = (changed: [String], deleted: [String], token: Data, moreComing: Bool)
    typealias ZonePage = (records: Records, deleted: Set<CKRecord.ID>, token: Data, moreComing: Bool)
    typealias Modification = (saveResults: Records, deleteResults: [CKRecord.ID: Result<Void, Error>])

    var accountStatus: @Sendable () async throws -> CKAccountStatus
    var userName: @Sendable () async throws -> String
    var databaseChanges: @Sendable (Data?) async throws -> DatabasePage
    var zoneChanges: @Sendable (CKRecordZone.ID, Data?) async throws -> ZonePage
    var record: @Sendable (CKRecord.ID) async throws -> CKRecord
    var saveZone: @Sendable (CKRecordZone.ID) async throws -> Void
    var deleteZone: @Sendable (CKRecordZone.ID) async throws -> Void
    var modify: @Sendable ([CKRecord], [CKRecord.ID], Bool) async throws -> Modification
}

extension CloudPlaylistTransport {
    init(container: CKContainer, database: CKDatabase) {
        let configuration = CKOperation.Configuration()
        configuration.timeoutIntervalForResource = 20
        accountStatus = { try await container.configuredWith(configuration: configuration) { try await $0.accountStatus() } }
        userName = { try await container.configuredWith(configuration: configuration) { try await $0.userRecordID().recordName } }
        databaseChanges = { cursor in
            try await database.configuredWith(configuration: configuration) { db in
                let page = try await db.databaseChanges(since: Self.token(cursor))
                return (page.modifications.map(\.zoneID.zoneName), page.deletions.map(\.zoneID.zoneName),
                        try Self.encode(page.changeToken), page.moreComing)
            }
        }
        zoneChanges = { zone, cursor in
            try await database.configuredWith(configuration: configuration) { db in
                let page = try await db.recordZoneChanges(inZoneWith: zone, since: Self.token(cursor))
                return (page.modificationResultsByID.mapValues { $0.map(\.record) }, Set(page.deletions.map(\.recordID)),
                        try Self.encode(page.changeToken), page.moreComing)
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
