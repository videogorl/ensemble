import XCTest
@testable import EnsembleAPI

final class PlexResourcesSpecTests: XCTestCase {

    func testDuplicateConnectionAddressesKeepTheHighestRankedConnection() {
        let address = "http://192.168.1.2:32400"
        let device = PlexDevice(
            name: "Server",
            product: "Plex Media Server",
            productVersion: nil,
            platform: nil,
            platformVersion: nil,
            device: nil,
            clientIdentifier: "server-id",
            provides: "server",
            owned: true,
            accessToken: nil,
            connections: [
                PlexConnection(uri: address, local: false, relay: false, address: nil, port: nil, protocol: "http"),
                PlexConnection(uri: address, local: true, relay: false, address: nil, port: nil, protocol: "http"),
                PlexConnection(uri: address, local: true, relay: false, address: nil, port: nil, protocol: "http"),
            ]
        )

        let connections = device.orderedConnections(selectionPolicy: .plexSpecBalanced, allowInsecure: .sameNetwork)
        XCTAssertEqual(connections.map(\.uri), [address])
        XCTAssertEqual(connections.first?.local, true)
    }

    func testResourcesRequestIncludesIPv6RelayAndHTTPSFlags() async throws {
        let client = PlexAPIClient(
            connection: PlexServerConnection(
                url: "https://example.com",
                token: "server-token",
                identifier: "server-id",
                name: "Server"
            ),
            keychain: TestKeychain()
        )

        let request = try await client.makeResourcesRequest(token: "user-token")
        let components = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)
        let queryItems = components?.queryItems ?? []
        let queryMap = Dictionary(uniqueKeysWithValues: queryItems.map { ($0.name, $0.value ?? "") })

        XCTAssertEqual(components?.host, "plex.tv")
        XCTAssertEqual(components?.path, "/api/v2/resources")
        XCTAssertEqual(queryMap["includeHttps"], "1")
        XCTAssertEqual(queryMap["includeRelay"], "1")
        XCTAssertEqual(queryMap["includeIPv6"], "1")
    }

    func testResourcesRequestIncludesExpectedPlexHeaders() async throws {
        let client = PlexAPIClient(
            connection: PlexServerConnection(
                url: "https://example.com",
                token: "server-token",
                identifier: "server-id",
                name: "Server"
            ),
            keychain: TestKeychain()
        )

        let request = try await client.makeResourcesRequest(token: "user-token")

        XCTAssertEqual(request.value(forHTTPHeaderField: "X-Plex-Token"), "user-token")
        XCTAssertNotNil(request.value(forHTTPHeaderField: "X-Plex-Client-Identifier"))
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-Plex-Product"), "Ensemble")
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-Plex-Version"), "1.0")
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-Plex-Provides"), "controller")
        XCTAssertNotNil(request.value(forHTTPHeaderField: "X-Plex-Platform"))
        XCTAssertNotNil(request.value(forHTTPHeaderField: "X-Plex-Device"))
        XCTAssertNotNil(request.value(forHTTPHeaderField: "X-Plex-Device-Name"))
    }
}
