import EnsembleDomain
import EnsembleSupport
import Foundation
import OSLog

/// Record names, types and the schema version of the `EnsembleSettings` zone.
public enum SettingsCloudRecord {
    public static let zoneName = "EnsembleSettings"
    public static let profileName = "currentUserProfile"
    public static let hiddenMediaName = "currentHiddenMediaState"
    public static let sharedPlaylistPersonalName = "sharedPlaylistPersonal"
    public static let settingRecordType = "SyncedSetting"
    public static let profileRecordType = "UserProfile"
    public static let hiddenMediaRecordType = "HiddenMediaState"
    /// The `SyncedSetting` schema this build writes. Readers reject a newer one.
    public static let schemaVersion: Int64 = 1

    /// One `SyncedSetting` record per existing key-value key.
    public static let settingNames: Set<String> = [
        EnsembleKVSKey.accentColor,
        EnsembleKVSKey.nowPlayingActions,
        EnsembleKVSKey.nowPlayingBackdrop,
        EnsembleKVSKey.swipeLayout,
        EnsembleKVSKey.pins,
        EnsembleKVSKey.libraryFlags,
        EnsembleKVSKey.mergingPreferences,
    ]

    static func recordType(for name: String) -> String? {
        if settingNames.contains(name) || name == sharedPlaylistPersonalName { return settingRecordType }
        switch name {
        case profileName: return profileRecordType
        case hiddenMediaName: return hiddenMediaRecordType
        default: return nil
        }
    }

    static func isReadable(_ value: SettingsCloudValue, for name: String) -> Bool {
        guard let expected = recordType(for: name) else { return true }
        switch value {
        case let .setting(payload, _):
            return expected == settingRecordType
                && (name != sharedPlaylistPersonalName || SharedPlaylistPersonalEntry.decoded(from: payload) != nil)
        case .profile: return expected == profileRecordType
        case .hiddenMedia: return expected == hiddenMediaRecordType
        }
    }
}

/// The value of one record in the settings zone, in the record's own field shapes.
public enum SettingsCloudValue: Codable, Equatable, Sendable {
    /// `SyncedSetting`: the same string or JSON the key-value store holds.
    case setting(payload: String, modifiedAt: Date)
    /// `UserProfile`. The image itself lives in a file next to the store's snapshot.
    case profile(displayName: String?, lastModified: Date, hasImage: Bool)
    /// `HiddenMediaState`.
    case hiddenMedia([HiddenMediaMutation])
}

/// The zone as this device last knew it, plus edits it has not yet sent.
/// Pure value logic, persisted by `SettingsCloudStore` and tested directly.
///
/// Deletion safety: nothing here ever removes a local value. A deleted record,
/// a deleted zone or an account change only forgets server bookkeeping, so the
/// record reads as missing ("not migrated yet") and is seeded again.
struct SettingsCloudState: Codable, Equatable {
    struct Entry: Codable, Equatable {
        var value: SettingsCloudValue?
        /// `CKRecord.encodeSystemFields` archive; nil until the server has the record.
        var systemFields: Data?
        /// The server holds a newer schema; this build neither applies nor overwrites it.
        var isNewerSchema = false
        var isServerUnreadable: Bool?
    }

    var entries: [String: Entry] = [:]
    /// Names with a local value the server has not confirmed. Kept by the app
    /// because the engine's own queue can lose an edit on a quick exit.
    var pending: Set<String> = []
    var engineState: Data?
    var personalOwner: String?

    func value(for name: String) -> SettingsCloudValue? {
        entries[name]?.value
    }

    /// True when the server has the record or this device has queued it.
    func hasRecord(_ name: String) -> Bool {
        entries[name]?.systemFields != nil || entries[name]?.isNewerSchema == true
            || entries[name]?.isServerUnreadable == true || pending.contains(name)
    }

    func valueToSend(_ name: String) -> SettingsCloudValue? {
        guard pending.contains(name), let entry = entries[name], !entry.isNewerSchema, entry.isServerUnreadable != true
        else { return nil }
        return entry.value
    }

    /// Records a local edit. Returns false when the server's schema is newer.
    mutating func saveLocal(_ value: SettingsCloudValue, for name: String) -> Bool {
        guard entries[name]?.isNewerSchema != true else { return false }
        entries[name, default: Entry()].value = value
        pending.insert(name)
        return true
    }

    /// Applies a fetched or conflicting server record. A pending local edit is
    /// merged with it and stays pending unless the merge equals the server value.
    /// Returns true when the local value changed and should be applied.
    mutating func receive(
        _ server: SettingsCloudValue?,
        isNewerSchema: Bool,
        systemFields: Data,
        for name: String
    ) -> Bool {
        guard isNewerSchema || server.map({ SettingsCloudRecord.isReadable($0, for: name) }) == true else {
            entries[name, default: Entry()].isServerUnreadable = true
            return false
        }
        var entry = entries[name, default: Entry()]
        entry.systemFields = systemFields
        entry.isNewerSchema = isNewerSchema
        entry.isServerUnreadable = nil
        defer { entries[name] = entry }

        guard !isNewerSchema, let server else {
            pending.remove(name)
            return false
        }

        guard pending.contains(name) || name == SettingsCloudRecord.sharedPlaylistPersonalName, let local = entry.value
        else {
            let changed = entry.value != server
            entry.value = server
            return changed
        }
        let resolved = SettingsCloudMerge.resolve(name: name, local: local, server: server)
        entry.value = resolved
        if resolved == server {
            pending.remove(name)
        }
        return resolved != local
    }

