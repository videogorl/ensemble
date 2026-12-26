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
        let mergedRemoval = laterRefresh.merged(with: removed)
        XCTAssertEqual(mergedRemoval.accounts.first?.isRemoved, true)
        XCTAssertEqual(mergedRemoval.accounts.first?.servers, [])
        XCTAssertEqual(removed.observing([plex(servers: [home])], at: 50), removed)
        let signedInAgain = removed.applying([plex(addedAt: 60, updatedAt: 60, servers: [home])])
        XCTAssertEqual(signedInAgain.accounts.first?.isRemoved, false)
        XCTAssertEqual(signedInAgain.accounts.first?.removedAt, 30)
        XCTAssertEqual(signedInAgain.accounts.first?.servers.map(\.serverID), ["home"])
        XCTAssertNil(EnsembleSourceInventory.decoded(from: #"{"version":2,"accounts":[]}"#))
    }

    func testMergeOrderKeepsNewestGenerationAndDeterministicMetadata() {
        func account(
            _ name: String, addedAt: Double, servers: [EnsembleSourceInventory.Server] = [],
            removedAt: Double? = nil
        ) -> EnsembleSourceInventory.Account {
            .init(
                provider: .plex, accountID: "robin", displayName: name, servers: servers,
                addedAt: addedAt, updatedAt: 90, removedAt: removedAt)
        }
        let old = EnsembleSourceInventory(accounts: [
            account(
                "Ada", addedAt: 10,
                servers: [
                    .init(
                        serverID: "shared", name: "Old Server",
                        libraries: [.init(libraryID: "old", title: "Old Library")], updatedAt: 100),
                    .init(serverID: "missing", name: "Missing Server", libraries: []),
                ])
        ])
        let removed = EnsembleSourceInventory(accounts: [account("Plex Account", addedAt: 10, removedAt: 20)])
        let new = EnsembleSourceInventory(accounts: [
            account(
                "Robin", addedAt: 30,
                servers: [
                    .init(
                        serverID: "shared", name: "New Server",
                        libraries: [.init(libraryID: "new", title: "New Library")],
                        updatedAt: 30, afterRemoval: 20)
                ], removedAt: 20)
        ])
        let inputs = [old, removed, new]
        for first in inputs.indices {
            for second in inputs.indices where second != first {
                let third = 3 - first - second
                let (a, b, c) = (inputs[first], inputs[second], inputs[third])
                XCTAssertEqual(a.merged(with: b).merged(with: c), new)
                XCTAssertEqual(a.merged(with: b.merged(with: c)), new)
            }
        }
        let sameGeneration = EnsembleSourceInventory(accounts: [
            account(
                "Robin", addedAt: 30,
                servers: [
                    .init(
                        serverID: "shared", name: "Zenith", libraries: [.init(libraryID: "new", title: "Zebra")],
                        updatedAt: 30, afterRemoval: 20)
                ], removedAt: 20)
        ])
        XCTAssertEqual(new.merged(with: sameGeneration), sameGeneration)
        XCTAssertEqual(sameGeneration.merged(with: new), sameGeneration)
        XCTAssertEqual(new.observing(old.accounts, at: 120).accounts.first?.servers.map(\.serverID), ["shared"])
    }

    func testFallbackLabelsNeverReplaceKnownNames() {
        let known = EnsembleSourceInventory(accounts: [
            .init(
                provider: .plex, accountID: "robin", displayName: "Robin",
                servers: [
                    .init(serverID: "home", name: "Home", libraries: [.init(libraryID: "music", title: "My Music")])
                ])
        ])
        let fallback = EnsembleSourceInventory(accounts: [
            .init(
                provider: .plex, accountID: "robin", displayName: "Plex Account",
                servers: [
                    .init(
                        serverID: "home", name: "Plex Server",
                        libraries: [.init(libraryID: "music", title: "Music Library", updatedAt: 50)], updatedAt: 50)
                ], updatedAt: 50)
        ])
        XCTAssertEqual(known.merged(with: fallback), known)
        XCTAssertEqual(fallback.merged(with: known), known)
        XCTAssertEqual(known.observing(fallback.accounts, previous: known.accounts, at: 100), known)
    }
}
