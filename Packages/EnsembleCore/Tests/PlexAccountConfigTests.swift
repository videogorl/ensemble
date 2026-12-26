import XCTest
import EnsembleDomain
@testable import EnsembleCore

final class PlexAccountConfigTests: XCTestCase {
    func testSourceInventoryExportsNamesAndIdentifiersWithoutCredentials() throws {
        let account = PlexAccountConfig(
            id: "account", email: "robin@example.com", plexUsername: "robin@example.com",
            displayTitle: " Robin ", authToken: "account-secret",
            servers: [
                .init(
                    id: "server", name: "Home", url: "https://private.example.com",
                    token: "server-secret", libraries: [.init(id: "section-key", key: "section-key", title: "Music")])
            ])
        let export = account.sourceInventoryEntry(signedInAt: 100)
        XCTAssertEqual(export.displayName, "Robin")
        XCTAssertEqual(export.servers.first?.libraries.first?.libraryID, "section-key")
        let payload = try XCTUnwrap(EnsembleSourceInventory(accounts: [export]).payload())
        for privateValue in ["robin@example.com", "account-secret", "server-secret", "private.example.com"] {
            XCTAssertFalse(payload.contains(privateValue))
        }
        let withoutPublicName = PlexAccountConfig(
            id: account.id, email: account.email, plexUsername: account.email,
            displayTitle: "Member <robin@example.com>", authToken: account.authToken, servers: [])
        XCTAssertEqual(withoutPublicName.sourceInventoryEntry().displayName, "Plex Account")
    }

    func testEndpointDescriptorTreatsHTTPSURIAsSecureWhenProtocolMetadataIsMissing() {
        let connection = PlexConnectionConfig(
            uri: "https://server.example.com",
            local: false,
            relay: false
        )

        XCTAssertTrue(connection.endpointDescriptor.secure)
        XCTAssertEqual(connection.endpointDescriptor.endpointClass, .remoteSecure)
    }

    func testEndpointDescriptorPreservesRelayAndLocalMetadata() {
        let connection = PlexConnectionConfig(
            uri: "http://relay.example.com",
            local: true,
            relay: true,
            protocol: "http"
        )

        XCTAssertTrue(connection.endpointDescriptor.local)
        XCTAssertTrue(connection.endpointDescriptor.relay)
        XCTAssertEqual(connection.endpointDescriptor.endpointClass, .relay)
    }
}
