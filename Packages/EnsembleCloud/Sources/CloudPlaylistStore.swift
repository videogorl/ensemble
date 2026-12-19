import CloudKit
import EnsembleDomain
import Foundation

public struct CloudPlaylistSummary: Codable, Equatable, Sendable {
    public let id: CloudPlaylistID
    public let title: String?
    public let itemCount: Int
    public let isNewerSchema: Bool
    /// For sorting. `modifiedAt` is the latest change iCloud reported to the playlist or one of its songs;
    /// removing a song does not move it. Nil in an index written before these were kept.
    public let createdAt: Date?
    public let modifiedAt: Date?
    public let duration: TimeInterval
    public let summary: String?
    let cover: String?
    public internal(set) var coverURL: URL?
    let share: CloudPlaylistShareInfo?

    /// The owner for a private playlist. For a joined one, as the share reports it for this
    /// user, and view-only until a read has found the share.
    public var access: CloudPlaylistAccess { id.isOwned ? .owner : share?.access ?? .view }
    /// Other accepted participants.
    public var sharedWith: Int { share?.sharedWith ?? 0 }
    /// Someone joined, someone is invited, or the link is open.
    public var isSharingActive: Bool { sharedWith > 0 || (share?.invited ?? 0) > 0 || share?.isLinkOpen == true }
    /// The owner's header line: who joined and who is still invited. Nil when not shared, or for a participant.
    public var ownerSharingText: String? {
        guard id.isOwned else { return nil }
        let invited = share?.invited ?? 0
        guard sharedWith > 0 else {
            return invited > 0 || share?.isLinkOpen == true ? "Invited · no one has joined yet" : nil
        }
        let joined = "Shared with \(sharedWith) \(sharedWith == 1 ? "person" : "people")"
        return invited > 0 ? "\(joined) · \(invited) invited" : joined
    }
    public var ownerName: String? { share?.ownerName }

    init(
        id: CloudPlaylistID, title: String?, itemCount: Int, isNewerSchema: Bool, share: CloudPlaylistShareInfo?,
        createdAt: Date? = nil, summary: String? = nil, cover: String? = nil, modifiedAt: Date? = nil,
        duration: TimeInterval = 0
    ) {
        self.id = id
        self.title = title
        self.itemCount = itemCount
        self.isNewerSchema = isNewerSchema
        self.share = share
        self.createdAt = createdAt
        self.modifiedAt = modifiedAt
        self.duration = duration
        self.summary = summary
        self.cover = cover
    }

    // Stage 1 wrote `zoneName` and no owner or share; those files still decode.
    private enum CodingKeys: String, CodingKey {
        case zoneName, owner, title, itemCount, isNewerSchema, share, createdAt, modifiedAt, duration, summary, cover
    }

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
        createdAt = try values.decodeIfPresent(Date.self, forKey: .createdAt)
        modifiedAt = try values.decodeIfPresent(Date.self, forKey: .modifiedAt)
        duration = try values.decodeIfPresent(TimeInterval.self, forKey: .duration) ?? 0
        summary = try values.decodeIfPresent(String.self, forKey: .summary)
        cover = try values.decodeIfPresent(String.self, forKey: .cover)
    }

    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(id.zoneName, forKey: .zoneName)
        try values.encodeIfPresent(id.owner, forKey: .owner)
        try values.encodeIfPresent(title, forKey: .title)
        try values.encode(itemCount, forKey: .itemCount)
        try values.encode(isNewerSchema, forKey: .isNewerSchema)
        try values.encodeIfPresent(share, forKey: .share)
        try values.encodeIfPresent(createdAt, forKey: .createdAt)
        try values.encodeIfPresent(modifiedAt, forKey: .modifiedAt)
        try values.encode(duration, forKey: .duration)
        try values.encodeIfPresent(summary, forKey: .summary)
        try values.encodeIfPresent(cover, forKey: .cover)
    }
}

public struct CloudPlaylistSnapshot: Equatable, Sendable {
    public struct Item: Equatable, Sendable {
        public let recordName: String
        public let value: CloudPlaylistItem
    }

    public let summary: CloudPlaylistSummary
    public let items: [Item]
    public let unreadableItems: [String]
    public let isComplete: Bool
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

public enum CloudPlaylistShareThumbnail: Equatable, Sendable {
    case keep
    case set(Data)
    case clear
}

public enum CloudPlaylistCreateResult: Equatable, Sendable {
    case saved(CloudPlaylistID)
    case rejected
    case unknown
}

public struct CloudPlaylistAddResult: Equatable, Sendable {
    public var saved: [String] = []
    public var accessDenied = false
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

struct CloudPlaylistStagedCovers {
    private(set) var files: [String: URL] = [:]
    var isMissingAsset = false

    mutating func add(_ name: String, at url: URL) {
        if let previous = files[name] { try? FileManager.default.removeItem(at: previous) }
        files[name] = url
    }

    mutating func discard() {
        for url in files.values { try? FileManager.default.removeItem(at: url) }
        self = .init()
    }
}

/// Requests and cache writes share a lane. Cached reads run directly on the actor.
/// One store reads the private database (playlists this account owns) and the shared
/// database (playlists others shared with it) behind one account gate and one lane.
struct CloudPlaylistCoverUpload {
    let asset: CKAsset?

    init(_ cover: PlaylistDetailsEdit.Cover?) throws {
        guard case let .set(data) = cover else {
            asset = nil
            return
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".jpg")
        try data.write(to: url, options: .atomic)
        asset = CKAsset(fileURL: url)
    }

