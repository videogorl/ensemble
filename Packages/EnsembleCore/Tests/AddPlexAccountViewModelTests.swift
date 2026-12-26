import XCTest
import EnsembleAPI
import EnsembleDomain
import EnsemblePersistence
@testable import EnsembleCore

@MainActor
final class AddPlexAccountViewModelTests: XCTestCase {

    private struct MockDiscoveryService: PlexAccountDiscoveryServiceProtocol {
        func discoverAccount(authToken: String) async throws -> PlexAccountDiscoveryResult {
            fatalError("Not used in these tests")
        }
    }

    private func makeViewModel(accountManager: AccountManager) -> AddPlexAccountViewModel {
        let stack = CoreDataStack.inMemory()
        let networkMonitor = NetworkMonitor(defaults: .isolated())
        let syncCoordinator = SyncCoordinator(
            accountManager: accountManager,
            libraryRepository: LibraryRepository(coreDataStack: stack),
            playlistRepository: PlaylistRepository(coreDataStack: stack),
            artworkDownloadManager: ArtworkDownloadManager(),
            networkMonitor: networkMonitor,
            serverHealthChecker: ServerHealthChecker(accountManager: accountManager, networkMonitor: networkMonitor)
        )
        let viewModel = AddPlexAccountViewModel(
            authService: PlexAuthService(keychain: TestKeychain()),
            accountDiscoveryService: MockDiscoveryService(),
            accountManager: accountManager,
            syncCoordinator: syncCoordinator
        )
        viewModel.refreshProvidersHandlerForTesting = {}
        viewModel.syncAllHandlerForTesting = {}
        return viewModel
    }

    private func applyTwoServerDiscovery(to viewModel: AddPlexAccountViewModel) {
        let identity = PlexAccountIdentity(
            id: "user-1",
            email: "user@example.com",
            plexUsername: "felicity",
            displayTitle: "Felicity"
        )
        let servers = [
            makeServer(id: "server-1", name: "Server 1", libraries: [("1", "Library One"), ("2", "Library Two")]),
            makeServer(id: "server-2", name: "Server 2", libraries: [("10", "Library Ten")])
        ]
        viewModel.applyDiscoveryForTesting(authToken: "auth-token", identity: identity, servers: servers)
    }

    func testApplyDiscoveryDefaultsToAllLibrariesSelected() {
        let accountManager = AccountManager(keychain: TestKeychain())
        let viewModel = makeViewModel(accountManager: accountManager)

        applyTwoServerDiscovery(to: viewModel)

        XCTAssertEqual(viewModel.selectedLibraryCompositeKeys.count, 3)
        XCTAssertTrue(viewModel.selectedLibraryCompositeKeys.contains("server-1:1"))
        XCTAssertTrue(viewModel.selectedLibraryCompositeKeys.contains("server-1:2"))
        XCTAssertTrue(viewModel.selectedLibraryCompositeKeys.contains("server-2:10"))
    }

    func testConfirmLibrariesRejectsEmptySelection() {
        let accountManager = AccountManager(keychain: TestKeychain())
        let viewModel = makeViewModel(accountManager: accountManager)

        viewModel.applyDiscoveryForTesting(
            authToken: "auth-token",
            identity: PlexAccountIdentity(id: "user-1", email: nil, plexUsername: "felicity", displayTitle: "Felicity"),
            servers: [makeServer(id: "server-1", name: "Server 1", libraries: [("1", "Library One")])]
        )
        viewModel.selectedLibraryCompositeKeys = []

        viewModel.confirmLibraries()

        XCTAssertEqual(viewModel.error, "Please select at least one library")
        XCTAssertTrue(accountManager.plexAccounts.isEmpty)
    }

    func testConfirmLibrariesSignsInAgainForExistingPlexAccount() {
        let accountManager = AccountManager(keychain: TestKeychain())
        accountManager.addPlexAccount(
            PlexAccountConfig(
                id: "user-1",
                authToken: "existing-token",
                servers: [makeServer(id: "server-1", name: "Server 1", libraries: [("1", "Library One")])]
            )
        )
        let viewModel = makeViewModel(accountManager: accountManager)
        var inventoryAccount: String?
        accountManager.onSourceInventoryEdit = { inventoryAccount = $0.accountID }
        viewModel.applyDiscoveryForTesting(
            authToken: "new-token",
            identity: PlexAccountIdentity(id: "user-1", email: nil, plexUsername: "felicity", displayTitle: "Felicity"),
            servers: [makeServer(id: "server-1", name: "Server 1", libraries: [("1", "Library One")])]
        )

        viewModel.confirmLibraries()

        XCTAssertNil(viewModel.error)
        XCTAssertEqual(accountManager.plexAccounts.count, 1)
        XCTAssertEqual(accountManager.plexAccounts.first?.authToken, "new-token")
        XCTAssertEqual(viewModel.state, .complete)
        XCTAssertEqual(inventoryAccount, "user-1")
    }

