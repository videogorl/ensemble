import XCTest
@testable import EnsembleCore
import EnsembleAPI

@MainActor
final class AccountManagerAuthPolicyTests: XCTestCase {

    private let migrationDefaultsKey = "plex_auth_migration_version"

    override func setUp() {
        super.setUp()
        UserDefaults.standard.removeObject(forKey: migrationDefaultsKey)
    }

    override func tearDown() {
        UserDefaults.standard.removeObject(forKey: migrationDefaultsKey)
        super.tearDown()
    }

    func testAppleMusicSetupStorePreservesPendingRetryUntilSyncCompletes() throws {
        let suiteName = "AccountManagerAuthPolicyTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        AccountManager.persistAppleMusicEnabled(true, to: defaults)
        XCTAssertEqual(
            AccountManager.loadAppleMusicSetupState(from: defaults),
            AccountManager.AppleMusicSetupState(isEnabled: true, isInitialSyncPending: true)
        )

        AccountManager.persistAppleMusicInitialSyncCompleted(to: defaults)
        XCTAssertEqual(
            AccountManager.loadAppleMusicSetupState(from: defaults),
            AccountManager.AppleMusicSetupState(isEnabled: true, isInitialSyncPending: false)
        )

        AccountManager.persistAppleMusicEnabled(false, to: defaults)
        XCTAssertEqual(
            AccountManager.loadAppleMusicSetupState(from: defaults),
            AccountManager.AppleMusicSetupState(isEnabled: false, isInitialSyncPending: false)
        )
    }

    func testServerNameUsesAppleMusicSourceName() {
        let manager = AccountManager(keychain: TestKeychain())

        XCTAssertEqual(
            manager.serverName(for: MusicSourceIdentifier.appleMusic.compositeKey),
            "Apple Music"
        )
    }

    func testSourcePresentationAcceptsServerScopedPlexPlaylistKey() {
        let manager = AccountManager(keychain: TestKeychain())
        manager.addPlexAccount(PlexAccountConfig(
            id: "account",
            displayTitle: "tester",
            authToken: "token",
            servers: [PlexServerConfig(
                id: "server",
                name: "Living Room",
                url: "https://example.com",
                token: "server-token",
                libraries: [PlexLibraryConfig(id: "1", key: "1", title: "Music")]
            )]
        ))

        XCTAssertEqual(manager.sourcePresentation(for: "plex:account:server")?.serverName, "Living Room")
        XCTAssertEqual(manager.sourcePresentation(for: "plex:account:server:1")?.libraryName, "Music")
    }

    func testLoadAccountsPreservesCredentialsWhenMigrationVersionIsMissing() throws {
        let keychain = TestKeychain()
        let existing = PlexAccountConfig(
            id: "account-1",
            displayTitle: "tester",
            authToken: "legacy-token",
            servers: []
        )
        let encoded = try JSONEncoder().encode([existing])
        try keychain.save(String(data: encoded, encoding: .utf8)!, forKey: KeychainKey.plexAccounts)

        let manager = AccountManager(keychain: keychain)
        manager.loadAccounts()

        XCTAssertEqual(manager.plexAccounts, [existing])
        XCTAssertEqual(try keychain.get(KeychainKey.plexAccounts), String(decoding: encoded, as: UTF8.self))
        XCTAssertEqual(UserDefaults.standard.integer(forKey: migrationDefaultsKey), 2)
    }

    func testLoadAccountsMarksMigrationCompleteOnFreshInstall() {
        let keychain = TestKeychain()
        let manager = AccountManager(keychain: keychain)

        manager.loadAccounts()

        XCTAssertTrue(manager.plexAccounts.isEmpty)
        XCTAssertEqual(UserDefaults.standard.integer(forKey: migrationDefaultsKey), 2)
    }

    func testLoadAccountsAsyncHydratesStoredAccounts() async throws {
        UserDefaults.standard.set(2, forKey: migrationDefaultsKey)
        let keychain = TestKeychain()
        let existing = PlexAccountConfig(
            id: "account-1",
            displayTitle: "tester",
            authToken: "token",
            servers: []
        )
        let encoded = try JSONEncoder().encode([existing])
        try keychain.save(String(data: encoded, encoding: .utf8)!, forKey: KeychainKey.plexAccounts)
        let manager = AccountManager(keychain: keychain)

        await manager.loadAccountsAsync()

        XCTAssertEqual(manager.plexAccounts.map(\.id), ["account-1"])
        XCTAssertEqual(manager.credentialLoadState, .loaded)
    }