    func remove() {
        if let url = asset?.fileURL { try? FileManager.default.removeItem(at: url) }
    }
}

public actor CloudPlaylistStore {
    private typealias Ticket = CloudPlaylistAccountGate.Ticket
    private let gate: CloudPlaylistAccountGate
    private let files: CloudPlaylistFiles
    private let privateTransport: CloudPlaylistTransport
    private let sharedTransport: CloudPlaylistTransport
    private let isSyncAllowed: @Sendable () async -> Bool
    /// The app's container; an invitation for another one is never accepted. Nil only in tests.
    private let containerIdentifier: String?
    /// Single consumer. Each transition carries the generation to publish on the UI actor.
    public nonisolated let accountEvents: AsyncStream<CloudPlaylistAccountEvent>
    private var lane: Task<Void, Never>?
    private var fetchInFlight: (generation: Int, task: Task<CloudPlaylistFetchSummary, Error>)?
    /// A failed index write can only be retried in memory until the filesystem recovers.
    private var repairs: [String: [CloudPlaylistID: CloudPlaylistIndex.Work]] = [:]
    private var stagedCovers = CloudPlaylistStagedCovers()
    public private(set) var commitRevision = 0

    public init(container: CKContainer, directory: URL? = nil, isSyncAllowed: @escaping @Sendable () async -> Bool = { true }) {
        self.init(
            transport: CloudPlaylistTransport(container: container, database: container.privateCloudDatabase),
            sharedTransport: CloudPlaylistTransport(container: container, database: container.sharedCloudDatabase),
            directory: directory ?? CloudPlaylistFiles.defaultRoot, isSyncAllowed: isSyncAllowed,
            containerIdentifier: container.containerIdentifier
        )
    }

    #if DEBUG
    /// A disposable cache for route tests.
    public init(container: CKContainer, debugSession: UUID, isSyncAllowed: @escaping @Sendable () async -> Bool) {
        self.init(container: container, directory: CloudPlaylistFiles.defaultRoot.appendingPathComponent("Debug-" + debugSession.uuidString),
                  isSyncAllowed: isSyncAllowed)
    }
    #endif

    init(
        transport: CloudPlaylistTransport, sharedTransport: CloudPlaylistTransport, directory: URL,
        isSyncAllowed: @escaping @Sendable () async -> Bool = { true }, containerIdentifier: String? = nil
    ) {
        self.containerIdentifier = containerIdentifier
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

    public nonisolated func account(generation: Int) -> String? {
        let ticket = gate.ticket()
        return ticket.generation == generation ? ticket.folder : nil
    }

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
            CloudPlaylistDatabase.allCases.flatMap { database in
                let index = loadIndex(folder, database)
                return index.zones.filter { index.work[$0.key] != .delete }.values.map { zone in
                    // An entry saved before the dates were kept takes them from its file until its next save.
                        guard zone.summary.createdAt == nil, !zone.summary.isNewerSchema else {
                            return served(zone.summary, folder)
                        }
                        return served(files.loadFile(zone.summary.id, folder: folder)?.summary ?? zone.summary, folder)
                }
            }
                .sorted { ($0.id.zoneName, $0.id.owner ?? "") < ($1.id.zoneName, $1.id.owner ?? "") }
        } ?? []
        return read(rows, fallback: [], ticket: ticket)
    }

    public func playlist(id: CloudPlaylistID) async -> CloudPlaylistRead<CloudPlaylistSnapshot?> {
        let ticket = gate.ticket()
        // A recorded deletion is never served again, even while its cleanup is still being retried.
        guard let folder = ticket.folder, case let index = loadIndex(folder, id.database),
            index.zones[id.key] != nil, index.work[id.key] != .delete
        else { return read(nil, fallback: nil, ticket: ticket) }
        guard let file = files.loadFile(id, folder: folder), let summary = file.summary else {
            _ = enqueue { store in
                guard store.isCurrent(generation: ticket.generation),
                    store.loadIndex(folder, id.database).zones[id.key] != nil,
                    store.files.loadFile(id, folder: folder)?.summary == nil
                else { return }
                store.queueRepair(id, folder: folder, ticket: ticket)
            }
            return read(nil, fallback: nil, ticket: ticket)
        }
        let items = Self.ordered(file.items).map { CloudPlaylistSnapshot.Item(recordName: $0.key, value: $0.value) }
        let isComplete = index.zones[id.key]?.token != nil && index.work[id.key] == nil && file.unreadable == nil
        return read(
            CloudPlaylistSnapshot(
                summary: served(summary, folder), items: items, unreadableItems: file.unreadableItems,
                isComplete: isComplete),
            fallback: nil, ticket: ticket)
    }

    public func isRemoved(_ id: CloudPlaylistID) async -> CloudPlaylistRead<Bool> {
        let ticket = gate.ticket()
        let removed = ticket.folder.map { loadIndex($0, id.database).removed?.contains(id.key) == true } ?? false
        return read(removed, fallback: false, ticket: ticket)
    }

    static func ordered(_ items: [String: CloudPlaylistItem]) -> [(key: String, value: CloudPlaylistItem)] {
        items.sorted { a, b in
            switch (a.value.position, b.value.position) {
            case let (x?, y?) where x != y: return x < y
            case (.some, nil): return true
            case (nil, .some): return false
            default: return (a.value.addedAt, a.key) < (b.value.addedAt, b.key)
            }
        }
    }

