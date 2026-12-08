import XCTest
@testable import EnsembleCore
import EnsembleAPI

@MainActor
final class PlexWebSocketCoordinatorTests: XCTestCase {

    private func makeCoordinator(
        accountManager: AccountManager? = nil
    ) -> (PlexWebSocketCoordinator, NetworkMonitor) {
        let monitor = NetworkMonitor(defaults: .isolated())
        let coordinator = PlexWebSocketCoordinator(
            accountManager: accountManager ?? AccountManager(keychain: TestKeychain()),
            networkMonitor: monitor,
            clientIdentifier: "test-client"
        )
        return (coordinator, monitor)
    }

    func testConnectionAvailabilityCallbackFiresOnlyWhenEmptyStateChanges() async {
        let (coordinator, _) = makeCoordinator()
        var values: [Bool] = []
        coordinator.onConnectionAvailabilityChanged = { isConnected in
            values.append(isConnected)
        }

        coordinator.setConnectedStateForTesting(["account:server-1"])
        await Task.yield()

        coordinator.setConnectedStateForTesting(["account:server-1", "account:server-2"])
        await Task.yield()

        coordinator.setConnectedStateForTesting(["account:server-2"])
        await Task.yield()

        coordinator.setConnectedStateForTesting([])
        await Task.yield()

        XCTAssertEqual(values, [true, false])
    }

    func testNetworkOfflineTransitionClearsConnectedState() async {
        let (coordinator, monitor) = makeCoordinator()
        var values: [Bool] = []
        coordinator.onConnectionAvailabilityChanged = { isConnected in
            values.append(isConnected)
        }

        monitor.injectNetworkStateForTesting(.online(.wifi), debounced: false)
        coordinator.start()
        coordinator.setConnectedStateForTesting(["account:server-1"])
        await Task.yield()

        monitor.injectNetworkStateForTesting(.offline, debounced: false)
        try? await Task.sleep(nanoseconds: 50_000_000)

        XCTAssertEqual(values, [true, false])
    }

    func testStopBeforeAsyncSetupFinishesDoesNotRestoreConnectionAvailability() async {
        let accountManager = AccountManager(keychain: TestKeychain())
        accountManager.addPlexAccount(PlexAccountConfig(
            id: "account",
            displayTitle: "Account",
            authToken: "token",
            servers: [PlexServerConfig(
                id: "server",
                name: "Server",
                url: "https://127.0.0.1:9",
                token: "server-token",
                libraries: [PlexLibraryConfig(id: "library", key: "1", title: "Music", isEnabled: true)]
            )]
        ))
        let (coordinator, monitor) = makeCoordinator(accountManager: accountManager)
        monitor.injectNetworkStateForTesting(.online(.wifi), debounced: false)
        let reconnected = expectation(description: "Stopped setup must not reconnect")
        reconnected.isInverted = true
        coordinator.onConnectionAvailabilityChanged = { connected in
            if connected { reconnected.fulfill() }
        }

        coordinator.start()
        coordinator.stop()
        await fulfillment(of: [reconnected], timeout: 0.2)
        XCTAssertTrue(coordinator.connectedServerKeys.isEmpty)
    }
}
