import EnsembleDomain
import EnsembleRules

#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif

private enum CloudSettingError: Error {
    case unreadable
}

struct CloudSetting: Codable {
    let payload: String
    let modifiedAt: Double?

    func value(for name: String) throws -> SettingsCloudValue {
        if name == SettingsCloudRecord.hiddenMediaName {
            guard let bytes = Data(base64Encoded: payload) else { throw CloudSettingError.unreadable }
            return .hiddenMedia(try JSONDecoder().decode([HiddenMediaMutation].self, from: bytes))
        }
        return .setting(
            payload: payload,
            modifiedAt: modifiedAt.map { Date(timeIntervalSince1970: $0 / 1_000) } ?? .distantPast
        )
    }

    init(_ value: SettingsCloudValue) throws {
        switch value {
        case .setting(let payload, let date):
            self.payload = payload
            modifiedAt = date.timeIntervalSince1970 * 1_000
        case .hiddenMedia(let mutations):
            payload = try JSONEncoder().encode(mutations).base64EncodedString()
            modifiedAt = nil
        case .profile:
            throw CloudSettingError.unreadable
        }
    }
}

struct CloudSettingChange: Decodable {
    let name: String
    let local: CloudSetting?
    let server: CloudSetting?

    struct Result: Encodable {
        let value: CloudSetting
        let write: Bool
        let libraryFlags: [EnsembleLibraryFlagEntry]?
        let hiddenMutations: [HiddenMediaMutation]?
        let mergingPreferences: EnsembleMergingPreferences?
        let personal: [String: SharedPlaylistPersonalEntry]?
        let sourceInventory: EnsembleSourceInventory?
    }

    func resolve() throws -> Result? {
        let localValue = try local.map { try validated($0) }
        let serverValue = try server.map { try validated($0) }
        let value: SettingsCloudValue
        switch (localValue, serverValue) {
        case (let local?, let server?): value = SettingsCloudMerge.resolve(name: name, local: local, server: server)
        case (let local?, nil): value = local
        case (nil, let server?): value = server
        case (nil, nil): return nil
        }
        let wire: CloudSetting
        if value == serverValue, let server {
            wire = server
        } else if value == localValue, let local {
            wire = local
        } else {
            wire = try CloudSetting(value)
        }
        let changes = name != EnsembleSourceInventory.recordName && localValue != nil && value != serverValue
        if case .hiddenMedia(let mutations) = value {
            return Result(
                value: wire, write: changes, libraryFlags: nil, hiddenMutations: mutations,
                mergingPreferences: nil, personal: nil, sourceInventory: nil)
        }
        return Result(
            value: wire, write: changes,
            libraryFlags: name == EnsembleKVSKey.libraryFlags
                ? EnsembleLibraryFlagPolicy.decodedEntries(from: Data(wire.payload.utf8))?.values.sorted {
                    $0.key < $1.key
                }
                : nil,
            hiddenMutations: nil,
            mergingPreferences: name == EnsembleKVSKey.mergingPreferences
                ? try JSONDecoder().decode(EnsembleMergingPreferences.self, from: Data(wire.payload.utf8)) : nil,
            personal: name == SettingsCloudRecord.sharedPlaylistPersonalName
                ? SharedPlaylistPersonalEntry.decoded(from: wire.payload) : nil,
            sourceInventory: name == EnsembleSourceInventory.recordName
                ? EnsembleSourceInventory.decoded(from: wire.payload) : nil
        )
    }

    private func validated(_ setting: CloudSetting) throws -> SettingsCloudValue {
        let value = try setting.value(for: name)
        guard SettingsCloudRecord.isReadable(value, for: name) else { throw CloudSettingError.unreadable }
        switch name {
        case EnsembleKVSKey.libraryFlags:
            guard EnsembleLibraryFlagPolicy.decodedEntries(from: Data(setting.payload.utf8)) != nil else {
                throw CloudSettingError.unreadable
            }
        case EnsembleKVSKey.mergingPreferences:
            _ = try JSONDecoder().decode(EnsembleMergingPreferences.self, from: Data(setting.payload.utf8))
        case EnsembleKVSKey.accentColor:
            guard ["purple", "blue", "pink", "red", "orange", "yellow", "green"].contains(setting.payload) else {
                throw CloudSettingError.unreadable
            }
        default:
            break
        }
        return value
    }
}