    /// The server saved `saved`. The edit is confirmed only if nothing changed since.
    mutating func confirmSaved(_ saved: SettingsCloudValue?, systemFields: Data, for name: String) {
        entries[name, default: Entry()].systemFields = systemFields
        if entries[name]?.value == saved {
            pending.remove(name)
        }
    }

    /// The server no longer has this record. Keep the value; it reads as missing.
    mutating func forgetServerRecord(_ name: String) {
        entries[name]?.systemFields = nil
        entries[name]?.isNewerSchema = false
        entries[name]?.isServerUnreadable = nil
    }

    /// The zone is gone or the account changed. Keep every value.
    mutating func forgetServerState(dropPending: Bool) {
        for name in entries.keys {
            forgetServerRecord(name)
        }
        if dropPending {
            pending.removeAll()
        }
    }

    mutating func forgetAccountValues() -> Bool {
        pending.remove(SettingsCloudRecord.sharedPlaylistPersonalName)
        return entries.removeValue(forKey: SettingsCloudRecord.sharedPlaylistPersonalName) != nil
    }

    mutating func adoptPersonalOwner(_ user: String?) -> Bool {
        defer { personalOwner = user }
        guard personalOwner != user else { return false }
        return forgetAccountValues()
    }
}

/// Conflict rules. Library flags and hidden media merge per entry with their
/// existing functions; everything else is last writer wins, server on a tie.
enum SettingsCloudMerge {
    static func resolve(
        name: String,
        local: SettingsCloudValue,
        server: SettingsCloudValue
    ) -> SettingsCloudValue {
        switch (local, server) {
        case let (.setting(localPayload, localDate), .setting(serverPayload, serverDate)):
            if name == EnsembleKVSKey.libraryFlags,
               let localEntries = EnsembleLibraryFlagPolicy.decodedEntries(from: Data(localPayload.utf8)),
               let serverEntries = EnsembleLibraryFlagPolicy.decodedEntries(from: Data(serverPayload.utf8)) {
                let merged = EnsembleLibraryFlagPolicy.merged(local: localEntries, remote: serverEntries)
                if merged == serverEntries { return server }
                if merged == localEntries { return local }
                guard let payload = encodedLibraryFlags(merged) else { return server }
                return .setting(payload: payload, modifiedAt: max(localDate, serverDate))
            }
            if name == SettingsCloudRecord.sharedPlaylistPersonalName {
                guard let serverEntries = SharedPlaylistPersonalEntry.decoded(from: serverPayload) else { return local }
                guard let localEntries = SharedPlaylistPersonalEntry.decoded(from: localPayload) else { return server }
                let merged = SharedPlaylistPersonalEntry.merged(localEntries, serverEntries)
                if merged == serverEntries { return server }
                if merged == localEntries { return local }
                guard let payload = SharedPlaylistPersonalEntry.payload(merged) else { return server }
                return .setting(payload: payload, modifiedAt: max(localDate, serverDate))
            }
            return localDate > serverDate ? local : server
        case let (.hiddenMedia(localMutations), .hiddenMedia(serverMutations)):
            let merged = HiddenMediaMutation.merged(localMutations, serverMutations)
            if merged == HiddenMediaMutation.merged(serverMutations, []) { return server }
            return .hiddenMedia(merged)
        case let (.profile(_, localDate, _), .profile(_, serverDate, _)):
            return localDate > serverDate ? local : server
        default:
            return server
        }
    }

    /// The same sorted-key encoding `AccountManager.exportLibraryFlags` writes.
    static func encodedLibraryFlags(_ entries: [String: EnsembleLibraryFlagEntry]) -> String? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let sorted = entries.values.sorted { $0.key < $1.key }
        return (try? encoder.encode(sorted)).map { String(decoding: $0, as: UTF8.self) }
    }
}

/// Package logger, wired into the persistent session log like the others.
public enum EnsembleCloudLogger {
    private static let logger = Logger(subsystem: "com.videogorl.ensemble", category: "cloud")
    private static let category = "cloud"
    public static var fileLogHandler: EnsembleFileLogHandler?

    static func debug(_ message: @autoclosure () -> String) {
        EnsembleLogEmitter.debug(message(), logger: logger, category: category, fileLogHandler: fileLogHandler)
    }

    static func info(_ message: @autoclosure () -> String) {
        EnsembleLogEmitter.info(message(), logger: logger, category: category, fileLogHandler: fileLogHandler)
    }

    static func error(_ message: @autoclosure () -> String) {
        EnsembleLogEmitter.error(message(), logger: logger, category: category, fileLogHandler: fileLogHandler)
    }
}
