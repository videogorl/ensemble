import CloudKit

/// One zone's share of the private database's single `CKSyncEngine`.
///
/// Apple: "When using CloudKit's production environment, don't create multiple sync engines that
/// target the same database" (`CKSyncEngine.Configuration.database`). So `SettingsCloudStore`
/// owns the engine, its serialized state, account-change handling and scheduling, and routes
/// each event to the handler of the zone it belongs to. Zones nobody hosts are ignored: the
/// engine never sends to, deletes or repairs them.
protocol CloudZoneHandler: Sendable {
    var zoneID: CKRecordZone.ID { get }
    /// The engine exists (or already did when the handler was registered).
    func engineStarted(_ engine: CKSyncEngine) async
    /// The zone's server copy was saved (created) by the engine.
    func zoneSaved() async
    /// The zone was deleted on the server.
    func zoneDeleted(engine: CKSyncEngine) async
    func accountChanged(_ type: CKSyncEngine.Event.AccountChange.ChangeType, engine: CKSyncEngine) async
    /// Records fetched from this zone.
    func fetched(modifications: [CKRecord], deletions: [CKRecord.ID]) async
    /// The outcome of a send, restricted to this zone's records.
    func sent(
        saved: [CKRecord],
        deleted: [CKRecord.ID],
        failedSaves: [CKSyncEngine.Event.SentRecordZoneChanges.FailedRecordSave],
        failedDeletes: [CKRecord.ID: CKError],
        engine: CKSyncEngine
    ) async
    /// The part of the next batch that belongs to this zone: its pending changes it will send now,
    /// and the records for its saves. Anything left out stays pending.
    func nextBatch(
        pending: [CKSyncEngine.PendingRecordZoneChange],
        engine: CKSyncEngine
    ) async -> (changes: [CKSyncEngine.PendingRecordZoneChange], records: [CKRecord.ID: CKRecord])
}
