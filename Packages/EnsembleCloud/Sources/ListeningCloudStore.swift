import CloudKit
import CryptoKit
import EnsembleSupport
import Foundation

/// The `EnsembleListening` zone of the private database, hosted on the settings store's engine
/// (see `CloudZoneHandler`). The store moves opaque day payloads; what a payload holds and which
/// rows it covers belong to the caller.
///
/// This device writes only its own `<deviceID>.<day>` records. Other devices' records are handed
/// to the incoming handler, and only a handler that reports success marks them applied.
///
/// Nothing is ever deleted from the zone. A Clear is one shared `cleared-at` record holding the
/// latest Clear time (the later date wins); a device that reads a later one removes its own rows
/// up to it and uploads its days again. A marker counts only when it was read from a fetched
/// record, never because a record, a zone or an answer is missing.
///
/// Nothing is sent, applied or read until the iCloud account is known and matches the one the
/// saved state belongs to; an account change forgets the server bookkeeping first.
public actor ListeningCloudStore: CloudZoneHandler {
    public static let zoneID = CKRecordZone.ID(
        zoneName: ListeningCloudRecord.zoneName,
        ownerName: CKCurrentUserDefaultName
    )

    public typealias PayloadProvider = @Sendable (_ day: String) async throws -> Data?
    public typealias IncomingHandler = @Sendable (_ days: [IncomingListeningDay]) async -> Bool
    /// A Clear later than any seen reached this device: remove local rows started at or before it.
    /// True when it was done; otherwise the marker is read again next time.
    public typealias MarkerHandler = @Sendable (_ clearedAt: Date) async -> Bool

    /// The most days one batch carries; CloudKit refuses a request over 250 records.
    private static let maximumBatchSize = 100
    /// The most payload bytes one batch holds, so a backlog never sits in memory at once.
    static let maximumBatchBytes = 4_000_000
    private static let markerRecordID = CKRecord.ID(recordName: ListeningCloudRecord.markerName, zoneID: zoneID)

    nonisolated var zoneID: CKRecordZone.ID { Self.zoneID }
    public nonisolated let isEnabled: Bool
    private let deviceID: String
    private let host: SettingsCloudStore
    private let snapshotURL: URL
    private var state = ListeningCloudState()
    private var engine: CKSyncEngine?
    private var payloadProvider: PayloadProvider?
    private var incomingHandler: IncomingHandler?
    private var markerHandler: MarkerHandler?
    private var resetHandler: (@Sendable () async -> Void)?
    /// What an upload of a day with no rows carries, so a cleared day's record empties.
    private var emptyPayload: Data?
    /// The saved state belongs to the account that is signed in now. Until then nothing is sent,
    /// applied or read.
    private var verified = false
    /// The marker failed to save for a reason a retry will not fix; it is tried again at the next start.
    private var markerParked = false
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
        // Older builds kept an engine state and queued deletes here; both are ignored and dropped
        // on the next save.
        if let data = try? Data(contentsOf: snapshotURL),
           let saved = try? JSONDecoder().decode(ListeningCloudState.self, from: data) {
            state = saved
        }
    }

    /// - Parameter payload: builds a day's payload when it is about to upload; nil means the day
    ///   has no rows. A throw leaves the day queued for the next attempt.
    /// - Parameter incoming: applies other devices' days; true when every row was applied.
    /// - Parameter marker: removes local rows up to a Clear another device made.
    /// - Parameter emptyPayload: the payload of a day with no rows.
    /// - Parameter reset: the server no longer holds this device's records (an account change or a
    ///   deleted zone), so every day this device has must be marked again.
    public func configure(
        payload: @escaping PayloadProvider,
        incoming: @escaping IncomingHandler,
        marker: @escaping MarkerHandler,
        emptyPayload: Data,
        reset: @escaping @Sendable () async -> Void
    ) {
        payloadProvider = payload
        incomingHandler = incoming
        markerHandler = marker
        self.emptyPayload = emptyPayload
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

    /// A Clear on this device: records the time as the shared marker and queues it. Nothing is
    /// deleted; this device's uploaded days are queued again, to upload without the cleared plays.
    /// Only while the iCloud account is verified: a Clear made before that stays local, and is never
    /// adopted into whatever account turns up later.
    public func saveMarker(_ date: Date) {
        guard verified else {
            EnsembleCloudLogger.info("Listening cloud: Clear kept on this device; the iCloud account is not known")
            return
        }
        state.clear(at: date)
        markKnownDaysDirty()
        engine?.state.add(pendingRecordZoneChanges: [.saveRecord(Self.markerRecordID)])
    }

    /// Sends what is queued now, for when uploads were held back (the Listening History switch).
    public func sendPending() async {
        guard verified, let engine else { return }
        try? await engine.sendChanges(CKSyncEngine.SendChangesOptions(scope: .zoneIDs([Self.zoneID])))
    }

    // MARK: - Engine

    /// Joins the shared engine, starting it if needed. Safe to call repeatedly. Does nothing until
    /// the iCloud account is known.
    public func start() async {
        guard payloadProvider != nil else { return }
        markerParked = false
        guard await verifyAccount() else { return }
        await host.register(self)
        await host.start()
    }

    /// Brings in other devices' days without waiting for a push, then retries days that were
    /// downloaded but not applied. Throws when the result is unknown; never read a throw, an empty
    /// answer or a missing zone as a deletion or a Clear.
    ///
    /// A manual `CKSyncEngine` fetch only reaches the server when the engine already knows of
    /// changes from a push, and pushes can reach the Mac up to 30 minutes late (see the settings
    /// store's `fetchChanges`). The zone's records are an open set, so rather than reading names it
    /// reads the zone's changes with its own saved token. Overlap with what the engine delivered is
    /// harmless: rows are upserted by id. Run it after the settings store's `fetchChanges`.
    public func fetchChanges() async throws {
        guard let container = host.container, await verifyAccount() else { throw CKError(.notAuthenticated) }
        guard incomingHandler != nil, markerHandler != nil, !isReading else { return }
        isReading = true
        defer { isReading = false }
        try await readZoneDirectly(container.privateCloudDatabase)
        let names = state.unapplied.sorted()
        guard !names.isEmpty else { return }
        let epochAtStart = epoch
        let batchSize = 100
        for start in stride(from: 0, to: names.count, by: batchSize) {
            let ids = names[start..<min(start + batchSize, names.count)].map(Self.recordID)
            let results = try await container.privateCloudDatabase.records(for: ids)
            guard epoch == epochAtStart else { return }
            var days: [IncomingListeningDay] = []
            for (id, result) in results {
                switch result {
                case let .success(record):
                    if let day = incomingDay(from: record) {
                        days.append(day)
                    } else {
                        state.unapplied.remove(id.recordName)
                    }
                case let .failure(error) where CloudKitSupport.code(for: error) == .unknownItem:
                    state.unapplied.remove(id.recordName)
                case .failure:
                    break
                }
            }
            await apply(days)
            guard epoch == epochAtStart else { return }
            persist()
        }
    }

    /// Reads the zone's changes since the saved token in small pages, applying each page before
    /// the token moves past it. Deletions are ignored: a missing record is never a Clear.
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
            var records: [CKRecord] = []
            var complete = true
            for (_, result) in page.modificationResultsByID {
                guard case let .success(modification) = result else { complete = false; continue }
                records.append(modification.record)
            }
            // A Clear is read before the days of its page, so the days are applied above it.
            for record in records where record.recordType == ListeningCloudRecord.markerType {
                // A Clear that could not be applied here must be read again: the token stays behind it.
                if !(await learnMarker(from: record)) { complete = false }
            }
            guard epoch == epochAtStart else { return }
            if page.deletions.contains(where: { $0.recordID == Self.markerRecordID }) { markerRecordLost() }
            guard complete else { break }
            var days: [IncomingListeningDay] = []
            for record in records {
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

    // MARK: - Account

    /// Confirms the saved state belongs to the iCloud account that is signed in. A different or
    /// unknown account resets the server bookkeeping (tokens, record tags, the marker) and marks
    /// this device's days again; local rows and the local Clear cutoff are never touched.
    /// False when the account cannot be read.
    @discardableResult
    private func verifyAccount() async -> Bool {
        if verified { return true }
        guard let container = host.container else { return false }
        let epochAtStart = epoch
        let account: String
        do {
            let user = try await container.userRecordID()
            account = SHA256.hash(data: Data(user.recordName.utf8)).map { String(format: "%02x", $0) }.joined()
        } catch {
            EnsembleCloudLogger.info("Listening cloud: iCloud account not known yet: \(CloudKitSupport.describe(error))")
            return false
        }
        guard epoch == epochAtStart else { return verified } // an account change took over
        verified = true
        if state.accountID != account {
            EnsembleCloudLogger.info("Listening cloud: new iCloud account; forgetting the server state, keeping the local log")
            epoch += 1
            let resetEpoch = epoch
            // The account is saved only after this device's days are queued again, so a quit in
            // between runs the reset again instead of leaving older days unsent.
            state.resetForAccount(nil)
            persist()
            if let engine { rejoin(engine) }
            await resetHandler?()
            guard epoch == resetEpoch else { return verified }
            state.accountID = account
            persist()
        }
        // Every verification, including the same account after a sign-out and in again, makes sure
        // the engine routes this zone here and queues its pending work.
        await registerWithHost()
        return true
    }

    private func registerWithHost() async {
        guard payloadProvider != nil else { return }
        await host.register(self)
    }

    // MARK: - CloudZoneHandler

    func engineStarted(_ engine: CKSyncEngine) async {
        self.engine = engine
        rejoin(engine)
        EnsembleCloudLogger.info("Listening cloud: joined the engine pendingSaves=\(state.pendingSaves.count)")
    }

    func zoneSaved() async {
        state.zoneSaved = true
        persist()
    }

    func zoneDeleted(engine: CKSyncEngine) async {
        EnsembleCloudLogger.info("Listening cloud: zone deleted on the server; keeping the local log")
        epoch += 1
        state.forgetServerState()
        persist()
        rejoin(engine)
        await resetHandler?()
    }

    func accountChanged(_ type: CKSyncEngine.Event.AccountChange.ChangeType, engine: CKSyncEngine) async {
        // Trust nothing until the account is read again; a different one resets the saved state.
        EnsembleCloudLogger.info("Listening cloud: iCloud account changed; keeping the local log")
        verified = false
        epoch += 1
        await verifyAccount()
    }

    func fetched(modifications: [CKRecord], deletions: [CKRecord.ID]) async {
        guard verified else { return } // the direct read brings these in once the account is known
        for record in modifications where record.recordType == ListeningCloudRecord.markerType {
            await learnMarker(from: record)
        }
        if deletions.contains(Self.markerRecordID) { markerRecordLost() }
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
            // A deletion never removes rows or moves the marker. A record of this device's that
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
        guard verified else { return }
        for record in saved {
            let name = record.recordID.recordName
            if name == ListeningCloudRecord.markerName {
                if let date = record["clearedAt"] as? Date {
                    state.confirmMarker(date, systemFields: CloudKitSupport.systemFields(of: record))
                }
            } else {
                state.confirmSaved(name, systemFields: CloudKitSupport.systemFields(of: record), sentVersion: inFlight[name])
                inFlight[name] = nil
            }
        }
        var zoneMissing = false
        for failure in failedSaves {
            if await handleFailedSave(failure.record, error: failure.error, engine: engine) { zoneMissing = true }
        }
        // A day edited while an older save was in flight is still unsent.
        requeuePending(on: engine)
        persist()
        // One full re-scan however many records failed.
        if zoneMissing { await resetHandler?() }
        EnsembleCloudLogger.info("Listening cloud: sent \(saved.count) saved, \(failedSaves.count) failed saves")
    }

    func nextBatch(
        pending: [CKSyncEngine.PendingRecordZoneChange],
        engine: CKSyncEngine
    ) async -> (changes: [CKSyncEngine.PendingRecordZoneChange], records: [CKRecord.ID: CKRecord]) {
        guard verified else { return ([], [:]) }
        var changes: [CKSyncEngine.PendingRecordZoneChange] = []
        var records: [CKRecord.ID: CKRecord] = [:]
        var bytes = 0
        for change in pending {
            // Count and bytes both bound a batch; what does not fit stays pending for the next one.
            if changes.count >= Self.maximumBatchSize || bytes >= Self.maximumBatchBytes { break }
            guard case .saveRecord(let id) = change else {
                // Nothing in this zone is ever deleted.
                engine.state.remove(pendingRecordZoneChanges: [change])
                continue
            }
            let name = id.recordName
            if name == ListeningCloudRecord.markerName {
                guard state.markerPending, let marker = state.marker else {
                    engine.state.remove(pendingRecordZoneChanges: [change])
                    continue
                }
                let record = state.systemFields[name].flatMap(CloudKitSupport.record(fromSystemFields:))
                    ?? CKRecord(recordType: ListeningCloudRecord.markerType, recordID: id)
                record["clearedAt"] = marker
                record["schemaVersion"] = ListeningCloudRecord.schemaVersion
                records[id] = record
                changes.append(change)
                continue
            }
            guard let day = ListeningCloudRecord.day(ofRecordNamed: name, deviceID: deviceID),
                  let version = state.pendingSaves[name], let payloadProvider else {
                // Not an unsent day of this device's.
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
            // A change of account, a Clear or a newer edit while the payload was built makes it stale:
            // the day stays queued and is built again.
            guard verified, state.pendingSaves[name] == version else { continue }
            let current = version
            // A day with no rows empties a record the server holds; with none held there is nothing to send.
            guard let body = payload ?? (state.systemFields[name] != nil ? emptyPayload : nil) else {
                if current == version {
                    state.pendingSaves[name] = nil
                    engine.state.remove(pendingRecordZoneChanges: [change])
                }
                continue
            }
            guard body.count <= ListeningCloudRecord.maximumPayloadBytes else {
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
            record["payload"] = body
            records[id] = record
            inFlight[name] = version
            bytes += body.count
            changes.append(change)
        }
        persist()
        return (changes, records)
    }

    // MARK: - Helpers

    private static func recordID(_ name: String) -> CKRecord.ID {
        CKRecord.ID(recordName: name, zoneID: zoneID)
    }

    /// The date of a canonical marker record (this zone, the fixed name and type, a supported schema);
    /// nil for anything else.
    static func clearedAt(in record: CKRecord) -> Date? {
        guard record.recordID == markerRecordID,
              record.recordType == ListeningCloudRecord.markerType,
              (record["schemaVersion"] as? Int64 ?? 1) <= ListeningCloudRecord.schemaVersion else { return nil }
        return record["clearedAt"] as? Date
    }

    /// Learns the shared Clear time from a fetched marker record. A later date than any seen makes
    /// the local log clear up to it first and is remembered after, so an interrupted clear is
    /// repeated by the next read. This device's uploaded days are queued again either way. False
    /// when a Clear could not be applied here, so a reader must not move past this record.
    @discardableResult
    private func learnMarker(from record: CKRecord) async -> Bool {
        guard let date = Self.clearedAt(in: record) else {
            EnsembleCloudLogger.info("Listening cloud: ignored a marker record that is not the Clear marker")
            return true
        }
        guard let markerHandler else { return false }
        let epochAtStart = epoch
        if date > (state.marker ?? .distantPast) {
            EnsembleCloudLogger.info("Listening cloud: another device cleared the listening history")
            guard await markerHandler(date) else { return false }
            guard epoch == epochAtStart else { return true }
            markKnownDaysDirty()
        }
        state.receiveMarker(date, systemFields: CloudKitSupport.systemFields(of: record))
        persist()
        if state.markerPending { engine?.state.add(pendingRecordZoneChanges: [.saveRecord(Self.markerRecordID)]) }
        return true
    }

    /// The marker record is gone from the server while this device still knows it: send it again.
    private func markerRecordLost() {
        guard state.marker != nil else { return }
        state.systemFields[ListeningCloudRecord.markerName] = nil
        state.markerPending = true
        persist()
        engine?.state.add(pendingRecordZoneChanges: [.saveRecord(Self.markerRecordID)])
    }

    /// Queues every day of this device's that the server holds or that still waits to upload, so a
    /// Clear is followed by uploads without the cleared plays: a save already built or in flight is
    /// replaced by a newer edit number, and an emptied day uploads an empty record.
    private func markKnownDaysDirty() {
        let names = Set(state.systemFields.keys).union(state.pendingSaves.keys).filter {
            ListeningCloudRecord.day(ofRecordNamed: $0, deviceID: deviceID) != nil
        }
        names.forEach { state.markDirty($0) }
        persist()
        engine?.state.add(pendingRecordZoneChanges: names.map { .saveRecord(Self.recordID($0)) })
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
        let isMarker = name == ListeningCloudRecord.markerName
        switch error.code {
        case .serverRecordChanged:
            guard let server = error.serverRecord else { return false }
            if isMarker {
                // The later of the two dates wins: learn the server's, and resend ours only if it is later.
                await learnMarker(from: server)
            } else if Self.isNewerSchema(server) {
                // Never overwrite what this build cannot read.
                EnsembleCloudLogger.info("Listening cloud: a day was written by a newer version; keeping it")
                state.pendingSaves[name] = nil
            } else if let day = incomingDay(from: server) {
                // Normally the server's copy is an earlier save of ours. If another install shares this
                // author id it holds rows this one lacks: merge them in by row id first, so the
                // resend (built from the local rows) is a union and replaces nothing.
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
            state.forgetServerState()
            engine.state.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: Self.zoneID))])
            return true
        case .unknownItem:
            state.systemFields[name] = nil
        case .networkFailure, .networkUnavailable, .serviceUnavailable, .requestRateLimited,
             .zoneBusy, .notAuthenticated, .accountTemporarilyUnavailable, .operationCancelled:
            // The engine retries these itself; the day stays pending.
            EnsembleCloudLogger.info("Listening cloud: will retry a save after \(CloudKitSupport.describe(error))")
        default:
            // Retrying a permanent failure would loop. The next edit of a day queues it again, and
            // the marker is tried again at the next start.
            if isMarker { markerParked = true } else { state.pendingSaves[name] = nil }
            EnsembleCloudLogger.error("Listening cloud: could not save a record: \(CloudKitSupport.describe(error))")
        }
        return false
    }

    /// Puts the zone, the unsent days and an unsent marker back on the engine's queue, and drops
    /// deletes queued by an older build.
    private func rejoin(_ engine: CKSyncEngine) {
        let legacy = engine.state.pendingRecordZoneChanges.filter {
            if case .deleteRecord(let id) = $0 { return id.zoneID == Self.zoneID }
            return false
        }
        if !legacy.isEmpty { engine.state.remove(pendingRecordZoneChanges: legacy) }
        requeuePending(on: engine)
        // The zone is new to an install whose engine already had state: ask for it once.
        if !state.zoneSaved {
            engine.state.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: Self.zoneID))])
        }
    }

    private func requeuePending(on engine: CKSyncEngine) {
        let queued = Set(engine.state.pendingRecordZoneChanges)
        var wanted = state.pendingSaves.keys.map { CKSyncEngine.PendingRecordZoneChange.saveRecord(Self.recordID($0)) }
        if state.markerPending, !markerParked { wanted.append(.saveRecord(Self.markerRecordID)) }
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
