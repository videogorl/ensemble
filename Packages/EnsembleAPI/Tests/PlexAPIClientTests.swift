import XCTest
@testable import EnsembleAPI

private final class PlexAPIClientURLProtocol: URLProtocol {
    private static let lock = NSLock()
    private static var handler: ((URLRequest) throws -> (Int, Data))?

    static func install(_ handler: @escaping (URLRequest) throws -> (Int, Data)) {
        lock.lock()
        self.handler = handler
        lock.unlock()
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lock.lock()
        let handler = Self.handler
        Self.lock.unlock()
        guard let handler, let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }

        do {
            let (statusCode, data) = try handler(request)
            let response = HTTPURLResponse(
                url: url,
                statusCode: statusCode,
                httpVersion: nil,
                headerFields: ["Content-Type": "application/json"]
            )!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

final class PlexAPIClientTests: XCTestCase {

    func testLibrarySectionsRequireCompleteInventoriesBeforeReplacingCachedLibraries() async throws {
        let responses: [(String, [String]?)] = [
            (#"{"MediaContainer":{"size":1,"totalSize":1,"offset":0,"Directory":[{"key":"1","title":"Music","type":"artist"}]}}"#, ["1"]),
            (#"{"MediaContainer":{"Directory":[{"key":"1","title":"Music","type":"artist"}]}}"#, ["1"]),
            (#"{"MediaContainer":{"size":2,"Directory":[{"key":"1","title":"Music","type":"artist"},{"key":"2","title":"Movies","type":"movie"}]}}"#, ["1", "2"]),
            (#"{"MediaContainer":{"size":0}}"#, []),
            (#"{"MediaContainer":{"Directory":[]}}"#, []),
            (#"{"MediaContainer":{"size":0,"Metadata":[{"key":"1","title":"Music","type":"artist"}]}}"#, nil),
            (#"{"MediaContainer":{}}"#, nil),
            (#"{"MediaContainer":{"size":1}}"#, nil),
            (#"{"MediaContainer":{"size":0,"Directory":[{"key":"1","title":"Music","type":"artist"}]}}"#, nil),
            (#"{"MediaContainer":{"size":2,"Directory":[{"key":"1","title":"Music","type":"artist"}]}}"#, nil),
            (#"{"MediaContainer":{"size":0,"totalSize":1,"Directory":[]}}"#, nil),
            (#"{"MediaContainer":{"size":1,"totalSize":2,"Directory":[{"key":"1","title":"Music","type":"artist"}]}}"#, nil),
            (#"{"MediaContainer":{"size":1,"offset":1,"Directory":[{"key":"1","title":"Music","type":"artist"}]}}"#, nil),
            (#"{"MediaContainer":{"size":2,"Directory":[{"key":"1","title":"Music","type":"artist"},{"key":"1","title":"Other music","type":"artist"}]}}"#, nil),
            (#"{"MediaContainer":{"size":1,"Directory":[{"key":" ","title":"Music","type":"artist"}]}}"#, nil),
            (#"{"MediaContainer":{"size":1,"Directory":[{"key":"1","title":" ","type":"artist"}]}}"#, nil),
            (#"{"MediaContainer":{"size":1,"Directory":[{"key":"1","title":"Music","type":" "}]}}"#, nil)
        ]
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [PlexAPIClientURLProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let client = PlexAPIClient(
            connection: PlexServerConnection(url: "https://example.com", token: "test", identifier: "server", name: "Server"),
            keychain: TestKeychain(), urlSession: session
        )
        for (json, expectedKeys) in responses {
            PlexAPIClientURLProtocol.install { request in
                XCTAssertEqual(request.url?.path, "/library/sections")
                return (200, Data(json.utf8))
            }
            do {
                let sections = try await client.getLibrarySections()
                guard let expectedKeys else {
                    XCTFail("Accepted incomplete library inventory: \(json)")
                    continue
                }
                XCTAssertEqual(sections.map(\.key), expectedKeys, json)
            } catch PlexAPIError.invalidResponse {
                XCTAssertNil(expectedKeys, "Rejected complete library inventory: \(json)")
            }
        }
    }

    func testMoodsRequireCompleteResponsesBeforeReplacingCachedSources() async throws {
        let responses: [(String, Bool)] = [
            (#"{"MediaContainer":{"size":1,"Directory":[{"key":"warm","title":"Warm"}]}}"#, true),
            (#"{"MediaContainer":{"Directory":[{"key":"warm","title":"Warm"}]}}"#, true),
            (#"{"MediaContainer":{"size":0}}"#, true),
            (#"{"MediaContainer":{"Directory":[]}}"#, true),
            (#"{"MediaContainer":{}}"#, false),
            (#"{"MediaContainer":{"size":1}}"#, false),
            (#"{"MediaContainer":{"size":0,"totalSize":1,"Directory":[]}}"#, false),
            (#"{"MediaContainer":{"size":1,"totalSize":2,"Directory":[{"key":"warm","title":"Warm"}]}}"#, false),
            (#"{"MediaContainer":{"size":1,"offset":1,"Directory":[{"key":"warm","title":"Warm"}]}}"#, false),
            (#"{"MediaContainer":{"size":1,"Directory":[{"key":"warm","title":" "}]}}"#, false)
        ]
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [PlexAPIClientURLProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let client = PlexAPIClient(
            connection: PlexServerConnection(url: "https://example.com", token: "test", identifier: "server", name: "Server"),
            keychain: TestKeychain(), urlSession: session
        )
        for (json, valid) in responses {
            PlexAPIClientURLProtocol.install { _ in (200, Data(json.utf8)) }
            do {
                _ = try await client.getMoods(sectionKey: "1")
                XCTAssertTrue(valid, "Accepted incomplete mood response: \(json)")
            } catch PlexAPIError.invalidResponse {
                XCTAssertFalse(valid, "Rejected complete mood response: \(json)")
            }
        }
    }

    func testTrackRadioCreatesFreshStationAndOmitsSeed() async throws {
        PlexAPIClientURLProtocol.install { request in
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.url?.path, "/playQueues")

            let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems
            XCTAssertEqual(query?.first(where: { $0.name == "type" })?.value, "audio")
            let uri = try XCTUnwrap(query?.first(where: { $0.name == "uri" })?.value)
            XCTAssertTrue(uri.hasPrefix("server://server/com.plexapp.plugins.library/library/metadata/123/station/"))
            XCTAssertTrue(uri.hasSuffix("?type=10&includeSharedContent=1&maxDegreesOfSeparation=-1"))
            let stationID = try XCTUnwrap(uri.split(separator: "?").first?.split(separator: "/").last)
            XCTAssertEqual(stationID, Substring(stationID.lowercased()))

            return (200, Data(#"{"MediaContainer":{"Metadata":[{"ratingKey":"123","key":"/library/metadata/123","title":"Seed"},{"ratingKey":"456","key":"/library/metadata/456","title":"Recommendation"}]}}"#.utf8))
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [PlexAPIClientURLProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let client = PlexAPIClient(
            connection: PlexServerConnection(url: "https://example.com", token: "test", identifier: "server", name: "Server"),
            keychain: TestKeychain(),
            urlSession: session
        )

        let tracks = try await client.getTrackRadio(ratingKey: "123")

        XCTAssertEqual(tracks.map(\.ratingKey), ["456"])
    }

    func testDownloadQueueReusesPreparedJobAfterTransientMediaFailure() async throws {
        let lock = NSLock()
        var adds = 0
        var mediaRequests = 0
        PlexAPIClientURLProtocol.install { request in
            lock.lock()
            defer { lock.unlock() }
            switch request.url?.path {
            case "/downloadQueue":
                return (200, Data(#"{"MediaContainer":{"DownloadQueue":[{"id":3}]}}"#.utf8))
            case "/downloadQueue/3/add":
                adds += 1
                return (200, Data(#"{"MediaContainer":{"AddedQueueItems":[{"id":42}]}}"#.utf8))
            case "/downloadQueue/3/items/42":
                return (200, Data(#"{"MediaContainer":{"DownloadQueueItem":[{"id":42,"status":"available"}]}}"#.utf8))
            default:
                XCTAssertFalse(request.allowsCellularAccess)
                XCTAssertFalse(request.allowsConstrainedNetworkAccess)
                mediaRequests += 1
                return (mediaRequests == 1 ? 503 : 200, Data([1, 2, 3]))
            }
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [PlexAPIClientURLProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let client = PlexAPIClient(
            connection: PlexServerConnection(url: "https://example.com", token: "test", identifier: "server", name: "Server"),
            keychain: TestKeychain(), urlSession: session
        )
        do {
            _ = try await client.downloadTranscodedMediaViaQueue(trackRatingKey: "1", quality: .high, networkPolicy: .init())
            XCTFail("Expected a deferred server failure")
        } catch { XCTAssertEqual(PlexErrorClassification.classify(error), .serverError) }
        let result = try await client.downloadTranscodedMediaViaQueue(trackRatingKey: "1", quality: .high, networkPolicy: .init())
        defer { try? FileManager.default.removeItem(at: result.fileURL) }
        XCTAssertEqual(try Data(contentsOf: result.fileURL), Data([1, 2, 3]))
        XCTAssertEqual(adds, 1)
        XCTAssertEqual(mediaRequests, 2)
    }

    func testDownloadQueueCachesIDAndRefreshesItAfterNotFound() async throws {
        let stateLock = NSLock()
        var queueRequests = 0
        var addPaths: [String] = []
        PlexAPIClientURLProtocol.install { request in
            stateLock.lock()
            defer { stateLock.unlock() }

            let path = request.url?.path ?? ""
            if path == "/downloadQueue" {
                queueRequests += 1
                let id = queueRequests == 1 ? 3 : 4
                return (200, Data(#"{"MediaContainer":{"DownloadQueue":[{"id":\#(id)}]}}"#.utf8))
            }

            addPaths.append(path)
            if path == "/downloadQueue/3/add" {
                return (404, Data())
            }
            let itemID = addPaths.count == 2 ? 42 : 43
            return (200, Data(#"{"MediaContainer":{"AddedQueueItems":[{"id":\#(itemID)}]}}"#.utf8))
        }

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [PlexAPIClientURLProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let client = PlexAPIClient(
            connection: PlexServerConnection(
                url: "https://example.com",
                token: "token123",
                identifier: "server",
                name: "Server"
            ),
            keychain: TestKeychain(),
            urlSession: session
        )

        let first = try await client.enqueueDownloadQueueItem(
            metadataKey: "/library/metadata/1",
            quality: .high
        )
        let second = try await client.enqueueDownloadQueueItem(
            metadataKey: "/library/metadata/2",
            quality: .high
        )

        XCTAssertEqual(first.queueId, 4)
        XCTAssertEqual(first.itemId, 42)
        XCTAssertEqual(second.queueId, 4)
        XCTAssertEqual(second.itemId, 43)
        XCTAssertEqual(queueRequests, 2)
        XCTAssertEqual(addPaths, [
            "/downloadQueue/3/add",
            "/downloadQueue/4/add",
            "/downloadQueue/4/add"
        ])
    }

    func testConcurrentDownloadQueueEnqueuesShareQueueRequest() async throws {
        let stateLock = NSLock()
        var queueRequests = 0
        PlexAPIClientURLProtocol.install { request in
            stateLock.lock()
            defer { stateLock.unlock() }

            if request.url?.path == "/downloadQueue" {
                queueRequests += 1
                Thread.sleep(forTimeInterval: 0.05)
                return (200, Data(#"{"MediaContainer":{"DownloadQueue":[{"id":3}]}}"#.utf8))
            }
            return (200, Data(#"{"MediaContainer":{"AddedQueueItems":[{"id":42}]}}"#.utf8))
        }

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [PlexAPIClientURLProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let client = PlexAPIClient(
            connection: PlexServerConnection(
                url: "https://example.com",
                token: "token123",
                identifier: "server",
                name: "Server"
            ),
            keychain: TestKeychain(),
            urlSession: session
        )

        async let first = client.enqueueDownloadQueueItem(
            metadataKey: "/library/metadata/1",
            quality: .high
        )
        async let second = client.enqueueDownloadQueueItem(
            metadataKey: "/library/metadata/2",
            quality: .high
        )
        _ = try await (first, second)

        XCTAssertEqual(queueRequests, 1)
    }

    func testOnlyLyrics404IsDurablyUnavailable() {
        XCTAssertTrue(
            PlexAPIClient.isUnavailableLyricsResponse(PlexAPIError.httpError(statusCode: 404))
        )
        XCTAssertFalse(
            PlexAPIClient.isUnavailableLyricsResponse(PlexAPIError.httpError(statusCode: 500))
        )
        XCTAssertFalse(
            PlexAPIClient.isUnavailableLyricsResponse(
                PlexAPIError.networkError(URLError(.timedOut))
            )
        )
    }

    func testArtworkURLCanBeBuiltWithoutAClient() throws {
        let url = try XCTUnwrap(PlexAPIClient.artworkURL(
            serverURL: "https://example.com:32400",
            token: "token123",
            path: "/library/metadata/42/thumb",
            size: 80
        ))
        let components = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))

        XCTAssertEqual(components.path, "/photo/:/transcode")
        XCTAssertEqual(components.queryItems?.first(where: { $0.name == "url" })?.value, "/library/metadata/42/thumb")
        XCTAssertEqual(components.queryItems?.first(where: { $0.name == "width" })?.value, "80")
        XCTAssertEqual(components.queryItems?.first(where: { $0.name == "X-Plex-Token" })?.value, "token123")
    }

    func testTranscodeDecisionRetriesAfterConnectionFailure() async throws {
        PlexAPIClientURLProtocol.install { request in
            let host = request.url?.host ?? ""
            if host == "failed.example.com" {
                throw URLError(.timedOut)
            }
            if host == "stale.example.com" {
                return (500, Data())
            }
            return (
                200,
                Data(#"{"MediaContainer":{"Metadata":[{"Media":[{"Part":[{"decision":"transcode"}]}]}]}}"#.utf8)
            )
        }

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [PlexAPIClientURLProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }

        let client = PlexAPIClient(
            connection: PlexServerConnection(
                url: "https://failed.example.com",
                alternativeURLs: ["https://fallback.example.com"],
                token: "token123",
                identifier: "server",
                name: "Server"
            ),
            keychain: TestKeychain(),
            probeURLSession: session,
            urlSession: session
        )

        let result = try await client.callTranscodeDecision(
            queryItems: [URLQueryItem(name: "session", value: "session-1")]
        )
        let currentURL = try await client.getCurrentServerURL()

        XCTAssertEqual(result.decision, .transcode)
        XCTAssertEqual(currentURL, "https://fallback.example.com")
    }

    func testImmediateFailoverExcludesTheRequestURLThatJustFailed() async throws {
        PlexAPIClientURLProtocol.install { _ in (200, Data()) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [PlexAPIClientURLProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let client = PlexAPIClient(
            connection: PlexServerConnection(
                url: "https://failed.example.com",
                alternativeURLs: ["https://fallback.example.com"],
                token: "token123",
                identifier: "server",
                name: "Server"
            ),
            keychain: TestKeychain(),
            probeURLSession: session
        )

        let result = try await client.attemptFailover(excluding: "https://failed.example.com")

        XCTAssertEqual(result.selected?.url, "https://fallback.example.com")
    }

    func testUniversalStreamQueryItemsIncludeSeekOffset() async {
        let client = PlexAPIClient(
            connection: PlexServerConnection(
                url: "https://example.com",
                token: "token123",
                identifier: "server",
                name: "Server"
            ),
            keychain: TestKeychain()
        )

        let queryItems = await client.buildUniversalStreamQueryItems(
            ratingKey: "10101",
            quality: .high,
            sessionId: "session-1",
            startTime: 184.7
        )

        XCTAssertEqual(queryItems.first(where: { $0.name == "offset" })?.value, "184")
    }

    /// A forced transcode turns off PMS's direct streaming, so a compatible original cannot come
    /// back as its own bytes ("copy" or a direct part), at offset zero or from a seek offset.
    func testOriginalReusesOnlyMatchingPartMetadata() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [PlexAPIClientURLProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let client = PlexAPIClient(
            connection: PlexServerConnection(
                url: "https://example.com", token: "test", identifier: "server", name: "Server"),
            keychain: TestKeychain(), urlSession: session
        )
        let part = "/library/parts/1/123/file.flac"
        var paths: [String] = []
        PlexAPIClientURLProtocol.install { request in
            paths.append(request.url?.path ?? "")
            if request.url?.path == "/library/metadata/42" {
                return (
                    200,
                    Data(
                        #"{"MediaContainer":{"Metadata":[{"ratingKey":"42","key":"/library/metadata/42","title":"Song","Media":[{"audioCodec":"flac","container":"flac","Part":[{"key":"\#(part)"}]}]}]}}"#
                            .utf8)
                )
            }
            return (
                200, Data(#"{"MediaContainer":{"Metadata":[{"Media":[{"Part":[{"decision":"transcode"}]}]}]}}"#.utf8)
            )
        }
        for key in [part, part, "/library/parts/1/456/file.flac"] {
            let decision = try await client.makeStreamDecision(
                ratingKey: "42", trackStreamKey: key, quality: .original, metadataDurationSeconds: 123
            )
            switch decision {
            case let .directStream(actual):
                XCTAssertEqual(actual, part)
                XCTAssertEqual(key, part)
            case .progressiveTranscode:
                XCTAssertNotEqual(key, part)
            }
        }
        XCTAssertEqual(
            paths, ["/library/metadata/42", "/library/metadata/42", "/music/:/transcode/universal/decision"])
    }

    func testForcedTranscodeDecisionNeverReturnsTheOriginal() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [PlexAPIClientURLProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let client = PlexAPIClient(
            connection: PlexServerConnection(url: "https://example.com", token: "test", identifier: "server", name: "Server"),
            keychain: TestKeychain(), urlSession: session
        )
        PlexAPIClientURLProtocol.install { request in
            XCTAssertEqual(request.url?.path, "/music/:/transcode/universal/decision")
            let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let directStream = query.first { $0.name == "directStream" }?.value
            // PMS copies the original audio unless direct streaming is off (curl, 2026-11-09).
            let decision = directStream == "0" ? "transcode" : "copy"
            return (200, Data(#"{"MediaContainer":{"Metadata":[{"Media":[{"Part":[{"decision":"\#(decision)","key":"/library/parts/1/file.mp3"}]}]}]}}"#.utf8))
        }

        for (startTime, forceTranscode, expectsDirect) in [(0.0, false, true), (0, true, false), (60, false, false), (60, true, false)] {
            let decision = try await client.makeStreamDecision(
                ratingKey: "8536",
                trackStreamKey: "/library/parts/1/file.mp3",
                quality: .high,
                metadataDurationSeconds: 262,
                startTime: startTime,
                forceTranscode: forceTranscode
            )
            switch decision {
            case .directStream:
                XCTAssertTrue(expectsDirect, "start \(startTime) forced \(forceTranscode)")
            case let .progressiveTranscode(transcode):
                XCTAssertFalse(expectsDirect, "start \(startTime) forced \(forceTranscode)")
                let flags = transcode.queryItems.filter { ["directStream", "directStreamAudio"].contains($0.name) }
                XCTAssertEqual(flags.map(\.value), forceTranscode ? ["0", "0"] : ["1", "1"])
                XCTAssertEqual(transcode.queryItems.first { $0.name == "musicBitrate" }?.value, "320")
            }
        }
    }

    func testUniversalStreamFileExtensionUsesContentTypeForOriginalQuality() {
        XCTAssertEqual(
            PlexAPIClient.universalStreamFileExtension(quality: .original, contentType: "audio/flac"),
            "flac"
        )
        XCTAssertEqual(
            PlexAPIClient.universalStreamFileExtension(quality: .original, contentType: "audio/mp4"),
            "m4a"
        )
        XCTAssertEqual(
            PlexAPIClient.universalStreamFileExtension(quality: .original, contentType: "audio/mpeg"),
            "mp3"
        )
        XCTAssertEqual(
            PlexAPIClient.universalStreamFileExtension(quality: .original, contentType: "audio/wav"),
            "wav"
        )
        XCTAssertEqual(
            PlexAPIClient.universalStreamFileExtension(quality: .original, contentType: "audio/aac"),
            "aac"
        )
        XCTAssertEqual(
            PlexAPIClient.universalStreamFileExtension(quality: .original, contentType: "application/octet-stream"),
            "audio"
        )
    }

    func testUniversalStreamFileExtensionUsesMP3ForTranscodedQuality() {
        XCTAssertEqual(
            PlexAPIClient.universalStreamFileExtension(quality: .low, contentType: "audio/flac"),
            "mp3"
        )
    }

    func testPlexModelsDecoding() throws {
        // Test PlexTrack decoding
        let trackJSON = """
        {
            "ratingKey": "12345",
            "key": "/library/metadata/12345",
            "title": "Test Song",
            "parentTitle": "Test Album",
            "grandparentTitle": "Test Artist",
            "duration": 180000
        }
        """

        let track = try JSONDecoder().decode(PlexTrack.self, from: trackJSON.data(using: .utf8)!)
        XCTAssertEqual(track.ratingKey, "12345")
        XCTAssertEqual(track.title, "Test Song")
        XCTAssertEqual(track.durationSeconds, 180.0)
    }

    func testPlexTrackExposesAudioStreamId() throws {
        let trackJSON = """
        {
            "ratingKey": "12345",
            "key": "/library/metadata/12345",
            "title": "Test Song",
            "Media": [
                {
                    "Part": [
                        {
                            "key": "/library/parts/12345",
                            "Stream": [
                                { "id": 111, "streamType": 4 },
                                { "id": 222, "streamType": 2 }
                            ]
                        }
                    ]
                }
            ]
        }
        """

        let track = try JSONDecoder().decode(PlexTrack.self, from: Data(trackJSON.utf8))
        XCTAssertEqual(track.audioStreamId, 222)
    }

    func testPlexAlbumDecodesFormatTags() throws {
        let albumJSON = """
        {
            "ratingKey": "12321",
            "key": "/library/metadata/12321/children",
            "title": "A Little Rhythm and a Wicked Feeling",
            "Format": [
                {
                    "id": 32101,
                    "filter": "format=32101",
                    "tag": "EP"
                }
            ]
        }
        """

        let album = try JSONDecoder().decode(PlexAlbum.self, from: Data(albumJSON.utf8))
        XCTAssertEqual(album.format?.map(\.tag), ["EP"])
    }

    func testPlexLibraryFormatFiltersDecode() throws {
        let filtersJSON = """
        {
            "MediaContainer": {
                "Directory": [
                    {
                        "fastKey": "/library/sections/3/all?format=31744",
                        "key": "31744",
                        "title": "Album"
                    },
                    {
                        "fastKey": "/library/sections/3/all?format=32101",
                        "key": "32101",
                        "title": "EP"
                    }
                ]
            }
        }
        """

        let container = try JSONDecoder().decode(
            PlexMediaContainer<PlexLibraryFilterValue>.self,
            from: Data(filtersJSON.utf8)
        )
        XCTAssertEqual(container.mediaContainer.items.map(\.key), ["31744", "32101"])
        XCTAssertEqual(container.mediaContainer.items.map(\.title), ["Album", "EP"])
    }

    func testPlexLibrarySectionDecodesUpdatedAt() throws {
        let sectionJSON = """
        {
            "MediaContainer": {
                "Directory": [
                    {
                        "key": "3",
                        "title": "Music",
                        "type": "artist",
                        "updatedAt": 1782502159
                    }
                ]
            }
        }
        """

        let container = try JSONDecoder().decode(
            PlexMediaContainer<PlexLibrarySection>.self,
            from: Data(sectionJSON.utf8)
        )
        XCTAssertEqual(container.mediaContainer.items.first?.updatedAt, 1782502159)
    }

    func testPlexTrackDecodesMultipleLyricsStreamsAndSidecarFile() throws {
        let trackJSON = """
        {
            "ratingKey": "12345",
            "key": "/library/metadata/12345",
            "title": "Test Song",
            "Media": [
                {
                    "Part": [
                        {
                            "key": "/library/parts/12345",
                            "Stream": [
                                {
                                    "id": 111,
                                    "streamType": 4,
                                    "key": "/library/streams/111",
                                    "codec": "lrc",
                                    "format": "lrc",
                                    "timed": 1,
                                    "provider": "com.plexapp.agents.lyricfind"
                                },
                                {
                                    "id": 222,
                                    "streamType": 4,
                                    "key": "/library/streams/222",
                                    "codec": "lrc",
                                    "format": "lrc",
                                    "timed": 1,
                                    "provider": "localmedia",
                                    "file": "/music/Test Song.chord.lrc"
                                }
                            ]
                        }
                    ]
                }
            ]
        }
        """

        let track = try JSONDecoder().decode(PlexTrack.self, from: Data(trackJSON.utf8))
        XCTAssertEqual(track.lyricsStreams.map(\.id), [111, 222])
        XCTAssertEqual(track.normalLyricsStreams.map(\.id), [111])
        XCTAssertEqual(track.lyricsStream?.id, 111)
        XCTAssertEqual(track.chordCandidateStreams.map(\.id), [222])
        XCTAssertEqual(track.chordCandidateStreams.first?.file, "/music/Test Song.chord.lrc")
    }

    func testPlexTrackNormalLyricsStreamsPreferTimedButKeepUntimedFallbacks() throws {
        let trackJSON = """
        {
            "ratingKey": "12345",
            "key": "/library/metadata/12345",
            "title": "Test Song",
            "Media": [
                {
                    "Part": [
                        {
                            "Stream": [
                                {
                                    "id": 100,
                                    "streamType": 2,
                                    "codec": "mp3"
                                },
                                {
                                    "id": 111,
                                    "streamType": 4,
                                    "key": "/library/streams/111",
                                    "codec": "txt",
                                    "format": "txt",
                                    "timed": 0,
                                    "provider": "localmedia",
                                    "file": "/music/Test Song.txt"
                                },
                                {
                                    "id": 222,
                                    "streamType": 4,
                                    "key": "/library/streams/222",
                                    "codec": "lrc",
                                    "format": "lrc",
                                    "timed": 1,
                                    "provider": "com.plexapp.agents.lyricfind"
                                },
                                {
                                    "id": 333,
                                    "streamType": 4,
                                    "key": "/library/streams/333",
                                    "codec": "lrc",
                                    "format": "lrc",
                                    "timed": 1,
                                    "provider": "localmedia",
                                    "file": "/music/Test Song.chord.lrc"
                                }
                            ]
                        }
                    ]
                }
            ]
        }
        """

        let track = try JSONDecoder().decode(PlexTrack.self, from: Data(trackJSON.utf8))

        XCTAssertEqual(track.normalLyricsStreams.map(\.id), [222, 111])
        XCTAssertEqual(track.lyricsStream?.id, 222)
        XCTAssertEqual(track.chordCandidateStreams.map(\.id), [111, 333])
    }

    func testPlexRequestBuilderCanRequestPlainTextForRawLyrics() throws {
        let context = PlexRequestHeaderContext(
            clientIdentifier: "test-client",
            productName: "EnsembleTests",
            productVersion: "1",
            platformName: "iOS",
            deviceName: "Simulator"
        )
        let request = try PlexRequestBuilder(
            baseURL: "https://example.test",
            token: "token",
            headerContext: context
        ).makeRequest(
            method: "GET",
            path: "/library/streams/123",
            query: ["format": "lrc"],
            accept: "text/plain"
        )

        XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "text/plain")
        XCTAssertEqual(request.url?.query?.contains("format=lrc"), true)
    }

    func testPlexTimestampComparisonUsesQueryDelimiterForEquals() throws {
        let context = PlexRequestHeaderContext(
            clientIdentifier: "test-client",
            productName: "EnsembleTests",
            productVersion: "1",
            platformName: "iOS",
            deviceName: "Simulator"
        )
        let request = try PlexRequestBuilder(
            baseURL: "https://example.test",
            token: "token",
            headerContext: context
        ).makeRequest(
            method: "GET",
            path: "/library/sections/3/all",
            query: ["type": "8", "updatedAt>": "999"]
        )

        XCTAssertEqual(
            URLComponents(url: try XCTUnwrap(request.url), resolvingAgainstBaseURL: false)?
                .queryItems?
                .first(where: { $0.name.hasPrefix("updatedAt") })?
                .name,
            "updatedAt>"
        )
        XCTAssertTrue(try XCTUnwrap(request.url?.absoluteString).contains("updatedAt%3E=999"))
        XCTAssertFalse(try XCTUnwrap(request.url?.absoluteString).contains("updatedAt%3E%3D=999"))
    }

    func testGenreInventoryRequiresConsistentPagesAndUniqueIDs() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [PlexAPIClientURLProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let client = PlexAPIClient(
            connection: PlexServerConnection(
                url: "https://example.com", token: "test", identifier: "server", name: "Server"),
            keychain: TestKeychain(), urlSession: session
        )
        for (offset, total, id, complete) in [
            (1, 2, "B", true), (0, 2, "B", false), (1, 3, "B", false), (1, 2, "A", false),
        ] {
            PlexAPIClientURLProtocol.install { request in
                let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems
                let start = query?.first { $0.name == "X-Plex-Container-Start" }?.value
                let json =
                    start == "0"
                    ? #"{"MediaContainer":{"offset":0,"size":1,"totalSize":2,"Directory":[{"ratingKey":"A","key":"1","title":"Rock"}]}}"#
                    : #"{"MediaContainer":{"offset":\#(offset),"size":1,"totalSize":\#(total),"Directory":[{"ratingKey":"\#(id)","key":"2","title":"Jazz"}]}}"#
                return (200, Data(json.utf8))
            }
            let result = try await client.getGenreInventory(sectionKey: "1")
            XCTAssertEqual(result.items.map(\.key), ["1", "2"])
            XCTAssertEqual(result.ids, complete ? ["A", "B"] : nil)
        }
    }

    func testPagedLibraryInventoryRejectsPrematureEmptyPage() async throws {
        PlexAPIClientURLProtocol.install { request in
            let components = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)
            let start = components?.queryItems?.first {
                $0.name == "X-Plex-Container-Start"
            }?.value
            guard start == "0" else {
                return (200, Data(#"{"MediaContainer":{"size":0,"totalSize":501,"offset":500,"Metadata":[]}}"#.utf8))
            }

            let items = (0..<500)
                .map { #"{"ratingKey":"\#($0)"}"# }
                .joined(separator: ",")
            return (
                200,
                Data("{\"MediaContainer\":{\"size\":500,\"totalSize\":501,\"offset\":0,\"Metadata\":[\(items)]}}".utf8)
            )
        }

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [PlexAPIClientURLProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let client = PlexAPIClient(
            connection: PlexServerConnection(
                url: "https://example.com",
                token: "token123",
                identifier: "server",
                name: "Server"
            ),
            keychain: TestKeychain(),
            urlSession: session
        )

        do {
            _ = try await client.getTrackInventory(sectionKey: "3")
            XCTFail("Expected an incomplete paginated inventory to fail")
        } catch PlexAPIError.invalidResponse {
            // Expected: orphan deletion must not consume a partial inventory.
        }
    }

    func testPlexTrackDecodingFallsBackToFileNameWhenTitleMissing() throws {
        let trackJSON = """
        {
            "ratingKey": "12345",
            "key": "/library/metadata/12345",
            "title": "",
            "Media": [
                {
                    "Part": [
                        { "file": "/music/Boards of Canada/Geogaddi/1969.mp3" }
                    ]
                }
            ]
        }
        """

        let track = try JSONDecoder().decode(PlexTrack.self, from: Data(trackJSON.utf8))
        XCTAssertEqual(track.title, "1969")
        XCTAssertEqual(track.parentTitle, "Geogaddi")
    }

    func testPlexAlbumDecodingFallsBackToDirectoryNameWhenTitleMissing() throws {
        let albumJSON = """
        {
            "ratingKey": "album-1",
            "key": "/library/metadata/album-1",
            "title": "   ",
            "Media": [
                {
                    "Part": [
                        { "file": "/music/Boards of Canada/Music Has the Right to Children/Turquoise Hexagon Sun.mp3" }
                    ]
                }
            ]
        }
        """

        let album = try JSONDecoder().decode(PlexAlbum.self, from: Data(albumJSON.utf8))
        XCTAssertEqual(album.title, "Music Has the Right to Children")
    }

    func testPlexDeviceDecoding() throws {
        let deviceJSON = """
        {
            "name": "My Plex Server",
            "product": "Plex Media Server",
            "productVersion": "1.32.0",
            "platform": "Linux",
            "clientIdentifier": "abc123",
            "provides": "server",
            "owned": true,
            "connections": [
                {
                    "uri": "https://192.168.1.100:32400",
                    "local": true
                }
            ]
        }
        """

        let device = try JSONDecoder().decode(PlexDevice.self, from: deviceJSON.data(using: .utf8)!)
        XCTAssertEqual(device.name, "My Plex Server")
        XCTAssertTrue(device.isServer)
        XCTAssertNotNil(device.bestConnection)
    }

    func testServerCapabilitiesExposeTriStateFeatureSupport() {
        let unknown = PlexServerCapabilities()
        XCTAssertEqual(unknown.lyricsSupport, .unknown)
        XCTAssertEqual(unknown.radioSupport, .unknown)
        XCTAssertEqual(unknown.plexPassSupport, .unknown)

        let unsupported = PlexServerCapabilities(
            myPlexSubscription: false,
            ownerFeatures: "collections,home"
        )
        XCTAssertEqual(unsupported.lyricsSupport, .unsupported)
        XCTAssertEqual(unsupported.radioSupport, .unsupported)
        XCTAssertEqual(unsupported.plexPassSupport, .unsupported)

        let supported = PlexServerCapabilities(
            myPlexSubscription: nil,
            ownerFeatures: "lyrics,shared-radio,pass"
        )
        XCTAssertEqual(supported.lyricsSupport, .supported)
        XCTAssertEqual(supported.radioSupport, .supported)
        XCTAssertEqual(supported.plexPassSupport, .supported)
    }

    func testDeletePlaylistBuildsDeleteRequest() async throws {
        let keychain = TestKeychain()
        let client = PlexAPIClient(
            connection: PlexServerConnection(
                url: "https://example.com",
                token: "token123",
                identifier: "server",
                name: "Server"
            ),
            keychain: keychain
        )

        let request = try await client.makeServerRequest(
            url: "https://example.com",
            method: "DELETE",
            path: "/playlists/abc123"
        )

        XCTAssertEqual(request.httpMethod, "DELETE")
        XCTAssertEqual(request.url?.path, "/playlists/abc123")
        XCTAssertEqual(
            URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?
                .queryItems?
                .first(where: { $0.name == "X-Plex-Token" })?
                .value,
            "token123"
        )
    }

    func testMakeServerRequestRejectsInvalidBaseURL() async {
        let keychain = TestKeychain()
        let client = PlexAPIClient(
            connection: PlexServerConnection(
                url: "https://example.com",
                token: "token123",
                identifier: "server",
                name: "Server"
            ),
            keychain: keychain
        )

        do {
            _ = try await client.makeServerRequest(
                url: "http://%",
                method: "GET",
                path: "/library/sections"
            )
            XCTFail("Expected invalidURL error")
        } catch {
            guard case PlexAPIError.invalidURL = error else {
                XCTFail("Expected invalidURL, got \(error)")
                return
            }
        }
    }

    func testServerRequestsSkipURLSessionWhenNetworkUnavailable() async {
        let keychain = TestKeychain()
        let client = PlexAPIClient(
            connection: PlexServerConnection(
                url: "https://example.com",
                token: "token123",
                identifier: "server",
                name: "Server"
            ),
            keychain: keychain,
            isNetworkAvailable: { false }
        )

        do {
            _ = try await client.getLibrarySections()
            XCTFail("Expected offline network error")
        } catch PlexAPIError.networkError(let error as URLError) {
            XCTAssertEqual(error.code, .notConnectedToInternet)
        } catch {
            XCTFail("Expected notConnectedToInternet, got \(error)")
        }
    }

    func testServerRequestCancellationIsNotWrappedAsNetworkError() async {
        let keychain = TestKeychain()
        let client = PlexAPIClient(
            connection: PlexServerConnection(
                url: "https://example.com",
                token: "token123",
                identifier: "server",
                name: "Server"
            ),
            keychain: keychain,
            isNetworkAvailable: {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                return true
            }
        )

        let task = Task {
            try await client.getLibrarySections()
        }
        task.cancel()

        do {
            _ = try await task.value
            XCTFail("Expected cancellation")
        } catch is CancellationError {
            // Expected: cancellation should not be logged/retried as a network failure.
        } catch {
            XCTFail("Expected CancellationError, got \(error)")
        }
    }

    func testBatchTrackFetchDecodesMultipleTracks() throws {
        // Test batch metadata response with multiple tracks
        let batchJSON = """
        {
            "MediaContainer": {
                "size": 3,
                "Metadata": [
                    {
                        "ratingKey": "12345",
                        "key": "/library/metadata/12345",
                        "title": "Track One",
                        "parentTitle": "Album",
                        "grandparentTitle": "Artist",
                        "duration": 180000
                    },
                    {
                        "ratingKey": "12346",
                        "key": "/library/metadata/12346",
                        "title": "Track Two",
                        "parentTitle": "Album",
                        "grandparentTitle": "Artist",
                        "duration": 200000
                    },
                    {
                        "ratingKey": "12347",
                        "key": "/library/metadata/12347",
                        "title": "Track Three",
                        "parentTitle": "Album",
                        "grandparentTitle": "Artist",
                        "duration": 220000
                    }
                ]
            }
        }
        """

        let container = try JSONDecoder().decode(
            PlexMediaContainer<PlexTrack>.self,
            from: batchJSON.data(using: .utf8)!
        )
        
        XCTAssertEqual(container.mediaContainer.items.count, 3)
        XCTAssertEqual(container.mediaContainer.items[0].ratingKey, "12345")
        XCTAssertEqual(container.mediaContainer.items[0].title, "Track One")
        XCTAssertEqual(container.mediaContainer.items[1].ratingKey, "12346")
        XCTAssertEqual(container.mediaContainer.items[1].title, "Track Two")
        XCTAssertEqual(container.mediaContainer.items[2].ratingKey, "12347")
        XCTAssertEqual(container.mediaContainer.items[2].title, "Track Three")
    }
}