    func testConfirmLibrariesPersistsAllServersWithEnabledSelection() {
        let accountManager = AccountManager(keychain: TestKeychain())
        let viewModel = makeViewModel(accountManager: accountManager)

        applyTwoServerDiscovery(to: viewModel)

        viewModel.selectedLibraryCompositeKeys = ["server-1:2", "server-2:10"]
        viewModel.confirmLibraries()

        XCTAssertEqual(viewModel.state, .complete)
        XCTAssertEqual(accountManager.plexAccounts.count, 1)

        guard let account = accountManager.plexAccounts.first else {
            XCTFail("Expected account to be persisted")
            return
        }
        XCTAssertEqual(account.id, "user-1")
        XCTAssertEqual(account.email, "user@example.com")
        XCTAssertEqual(account.plexUsername, "felicity")
        XCTAssertEqual(account.displayTitle, "Felicity")
        XCTAssertEqual(account.servers.count, 2)

        let server1 = account.servers.first(where: { $0.id == "server-1" })
        XCTAssertEqual(server1?.libraries.first(where: { $0.key == "1" })?.isEnabled, false)
        XCTAssertEqual(server1?.libraries.first(where: { $0.key == "2" })?.isEnabled, true)

        let server2 = account.servers.first(where: { $0.id == "server-2" })
        XCTAssertEqual(server2?.libraries.first(where: { $0.key == "10" })?.isEnabled, true)
    }

    func testSigningInAgainKeepsUnavailableServerLibrariesInLocalAndSyncedAccounts() throws {
        let keychain = TestKeychain()
        let accountManager = AccountManager(keychain: keychain)
        let accountID = "repeat-unavailable-server"
        let reachable = makeServer(id: "server-1", name: "Reachable", libraries: [("1", "Music")])
        let unavailable = makeServer(
            id: "server-2", name: "Unavailable", libraries: [("10", "Albums"), ("11", "Live")])
        XCTAssertTrue(
            accountManager.addPlexAccount(.init(id: accountID, authToken: "old", servers: [reachable, unavailable])))
        XCTAssertTrue(
            accountManager.setLibraryEnabled(
                accountId: accountID, serverId: unavailable.id, libraryKey: "10", isEnabled: true))
        let viewModel = makeViewModel(accountManager: accountManager)
        viewModel.applyDiscoveryForTesting(
            authToken: "new",
            identity: .init(id: accountID, email: nil, plexUsername: nil, displayTitle: nil),
            servers: [reachable, unavailable.replacing(libraries: [])],
            serverLibraryErrors: [unavailable.id: "Couldn’t reach this server."]
        )

        XCTAssertFalse(viewModel.isLibrarySelected(serverId: unavailable.id, libraryKey: "10"))
        XCTAssertTrue(viewModel.canConfirmLibraries)
        viewModel.confirmLibraries()

        XCTAssertEqual(viewModel.state, .complete)
        let local = try XCTUnwrap(accountManager.plexAccounts.first?.servers.first { $0.id == unavailable.id })
        XCTAssertEqual(local.libraries.map(\.key), ["10", "11"])
        XCTAssertEqual(local.libraries.map(\.isEnabled), [true, false])
        let syncedJSON = try XCTUnwrap(keychain.getSynchronizable(KeychainKey.plexAccountsSync))
        let synced = try JSONDecoder().decode([SyncableAccountCredential].self, from: Data(syncedJSON.utf8))
        let syncedServer = try XCTUnwrap(synced.first?.servers.first { $0.serverId == unavailable.id })
        XCTAssertEqual(syncedServer.libraries.map(\.key), ["10", "11"])
        XCTAssertEqual(syncedServer.libraries.map(\.isEnabled), [true, false])
    }

    func testSigningInAgainPreselectsSavedLibrariesAndTimestampsConfirmedChanges() throws {
        let accountManager = AccountManager(keychain: TestKeychain())
        let accountID = "repeat-library-choice"
        let server = makeServer(id: "server", name: "Server", libraries: [("1", "Music"), ("2", "Live")])
        XCTAssertTrue(accountManager.addPlexAccount(.init(id: accountID, authToken: "old", servers: [server])))
        XCTAssertTrue(
            accountManager.setLibraryEnabled(
                accountId: accountID, serverId: server.id, libraryKey: "1", isEnabled: true))
        let before = try XCTUnwrap(
            EnsembleLibraryFlagPolicy.decodedEntries(from: XCTUnwrap(accountManager.exportLibraryFlags())))
        let viewModel = makeViewModel(accountManager: accountManager)
        viewModel.applyDiscoveryForTesting(
            authToken: "new", identity: .init(id: accountID, email: nil, plexUsername: nil, displayTitle: nil),
            servers: [server])

        XCTAssertEqual(viewModel.selectedLibraryCompositeKeys, ["server:1"])
        viewModel.selectedLibraryCompositeKeys = ["server:2"]
        viewModel.confirmLibraries()

        XCTAssertEqual(viewModel.state, .complete)
        let after = try XCTUnwrap(
            EnsembleLibraryFlagPolicy.decodedEntries(from: XCTUnwrap(accountManager.exportLibraryFlags())))
        for (library, enabled) in [("1", false), ("2", true)] {
            let key = "\(accountID):server:\(library)"
            XCTAssertEqual(after[key]?.isEnabled, enabled)
            XCTAssertGreaterThan(try XCTUnwrap(after[key]?.updatedAt), before[key]?.updatedAt ?? 0)
        }
    }

    private func makeServer(
        id: String,
        name: String,
        libraries: [(String, String)]
    ) -> PlexServerConfig {
        PlexServerConfig(
            id: id,
            name: name,
            url: "https://\(id).example.com",
            connections: [
                PlexConnectionConfig(
                    uri: "https://\(id).example.com",
                    local: false,
                    relay: false,
                    protocol: "https"
                )
            ],
            token: "\(id)-token",
            platform: "macOS",
            libraries: libraries.map { key, title in
                PlexLibraryConfig(id: key, key: key, title: title, isEnabled: false)
            }
        )
    }
}
