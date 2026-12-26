import EnsembleDomain
#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif

public enum SettingsCloudRecord {
    public static let zoneName = "EnsembleSettings"
    public static let profileName = "currentUserProfile"
    public static let hiddenMediaName = "currentHiddenMediaState"
    public static let sharedPlaylistPersonalName = "sharedPlaylistPersonal"
    public static let settingRecordType = "SyncedSetting"
    public static let profileRecordType = "UserProfile"
    public static let hiddenMediaRecordType = "HiddenMediaState"
    public static let schemaVersion: Int64 = 1
    public static let accountSettingNames: Set<String> = [
        sharedPlaylistPersonalName, EnsembleSourceInventory.recordName,
    ]

    public static let settingNames: Set<String> = [
        EnsembleKVSKey.accentColor,
        EnsembleKVSKey.nowPlayingActions,
        EnsembleKVSKey.nowPlayingBackdrop,
        EnsembleKVSKey.swipeLayout,
        EnsembleKVSKey.pins,
        EnsembleKVSKey.libraryFlags,
        EnsembleKVSKey.mergingPreferences,
        EnsembleSourceInventory.recordName,
    ]

    public static func recordType(for name: String) -> String? {
        if settingNames.contains(name) || name == sharedPlaylistPersonalName { return settingRecordType }
        switch name {
        case profileName: return profileRecordType
        case hiddenMediaName: return hiddenMediaRecordType
        default: return nil
        }
    }

    public static func isReadable(_ value: SettingsCloudValue, for name: String) -> Bool {
        guard let expected = recordType(for: name) else { return true }
        switch value {
        case .setting(let payload, _):
            return expected == settingRecordType
                && (name != sharedPlaylistPersonalName || SharedPlaylistPersonalEntry.decoded(from: payload) != nil)
                && (name != EnsembleSourceInventory.recordName || EnsembleSourceInventory.decoded(from: payload) != nil)
        case .profile: return expected == profileRecordType
        case .hiddenMedia: return expected == hiddenMediaRecordType
        }
    }
}

public enum SettingsCloudValue: Codable, Equatable, Sendable {
    case setting(payload: String, modifiedAt: Date)
    case profile(displayName: String?, lastModified: Date, hasImage: Bool)
    case hiddenMedia([HiddenMediaMutation])
}

public enum SettingsCloudMerge {
    public static func resolve(
        name: String,
        local: SettingsCloudValue,
        server: SettingsCloudValue
    ) -> SettingsCloudValue {
        switch (local, server) {
        case (.setting(let localPayload, let localDate), .setting(let serverPayload, let serverDate)):
            if name == EnsembleKVSKey.libraryFlags,
                let localEntries = EnsembleLibraryFlagPolicy.decodedEntries(from: Data(localPayload.utf8)),
                let serverEntries = EnsembleLibraryFlagPolicy.decodedEntries(from: Data(serverPayload.utf8))
            {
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
            if name == EnsembleSourceInventory.recordName {
                guard let remote = EnsembleSourceInventory.decoded(from: serverPayload),
                    let inventory = EnsembleSourceInventory.decoded(from: localPayload)
                else { return server }
                let merged = inventory.merged(with: remote)
                if merged == remote { return server }
                if merged == inventory { return local }
                guard let payload = merged.payload() else { return server }
                return .setting(payload: payload, modifiedAt: max(localDate, serverDate))
            }
            return localDate > serverDate ? local : server
        case (.hiddenMedia(let localMutations), .hiddenMedia(let serverMutations)):
            let merged = HiddenMediaMutation.merged(localMutations, serverMutations)
            if merged == HiddenMediaMutation.merged(serverMutations, []) { return server }
            return .hiddenMedia(merged)
        case (.profile(_, let localDate, _), .profile(_, let serverDate, _)):
            return localDate > serverDate ? local : server
        default:
            return server
        }
    }

    static func encodedLibraryFlags(_ entries: [String: EnsembleLibraryFlagEntry]) -> String? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let sorted = entries.values.sorted { $0.key < $1.key }
        return (try? encoder.encode(sorted)).map { String(decoding: $0, as: UTF8.self) }
    }
}
