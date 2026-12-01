import EnsembleAPI
import EnsemblePersistence
import XCTest
@testable import EnsembleCore

final class ListeningHistoryImportTests: XCTestCase {
    private let source = MusicSourceIdentifier(type: .plex, accountId: "acct", serverId: "srv", libraryId: "3")

    // MARK: - Plex mapping

    /// Trimmed from a real `history/all` page: synthetic titles, the real field shapes.
    private let fixture = """
    {"MediaContainer":{"size":7,"totalSize":9,"offset":0,"Metadata":[
      {"historyKey":"/status/sessions/history/11","ratingKey":"101","librarySectionID":"3","title":"One","parentTitle":"Album A","grandparentTitle":"Artist A","type":"track","viewedAt":1000,"accountID":1,"deviceID":17},
      {"historyKey":"/status/sessions/history/12","ratingKey":"102","librarySectionID":"3","title":"Other account","parentTitle":"Album A","grandparentTitle":"Artist A","type":"track","viewedAt":1100,"accountID":2,"deviceID":4},
      {"historyKey":"/status/sessions/history/13","librarySectionID":"3","title":"Deleted item","parentTitle":"Album B","grandparentTitle":"Artist B","type":"track","viewedAt":1200,"accountID":1,"deviceID":17},
      {"historyKey":"/status/sessions/history/10","ratingKey":"105","librarySectionID":"3","parentTitle":"Album D","grandparentTitle":"Artist D","type":"track","viewedAt":900,"accountID":1,"deviceID":17},
      {"historyKey":"/status/sessions/history/14","ratingKey":"900","librarySectionID":"2","title":"An episode","grandparentTitle":"A Show","type":"episode","viewedAt":1300,"accountID":1,"deviceID":17},
      {"historyKey":"/status/sessions/history/15","ratingKey":"103","librarySectionID":"5","title":"Other library","type":"track","viewedAt":1400,"accountID":1,"deviceID":17},
      {"historyKey":"/status/sessions/history/16","ratingKey":"104","librarySectionID":"3","title":"Last","parentTitle":"Album C","grandparentTitle":"Artist C","type":"track","viewedAt":1500,"accountID":1,"deviceID":37}
    ]}}
    """

    private func fixturePage(offset: Int = 0, total: Int = 9) throws -> PlexHistoryPage {
        let container = try JSONDecoder().decode(PlexMediaContainer<PlexHistoryItem>.self, from: Data(fixture.utf8)).mediaContainer
        return PlexHistoryPage(items: container.items, offset: offset, totalSize: total)
    }

    func testOwnerPageKeepsOnlyTheOwnersTrackPlaysOfThisLibrary() throws {
        let page = try PlexConnector.listeningHistoryPage(
            from: fixturePage(), serverId: "srv", sectionKey: "3", ownsServer: true, expectedAccount: nil
        )

        XCTAssertEqual(page.entries.map(\.title), ["One", "Deleted item", "", "Last"])
        XCTAssertEqual(page.entries.map(\.trackKey), ["101", nil, "105", "104"])
        XCTAssertEqual(page.entries[0].id, "srv:/status/sessions/history/11")
        XCTAssertEqual(page.entries[0].artistName, "Artist A")
        XCTAssertEqual(page.entries[0].origin, .plexHistory)
        XCTAssertEqual(page.entries.map(\.deviceID), ["17", "17", "17", "37"])
        XCTAssertEqual(page.nextOffset, 7)
        XCTAssertEqual(page.coveredFrom, Date(timeIntervalSince1970: 900))
        XCTAssertEqual(page.coveredThrough, Date(timeIntervalSince1970: 1500))
        XCTAssertEqual(page.account, "1")
    }

