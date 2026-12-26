import EnsembleRules
import EnsembleSupport
import Foundation
import OSLog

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

        guard pending.contains(name) || SettingsCloudRecord.accountSettingNames.contains(name), let local = entry.value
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
        pending.subtract(SettingsCloudRecord.accountSettingNames)
        let previousCount = entries.count
        for name in SettingsCloudRecord.accountSettingNames { entries.removeValue(forKey: name) }
        return entries.count != previousCount
    }

    mutating func adoptPersonalOwner(_ user: String?) -> Bool {
        defer { personalOwner = user }
        guard personalOwner != user else { return false }
        return forgetAccountValues()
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
