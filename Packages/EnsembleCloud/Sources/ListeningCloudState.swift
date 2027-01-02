import Foundation

/// Record names and the schema version of the `EnsembleListening` zone. Each device writes one
/// `ListeningDay` record per day, named `<deviceID>.<day>`, so a device only ever writes its own
/// day records and no two devices conflict. One shared `ListeningCleared` record, named
/// `cleared-at`, holds the time of the latest Clear on any device; the later date always wins.
public enum ListeningCloudRecord {
    public static let zoneName = "EnsembleListening"
    public static let recordType = "ListeningDay"
    public static let markerType = "ListeningCleared"
    public static let markerName = "cleared-at"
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
/// Nothing here ever removes a local row, and nothing is ever deleted from the server. A deleted
/// record, a deleted zone or an account change only forgets server bookkeeping; the device's own
/// days are then uploaded again.
struct ListeningCloudState: Codable, Equatable {
    /// The iCloud account this state belongs to (a hash of its user record name); nil until known.
    var accountID: String?
    /// The zone has been created on the server by the shared engine.
    var zoneSaved = false
    /// Where the direct zone read (`ListeningCloudStore.fetchChanges`) stopped: an archived
    /// `CKServerChangeToken`, moved only after the days it covered were applied.
    var changeToken: Data?
    /// This device's records the server holds, with their system fields (the marker's too).
    var systemFields: [String: Data] = [:]
    /// This device's days with an edit the server has not confirmed. The number grows with each
    /// edit, so a save that was in flight when the day changed again does not clear it.
    var pendingSaves: [String: Int] = [:]
    /// The last edit number handed out. It never goes back, so a save in flight can never be
    /// mistaken for a later edit of the same day.
    var editCounter = 0
    /// Other devices' records that were downloaded but not yet applied to the log.
    var unapplied: Set<String> = []
    var uploadsAwaitingMerge: Set<String> = []
    /// The latest Clear time known, as the server stores it (before any clamping to now). It only
    /// moves forward.
    var marker: Date?
    /// The marker holds a value the server may not have.
    var markerPending = false

    init() {}

    /// Tolerant of older files: unknown keys (a build that ran its own engine, or queued deletes,
    /// which no longer exist) are ignored and missing ones take their defaults.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        accountID = try container.decodeIfPresent(String.self, forKey: .accountID)
        zoneSaved = try container.decodeIfPresent(Bool.self, forKey: .zoneSaved) ?? false
        changeToken = try container.decodeIfPresent(Data.self, forKey: .changeToken)
        systemFields = try container.decodeIfPresent([String: Data].self, forKey: .systemFields) ?? [:]
        pendingSaves = try container.decodeIfPresent([String: Int].self, forKey: .pendingSaves) ?? [:]
        editCounter = max(
            try container.decodeIfPresent(Int.self, forKey: .editCounter) ?? 0,
            pendingSaves.values.max() ?? 0
        )
        unapplied = try container.decodeIfPresent(Set<String>.self, forKey: .unapplied) ?? []
        if let waiting = try container.decodeIfPresent(Set<String>.self, forKey: .uploadsAwaitingMerge) {
            uploadsAwaitingMerge = waiting
        } else {
            let daysWithUnprovenMerge = Set(systemFields.keys).subtracting([ListeningCloudRecord.markerName])
            uploadsAwaitingMerge = unapplied.intersection(daysWithUnprovenMerge)
            unapplied.formUnion(daysWithUnprovenMerge)
        }
        marker = try container.decodeIfPresent(Date.self, forKey: .marker)
        markerPending = try container.decodeIfPresent(Bool.self, forKey: .markerPending) ?? false
    }

    mutating func markDirty(_ name: String) {
        editCounter += 1
        pendingSaves[name] = editCounter
    }

    /// Returns true when the day changed again while the save was in flight, so it is still unsent.
    @discardableResult
    mutating func confirmSaved(_ name: String, systemFields fields: Data, sentVersion: Int?) -> Bool {
        systemFields[name] = fields
        guard pendingSaves[name] == sentVersion else { return true }
        pendingSaves[name] = nil
        return false
    }

    mutating func holdUploadUntilMerged(_ name: String) {
        pendingSaves[name] = nil
        unapplied.insert(name)
        uploadsAwaitingMerge.insert(name)
    }

    mutating func settle(_ names: Set<String>) -> Set<String> {
        unapplied.subtract(names)
        defer { uploadsAwaitingMerge.subtract(names) }
        return uploadsAwaitingMerge.intersection(names)
    }

    func fieldsAllowingReplacement(_ name: String) -> Data? {
        unapplied.contains(name) ? nil : systemFields[name]
    }

    func serverHolds(_ name: String) -> Bool {
        systemFields[name] != nil || unapplied.contains(name)
    }

    // MARK: Marker

    /// Merges a marker date seen on the server or made by a Clear. The later date wins, so it only
    /// moves forward. Returns true when the known marker moved.
    @discardableResult
    mutating func raiseMarker(_ date: Date) -> Bool {
        guard marker.map({ date > $0 }) ?? true else { return false }
        marker = date
        return true
    }

    /// A Clear on this device: raise the marker and queue it for the server.
    mutating func clear(at date: Date) {
        if raiseMarker(date) { markerPending = true }
    }

    /// The server's copy of the marker, from a fetch or a save conflict: raise ours to it, and keep
    /// the marker pending only if ours is still later. Returns true when the known marker moved.
    @discardableResult
    mutating func receiveMarker(_ serverDate: Date, systemFields fields: Data?) -> Bool {
        if let fields { systemFields[ListeningCloudRecord.markerName] = fields }
        let moved = raiseMarker(serverDate)
        markerPending = marker.map { $0 > serverDate } ?? false
        return moved
    }

    /// The server took our marker. It is settled unless a later Clear raised it meanwhile.
    mutating func confirmMarker(_ saved: Date, systemFields fields: Data) {
        systemFields[ListeningCloudRecord.markerName] = fields
        if marker == saved { markerPending = false }
    }

    // MARK: Resets

    /// The zone was lost on the server. Local rows are untouched; the known marker is sent again.
    mutating func forgetServerState() {
        zoneSaved = false
        changeToken = nil
        systemFields = [:]
        unapplied = []
        uploadsAwaitingMerge = []
        markerPending = marker != nil
    }

    /// This state belongs to another iCloud account, or to none that is known: nothing derived from
    /// it (tokens, record tags, the marker, an unsent marker) is trusted or sent. Local rows and the
    /// local cutoff are untouched, and the device's own days still wait to upload.
    mutating func resetForAccount(_ id: String?) {
        forgetServerState()
        marker = nil
        markerPending = false
        accountID = id
    }
}