    func testMalformedLocalAccountPayloadIsPreservedDuringAccountChanges() throws {
        let malformed = #"[{"id":"broken","servers":[]}]"#
        for version in [nil, 2] as [Int?] {
            let keychain = TestKeychain()
            UserDefaults.standard.set(version, forKey: migrationDefaultsKey)
            try keychain.save(malformed, forKey: KeychainKey.plexAccounts)
            let manager = AccountManager(keychain: keychain)

            manager.loadAccounts()
            XCTAssertEqual(manager.credentialLoadState, .unavailable)
            let account = PlexAccountConfig(id: "new", authToken: "token", servers: [])
            XCTAssertFalse(manager.addPlexAccount(account, fromCloudSync: true))
            manager.removePlexAccount(id: "broken")

            XCTAssertEqual(try keychain.get(KeychainKey.plexAccounts), malformed)
            XCTAssertNil(try keychain.getSynchronizable(KeychainKey.plexAccountsSync))

            keychain.localWriteFailure = .unavailable
            XCTAssertFalse(manager.addPlexAccount(account))
            XCTAssertEqual(manager.credentialLoadState, .unavailable)
            keychain.localWriteFailure = nil

            XCTAssertTrue(manager.addPlexAccount(account))
            XCTAssertEqual(manager.credentialLoadState, .loaded)
            XCTAssertEqual(manager.plexAccounts.map(\.id), ["new"])
        }
    }

    func testOnlySigningInReplacesAnUnreadableSyncedAccountPayload() throws {
        let keychain = TestKeychain()
        let malformed = #"[{"accountId":"broken"}]"#
        let manager = AccountManager(keychain: keychain)
        XCTAssertTrue(manager.addPlexAccount(PlexAccountConfig(id: "first", authToken: "token", servers: [])))
        try keychain.saveSynchronizable(malformed, forKey: KeychainKey.plexAccountsSync)

        XCTAssertFalse(manager.seedCloudSyncCredentialsFromLocal())
        XCTAssertEqual(try keychain.getSynchronizable(KeychainKey.plexAccountsSync), malformed)

        XCTAssertTrue(manager.addPlexAccount(PlexAccountConfig(id: "new", authToken: "token", servers: [])))
        XCTAssertTrue(manager.hasSyncedCloudCredentials())
    }

    func testRemovedAccountDoesNotReturnFromICloud() throws {
        let keychain = TestKeychain()
        let manager = AccountManager(keychain: keychain)
        XCTAssertTrue(manager.addPlexAccount(PlexAccountConfig(id: "removed", authToken: "token", servers: [])))
        XCTAssertTrue(manager.addPlexAccount(PlexAccountConfig(id: "kept", authToken: "token", servers: [])))
        keychain.syncReadFailure = .unavailable
        XCTAssertTrue(manager.removePlexAccount(id: "removed"))
        keychain.syncReadFailure = nil

        let relaunched = AccountManager(keychain: keychain)
        relaunched.loadAccounts()

        XCTAssertEqual(relaunched.plexAccounts.map(\.id), ["kept"])
        XCTAssertEqual(relaunched.pullSyncCredentials(), [])

        let otherDevice = SyncableAccountCredential(
            from: PlexAccountConfig(id: "removed", authToken: "token", servers: []))
        let payload = String(decoding: try JSONEncoder().encode([otherDevice]), as: UTF8.self)
        try keychain.saveSynchronizable(payload, forKey: KeychainKey.plexAccountsSync)
        XCTAssertEqual(relaunched.pullSyncCredentials(), [])

        XCTAssertTrue(relaunched.addPlexAccount(PlexAccountConfig(id: "removed", authToken: "token", servers: [])))
        XCTAssertTrue(relaunched.removePlexAccount(id: "kept"))
        XCTAssertEqual(relaunched.plexAccounts.map(\.id), ["removed"])
    }