    private func served(_ summary: CloudPlaylistSummary, _ folder: String) -> CloudPlaylistSummary {
        var summary = summary
        summary.coverURL = summary.cover.map { files.coverURL($0, summary.id, folder: folder) }
        return summary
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
        var failure: Error?
        // One database failing never stops the other's pass; each reports its own outcome.
        for database in CloudPlaylistDatabase.allCases {
            do {
                try await fetchDatabase(database, folder: folder, ticket: ticket, summary: &summary)
            } catch {
                switch error as? CloudPlaylistStoreError {
                case .accountChanged?, .accountNotSettled?, .syncUnavailable?: throw error
                default: break
                }
                try requireCurrent(ticket.generation)
                EnsembleCloudLogger.error("Shared playlists: \(database) pass failed: \(Self.describe(error))")
                failure = failure ?? error
            }
        }
        try requireCurrent(ticket.generation)
        if let failure { throw failure }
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
                    // Leave the row first, so a failed cleanup below is retried without serving it.
                    index.setZone(nil, for: id)
                    try removeFile(id, folder: folder, ticket: ticket)
                    index.work[key] = nil
                case .fetch:
                    let zone = try await readZone(id, token: index.zones[key]?.token, folder: folder,
                                                  ticket: ticket, summary: &summary)
                    index.setZone(zone, for: id)
                    if zone == nil || zone?.token != nil { index.work[key] = nil }
                }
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
                // A zone listed as both changed and deleted (left, then joined again) is read, not dropped.
                for zone in page.deleted { if let id = CloudPlaylistID(zoneID: zone, database: database) { work[id.key] = .delete } }
                for zone in page.changed { if let id = CloudPlaylistID(zoneID: zone, database: database) { work[id.key] = .fetch } }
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
        // A complete inventory and explicit deletions can unlink cached files. Another account may
        // reach the same shared zone, so shared data is committed only after a live check.
        if database == .shared || start == nil || listing.work.values.contains(.delete) { _ = try await confirmAccount(ticket) }
        summary.zonesListed += listing.work.count
        index.work.merge(listing.work) { _, latest in latest }
        // Remember deletions in memory first: they hide the playlist even if the index write below fails.
        for (key, work) in listing.work where work == .delete {
            if let id = CloudPlaylistID(key: key) { repairs[folder, default: [:]][id] = .delete }
        }
        index.databaseToken = listing.token
        try writeIndex(index, folder: folder, database: database, ticket: ticket)
    }

