import CloudKit
import EnsembleSupport
import Foundation

/// Syncs the `EnsembleListening` zone of the private database with `CKSyncEngine`, beside the
/// settings zone and on the same pattern. The store moves opaque day payloads; what a payload holds
/// and which rows it covers belong to the caller.
///
/// This device writes only its own `<deviceID>.<day>` records. Other devices' records are handed
/// to the incoming handler, and only a handler that reports success marks them applied.
public actor ListeningCloudStore: CKSyncEngineDelegate {
    public static let zoneID = CKRecordZone.ID(
        zoneName: ListeningCloudRecord.zoneName,
        ownerName: CKCurrentUserDefaultName
    )

    public typealias PayloadProvider = @Sendable (_ day: String) async throws -> Data?
    public typealias IncomingHandler = @Sendable (_ days: [IncomingListeningDay]) async -> Bool

    public let isEnabled: Bool
    private let deviceID: String
    private let container: CKContainer?
    private let snapshotURL: URL
    private var state = ListeningCloudState()
    private var engine: CKSyncEngine?
    private var payloadProvider: PayloadProvider?
    private var incomingHandler: IncomingHandler?
    private var resetHandler: (@Sendable () async -> Void)?
    /// The edit number each save carried when it was built, to tell a stale confirmation.
    private var inFlight: [String: Int] = [:]

    /// - Parameter isEnabled: false when the build lacks the container entitlement.
    public init(
        deviceID: String,
        containerIdentifier: String = "iCloud.com.videogorl.ensemble",
        directory: URL = SettingsCloudStore.defaultDirectory,
        isEnabled: Bool = true
    ) {
        self.deviceID = deviceID
        self.isEnabled = isEnabled
        container = isEnabled ? CKContainer(identifier: containerIdentifier) : nil
        snapshotURL = directory.appendingPathComponent("listening-cloud.json")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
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
        // A day played again after a Clear is saved over its record instead of deleted.
        engine?.state.remove(pendingRecordZoneChanges: names.map { .deleteRecord(Self.recordID($0)) })
        engine?.state.add(pendingRecordZoneChanges: names.map { .saveRecord(Self.recordID($0)) })
    }

    /// Deletes every record this device has in the zone and cancels its unsent days. Other devices'
    /// records are never touched. Deletions the server cannot take now stay queued.
    public func deleteOwnRecords() {
        state.deleteAllOwn()
        persist()
        guard let engine else { return }
        let unsent = engine.state.pendingRecordZoneChanges.filter {
            if case .saveRecord = $0 { return true }
            return false
        }
        engine.state.remove(pendingRecordZoneChanges: unsent)
        engine.state.add(pendingRecordZoneChanges: state.pendingDeletes.map { .deleteRecord(Self.recordID($0)) })
    }

    // MARK: - Engine

    /// Creates the engine on first use. Safe to call repeatedly.
    public func start() {
        guard engine == nil, let container, payloadProvider != nil else { return }
        let serialization = state.engineState.flatMap {
            try? JSONDecoder().decode(CKSyncEngine.State.Serialization.self, from: $0)
        }
        let configuration = CKSyncEngine.Configuration(
            database: container.privateCloudDatabase,
            stateSerialization: serialization,
            delegate: self
        )
        let engine = CKSyncEngine(configuration)
        self.engine = engine
        if serialization == nil {
            engine.state.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: Self.zoneID))])
        }
        requeuePending(on: engine)
        EnsembleCloudLogger.info(
            "Listening cloud: engine started savedState=\(serialization != nil) pendingSaves=\(state.pendingSaves.count) pendingDeletes=\(state.pendingDeletes.count)"
        )
    }

    /// Fetches zone changes, then retries records that were downloaded but not applied. Throws when
    /// the result is unknown; callers must not treat a throw as "no records".
    public func fetchChanges() async throws {
        start()
        guard let engine, let container else { throw CKError(.notAuthenticated) }
        try await engine.fetchChanges()
        let names = state.unapplied
        guard !names.isEmpty else { return }
        let results = try await container.privateCloudDatabase.records(for: names.map(Self.recordID))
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

    public func handleEvent(_ event: CKSyncEngine.Event, syncEngine: CKSyncEngine) async {
        switch event {
        case .stateUpdate(let update):
            state.engineState = try? JSONEncoder().encode(update.stateSerialization)
            persist()
        case .accountChange(let change):
            switch change.changeType {
            case .signIn, .switchAccounts:
                // A different account has none of this device's records; send every day again.
                EnsembleCloudLogger.info("Listening cloud: iCloud account signed in or switched")
                state.forgetServerState()
                persist()
                requeuePending(on: syncEngine)
                await resetHandler?()
            case .signOut:
                EnsembleCloudLogger.info("Listening cloud: iCloud account signed out; keeping the local log")
                state.forgetServerState()
                persist()
            @unknown default:
                break
            }
        case .fetchedDatabaseChanges(let changes):
            if changes.deletions.contains(where: { $0.zoneID == Self.zoneID }) {
                EnsembleCloudLogger.info("Listening cloud: zone deleted on the server; keeping the local log")
                state.forgetServerState()
                persist()
                syncEngine.state.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: Self.zoneID))])
                await resetHandler?()
            }
        case .fetchedRecordZoneChanges(let changes):
            var days: [IncomingListeningDay] = []
            for modification in changes.modifications where modification.record.recordID.zoneID == Self.zoneID {
                let record = modification.record
                if ListeningCloudRecord.day(ofRecordNamed: record.recordID.recordName, deviceID: deviceID) != nil {
                    state.receiveOwn(record.recordID.recordName, systemFields: CloudKitSupport.systemFields(of: record))
                } else if let day = incomingDay(from: record) {
                    days.append(day)
                }
            }
            for deletion in changes.deletions where deletion.recordID.zoneID == Self.zoneID {
                // Another device's deletion never removes rows here. A record of this device's that
                // is gone only forgets its system fields.
                state.systemFields[deletion.recordID.recordName] = nil
                state.unapplied.remove(deletion.recordID.recordName)
            }
            EnsembleCloudLogger.info("Listening cloud: fetched \(changes.modifications.count) changes, \(changes.deletions.count) deletions")
            await apply(days)
            persist()
        case .sentRecordZoneChanges(let sent):
            for record in sent.savedRecords {
                let name = record.recordID.recordName
                state.confirmSaved(name, systemFields: CloudKitSupport.systemFields(of: record), sentVersion: inFlight[name])
                inFlight[name] = nil
            }
            for id in sent.deletedRecordIDs { state.confirmDeleted(id.recordName) }
            for failure in sent.failedRecordSaves {
                await handleFailedSave(failure.record, error: failure.error, engine: syncEngine)
            }
            for failure in sent.failedRecordDeletes where failure.value.code == .unknownItem {
                state.confirmDeleted(failure.key.recordName)
            }
            // A day edited while an older save was in flight is still unsent.
            requeuePending(on: syncEngine)
            persist()
            EnsembleCloudLogger.info(
                "Listening cloud: sent \(sent.savedRecords.count) saved, \(sent.deletedRecordIDs.count) deleted, \(sent.failedRecordSaves.count) failed saves"
            )
        case .sentDatabaseChanges(let sent):
            for failure in sent.failedZoneSaves {
                EnsembleCloudLogger.error("Listening cloud: zone save failed: \(CloudKitSupport.describe(failure.error))")
            }
        case .didFetchRecordZoneChanges(let fetch):
            if let error = fetch.error {
                EnsembleCloudLogger.error("Listening cloud: zone fetch failed: \(CloudKitSupport.describe(error))")
            }
        case .willFetchChanges, .didFetchChanges, .willFetchRecordZoneChanges, .willSendChanges, .didSendChanges:
            break
        @unknown default:
            break
        }
    }

    public func nextRecordZoneChangeBatch(
        _ context: CKSyncEngine.SendChangesContext,
        syncEngine: CKSyncEngine
    ) async -> CKSyncEngine.RecordZoneChangeBatch? {
        var changes = syncEngine.state.pendingRecordZoneChanges.filter { context.options.scope.contains($0) }
        var records: [CKRecord.ID: CKRecord] = [:]
        var deferred: Set<CKSyncEngine.PendingRecordZoneChange> = []
        for case .saveRecord(let id) in changes {
            let name = id.recordName
            guard let day = ListeningCloudRecord.day(ofRecordNamed: name, deviceID: deviceID),
                  state.pendingSaves[name] != nil, let payloadProvider else {
                // Not an unsent day of this device's: a deleted, cleared or foreign entry.
                syncEngine.state.remove(pendingRecordZoneChanges: [.saveRecord(id)])
                deferred.insert(.saveRecord(id))
                continue
            }
            let payload: Data?
            do {
                payload = try await payloadProvider(day)
            } catch {
                EnsembleCloudLogger.error("Listening cloud: could not read a day to upload; will retry")
                deferred.insert(.saveRecord(id))
                continue
            }
            guard let payload, payload.count <= ListeningCloudRecord.maximumPayloadBytes else {
                if payload != nil { EnsembleCloudLogger.error("Listening cloud: a day is too large to upload") }
                state.pendingSaves[name] = nil
                syncEngine.state.remove(pendingRecordZoneChanges: [.saveRecord(id)])
                deferred.insert(.saveRecord(id))
                continue
            }
            let record = state.systemFields[name].flatMap(CloudKitSupport.record(fromSystemFields:))
                ?? CKRecord(recordType: ListeningCloudRecord.recordType, recordID: id)
            record["deviceID"] = deviceID
            record["day"] = day
            record["schemaVersion"] = ListeningCloudRecord.schemaVersion
            record["payload"] = payload
            records[id] = record
            inFlight[name] = state.pendingSaves[name]
        }
        persist()
        changes.removeAll { deferred.contains($0) }
        guard !changes.isEmpty else { return nil }
        let built = records
        return await CKSyncEngine.RecordZoneChangeBatch(pendingChanges: changes) { built[$0] }
    }

    // MARK: - Helpers

    private static func recordID(_ name: String) -> CKRecord.ID {
        CKRecord.ID(recordName: name, zoneID: zoneID)
    }

    /// Another device's day record, or nil when it is unreadable or from a newer schema.
    private func incomingDay(from record: CKRecord) -> IncomingListeningDay? {
        guard record.recordType == ListeningCloudRecord.recordType,
              let author = record["deviceID"] as? String, author != deviceID,
              let day = record["day"] as? String,
              let payload = record["payload"] as? Data else { return nil }
        guard (record["schemaVersion"] as? Int64 ?? 1) <= ListeningCloudRecord.schemaVersion else {
            EnsembleCloudLogger.info("Listening cloud: skipped a day written by a newer version")
            return nil
        }
        return IncomingListeningDay(recordName: record.recordID.recordName, deviceID: author, day: day, payload: payload)
    }

    /// Hands downloaded days to the handler; whatever it could not apply is retried by `fetchChanges`.
    private func apply(_ days: [IncomingListeningDay]) async {
        guard !days.isEmpty else { return }
        let names = Set(days.map(\.recordName))
        state.unapplied.formUnion(names)
        persist()
        if let incomingHandler, await incomingHandler(days) {
            state.unapplied.subtract(names)
        }
    }

    private func handleFailedSave(_ record: CKRecord, error: CKError, engine: CKSyncEngine) async {
        let name = record.recordID.recordName
        inFlight[name] = nil
        switch error.code {
        case .serverRecordChanged:
            // Only this device writes the record, so the server's copy is an earlier save of ours.
            if let server = error.serverRecord {
                state.systemFields[name] = CloudKitSupport.systemFields(of: server)
            }
        case .zoneNotFound:
            EnsembleCloudLogger.info("Listening cloud: zone missing; recreating it and sending every day again")
            state.forgetServerState()
            engine.state.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: Self.zoneID))])
            await resetHandler?()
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
