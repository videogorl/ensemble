import XCTest
@testable import EnsembleAPI

final class PlexHistoryPageTests: XCTestCase {
    func testPageRequestFiltersSectionAccountAndTimeAndChecksTheContainer() async throws {
        let seen = Seen()
        HistoryURLProtocol.install { request in
            seen.set(URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.queryItems ?? [])
            return Data(#"{"MediaContainer":{"size":1,"totalSize":5,"offset":2,"Metadata":[{"historyKey":"/status/sessions/history/7","ratingKey":"9","librarySectionID":"3","title":"T","type":"track","viewedAt":1000,"accountID":1}]}}"#.utf8)
        }
        let client = makeClient()

        let page = try await client.getPlayHistoryPage(
            sectionKey: "3", accountID: 1, viewedAtOnOrAfter: Date(timeIntervalSince1970: 1_000), offset: 2, limit: 1
        )

        let query = Dictionary(seen.items.map { ($0.name, $0.value ?? "") }) { first, _ in first }
        XCTAssertEqual(query["librarySectionID"], "3")
        XCTAssertEqual(query["accountID"], "1")
        XCTAssertEqual(query["viewedAt>"], "1000")
        XCTAssertEqual(query["sort"], "viewedAt:asc")
        XCTAssertEqual(query["X-Plex-Container-Start"], "2")
        XCTAssertEqual(query["X-Plex-Container-Size"], "1")
        XCTAssertEqual(page.items.first?.librarySectionID, "3")
        XCTAssertFalse(page.isLast)
    }

    func testDevicesDecodeByIdAndRowsNameTheirDevice() async throws {
        HistoryURLProtocol.install { _ in
            Data(#"{"MediaContainer":{"size":2,"Device":[{"id":17,"name":"Studio Mac","platform":"macOS","clientIdentifier":"abc","createdAt":1},{"id":4,"clientIdentifier":"def","createdAt":2}]}}"#.utf8)
        }
        let devices = try await makeClient().getDevices()
        XCTAssertEqual(devices, [
            PlexServerDevice(id: 17, name: "Studio Mac", platform: "macOS"),
            PlexServerDevice(id: 4, name: nil, platform: nil),
        ])

        let rows = try JSONDecoder().decode([PlexHistoryItem].self, from: Data(#"[{"deviceID":17},{}]"#.utf8))
        XCTAssertEqual(rows.map(\.deviceID), [17, nil])
    }

    func testContainerThatDisagreesWithItselfIsRejected() async {
        HistoryURLProtocol.install { _ in
            Data(#"{"MediaContainer":{"size":2,"totalSize":5,"offset":0,"Metadata":[{"historyKey":"/h/1","viewedAt":1}]}}"#.utf8)
        }
        do {
            _ = try await makeClient().getPlayHistoryPage(
                sectionKey: "3", accountID: nil, viewedAtOnOrAfter: nil, offset: 0, limit: 2
            )
            XCTFail("A page whose size does not match its rows must throw")
        } catch {}
    }

    func testSectionIDDecodesFromNumberOrString() throws {
        let rows = try JSONDecoder().decode(
            [PlexHistoryItem].self,
            from: Data(#"[{"librarySectionID":3},{"librarySectionID":"4"},{}]"#.utf8)
        )
        XCTAssertEqual(rows.map(\.librarySectionID), ["3", "4", nil])
    }

    private func makeClient() -> PlexAPIClient {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [HistoryURLProtocol.self]
        let session = URLSession(configuration: configuration)
        return PlexAPIClient(
            connection: PlexServerConnection(url: "https://server.invalid", token: "test", identifier: "server", name: "Test"),
            probeURLSession: session,
            urlSession: session
        )
    }
}

private final class Seen: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [URLQueryItem] = []
    var items: [URLQueryItem] { lock.withLock { stored } }
    func set(_ items: [URLQueryItem]) { lock.withLock { stored = items } }
}

private final class HistoryURLProtocol: URLProtocol {
    private static let lock = NSLock()
    private static var response: ((URLRequest) -> Data)?
    static func install(_ response: @escaping (URLRequest) -> Data) { lock.withLock { self.response = response } }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let data = Self.lock.withLock { Self.response }?(request) ?? Data()
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