    private func readZone(
        _ id: CloudPlaylistID, token: Data?, folder: String, ticket: Ticket, summary: inout CloudPlaylistFetchSummary
    ) async throws -> CloudPlaylistIndex.Zone? {
        func collect(into file: inout CloudPlaylistFile, seen: inout Set<String>, from start: Data?) async throws
            -> Data?
        {
            var shareID = file.share?.recordName.map { CKRecord.ID(recordName: $0, zoneID: id.zoneID) }
            var shares: [CKRecord.ID: CloudPlaylistShareInfo] = [:]
            var errors: [CKRecord.ID: Error] = [:]
            var deleted: Set<CKRecord.ID> = []
            let end = try await zonePages(id, from: start, ticket: ticket) { page in
                for (recordID, result) in page.records {
                    let name = recordID.recordName
                    seen.insert(name)
                    let isPlaylistRecord = CloudPlaylistRecord.isPlaylistRecordName(name)
                    if isPlaylistRecord { summary.recordsRead += 1 }
                    deleted.remove(recordID)
                    switch result {
                    case let .success(record as CKShare):
                        shares[recordID] = page.shares[recordID] ?? CloudPlaylistTransport.shareInfo(record)
                    case let .success(record) where isPlaylistRecord:
                        if recordID == id.rootID { shareID = record.share?.recordID }
                        try apply(record, name: name, to: &file, folder: folder)
                    case let .failure(error):
                        shares[recordID] = nil
                        errors[recordID] = error
                    default: break
                    }
                }
                for recordID in page.deleted {
                    if recordID == id.rootID { shareID = nil }
                    shares[recordID] = nil
                    deleted.insert(recordID)
                    file.apply(nil, name: recordID.recordName)
                }
                summary.deletionsRead += page.deleted.lazy.filter { CloudPlaylistRecord.isPlaylistRecordName($0.recordName) }.count
            }
            // Unlike a failed root or song read, a failed share read leaves playlist data usable.
            let playlistErrors = errors.filter {
                $0.key != shareID && CloudPlaylistRecord.isPlaylistRecordName($0.key.recordName)
            }.values
            if let error = playlistErrors.lazy.compactMap({ Self.serviceError($0, includeZoneBusy: false) }).first { throw error }
            if let error = playlistErrors.first { throw error }
            guard let shareID, shareID.zoneID == id.zoneID else {
                file.share = nil
                return end
            }
            if let share = shares[shareID] {
                file.share = share
            } else if errors[shareID] != nil || deleted.contains(shareID) {
                file.share = nil
            } else if file.share?.recordName != shareID.recordName {
                let transport = transport(id.database)
                let record = try? await cloud(ticket.generation) { try await transport.record(shareID) }
                file.share = (record as? CKShare).map(CloudPlaylistTransport.shareInfo)
            }
            // Keep the songs readable, but retry a failed share read from a full inventory.
            return file.share == nil ? nil : end
        }

        stagedCovers.discard()
        defer { stagedCovers.discard() }
        let cachedFile = files.loadFile(id, folder: folder) ?? CloudPlaylistFile(id)
        var file = cachedFile
        var start = file.root == nil ? nil : token
        var seen: Set<String> = []
        let end: Data?
        do {
            end = try await collect(into: &file, seen: &seen, from: start)
        } catch let error as CKError where error.code == .changeTokenExpired && start != nil {
            start = nil
            file = cachedFile
            seen = []
            stagedCovers.discard()
            end = try await collect(into: &file, seen: &seen, from: nil)
        }
        if start == nil { file.keepOnly(seen) }
        if file.root == nil, file.unreadable?.contains(CloudPlaylistRecord.rootName) == true {
            throw CloudPlaylistStoreError.unexpectedResponse
        }
        if id.database == .shared || start == nil || file.root == nil { _ = try await confirmAccount(ticket) }
        try requireCurrent(ticket.generation)
        let cached = file.summary
        if cached != nil {
            try saveFile(file, folder: folder)
        } else {
            try removeFile(id, folder: folder, ticket: ticket)
        }
        summary.zonesRead += 1
        return cached.map { .init(summary: $0, token: stagedCovers.isMissingAsset ? nil : end) }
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
            try store.apply(saved, name: CloudPlaylistRecord.rootName, to: &file, folder: folder)
            store.cacheEdit(file, folder: folder, ticket: ticket)
            return .saved(id)
        }
    }

    public func editDetails(id: CloudPlaylistID, _ details: PlaylistDetailsEdit, generation: Int) async throws {
        try await edit(id, writing: true, generation: generation) { store, ticket, folder in
            var file = try store.editableFile(id, folder: folder, ticket: ticket)
            guard file.root?.isEditable == true else { throw CloudPlaylistStoreError.notEditable }
            let upload = try CloudPlaylistCoverUpload(details.cover)
            defer { upload.remove() }
            func write(_ record: CKRecord) {
                if let title = details.title { record[CloudPlaylistRecord.Field.title] = title }
                if let summary = details.summary {
                    record[CloudPlaylistRecord.Field.summary] = summary.isEmpty ? nil : summary
                }
                if let asset = upload.asset {
                    record[CloudPlaylistRecord.Field.cover] = asset
                } else if details.cover == .remove {
                    record[CloudPlaylistRecord.Field.cover] = nil
                }
            }
            let saved: CKRecord
            do {
                let record = try await store.liveRoot(id, ticket: ticket)
                write(record)
                try await store.confirmSharedAccount(id, ticket)
                do { saved = try await store.saveRecord(record, in: id, ticket: ticket) }
                catch let error as CKError where error.code == .serverRecordChanged {
                    guard let server = error.serverRecord, server.recordID == record.recordID,
                        case .root = Self.decode(server)
                    else { throw CloudPlaylistStoreError.notEditable }
                    write(server)
                    try await store.confirmSharedAccount(id, ticket)
                    saved = try await store.saveRecord(server, in: id, ticket: ticket)
                }
            } catch {
                if (error as? CKError)?.code == .serverRecordChanged { throw error }
                try await store.repairMissing(error, id, folder: folder, ticket: ticket)
                throw error
            }
            try await store.confirmSharedAccount(id, ticket)
            try store.apply(
                saved, name: CloudPlaylistRecord.rootName, to: &file, folder: folder,
                uploadedCover: upload.asset?.fileURL
            )
            if details.cover == .remove, id.isOwned, let share = saved.share, let title = file.root?.value?.title {
                do {
                    _ = try await store.updateShare(share, of: id, title: title, thumbnail: .clear, ticket: ticket)
                    file.coverRemovedSinceShare = nil
                } catch {
                    EnsembleCloudLogger.error(
                        "Shared playlists: share photo not cleared; the next Share clears it: \(Self.describe(error))")
                }
            }
            store.cacheEdit(file, folder: folder, ticket: ticket)
        }
    }

    /// Adds `items`, dated now so they follow the songs already there. `keepsAddedAt` keeps each item's own date,
    /// so a song put back by Undo returns to its place.
    public func add(
        _ items: [CloudPlaylistItem], to id: CloudPlaylistID, generation: Int, keepsAddedAt: Bool = false
    ) async throws -> CloudPlaylistAddResult {
        try await edit(id, writing: true, generation: generation) { store, ticket, folder in
            try await store.performAdd(items, id: id, folder: folder, ticket: ticket, keepsAddedAt: keepsAddedAt)
        }
    }

    private func performAdd(
        _ items: [CloudPlaylistItem], id: CloudPlaylistID, folder: String, ticket: Ticket, keepsAddedAt: Bool
    ) async throws -> CloudPlaylistAddResult {
        let transport = transport(id.database)
        var file = try editableFile(id, folder: folder, ticket: ticket)
        if items.isEmpty { return CloudPlaylistAddResult() }
        do { _ = try await liveRoot(id, ticket: ticket) }
        catch {
            if Self.serviceError(error) == nil { try await repairMissing(error, id, folder: folder, ticket: ticket) }
            throw error
        }
        let cursor = loadIndex(folder, id.database).zones[id.key]?.token
        var result = CloudPlaylistAddResult()
        var confirmed: [CKRecord] = []
        var needsFetch = false
        var stop = false
        for batch in Self.batches(keepsAddedAt ? items : CloudPlaylistItem.stamped(items, from: Date())) {
            if stop {
                result.failed += batch.count
                continue
            }
            try await confirmSharedAccount(id, ticket)
            let records = batch.map { item in
                let record = CKRecord(recordType: CloudPlaylistRecord.itemType,
                                      recordID: CKRecord.ID(recordName: UUID().uuidString, zoneID: id.zoneID))
                Self.setFields(CloudPlaylistRecord.fields(of: item), on: record)
                // Each song hangs off the playlist record, so sharing that record shares its songs.
                record.setParent(id.rootID)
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
                    result.accessDenied = Self.isDenied(error)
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
                    if Self.isDenied(error) {
                        result.accessDenied = true
                        stop = true
                    }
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
                _ = try await liveRoot(id, ticket: ticket)
                try await confirmSharedAccount(id, ticket)
                for record in confirmed {
                    try apply(record, name: record.recordID.recordName, to: &file, folder: folder)
                }
                cacheEdit(file, folder: folder, ticket: ticket)
            } catch {
                try requireCurrent(ticket.generation)
                needsFetch = true
            }
        }
        if needsFetch || result.accessDenied { queueRepair(id, folder: folder, ticket: ticket) }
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
        do { _ = try await liveRoot(id, ticket: ticket) }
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
            try await confirmSharedAccount(id, ticket)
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
            try await confirmSharedAccount(id, ticket)
            for name in result.removed { file.items[name] = nil }
            cacheEdit(file, folder: folder, ticket: ticket)
        }
        if stop { queueRepair(id, folder: folder, ticket: ticket) }
        return result
    }

    public func reorder(_ order: [String], in id: CloudPlaylistID, generation: Int) async throws {
        try await edit(id, writing: true, generation: generation) { store, ticket, folder in
            try await store.performReorder(order, id: id, folder: folder, ticket: ticket)
        }
    }

    private func performReorder(_ order: [String], id: CloudPlaylistID, folder: String, ticket: Ticket) async throws {
        var file = try editableFile(id, folder: folder, ticket: ticket)
        var saved: [CKRecord] = []
        do {
            for attempt in 0...1 {
                do {
                    try await writeOrder(order, id: id, ticket: ticket, saved: &saved)
                    break
                } catch  where Self.isWriteConflict(error) {
                    try requireCurrent(ticket.generation)
                    if attempt == 1 { throw CloudPlaylistStoreError.unexpectedResponse }
                }
            }
        } catch {
            try requireCurrent(ticket.generation)
            for record in saved { try? apply(record, name: record.recordID.recordName, to: &file, folder: folder) }
            if !saved.isEmpty { cacheEdit(file, folder: folder, ticket: ticket) }
            try await repairMissing(error, id, folder: folder, ticket: ticket)
            throw error
        }
        try await confirmSharedAccount(id, ticket)
        for record in saved { try apply(record, name: record.recordID.recordName, to: &file, folder: folder) }
        cacheEdit(file, folder: folder, ticket: ticket)
    }

    private func writeOrder(_ order: [String], id: CloudPlaylistID, ticket: Ticket, saved: inout [CKRecord])
        async throws
    {
        let live = try await liveItems(id, ticket: ticket)
        let items = live.compactMapValues { record -> CloudPlaylistItem? in
            guard case let .item(item) = Self.decode(record) else { return nil }
            return item
        }
        var seen: Set<String> = []
        let names = order.filter { items[$0] != nil && seen.insert($0).inserted }
        let positions = CloudPlaylistItem.positions(for: names, in: items)
        let transport = transport(id.database)
        for batch in Self.batches(names.filter { positions[$0] != nil }) {
            try await confirmSharedAccount(id, ticket)
            let records = batch.compactMap { name in
                live[name].map { record in
                    record[CloudPlaylistRecord.Field.position] = positions[name]
                    return record
                }
            }
            let responses = try await cloud(ticket.generation) { try await transport.modify(records, [], true) }
            let results = records.map { responses.saveResults[$0.recordID] }
            let errors = results.compactMap { result -> Error? in
                if case let .failure(error)? = result { return error }
                return nil
            }
            if let error = errors.first(where: { ($0 as? CKError)?.code != .batchRequestFailed }) ?? errors.first {
                throw error
            }
            let batchSaved = results.compactMap { try? $0?.get() }
            guard batchSaved.count == records.count else { throw CloudPlaylistStoreError.unexpectedResponse }
            saved += batchSaved
        }
    }

    private func liveItems(_ id: CloudPlaylistID, ticket: Ticket) async throws -> [String: CKRecord] {
        var records: [String: CKRecord] = [:]
        _ = try await zonePages(id, from: nil, ticket: ticket) { page in
            for (recordID, result) in page.records where CloudPlaylistRecord.isItemName(recordID.recordName) {
                records[recordID.recordName] = try result.get()
            }
            for recordID in page.deleted { records[recordID.recordName] = nil }
        }
        return records
    }

    private static func isWriteConflict(_ error: Error) -> Bool {
        guard let error = error as? CKError else { return false }
        let conflicts: Set<CKError.Code> = [.serverRecordChanged, .unknownItem]
        return conflicts.contains(error.code)
            || error.partialErrorsByItemID?.values.contains {
                ($0 as? CKError).map { conflicts.contains($0.code) } == true
            } == true
    }

    /// Owner only: deletes the zone for everyone it is shared with.
    public func delete(id: CloudPlaylistID, generation: Int) async throws {
        guard id.isOwned else { throw CloudPlaylistStoreError.notEditable }
        try await edit(generation: generation) { store, ticket, folder in
            do {
                _ = try await store.liveRoot(id, ticket: ticket)
                _ = try await store.confirmAccount(ticket)
                try await store.cloud(generation) { try await store.privateTransport.deleteZone(id.zoneID) }
            } catch where Self.isMissingZone(error) {
                // An already missing zone is the same end state as a successful delete.
            } catch {
                try store.requireCurrent(generation)
                store.queueRepair(id, folder: folder, ticket: ticket)
                throw error
            }
            _ = try await store.confirmAccount(ticket)
            store.dropCache(id, folder: folder, ticket: ticket)
        }
    }

    // MARK: - Sharing

    /// Owner only: the root's share, created invited-only if there is none and renamed to the playlist's
    /// current title if it differs. A save that cannot be confirmed throws and queues a refresh.
    public func prepareShare(
        _ id: CloudPlaylistID, thumbnail: CloudPlaylistShareThumbnail = .keep, generation: Int
    ) async throws -> CKShare {
        guard id.isOwned else { throw CloudPlaylistStoreError.notEditable }
        return try await edit(generation: generation) { store, ticket, folder in
            let file = try store.editableFile(id, folder: folder, ticket: ticket)
            guard let title = file.root?.value?.title else { throw CloudPlaylistStoreError.notEditable }
            let thumbnail = thumbnail == .keep && file.coverRemovedSinceShare == true ? .clear : thumbnail
            do {
                let share = try await store.writeShare(id, title: title, thumbnail: thumbnail, ticket: ticket)
                if file.coverRemovedSinceShare == true { store.forgetCoverRemoval(id, folder: folder, ticket: ticket) }
                return share
            } catch {
                try await store.repairMissing(error, id, folder: folder, ticket: ticket)
                throw error
            }
        }
    }

    private func writeShare(
        _ id: CloudPlaylistID, title: String, thumbnail: CloudPlaylistShareThumbnail, ticket: Ticket
    ) async throws -> CKShare {
        var root = try await liveRoot(id, ticket: ticket)
        if root.share == nil {
            // Parenting a song advances the root's change tag.
            try await parentOrphanedSongs(id, ticket: ticket)
            root = try await liveRoot(id, ticket: ticket)
        }
        for attempt in 0...1 {
            if let reference = root.share {
                return try await updateShare(reference, of: id, title: title, thumbnail: thumbnail, ticket: ticket)
            }
            let share = CKShare(rootRecord: root)
            share.publicPermission = .none
            share[CKShare.SystemFieldKey.title] = title
            if case let .set(data) = thumbnail {
                share[CKShare.SystemFieldKey.thumbnailImageData] = data as NSData
            }
            do {
                let responses = try await cloud(ticket.generation) {
                    try await privateTransport.modify([share, root], [], true)
                }
                let rootResult = responses.saveResults[root.recordID]
                let shareResult = responses.saveResults[share.recordID]
                if case let .failure(error)? = rootResult, (error as? CKError)?.code != .batchRequestFailed {
                    throw error
                }
                guard let saved = try shareResult?.get() as? CKShare, try rootResult?.get() != nil
                else { throw CloudPlaylistStoreError.unexpectedResponse }
                return saved
            } catch let error as CKError
                where attempt == 0
                && (error.code == .serverRecordChanged
                    || (error.partialErrorsByItemID?[root.recordID] as? CKError)?.code == .serverRecordChanged
                    || (error.partialErrorsByItemID?[share.recordID] as? CKError)?.code == .serverRecordChanged)
            {
                root = try await liveRoot(id, ticket: ticket)
            }
        }
        throw CloudPlaylistStoreError.unexpectedResponse
    }

    private func updateShare(
        _ reference: CKRecord.Reference, of id: CloudPlaylistID, title: String, thumbnail: CloudPlaylistShareThumbnail,
        ticket: Ticket
    ) async throws -> CKShare {
        let record = try await cloud(ticket.generation) {
            try await privateTransport.record(reference.recordID)
        }
        guard let existing = record as? CKShare else { throw CloudPlaylistStoreError.unexpectedResponse }
        let current = existing[CKShare.SystemFieldKey.thumbnailImageData] as? Data
        let thumbnailChanged =
            switch thumbnail {
            case .keep: false
            case let .set(data): current != data
            case .clear: current != nil
            }
        if existing[CKShare.SystemFieldKey.title] as? String == title, !thumbnailChanged {
            return existing
        }
        existing[CKShare.SystemFieldKey.title] = title
        switch thumbnail {
        case .keep: break
        case let .set(data): existing[CKShare.SystemFieldKey.thumbnailImageData] = data as NSData
        case .clear: existing[CKShare.SystemFieldKey.thumbnailImageData] = nil
        }
        guard let saved = try await saveRecord(existing, in: id, ticket: ticket) as? CKShare
        else { throw CloudPlaylistStoreError.unexpectedResponse }
        return saved
    }

    private func forgetCoverRemoval(_ id: CloudPlaylistID, folder: String, ticket: Ticket) {
        guard var file = files.loadFile(id, folder: folder), file.coverRemovedSinceShare != nil else { return }
        file.coverRemovedSinceShare = nil
        cacheEdit(file, folder: folder, ticket: ticket)
    }

    /// Songs saved before sharing existed have no parent, and only records under the root are shared.
    private func parentOrphanedSongs(_ id: CloudPlaylistID, ticket: Ticket) async throws {
        var orphans: [CKRecord] = []
        _ = try await zonePages(id, from: nil, ticket: ticket) { page in
            for (recordID, result) in page.records where CloudPlaylistRecord.isItemName(recordID.recordName) {
                let record = try result.get()
                if record.recordType == CloudPlaylistRecord.itemType, record.parent == nil {
                    record.setParent(id.rootID)
                    orphans.append(record)
                }
            }
        }
        let transport = transport(id.database)
        for batch in Self.batches(orphans) {
            let responses = try await cloud(ticket.generation) { try await transport.modify(Array(batch), [], false) }
            for record in batch {
                guard let result = responses.saveResults[record.recordID] else { throw CloudPlaylistStoreError.unexpectedResponse }
                _ = try result.get()
            }
        }
    }

    public nonisolated func playlistID(sharedBy metadata: CKShare.Metadata) -> CloudPlaylistID? {
        guard containerIdentifier == nil || metadata.containerIdentifier == containerIdentifier,
            let root = metadata.hierarchicalRootRecordID, metadata.rootRecord.map(Self.isPlaylistRoot) ?? true
        else { return nil }
        return Self.playlistID(root: root, role: metadata.participantRole)
    }

    public static let rootValidationKeys = [
        CloudPlaylistRecord.Field.schemaVersion, CloudPlaylistRecord.Field.title, CloudPlaylistRecord.Field.createdAt,
    ]

    static func isPlaylistRoot(_ record: CKRecord) -> Bool {
        switch decode(record) {
        case .root, .unreadable(.newer): record.recordID.recordName == CloudPlaylistRecord.rootName
        default: false
        }
    }

    static func playlistID(root: CKRecord.ID, role: CKShare.ParticipantRole) -> CloudPlaylistID? {
        guard root.recordName == CloudPlaylistRecord.rootName else { return nil }
        return CloudPlaylistID(zoneID: root.zoneID, database: role == .owner ? .private : .shared)
    }

    /// Joins the playlist a share link names, then reads the shared database so it is cached.
    public func accept(_ metadata: CKShare.Metadata, generation: Int) async throws -> CloudPlaylistID {
        guard playlistID(sharedBy: metadata) != nil, let root = metadata.hierarchicalRootRecordID
        else { throw CloudPlaylistStoreError.notAPlaylistZone }
        let transport = privateTransport
        if metadata.participantRole != .owner, metadata.participantStatus != .accepted, metadata.rootRecord == nil {
            try await requireSync()
            guard let fetched = try await transport.shareRoot(metadata), Self.isPlaylistRoot(fetched)
            else { throw CloudPlaylistStoreError.notAPlaylistZone }
        }
        return try await accept(
            root: root, role: metadata.participantRole, status: metadata.participantStatus,
            owner: metadata.ownerIdentity.userRecordID?.recordName, generation: generation
        ) { try await transport.acceptShare(metadata) }
    }

    /// Tests pass the invite's parts because `CKShare.Metadata` cannot be constructed offline.
    func accept(
        root: CKRecord.ID, role: CKShare.ParticipantRole, status: CKShare.ParticipantAcceptanceStatus,
        owner: String? = nil, generation: Int, accepting: @escaping @Sendable () async throws -> Void
    ) async throws -> CloudPlaylistID {
        guard let id = Self.playlistID(root: root, role: role) else { throw CloudPlaylistStoreError.notAPlaylistZone }
        if status == .removed { throw CloudPlaylistStoreError.playlistMissing }
        return try await edit(generation: generation) { store, ticket, folder in
            if id.isOwned {
                // CloudKit can name the current user's own records with the default owner name.
                let named = owner ?? root.zoneID.ownerName
                guard try await store.confirmAccount(ticket) == named || named == CKCurrentUserDefaultName
                else { throw CloudPlaylistStoreError.accountChanged }
                if store.loadIndex(folder, .private).zones[id.key] == nil {
                    var summary = CloudPlaylistFetchSummary()
                    try await store.fetchDatabase(.private, folder: folder, ticket: ticket, summary: &summary)
                }
                _ = try await store.confirmAccount(ticket)
                return id
            }

            let acceptedNow = status != .accepted
            if acceptedNow {
                _ = try await store.confirmAccount(ticket)
                try await store.cloud(generation) { try await accepting() }
            }
            var verificationFailure: Error?
            do {
                let record = try await store.cloud(generation) { try await store.sharedTransport.record(id.rootID) }
                guard record.recordID == id.rootID else { throw CloudPlaylistStoreError.unexpectedResponse }
                switch Self.decode(record) {
                case .root, .unreadable(.newer): break
                default: throw CloudPlaylistStoreError.playlistMissing
                }
            } catch {
                try store.requireCurrent(generation)
                if Self.isDenied(error) || error as? CloudPlaylistStoreError == .playlistMissing { throw error }
                verificationFailure = error
            }

            // An incremental feed may have no entry for an accessible root. Queue that zone
            // explicitly so the first pass reads it even when the feed has nothing new.
            _ = try await store.confirmAccount(ticket)
            store.queueRepair(id, folder: folder, ticket: ticket)
            var summary = CloudPlaylistFetchSummary()
            do {
                try await store.fetchDatabase(.shared, folder: folder, ticket: ticket, summary: &summary)
            } catch {
                try store.requireCurrent(generation)
                if !acceptedNow, verificationFailure != nil { throw error }
                EnsembleCloudLogger.error("Shared playlists: first read after joining failed; will retry: \(Self.describe(error))")
            }
            _ = try await store.confirmAccount(ticket)
            let index = store.loadIndex(folder, .shared)
            let loading = index.work[id.key] == .fetch
            guard index.work[id.key] != .delete, index.zones[id.key] != nil || loading
            else { throw CloudPlaylistStoreError.playlistMissing }
            if !acceptedNow, loading, let verificationFailure { throw verificationFailure }
            return id
        }
    }

    /// Participant only: deletes the share referenced by the live root, then the cache.
    public func leave(_ id: CloudPlaylistID, generation: Int) async throws {
        guard !id.isOwned else { throw CloudPlaylistStoreError.notEditable }
        try await edit(generation: generation) { store, ticket, folder in
            do {
                do {
                    let root = try await store.cloud(generation) { try await store.sharedTransport.record(id.rootID) }
                    guard root.recordID == id.rootID, root.recordType == CloudPlaylistRecord.rootType,
                          let shareID = root.share?.recordID,
                          shareID.zoneID == id.zoneID else { throw CloudPlaylistStoreError.unexpectedResponse }
                    try await store.confirmSharedAccount(id, ticket)
                    let responses = try await store.cloud(generation) { try await store.sharedTransport.modify([], [shareID], false) }
                    guard let result = responses.deleteResults[shareID] else { throw CloudPlaylistStoreError.unexpectedResponse }
                    try result.get()
                } catch where Self.isMissingZone(error) || (error as? CKError)?.code == .unknownItem {
                    // The share we tried to delete may have been replaced. Resolve membership via the feed
                    // and a fresh zone read before removing anything from the cache.
                    try await store.confirmSharedAccount(id, ticket)
                    store.queueRepair(id, folder: folder, ticket: ticket)
                    var summary = CloudPlaylistFetchSummary()
                    try await store.fetchDatabase(.shared, folder: folder, ticket: ticket, summary: &summary)
                    let index = store.loadIndex(folder, .shared)
                    guard index.zones[id.key] == nil, index.work[id.key] == nil else {
                        throw CloudPlaylistStoreError.unexpectedResponse
                    }
                }
                try await store.confirmSharedAccount(id, ticket)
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
        index.replayIfOlderFormat()
        for (id, work) in repairs[folder] ?? [:] where id.database == database {
            index.invalidate(id)
            if work == .delete { index.work[id.key] = .delete }
        }
        return index
    }

    private func writeIndex(_ index: CloudPlaylistIndex, folder: String, database: CloudPlaylistDatabase, ticket: Ticket) throws {
        try requireCurrent(ticket.generation)
        let previous = files.loadIndex(folder: folder, database: database)
        try files.saveIndex(index, folder: folder, database: database)
        repairs[folder] = repairs[folder]?.filter { $0.key.database != database }
        if previous?.zones != index.zones || previous?.work != index.work || previous?.removed != index.removed {
            commitRevision &+= 1
        }
    }

    private func saveFile(_ file: CloudPlaylistFile, folder: String) throws {
        try files.saveFile(file, folder: folder, stagedCovers: stagedCovers.files)
        commitRevision &+= 1
    }

    private func removeFile(_ id: CloudPlaylistID, folder: String, ticket: Ticket) throws {
        try requireCurrent(ticket.generation)
        try files.removeFile(id, folder: folder)
        commitRevision &+= 1
    }

    private func queueRepair(_ id: CloudPlaylistID, folder: String, ticket: Ticket, work: CloudPlaylistIndex.Work = .fetch) {
        guard isCurrent(generation: ticket.generation) else { return }
        if repairs[folder]?[id] != .delete { repairs[folder, default: [:]][id] = work }
        do { try writeIndex(loadIndex(folder, id.database), folder: folder, database: id.database, ticket: ticket) }
        catch { EnsembleCloudLogger.error("Shared playlists: cache repair could not be saved") }
    }

    private func cacheEdit(_ file: CloudPlaylistFile, folder: String, ticket: Ticket) {
        defer { stagedCovers.discard() }
        guard let id = file.id else { return }
        var index = loadIndex(folder, id.database)
        do {
            try requireCurrent(ticket.generation)
            if index.work[id.key] == .delete { return }
            guard let summary = file.summary else { throw CloudPlaylistStoreError.unexpectedResponse }
            try saveFile(file, folder: folder)
            index.setZone(.init(summary: summary, token: index.zones[id.key]?.token), for: id)
            if index.zones[id.key]?.token == nil || stagedCovers.isMissingAsset { index.invalidate(id) }
            try writeIndex(index, folder: folder, database: id.database, ticket: ticket)
        } catch { queueRepair(id, folder: folder, ticket: ticket) }
    }

    /// After a confirmed delete or leave.
    private func dropCache(_ id: CloudPlaylistID, folder: String, ticket: Ticket) {
        var index = loadIndex(folder, id.database)
        do {
            try removeFile(id, folder: folder, ticket: ticket)
            index.setZone(nil, for: id)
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
        guard root.isEditable else { throw CloudPlaylistStoreError.notEditable }
        return file
    }

    /// Two iCloud accounts can reach one shared zone, and `CKAccountChanged` can arrive late. Shared work
    /// checks the live account again before each write and before it commits what it read or wrote.
    private func confirmSharedAccount(_ id: CloudPlaylistID, _ ticket: Ticket) async throws {
        if id.database == .shared { _ = try await confirmAccount(ticket) }
    }

    /// The playlist record as the server has it now, with its current change tag.
    private func liveRoot(_ id: CloudPlaylistID, ticket: Ticket) async throws -> CKRecord {
        let transport = transport(id.database)
        let record = try await cloud(ticket.generation) { try await transport.record(id.rootID) }
        guard record.recordID == id.rootID, case .root = Self.decode(record) else { throw CloudPlaylistStoreError.notEditable }
        return record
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

    private static func decode(_ record: CKRecord) -> CloudPlaylistDecoded {
        CloudPlaylistRecord.decode(name: record.recordID.recordName, type: record.recordType) { record.object(forKey: $0) }
    }

    private func apply(
        _ record: CKRecord, name: String, to file: inout CloudPlaylistFile, folder: String, uploadedCover: URL? = nil
    ) throws {
        let decoded = Self.decode(record)
        file.apply(decoded, name: name)
        if case .root = decoded, let id = file.id {
            let asset = record[CloudPlaylistRecord.Field.cover] as? CKAsset
            if uploadedCover != nil || asset != nil {
                do {
                    guard let source = uploadedCover ?? asset?.fileURL else { throw CocoaError(.fileNoSuchFile) }
                    guard let staged = try files.stageCover(from: source, id) else {
                        throw CocoaError(.fileReadTooLarge)
                    }
                    file.cover = staged.name
                    stagedCovers.add(staged.name, at: staged.url)
                } catch {
                    stagedCovers.isMissingAsset = true
                }
            } else {
                if file.cover != nil { file.coverRemovedSinceShare = true }
                file.cover = nil
            }
        }
        if let date = record.modificationDate, date > file.modifiedAt ?? .distantPast { file.modifiedAt = date }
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
            case let value as Double: record[key] = value
            default: break
            }
        }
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
        /// Offline transports can supply access for a share whose participants cannot be built locally.
        var shares: [CKRecord.ID: CloudPlaylistShareInfo] = [:]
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
    var shareRoot: @Sendable (CKShare.Metadata) async throws -> CKRecord? = { _ in nil }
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
                return ZonePage(records: page.modificationResultsByID.mapValues { $0.map(\.record) },
                                deleted: Set(page.deletions.map(\.recordID)),
                                token: try Self.encode(page.changeToken), moreComing: page.moreComing)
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
        shareRoot = { metadata in
            guard let url = metadata.share.url else { return nil }
            return try await withCheckedThrowingContinuation { continuation in
                let operation = CKFetchShareMetadataOperation(shareURLs: [url])
                operation.configuration = configuration
                operation.shouldFetchRootRecord = true
                operation.rootRecordDesiredKeys = CloudPlaylistStore.rootValidationKeys
                var root: Result<CKRecord?, Error> = .success(nil)
                operation.perShareMetadataResultBlock = { _, result in root = result.map(\.rootRecord) }
                operation.fetchShareMetadataResultBlock = { result in
                    if case let .failure(error) = result {
                        continuation.resume(throwing: error)
                    } else {
                        continuation.resume(with: root)
                    }
                }
                container.add(operation)
            }
        }
        saveSubscription = {
            let subscription = CKDatabaseSubscription(subscriptionID: Self.subscriptionID)
            let info = CKSubscription.NotificationInfo()
            info.shouldSendContentAvailable = true
            subscription.notificationInfo = info
            _ = try await database.configuredWith(configuration: configuration) { try await $0.save(subscription) }
        }
    }

    /// This user's access as the share reports it. With no entry for this user, or anything else
    /// unclear, access is view-only: a link joiner's permission is settled by a live run, not guessed.
    static func shareInfo(_ share: CKShare) -> CloudPlaylistShareInfo {
        let me = share.currentUserParticipant
        let access: CloudPlaylistAccess = me?.role == .owner ? .owner : me?.permission == .readWrite ? .edit : .view
        let myID = me?.userIdentity.userRecordID
        let others = share.participants.filter {
            $0.role != .owner && (myID == nil || $0.userIdentity.userRecordID != myID)
        }
        let name = share.owner.userIdentity.nameComponents.map { PersonNameComponentsFormatter().string(from: $0) }
        return CloudPlaylistShareInfo(
            access: access, sharedWith: others.filter { $0.acceptanceStatus == .accepted }.count,
            ownerName: name?.isEmpty == false ? name : nil, recordName: share.recordID.recordName,
            invited: others.filter { $0.acceptanceStatus == .pending }.count,
            isLinkOpen: share.publicPermission == .readOnly || share.publicPermission == .readWrite
        )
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