    func testLocalAccountChangesPreserveUndiscoveredCloudCredentials() throws {
        let keychain = TestKeychain()
        let sameDevice = PlexAccountConfig(id: "local", authToken: "local-token", servers: [])
        let otherDevice = SyncableAccountCredential(
            from: PlexAccountConfig(id: "remote", authToken: "remote-token", servers: []))
        let manager = AccountManager(keychain: keychain)
        let data = try JSONEncoder().encode([otherDevice])
        try keychain.saveSynchronizable(String(decoding: data, as: UTF8.self), forKey: KeychainKey.plexAccountsSync)
        func syncedIDs() throws -> [String] {
            let json = try XCTUnwrap(keychain.getSynchronizable(KeychainKey.plexAccountsSync))
            return try JSONDecoder().decode([SyncableAccountCredential].self, from: Data(json.utf8)).map(\.accountId)
        }

        XCTAssertTrue(manager.addPlexAccount(sameDevice))
        XCTAssertEqual(try syncedIDs(), ["local", "remote"])
        manager.removePlexAccount(id: "local")
        XCTAssertEqual(try syncedIDs(), ["remote"])
    }

    func testFailedLocalSaveDoesNotApplyOrSyncAccountChanges() throws {
        let keychain = TestKeychain()
        let manager = AccountManager(keychain: keychain)
        let first = PlexAccountConfig(id: "first", authToken: "token", servers: [])
        XCTAssertTrue(manager.addPlexAccount(first))
        let stored = try keychain.get(KeychainKey.plexAccounts)
        let synced = try keychain.getSynchronizable(KeychainKey.plexAccountsSync)
        keychain.localWriteFailure = .unavailable

        XCTAssertFalse(manager.addPlexAccount(PlexAccountConfig(id: "other", authToken: "token", servers: [])))
        XCTAssertFalse(manager.removePlexAccount(id: "first"))
        XCTAssertEqual(manager.plexAccounts, [first])
        XCTAssertEqual(manager.credentialLoadState, .loaded)
        XCTAssertEqual(try keychain.get(KeychainKey.plexAccounts), stored)
        XCTAssertEqual(try keychain.getSynchronizable(KeychainKey.plexAccountsSync), synced)

        keychain.localWriteFailure = nil
        XCTAssertTrue(manager.removePlexAccount(id: "first"))
        XCTAssertEqual(manager.plexAccounts, [])
    }

    func testLoadAccountsReportsUnavailableWithoutClearingExistingAccounts() {
        UserDefaults.standard.set(2, forKey: migrationDefaultsKey)
        let keychain = TestKeychain()
        let manager = AccountManager(keychain: keychain)
        manager.addPlexAccount(
            PlexAccountConfig(
                id: "account-1",
                displayTitle: "tester",
                authToken: "token",
                servers: []
            )
        )
        keychain.localReadFailure = .unavailable

        manager.loadAccounts()

        XCTAssertEqual(manager.credentialLoadState, .unavailable)
        XCTAssertEqual(manager.plexAccounts.map(\.id), ["account-1"])
        XCTAssertFalse(manager.isSourceConfigurationAuthoritative)
    }

    func testAsyncCredentialRetryRecoversAfterAccessReturns() async {
        UserDefaults.standard.set(2, forKey: migrationDefaultsKey)
        let keychain = TestKeychain()
        let manager = AccountManager(keychain: keychain)
        manager.addPlexAccount(
            PlexAccountConfig(
                id: "account-1",
                displayTitle: "tester",
                authToken: "token",
                servers: []
            )
        )
        keychain.localReadFailure = .unavailable

        await manager.loadAccountsAsync()
        XCTAssertEqual(manager.credentialLoadState, .unavailable)

        keychain.localReadFailure = nil
        await manager.loadAccountsAsync()

        XCTAssertEqual(manager.credentialLoadState, .loaded)
        XCTAssertEqual(manager.plexAccounts.map(\.id), ["account-1"])
    }

    func testExpiredAccountIsRemovedDuringPolicyEnforcement() {
        UserDefaults.standard.set(2, forKey: migrationDefaultsKey)

        let keychain = TestKeychain()
        let manager = AccountManager(keychain: keychain)
        let expiredMetadata = PlexAuthTokenMetadata(
            rawToken: "token",
            issuedAt: Date(timeIntervalSince1970: 1_000),
            expiresAt: Date(timeIntervalSince1970: 2_000)
        )
        manager.addPlexAccount(
            PlexAccountConfig(
                id: "account-1",
                displayTitle: "tester",
                authToken: "token",
                authTokenMetadata: expiredMetadata,
                servers: []
            )
        )

        let removed = manager.enforceAuthTokenPolicy()

        XCTAssertTrue(removed)
        XCTAssertTrue(manager.plexAccounts.isEmpty)
    }
}
