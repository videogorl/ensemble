import CloudKit
import EnsembleSupport
import Foundation

/// The `EnsembleListening` zone of the private database, hosted on the settings store's engine
/// (see `CloudZoneHandler`). The store moves opaque day payloads; what a payload holds and which
/// rows it covers belong to the caller.
///
/// This device writes only its own `<deviceID>.<day>` records. Other devices' records are handed
/// to the incoming handler, and only a handler that reports success marks them applied.
public actor ListeningCloudStore: CloudZoneHandler {
    public static let zoneID = CKRecordZone.ID(
        zoneName: ListeningCloudRecord.zoneName,
        ownerName: CKCurrentUserDefaultName
    )

    public typealias PayloadProvider = @Sendable (_ day: String) async throws -> Data?
    public typealias IncomingHandler = @Sendable (_ days: [IncomingListeningDay]) async -> Bool

    /// The most days one batch carries; CloudKit refuses a request over 250 records.
    private static let maximumBatchSize = 100
    /// The most payload bytes one batch holds, so a backlog never sits in memory at once.
    static let maximumBatchBytes = 4_000_000

    nonisolated var zoneID: CKRecordZone.ID { Self.zoneID }
    public nonisolated let isEnabled: Bool
    private let deviceID: String
    private let host: SettingsCloudStore
    private let snapshotURL: URL
    private var state = ListeningCloudState()
    private var engine: CKSyncEngine?
    private var payloadProvider: PayloadProvider?
    private var incomingHandler: IncomingHandler?
    private var resetHandler: (@Sendable () async -> Void)?
    /// The edit number each save carried when it was built, to tell a stale confirmation.
    private var inFlight: [String: Int] = [:]
    /// Bumped when the server side is forgotten (account change, deleted zone); a direct read that
    /// started before the bump must not apply rows or save its token.
    private var epoch = 0
    /// One direct read at a time; a refresh that finds one running leaves it to finish.
    private var isReading = false

    /// - Parameter host: the settings store, which owns the private database's engine.
    public init(
        deviceID: String,
        host: SettingsCloudStore,
        directory: URL = SettingsCloudStore.defaultDirectory
    ) {
        self.deviceID = deviceID
        self.host = host
        isEnabled = host.isEnabled
        snapshotURL = directory.appendingPathComponent("listening-cloud.json")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        // An older build kept its own engine state here; it is ignored and dropped on the next save.
        if let data = try? Data(contentsOf: snapshotURL),
           let saved = try? JSONDecoder().decode(ListeningCloudState.self, from: data) {
            state = saved
        }
    }

    /// - Parameter payload: builds a day's payload when it is about to upload; nil means the day
    ///   has nothing to upload. A throw leaves the day queued for the next attempt.
    /// - Parameter incoming: applies other devices' days; true when every row was applied.
    /// - Parameter reset: the server no longer holds this device's records (an account change or a
    ///   deleted zone), so every day this device has must be marked again.
    public func configure(
        payload: @escaping PayloadProvider,
        incoming: @escaping IncomingHandler,
        reset: @escaping @Sendable () async -> Void
    ) {
        payloadProvider = payload
        incomingHandler = incoming
        resetHandler = reset
    }

    // MARK: - Writes

    /// Queues the days for upload. The payload is built at send time, so repeated calls for a
    /// busy day upload its latest rows once.
    public func markDirty(days: [String]) {
        guard !days.isEmpty else { return }
        let names = days.map { ListeningCloudRecord.recordName(deviceID: deviceID, day: $0) }
        names.forEach { state.markDirty($0) }
        persist()
        engine?.state.add(pendingRecordZoneChanges: names.map { .saveRecord(Self.recordID($0)) })
    }

    /// Deletes every record this device has in the zone and cancels its unsent days. Other devices'
    /// records are never touched. Deletions the server cannot take now stay queued.
    public func deleteOwnRecords() {
        state.deleteAllOwn()
        persist()
        guard let engine else { return }
        let unsent = engine.state.pendingRecordZoneChanges.filter {
            if case .saveRecord(let id) = $0 { return id.zoneID == Self.zoneID }
            return false
        }
        engine.state.remove(pendingRecordZoneChanges: unsent)
        engine.state.add(pendingRecordZoneChanges: state.pendingDeletes.map { .deleteRecord(Self.recordID($0)) })
    }

    /// Sends what is queued now, for when uploads were held back (the Listening History switch).
    public func sendPending() async {
        guard let engine else { return }
        try? await engine.sendChanges(CKSyncEngine.SendChangesOptions(scope: .zoneIDs([Self.zoneID])))
    }

    // MARK: - Engine

    /// Joins the shared engine, starting it if needed. Safe to call repeatedly.
    public func start() async {
        guard payloadProvider != nil else { return }
        await host.register(self)
        await host.start()
    }

    /// Brings in other devices' days without waiting for a push, then retries days that were
    /// downloaded but not applied. Throws when the result is unknown; never read a throw, an empty
    /// answer or a missing zone as a deletion.
    ///
    /// A manual `CKSyncEngine` fetch only reaches the server when the engine already knows of
    /// changes from a push, and pushes can reach the Mac up to 30 minutes late (see the settings
    /// store's `fetchChanges`). The zone's records are an open set, so rather than reading names it
    /// reads the zone's changes with its own saved token. Overlap with what the engine delivered is
    /// harmless: rows are upserted by id. Run it after the settings store's `fetchChanges`.
    public func fetchChanges() async throws {
        guard let container = host.container else { throw CKError(.notAuthenticated) }
        guard !isReading else { return }
        isReading = true
        defer { isReading = false }
        try await readZoneDirectly(container.privateCloudDatabase)
        let names = state.unapplied
        guard !names.isEmpty else { return }
        let epochAtStart = epoch
        let results = try await container.privateCloudDatabase.records(for: names.map(Self.recordID))
        guard epoch == epochAtStart else { return } // the account changed while reading
        var days: [IncomingListeningDay] = []
        for (id, result) in results {
            switch result {
            case let .success(record):
                if let day = incomingDay(from: record) { days.append(day) } else { state.unapplied.remove(id.recordName) }
            case let .failure(error as CKError) where error.code == .unknownItem:
                state.unapplied.remove(id.recordName)
            case .failure:
                break
            }
        }
        await apply(days)
        persist()
    }

    /// Reads the zone's changes since the saved token in small pages, applying each page before
    /// the token moves past it. Deletions are ignored.
    private func readZoneDirectly(_ database: CKDatabase) async throws {
        var applied = 0
        var more = true
        let epochAtStart = epoch
        while more {
            let token = state.changeToken.flatMap { try? NSKeyedUnarchiver.unarchivedObject(ofClass: CKServerChangeToken.self, from: $0) }
            let page: (modificationResultsByID: [CKRecord.ID: Result<CKDatabase.RecordZoneChange.Modification, any Error>], deletions: [CKDatabase.RecordZoneChange.Deletion], changeToken: CKServerChangeToken, moreComing: Bool)
            do {
                page = try await database.recordZoneChanges(inZoneWith: Self.zoneID, since: token, resultsLimit: 50)
            } catch let error as CKError where error.code == .zoneNotFound {
                return // Nothing uploaded anywhere yet.
            } catch let error as CKError where error.code == .changeTokenExpired {
                state.changeToken = nil // Read the zone again from the start; upserts make that safe.
                persist()
                continue
            }
            guard epoch == epochAtStart else { return } // the account or zone changed meanwhile
            var days: [IncomingListeningDay] = []
            var complete = true
            for (_, result) in page.modificationResultsByID {
                guard case let .success(modification) = result else { complete = false; continue }
                let record = modification.record
                if ListeningCloudRecord.day(ofRecordNamed: record.recordID.recordName, deviceID: deviceID) != nil {
                    state.receiveOwn(record.recordID.recordName, systemFields: CloudKitSupport.systemFields(of: record))
                }
                if let day = incomingDay(from: record) { days.append(day) }
            }
            if !days.isEmpty {
                guard let incomingHandler, await incomingHandler(days) else { complete = false; break }
                applied += days.count
            }
            // The token moves only past pages that were read and applied in full, and only if
            // nothing was reset since the page was read.
            guard complete, epoch == epochAtStart else { break }
            state.changeToken = try? NSKeyedArchiver.archivedData(withRootObject: page.changeToken, requiringSecureCoding: true)
            persist()
            more = page.moreComing
        }
        if applied > 0 { EnsembleCloudLogger.info("Listening cloud: read the zone directly, applied \(applied) days") }
    }

    // MARK: - CloudZoneHandler

    func engineStarted(_ engine: CKSyncEngine) async {
        self.engine = engine
        requeuePending(on: engine)
        // The zone is new to an install whose engine already had state: ask for it once.
        if !state.zoneSaved {
            engine.state.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: Self.zoneID))])
        }
        EnsembleCloudLogger.info(
            "Listening cloud: joined the engine pendingSaves=\(state.pendingSaves.count) pendingDeletes=\(state.pendingDeletes.count)"
        )
    }

    func zoneSaved() async {
        state.zoneSaved = true
        persist()
    }

    func zoneDeleted(engine: CKSyncEngine) async {
        EnsembleCloudLogger.info("Listening cloud: zone deleted on the server; keeping the local log")
        epoch += 1
        state.forgetServerState(keepingDeletes: false)
        persist()
        engine.state.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: Self.zoneID))])
        await resetHandler?()
    }

    func accountChanged(_ type: CKSyncEngine.Event.AccountChange.ChangeType, engine: CKSyncEngine) async {
        switch type {
        case .signIn, .switchAccounts:
            // A different account has none of this device's records; send every day again.
            EnsembleCloudLogger.info("Listening cloud: iCloud account signed in or switched")
            epoch += 1
            state.forgetServerState(keepingDeletes: true)
            persist()
            engine.state.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: Self.zoneID))])
            requeuePending(on: engine)
            await resetHandler?()
        case .signOut:
            EnsembleCloudLogger.info("Listening cloud: iCloud account signed out; keeping the local log")
            epoch += 1
            state.forgetServerState(keepingDeletes: true)
            persist()
        @unknown default:
            break
        }
    }

    func fetched(modifications: [CKRecord], deletions: [CKRecord.ID]) async {
        var days: [IncomingListeningDay] = []
        for record in modifications {
            if ListeningCloudRecord.day(ofRecordNamed: record.recordID.recordName, deviceID: deviceID) != nil {
                state.receiveOwn(record.recordID.recordName, systemFields: CloudKitSupport.systemFields(of: record))
            }
            // A record under this device's own name is read too: if another install shares the
            // author id, its rows are merged here by id instead of being skipped.
            if let day = incomingDay(from: record) { days.append(day) }
        }
        for id in deletions {
            // Another device's deletion never removes rows here. A record of this device's that
            // is gone only forgets its system fields.
            state.systemFields[id.recordName] = nil
            state.unapplied.remove(id.recordName)
        }
        guard !modifications.isEmpty || !deletions.isEmpty else { return }
        EnsembleCloudLogger.info("Listening cloud: fetched \(modifications.count) changes, \(deletions.count) deletions")
        await apply(days)
        persist()
    }

    func sent(
        saved: [CKRecord],
        deleted: [CKRecord.ID],
        failedSaves: [CKSyncEngine.Event.SentRecordZoneChanges.FailedRecordSave],
        failedDeletes: [CKRecord.ID: CKError],
        engine: CKSyncEngine
    ) async {
        for record in saved {
            let name = record.recordID.recordName
            state.confirmSaved(name, systemFields: CloudKitSupport.systemFields(of: record), sentVersion: inFlight[name])
            inFlight[name] = nil
        }
        for id in deleted { state.confirmDeleted(id.recordName) }
        var zoneMissing = false
        for failure in failedSaves {
            if await handleFailedSave(failure.record, error: failure.error, engine: engine) { zoneMissing = true }
        }
        // A record or its whole zone that is already gone is a finished delete.
        for failure in failedDeletes where failure.value.code == .unknownItem || failure.value.code == .zoneNotFound {
            state.confirmDeleted(failure.key.recordName)
        }
        // A day edited while an older save was in flight is still unsent.
        requeuePending(on: engine)
        persist()
        // One full re-scan however many records failed.
        if zoneMissing { await resetHandler?() }
        EnsembleCloudLogger.info(
            "Listening cloud: sent \(saved.count) saved, \(deleted.count) deleted, \(failedSaves.count) failed saves"
        )
    }

    func nextBatch(
        pending: [CKSyncEngine.PendingRecordZoneChange],
        engine: CKSyncEngine
    ) async -> (changes: [CKSyncEngine.PendingRecordZoneChange], records: [CKRecord.ID: CKRecord]) {
        var changes: [CKSyncEngine.PendingRecordZoneChange] = []
        var records: [CKRecord.ID: CKRecord] = [:]
        var bytes = 0
        for change in pending {
            // Count and bytes both bound a batch; what does not fit stays pending for the next one.
            if changes.count >= Self.maximumBatchSize || bytes >= Self.maximumBatchBytes { break }
            guard case .saveRecord(let id) = change else {
                changes.append(change)
                continue
            }
            let name = id.recordName
            guard let day = ListeningCloudRecord.day(ofRecordNamed: name, deviceID: deviceID),
                  let version = state.pendingSaves[name], let payloadProvider else {
                // Not an unsent day of this device's: a deleted, cleared or foreign entry.
                engine.state.remove(pendingRecordZoneChanges: [change])
                continue
            }
            let payload: Data?
            do {
                // The edit number is read before the suspension: a payload built from rows at
                // least this new must never be credited with a later edit.
                payload = try await payloadProvider(day)
            } catch {
                EnsembleCloudLogger.info("Listening cloud: a day is not ready to upload; will retry")
                continue
            }
            // A Clear while the payload was built removed the day.
            guard let current = state.pendingSaves[name] else { continue }
            guard let payload else {
                if current == version {
                    state.pendingSaves[name] = nil
                    engine.state.remove(pendingRecordZoneChanges: [change])
                    // Nothing to upload: a delete a Clear queued stays, and a record the server still
                    // holds (known by its system fields) is deleted.
                    if state.pendingDeletes.contains(name) || state.systemFields[name] != nil {
                        state.pendingDeletes.insert(name)
                        engine.state.add(pendingRecordZoneChanges: [.deleteRecord(id)])
                        if !changes.contains(.deleteRecord(id)) { changes.append(.deleteRecord(id)) }
                    }
                }
                continue
            }
            // Rows exist for the day: a day played again after a Clear is saved over its record,
            // so the delete the Clear queued goes.
            if state.pendingDeletes.remove(name) != nil {
                engine.state.remove(pendingRecordZoneChanges: [.deleteRecord(id)])
                changes.removeAll { $0 == .deleteRecord(id) }
            }
            guard payload.count <= ListeningCloudRecord.maximumPayloadBytes else {
                EnsembleCloudLogger.error("Listening cloud: a day record is too large to upload")
                if current == version {
                    state.pendingSaves[name] = nil
                    engine.state.remove(pendingRecordZoneChanges: [change])
                }
                continue
            }
            let record = state.systemFields[name].flatMap(CloudKitSupport.record(fromSystemFields:))
                ?? CKRecord(recordType: ListeningCloudRecord.recordType, recordID: id)
            record["deviceID"] = deviceID
            record["day"] = day
            record["schemaVersion"] = ListeningCloudRecord.schemaVersion
            record["payload"] = payload
            records[id] = record
            inFlight[name] = version
            bytes += payload.count
            changes.append(change)
        }
        persist()
        return (changes, records)
    }

    // MARK: - Helpers

    private static func recordID(_ name: String) -> CKRecord.ID {
        CKRecord.ID(recordName: name, zoneID: zoneID)
    }

    /// Another device's day record, or nil when it is unreadable or from a newer schema.
    private func incomingDay(from record: CKRecord) -> IncomingListeningDay? {
        guard record.recordType == ListeningCloudRecord.recordType,
              let author = record["deviceID"] as? String,
              let day = record["day"] as? String,
              let payload = record["payload"] as? Data else { return nil }
        guard (record["schemaVersion"] as? Int64 ?? 1) <= ListeningCloudRecord.schemaVersion else {
            EnsembleCloudLogger.info("Listening cloud: skipped a day written by a newer version")
            return nil
        }
        return IncomingListeningDay(recordName: record.recordID.recordName, deviceID: author, day: day, payload: payload)
    }

    /// Hands downloaded days to the handler; whatever it could not apply is retried by `fetchChanges`.
    @discardableResult
    private func apply(_ days: [IncomingListeningDay]) async -> Bool {
        guard !days.isEmpty else { return true }
        let names = Set(days.map(\.recordName))
        state.unapplied.formUnion(names)
        persist()
        guard let incomingHandler, await incomingHandler(days) else { return false }
        state.unapplied.subtract(names)
        return true
    }

    private static func isNewerSchema(_ record: CKRecord) -> Bool {
        (record["schemaVersion"] as? Int64 ?? 1) > ListeningCloudRecord.schemaVersion
    }

    /// Returns true when the zone is gone from the server, so every day must be marked again.
    private func handleFailedSave(_ record: CKRecord, error: CKError, engine: CKSyncEngine) async -> Bool {
        let name = record.recordID.recordName
        inFlight[name] = nil
        switch error.code {
        case .serverRecordChanged:
            // Normally the server's copy is an earlier save of ours. If another install shares this
            // author id it holds rows this one lacks: merge them in by row id first, so the
            // resend (built from the local rows) is a union and replaces nothing.
            guard let server = error.serverRecord else { return false }
            if Self.isNewerSchema(server) {
                // Never overwrite what this build cannot read.
                EnsembleCloudLogger.info("Listening cloud: a day was written by a newer version; keeping it")
                state.pendingSaves[name] = nil
            } else if let day = incomingDay(from: server) {
                if await apply([day]) {
                    state.systemFields[name] = CloudKitSupport.systemFields(of: server)
                } else {
                    // The server's rows are not merged in yet; resending now would replace them.
                    // The next edit of the day queues it again, after the retry applies them.
                    state.pendingSaves[name] = nil
                }
            } else {
                state.systemFields[name] = CloudKitSupport.systemFields(of: server) // unreadable: ours replaces it
            }
        case .zoneNotFound:
            EnsembleCloudLogger.info("Listening cloud: zone missing; recreating it and sending every day again")
            epoch += 1
            state.forgetServerState(keepingDeletes: false)
            engine.state.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: Self.zoneID))])
            return true
        case .unknownItem:
            state.systemFields[name] = nil
        case .networkFailure, .networkUnavailable, .serviceUnavailable, .requestRateLimited,
             .zoneBusy, .notAuthenticated, .accountTemporarilyUnavailable, .operationCancelled:
            // The engine retries these itself; the day stays pending.
            EnsembleCloudLogger.info("Listening cloud: will retry a day after \(CloudKitSupport.describe(error))")
        default:
            // Retrying a permanent failure would loop. The next edit of the day queues it again.
            state.pendingSaves[name] = nil
            EnsembleCloudLogger.error("Listening cloud: could not save a day: \(CloudKitSupport.describe(error))")
        }
        return false
    }

    private func requeuePending(on engine: CKSyncEngine) {
        let queued = Set(engine.state.pendingRecordZoneChanges)
        let wanted = state.pendingSaves.keys.map { CKSyncEngine.PendingRecordZoneChange.saveRecord(Self.recordID($0)) }
            + state.pendingDeletes.map { CKSyncEngine.PendingRecordZoneChange.deleteRecord(Self.recordID($0)) }
        let missing = wanted.filter { !queued.contains($0) }
        if !missing.isEmpty {
            engine.state.add(pendingRecordZoneChanges: missing)
        }
    }

    private func persist() {
        do {
            try JSONEncoder().encode(state).write(to: snapshotURL, options: .atomic)
        } catch {
            EnsembleCloudLogger.error("Listening cloud: could not save the local state: \(error.localizedDescription)")
        }
    }
}
