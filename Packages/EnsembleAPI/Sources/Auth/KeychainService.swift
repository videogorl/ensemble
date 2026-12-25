import Foundation
@preconcurrency import KeychainAccess

public protocol KeychainServiceProtocol: Sendable {
    func save(_ value: String, forKey key: String) throws
    func get(_ key: String) throws -> String?
    func delete(_ key: String) throws

    // iCloud Keychain sync (optional — default no-ops for test mocks)
    func saveSynchronizable(_ value: String, forKey key: String) throws
    func getSynchronizable(_ key: String) throws -> String?
}

/// Default no-op implementations for sync methods (mocks don't need them)
public extension KeychainServiceProtocol {
    func saveSynchronizable(_ value: String, forKey key: String) throws {}
    func getSynchronizable(_ key: String) throws -> String? { nil }
}

public final class KeychainService: KeychainServiceProtocol, Sendable {
    private let keychain: Keychain
    /// Synchronizable keychain for iCloud Keychain sync (account credentials)
    private let syncKeychain: Keychain
    /// Values that must stay on this device: not synced, and not restored onto another device.
    private let deviceKeychain: Keychain

    public static let shared = KeychainService()

    public init(service: String = "com.ensemble.plex") {
        self.keychain = Keychain(service: service)
            .accessibility(.afterFirstUnlock)
        // Use a separate service for sync to avoid attribute conflicts
#if os(watchOS)
        let syncKeychain = Keychain(
            service: "\(service).sync",
            accessGroup: "86QFS2R7RZ.com.videogorl.ensemble"
        )
#else
        let syncKeychain = Keychain(service: "\(service).sync")
#endif
        self.deviceKeychain = Keychain(service: "\(service).device")
            .accessibility(.afterFirstUnlockThisDeviceOnly)
        self.syncKeychain = syncKeychain
            .accessibility(.afterFirstUnlock)
            .synchronizable(true)
    }

    public func save(_ value: String, forKey key: String) throws {
        try keychain.set(value, key: key)
    }

    public func get(_ key: String) throws -> String? {
        try keychain.get(key)
    }

    public func delete(_ key: String) throws {
        try keychain.remove(key)
    }

    /// Stores a value that never leaves this device (not in iCloud Keychain, not in a backup restore).
    public func saveThisDeviceOnly(_ value: String, forKey key: String) throws {
        try deviceKeychain.set(value, key: key)
    }

    public func getThisDeviceOnly(_ key: String) throws -> String? {
        try deviceKeychain.get(key)
    }

    /// Save a value to the synchronizable (iCloud Keychain) store
    public func saveSynchronizable(_ value: String, forKey key: String) throws {
        try syncKeychain.set(value, key: key)
    }

    /// Read a value from the synchronizable (iCloud Keychain) store
    public func getSynchronizable(_ key: String) throws -> String? {
        try syncKeychain.get(key)
    }
}

// MARK: - Keychain Keys

public enum KeychainKey {
    // Multi-account storage (JSON blob, local-only)
    public static let plexAccounts = "plex_accounts"
    public static let plexAccountsAwaitingCloudRemoval = "plex_accounts_awaiting_cloud_removal"

    // Syncable account credentials (JSON blob, iCloud Keychain)
    public static let plexAccountsSync = "plex_accounts_sync"

    // Shared client identifier
}