    func testSharedUserPageMustNameOneAccountThatMatchesEarlierPages() throws {
        func shared(_ rows: String, expected: String? = nil) throws -> ListeningHistoryPage {
            let data = Data(#"{"MediaContainer":{"size":2,"totalSize":2,"offset":0,"Metadata":[\#(rows)]}}"#.utf8)
            let items = try JSONDecoder().decode(PlexMediaContainer<PlexHistoryItem>.self, from: data).mediaContainer.items
            return try PlexConnector.listeningHistoryPage(
                from: PlexHistoryPage(items: items, offset: 0, totalSize: 2),
                serverId: "srv", sectionKey: "3", ownsServer: false, expectedAccount: expected
            )
        }
        let a = #"{"historyKey":"/h/1","type":"track","viewedAt":1,"accountID":7},{"historyKey":"/h/2","type":"track","viewedAt":2,"accountID":7}"#
        XCTAssertEqual(try shared(a).account, "7")
        XCTAssertEqual(try shared(a, expected: "7").entries.count, 2)
        XCTAssertThrowsError(try shared(a, expected: "8"))
        XCTAssertThrowsError(try shared(#"{"historyKey":"/h/1","type":"track","viewedAt":1,"accountID":7},{"historyKey":"/h/2","type":"track","viewedAt":2,"accountID":8}"#))
        XCTAssertThrowsError(try shared(#"{"historyKey":"/h/1","type":"track","viewedAt":1,"accountID":7},{"historyKey":"/h/2","type":"track","viewedAt":2}"#))
    }

    func testLastPageHasNoNextOffset() throws {
        let page = try PlexConnector.listeningHistoryPage(
            from: fixturePage(offset: 3, total: 10), serverId: "srv", sectionKey: "3", ownsServer: true, expectedAccount: nil
        )
        XCTAssertNil(page.nextOffset)
    }

    // MARK: - Importer

    func testPagesByTimeAndContinuesByOffsetOnlyInsideOneSecond() async throws {
        let (importer, history, cursors) = makeImporter(pageSize: 3)
        // Times 1, 2, then five plays in second 3 (a full page of one second), then 4.
        let provider = FakeHistorySource(times: [1, 2, 3, 3, 3, 3, 3, 4])

        let added = await importer.importHistory(source: source, provider: provider)
        let total = try await history.count()
        let cursor = try await cursors.fetchCursor(scopeKey: source.compositeKey, scopeType: .listeningHistory)
        XCTAssertEqual(added, 8)
        XCTAssertEqual(total, 8)
        XCTAssertEqual(cursor?.lastIncrementalSyncAt, date(4))
        // A page spanning seconds asks again by time; only the one-second page continues by offset.
        XCTAssertEqual(provider.requests.map(\.offset), [0, 0, 3])
        XCTAssertEqual(provider.requests.map(\.since), [nil, date(3), date(3)])
    }

    func testRepeatImportReadsFromTheCursorAndAddsNothing() async throws {
        let (importer, history, cursors) = makeImporter()
        let provider = FakeHistorySource(times: [1, 2, 3])
        _ = await importer.importHistory(source: source, provider: provider)

        let (again, _, _) = makeImporter(history: history, cursors: cursors, now: date(1_000))
        let provider2 = FakeHistorySource(times: [1, 2, 3])
        let addedAgain = await again.importHistory(source: source, provider: provider2)
        let total = try await history.count()
        XCTAssertEqual(addedAgain, 0)
        XCTAssertEqual(provider2.requests.first?.since, date(3))
        XCTAssertEqual(total, 3)
    }

    func testEmptyPageThatReportsMoreResultsIsAFailedReadAndStopsWithoutLooping() async throws {
        let (importer, history, cursors) = makeImporter()
        let provider = FakeHistorySource(times: [], reportsMoreWhenEmpty: true)

        let added = await importer.importHistory(source: source, provider: provider)
        let total = try await history.count()
        let cursor = try await cursors.fetchCursor(scopeKey: source.compositeKey, scopeType: .listeningHistory)
        XCTAssertEqual(added, 0)
        XCTAssertEqual(total, 0)
        XCTAssertNil(cursor?.lastIncrementalSyncAt)
        XCTAssertEqual(provider.requests.count, 1)
    }

    func testFailureAfterOnePageKeepsStoredRowsAndTheCursorAtTheStoredPage() async throws {
        let (importer, history, cursors) = makeImporter(pageSize: 2)
        let provider = FakeHistorySource(times: [1, 2, 3, 4], failsAfterPages: 1)

        let added = await importer.importHistory(source: source, provider: provider)
        let total = try await history.count()
        let cursor = try await cursors.fetchCursor(scopeKey: source.compositeKey, scopeType: .listeningHistory)
        XCTAssertEqual(added, 2)
        XCTAssertEqual(total, 2)
        XCTAssertEqual(cursor?.lastIncrementalSyncAt, date(2))
    }

    func testSwitchTurnedOffWhileAPageIsInFlightStoresNothingAndKeepsTheCursor() async throws {
        let defaults = makeDefaults()
        let (importer, history, cursors) = makeImporter(defaults: defaults, pageSize: 2)
        let provider = FakeHistorySource(times: [1, 2, 3, 4], onFetch: { count in
            if count == 2 { defaults.set(false, forKey: SettingsManager.listeningHistoryEnabledKey) }
        })

        let added = await importer.importHistory(source: source, provider: provider)
        let total = try await history.count()
        let cursor = try await cursors.fetchCursor(scopeKey: source.compositeKey, scopeType: .listeningHistory)
        XCTAssertEqual(added, 2)
        XCTAssertEqual(total, 2)
        XCTAssertEqual(cursor?.lastIncrementalSyncAt, date(2))
    }

    func testSwitchOffImportsNothing() async throws {
        let defaults = makeDefaults()
        defaults.set(false, forKey: SettingsManager.listeningHistoryEnabledKey)
        let (importer, history, _) = makeImporter(defaults: defaults)
        let provider = FakeHistorySource(times: [1])

        let added = await importer.importHistory(source: source, provider: provider)
        let total = try await history.count()
        XCTAssertEqual(added, 0)
        XCTAssertEqual(total, 0)
        XCTAssertTrue(provider.requests.isEmpty)
    }

    func testAccountSeenOnTheFirstRunIsKeptAndAnotherAccountIsRefusedLater() async throws {
        let (importer, history, cursors) = makeImporter()
        _ = await importer.importHistory(source: source, provider: FakeHistorySource(times: [1], account: "7"))
        let stored = try await cursors.fetchCursor(scopeKey: source.compositeKey, scopeType: .listeningHistory)
        XCTAssertEqual(stored?.scopeValue, "7")

        let (later, _, _) = makeImporter(history: history, cursors: cursors, now: date(1_000))
        let other = FakeHistorySource(times: [1, 2], account: "8")
        let added = await later.importHistory(source: source, provider: other)
        let total = try await history.count()
        XCTAssertEqual(added, 0)
        XCTAssertEqual(total, 1)
        XCTAssertEqual(other.requests.first?.expectedAccount, "7")
    }

    // MARK: - Clear

    func testAfterAClearOnlyLaterPlaysComeBack() async throws {
        let defaults = makeDefaults()
        let (importer, history, cursors) = makeImporter(defaults: defaults)
        _ = await importer.importHistory(source: source, provider: FakeHistorySource(times: [1, 2, 3]))

        // Clear at 3.5: the stored cursor stays at 3, and the next read still returns play 3.
        SettingsManager.setListeningHistoryClearedAt(date(3.5), in: defaults)
        try await history.deleteAll()
        let (again, _, _) = makeImporter(history: history, cursors: cursors, defaults: defaults, now: date(1_000))
        let nothing = await again.importHistory(source: source, provider: FakeHistorySource(times: [1, 2, 3]))
        let afterClear = try await history.count()
        XCTAssertEqual(nothing, 0)
        XCTAssertEqual(afterClear, 0)

        let (later, _, _) = makeImporter(history: history, cursors: cursors, defaults: defaults, now: date(2_000))
        let provider = FakeHistorySource(times: [1, 2, 3, 4])
        let added = await later.importHistory(source: source, provider: provider)
        let total = try await history.count()
        XCTAssertEqual(added, 1)
        XCTAssertEqual(total, 1)
        XCTAssertEqual(provider.requests.first?.since, date(3.5))
    }

    func testANewSourceAfterAClearStartsFromTheClearNotFromNothing() async throws {
        let defaults = makeDefaults()
        SettingsManager.setListeningHistoryClearedAt(date(2.5), in: defaults)
        let (importer, history, _) = makeImporter(defaults: defaults)
        let provider = FakeHistorySource(times: [1, 2, 3])
        let added = await importer.importHistory(source: source, provider: provider)
        let total = try await history.count()
        XCTAssertEqual(added, 1)
        XCTAssertEqual(total, 1)
    }

    func testWithoutAClearANewSourceImportsFromTheBeginning() async throws {
        let (importer, _, _) = makeImporter()
        let provider = FakeHistorySource(times: [1, 2, 3])
        _ = await importer.importHistory(source: source, provider: provider)
        XCTAssertNil(provider.requests.first?.since)
    }

    // MARK: - Device information

    func testImportedRowsCarryTheDeviceTheServerNamesAndFailSoftWhenItCannot() async throws {
        let (importer, history, _) = makeImporter()
        let provider = FakeHistorySource(times: [1, 2, 3], devices: [
            "d1": ListeningDevice(name: " Living Room ", platform: "macos"),
        ])
        provider.deviceIDs = ["d1", "unknown", nil]
        _ = await importer.importHistory(source: source, provider: provider)

        let rows = try await history.fetchListens(limit: 10).sorted { $0.startedAt < $1.startedAt }
        XCTAssertEqual(rows.map(\.deviceName), ["Living Room", nil, nil])
        XCTAssertEqual(rows.map(\.devicePlatform), ["macOS", nil, nil])

        // A refused /devices read (a shared user's token) still imports every play.
        let (other, otherHistory, _) = makeImporter()
        let refusing = FakeHistorySource(times: [1, 2], devicesFail: true)
        refusing.deviceIDs = ["d1", "d1"]
        let added = await other.importHistory(source: source, provider: refusing)
        let stored = try await otherHistory.fetchListens(limit: 10)
        XCTAssertEqual(added, 2)
        XCTAssertEqual(stored.compactMap(\.deviceName), [])
        XCTAssertEqual(refusing.deviceReads, 1)
    }

    func testPlatformSpellingsMatchWhatTheRecorderWrites() {
        let spellings = ["macos", "Mac OS X", "IOS", "ipados", "WatchOS", "tvos", "Windows", " "]
        XCTAssertEqual(
            spellings.map { ListeningDevice(name: nil, platform: $0).platform },
            ["macOS", "macOS", "iOS", "iPadOS", "watchOS", "tvOS", "Windows", nil]
        )
    }

    // MARK: - Helpers

    private func date(_ seconds: TimeInterval) -> Date { Date(timeIntervalSince1970: seconds) }

    private func makeImporter(
        history: ListeningHistoryRepository? = nil,
        cursors: SyncCursorRepository? = nil,
        defaults: UserDefaults? = nil,
        pageSize: Int = 200,
        now: Date = Date(timeIntervalSince1970: 0)
    ) -> (ListeningHistoryImporter, ListeningHistoryRepository, SyncCursorRepository) {
        let stack = CoreDataStack.inMemory()
        let history = history ?? ListeningHistoryRepository(coreDataStack: stack)
        let cursors = cursors ?? SyncCursorRepository(coreDataStack: stack)
        let importer = ListeningHistoryImporter(
            history: history, cursors: cursors, defaults: defaults ?? makeDefaults(), pageSize: pageSize, now: { now }
        )
        return (importer, history, cursors)
    }

    private func makeDefaults() -> UserDefaults {
        let suite = "ListeningHistoryImportTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        return defaults
    }
}

/// A history list that answers like the server: plays on or after `since`, oldest first, by offset.
private final class FakeHistorySource: MusicSourceConnector, MusicSourceListeningHistoryProviding, MusicSourceListeningDevicesProviding, @unchecked Sendable {
    struct Request { let since: Date?; let offset: Int; let expectedAccount: String? }

    private let lock = NSLock()
    private let times: [TimeInterval]
    private let account: String?
    private let reportsMoreWhenEmpty: Bool
    private let failsAfterPages: Int?
    private let onFetch: (Int) -> Void
    private let devices: [String: ListeningDevice]
    private let devicesFail: Bool
    private var recorded: [Request] = []
    private var reads = 0
    /// The device id of each play, by position; nil entries carry none.
    var deviceIDs: [String?] = []
    var deviceReads: Int { lock.withLock { reads } }
    var requests: [Request] { lock.withLock { recorded } }

    var sourceIdentifier: MusicSourceIdentifier { MusicSourceIdentifier(type: .plex, accountId: "acct", serverId: "srv", libraryId: "3") }

    init(
        times: [TimeInterval],
        account: String? = nil,
        reportsMoreWhenEmpty: Bool = false,
        failsAfterPages: Int? = nil,
        devices: [String: ListeningDevice] = [:],
        devicesFail: Bool = false,
        onFetch: @escaping (Int) -> Void = { _ in }
    ) {
        self.devices = devices
        self.devicesFail = devicesFail
        self.times = times
        self.account = account
        self.reportsMoreWhenEmpty = reportsMoreWhenEmpty
        self.failsAfterPages = failsAfterPages
        self.onFetch = onFetch
    }

    func fetchListeningHistory(since: Date?, offset: Int, limit: Int, expectedAccount: String?) async throws -> ListeningHistoryPage {
        let count = lock.withLock { () -> Int in
            recorded.append(Request(since: since, offset: offset, expectedAccount: expectedAccount))
            return recorded.count
        }
        onFetch(count)
        if let failsAfterPages, count > failsAfterPages { throw PlexAPIError.invalidResponse }
        if reportsMoreWhenEmpty { return ListeningHistoryPage(entries: [], nextOffset: offset + limit, coveredFrom: nil, coveredThrough: nil) }

        let matching = times.enumerated().filter { since == nil || $0.element >= since!.timeIntervalSince1970 }
        let slice = Array(matching.dropFirst(offset).prefix(limit))
        let entries = slice.map {
            ListeningHistoryEntry(
                id: "srv:/h/\($0.offset)", trackKey: "t\($0.offset)", title: "Song \($0.offset)", artistName: nil, albumName: nil,
                playedAt: Date(timeIntervalSince1970: $0.element), origin: .plexHistory,
                deviceID: $0.offset < deviceIDs.count ? deviceIDs[$0.offset] : nil
            )
        }
        return ListeningHistoryPage(
            entries: entries,
            nextOffset: offset + slice.count < matching.count ? offset + slice.count : nil,
            coveredFrom: slice.first.map { Date(timeIntervalSince1970: $0.element) },
            coveredThrough: slice.last.map { Date(timeIntervalSince1970: $0.element) },
            account: account
        )
    }

    func fetchListeningDevices() async throws -> [String: ListeningDevice] {
        lock.withLock { reads += 1 }
        if devicesFail { throw PlexAPIError.invalidResponse }
        return devices
    }

    func fetchLibrary(plan: LibrarySyncPlan) async throws -> LibraryBatch { fatalError("unused") }
    func fetchPlaylistHeaders() async throws -> PlaylistHeaderList { fatalError("unused") }
    func fetchPlaylistBodies(for headers: [PlaylistUpsertInput]) async throws -> [PlaylistEntry] { fatalError("unused") }
    func getArtworkURL(path: String?, size: Int) async throws -> URL? { nil }
}
