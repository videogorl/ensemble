import EnsembleDomain
import XCTest

final class SourceInventoryTests: XCTestCase {
    func testMergePreservesUnobservedSourcesAndRequiresSignInAfterRemoval() throws {
        func plex(
            _ name: String = "Robin", addedAt: Double = 0, updatedAt: Double = 0, removedAt: Double? = nil,
            servers: [EnsembleSourceInventory.Server] = []
        ) -> EnsembleSourceInventory.Account {
            .init(
                provider: .plex, accountID: "robin", displayName: name, servers: servers,
                addedAt: addedAt, updatedAt: updatedAt, removedAt: removedAt)
        }
        let home = EnsembleSourceInventory.Server(
            serverID: "home", name: "Home", libraries: [.init(libraryID: "music", title: "Music")], updatedAt: 20)
        let observed = EnsembleSourceInventory(accounts: [plex(addedAt: 10, updatedAt: 10, servers: [home])])
        XCTAssertEqual(observed.observing([plex(servers: [home])], at: 50), observed)
        XCTAssertEqual(observed.observing([], at: 50), observed)

        let office = EnsembleSourceInventory.Server(serverID: "office", name: "Office", libraries: [], updatedAt: 15)
        let renamedHome = EnsembleSourceInventory.Server(serverID: "home", name: "House", libraries: [], updatedAt: 25)
        let other = EnsembleSourceInventory(accounts: [plex("Robin P", updatedAt: 15, servers: [office, renamedHome])])
        let merged = observed.merged(with: other)
        XCTAssertEqual(merged.accounts.first?.displayName, "Robin P")
        XCTAssertEqual(merged.accounts.first?.servers.map(\.name), ["House", "Office"])
        XCTAssertEqual(merged.accounts.first?.servers.first?.libraries, home.libraries)
        XCTAssertEqual(EnsembleSourceInventory.decoded(from: try XCTUnwrap(merged.payload())), merged)

        let removed = EnsembleSourceInventory(accounts: [plex(updatedAt: 30, removedAt: 30)])
        let laterRefresh = observed.observing([plex("New name", servers: [])], previous: observed.accounts, at: 40)
        XCTAssertEqual(laterRefresh.accounts.first?.updatedAt, 40)
        XCTAssertEqual(laterRefresh.merged(with: removed), removed)
        XCTAssertEqual(removed.observing([plex(servers: [home])], at: 50), removed)
        let signedInAgain = EnsembleSourceInventory(accounts: [plex(addedAt: 60, updatedAt: 60, servers: [home])])
        XCTAssertEqual(removed.merged(with: signedInAgain), signedInAgain)
        XCTAssertNil(EnsembleSourceInventory.decoded(from: #"{"version":2,"accounts":[]}"#))
    }
}
