import Foundation

/// Record names and the schema version of the `EnsembleListening` zone. Each device writes one
/// `ListeningDay` record per local day, named `<deviceID>.<day>`, so a device only ever
/// writes its own records and no two devices conflict.
public enum ListeningCloudRecord {
    public static let zoneName = "EnsembleListening"
    public static let recordType = "ListeningDay"
    /// The record layout this build writes. Readers skip a newer one.
    public static let schemaVersion: Int64 = 1
    /// The largest payload one record may carry; CloudKit caps a record at 1 MB.
    static let maximumPayloadBytes = 900_000

    public static func recordName(deviceID: String, day: String) -> String {
        "\(deviceID).\(day)"
    }

    /// The day of one of this device's record names, or nil for another device's.
    static func day(ofRecordNamed name: String, deviceID: String) -> String? {
        let prefix = deviceID + "."
        return name.hasPrefix(prefix) ? String(name.dropFirst(prefix.count)) : nil
    }
}

/// Another device's day record, as downloaded.
public struct IncomingListeningDay: Equatable, Sendable {
    public let recordName: String
    public let deviceID: String
    public let day: String
    public let payload: Data

    public init(recordName: String, deviceID: String, day: String, payload: Data) {
        self.recordName = recordName
        self.deviceID = deviceID
        self.day = day
        self.payload = payload
    }
}

/// What this device knows about the listening zone, plus work it has not finished. Pure value
/// logic, persisted by `ListeningCloudStore` and tested directly.
///
/// Deletion safety: nothing here ever removes a local row. A deleted record, a deleted zone or
/// an account change only forgets server bookkeeping; the device's own days are then uploaded
/// again.
struct ListeningCloudState: Codable, Equatable {
    /// The zone has been created on the server by the shared engine.
    var zoneSaved = false
    /// Where the direct zone read (`ListeningCloudStore.fetchChanges`) stopped: an archived
    /// `CKServerChangeToken`, moved only after the days it covered were applied.
    var changeToken: Data?
    /// This device's records the server holds, with their system fields.
    var systemFields: [String: Data] = [:]
    /// This device's days with an edit the server has not confirmed. The number grows with each
    /// edit, so a save that was in flight when the day changed again does not clear it.
    var pendingSaves: [String: Int] = [:]
    /// The last edit number handed out. It never goes back, not even on Clear, so a save that was
    /// in flight across a Clear can never be mistaken for one of the edits made after it.
    var editCounter = 0
    /// This device's records to delete from the server.
    var pendingDeletes: Set<String> = []
    /// Other devices' records that were downloaded but not yet applied to the log.
    var unapplied: Set<String> = []

    init() {}

    /// Tolerant of older files: a build that ran its own engine also stored that engine's state
    /// here, which is ignored, and lacks `zoneSaved`.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        zoneSaved = try container.decodeIfPresent(Bool.self, forKey: .zoneSaved) ?? false
        changeToken = try container.decodeIfPresent(Data.self, forKey: .changeToken)
        systemFields = try container.decodeIfPresent([String: Data].self, forKey: .systemFields) ?? [:]
        pendingSaves = try container.decodeIfPresent([String: Int].self, forKey: .pendingSaves) ?? [:]
        editCounter = max(
            try container.decodeIfPresent(Int.self, forKey: .editCounter) ?? 0,
            pendingSaves.values.max() ?? 0
        )
        pendingDeletes = try container.decodeIfPresent(Set<String>.self, forKey: .pendingDeletes) ?? []
        unapplied = try container.decodeIfPresent(Set<String>.self, forKey: .unapplied) ?? []
    }

    /// Queues the day's save. It never cancels a delete a Clear queued for the record: the delete is
    /// dropped only when a save with rows is actually built for it (`ListeningCloudStore.nextBatch`),
    /// so a stale mark cannot bring back a day that was cleared.
    mutating func markDirty(_ name: String) {
        editCounter += 1
        pendingSaves[name] = editCounter
    }

    /// Clear: no day uploads any more, and every record this device has on the server goes. A
    /// day whose first save is still queued or in flight is deleted too, so it cannot land after.
    mutating func deleteAllOwn() {
        pendingDeletes.formUnion(systemFields.keys)
        pendingDeletes.formUnion(pendingSaves.keys)
        pendingSaves = [:]
    }

    /// Returns true when the day changed again while the save was in flight, so it is still unsent.
    @discardableResult
    mutating func confirmSaved(_ name: String, systemFields fields: Data, sentVersion: Int?) -> Bool {
        systemFields[name] = fields
        guard pendingSaves[name] == sentVersion else { return true }
        pendingSaves[name] = nil
        return false
    }

    mutating func confirmDeleted(_ name: String) {
        pendingDeletes.remove(name)
        systemFields[name] = nil
    }

    /// A record of this device's that the server sent back; keep it so it can be updated or deleted.
    mutating func receiveOwn(_ name: String, systemFields fields: Data) {
        guard !pendingDeletes.contains(name) else { return }
        systemFields[name] = fields
    }

    /// The server lost or replaced this device's records (account change, zone deleted). Queued
    /// deletes survive an account change, so signing back in to the account they were meant for
    /// still removes the records; a deleted zone has nothing left to delete.
    mutating func forgetServerState(keepingDeletes: Bool) {
        zoneSaved = false
        changeToken = nil
        systemFields = [:]
        if !keepingDeletes { pendingDeletes = [] }
        unapplied = []
    }
}
