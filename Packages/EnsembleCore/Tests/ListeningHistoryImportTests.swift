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
        let page = try PlexConnector.listeningHistoryPage(from: fixturePage(), serverId: "srv", sectionKey: "3", ownsServer: true)

        XCTAssertEqual(page.entries.map(\.title), ["One", "Deleted item", "", "Last"])
        XCTAssertEqual(page.entries.map(\.trackKey), ["101", nil, "105", "104"])
        XCTAssertEqual(page.entries[0].id, "srv:/status/sessions/history/11")
        XCTAssertEqual(page.entries[0].artistName, "Artist A")
        XCTAssertEqual(page.entries[0].origin, .plexHistory)
        XCTAssertEqual(page.nextOffset, 7)
        XCTAssertEqual(page.coveredThrough, Date(timeIntervalSince1970: 1500))
    }

    func testSharedUserPageIsRefusedWhenItMixesAccounts() throws {
        XCTAssertThrowsError(
            try PlexConnector.listeningHistoryPage(from: fixturePage(), serverId: "srv", sectionKey: "3", ownsServer: false)
        )
    }

    func testLastPageHasNoNextOffset() throws {
        let page = try PlexConnector.listeningHistoryPage(
            from: fixturePage(offset: 3, total: 9), serverId: "srv", sectionKey: "3", ownsServer: true
        )
        XCTAssertNil(page.nextOffset)
    }

    // MARK: - Importer

    func testImportPagesStoresEachPlayOnceAndAdvancesTheCursor() async throws {
        let (importer, history, cursors) = makeImporter()
        let provider = StubHistoryProvider(pages: [
            .init(entries: [entry(1), entry(2)], nextOffset: 2, coveredThrough: date(2)),
            .init(entries: [entry(3)], nextOffset: nil, coveredThrough: date(3)),
        ])

        let added = await importer.importHistory(source: source, provider: provider)
        let total = try await history.count()
        let cursor = try await cursors.fetchCursor(scopeKey: source.compositeKey, scopeType: .listeningHistory)
        XCTAssertEqual(added, 3)
        XCTAssertEqual(total, 3)
        XCTAssertEqual(cursor?.lastIncrementalSyncAt, date(3))

        // A second pass from the stored cursor re-reads the newest play and adds nothing.
        let (again, _, _) = makeImporter(history: history, cursors: cursors, now: date(1_000))
        let provider2 = StubHistoryProvider(pages: [.init(entries: [entry(3)], nextOffset: nil, coveredThrough: date(3))])
        let addedAgain = await again.importHistory(source: source, provider: provider2)
        let requestedSince = provider2.requests.first?.since
        let totalAgain = try await history.count()
        XCTAssertEqual(addedAgain, 0)
        XCTAssertEqual(requestedSince, date(3))
        XCTAssertEqual(totalAgain, 3)
    }

    func testFailureAfterOnePageKeepsStoredRowsAndTheCursorAtTheStoredPage() async throws {
        let (importer, history, cursors) = makeImporter()
        let provider = StubHistoryProvider(
            pages: [.init(entries: [entry(1), entry(2)], nextOffset: 2, coveredThrough: date(2))],
            thenFails: true
        )

        let added = await importer.importHistory(source: source, provider: provider)
        let total = try await history.count()
        let cursor = try await cursors.fetchCursor(scopeKey: source.compositeKey, scopeType: .listeningHistory)
        XCTAssertEqual(added, 2)
        XCTAssertEqual(total, 2)
        XCTAssertEqual(cursor?.lastIncrementalSyncAt, date(2))
    }

    func testFailedOrEmptyReadChangesNothing() async throws {
        let (importer, history, cursors) = makeImporter()
        _ = await importer.importHistory(source: source, provider: StubHistoryProvider(pages: [
            .init(entries: [entry(1)], nextOffset: nil, coveredThrough: date(1)),
        ]))

        let (later, _, _) = makeImporter(history: history, cursors: cursors, now: date(1_000))
        let failing = await later.importHistory(source: source, provider: StubHistoryProvider(pages: [], thenFails: true))
        let (muchLater, _, _) = makeImporter(history: history, cursors: cursors, now: date(2_000))
        let empty = await muchLater.importHistory(source: source, provider: StubHistoryProvider(pages: [
            .init(entries: [], nextOffset: nil, coveredThrough: nil),
        ]))

        let total = try await history.count()
        let cursor = try await cursors.fetchCursor(scopeKey: source.compositeKey, scopeType: .listeningHistory)
        XCTAssertEqual(failing, 0)
        XCTAssertEqual(empty, 0)
        XCTAssertEqual(total, 1)
        XCTAssertEqual(cursor?.lastIncrementalSyncAt, date(1))
    }

    func testSwitchOffImportsNothing() async throws {
        let defaults = makeDefaults()
        defaults.set(false, forKey: SettingsManager.listeningHistoryEnabledKey)
        let (importer, history, _) = makeImporter(defaults: defaults)
        let provider = StubHistoryProvider(pages: [.init(entries: [entry(1)], nextOffset: nil, coveredThrough: date(1))])

        let added = await importer.importHistory(source: source, provider: provider)
        let total = try await history.count()
        XCTAssertEqual(added, 0)
        XCTAssertEqual(total, 0)
        XCTAssertTrue(provider.requests.isEmpty)
    }

    // MARK: - Helpers

    private func date(_ seconds: TimeInterval) -> Date { Date(timeIntervalSince1970: seconds) }

    private func entry(_ n: Int) -> ListeningHistoryEntry {
        ListeningHistoryEntry(
            id: "srv:/h/\(n)", trackKey: "t\(n)", title: "Song \(n)", artistName: "Artist", albumName: "Album",
            playedAt: date(TimeInterval(n)), origin: .plexHistory
        )
    }

    private func makeImporter(
        history: ListeningHistoryRepository? = nil,
        cursors: SyncCursorRepository? = nil,
        defaults: UserDefaults? = nil,
        now: Date = Date(timeIntervalSince1970: 0)
    ) -> (ListeningHistoryImporter, ListeningHistoryRepository, SyncCursorRepository) {
        let stack = CoreDataStack.inMemory()
        let history = history ?? ListeningHistoryRepository(coreDataStack: stack)
        let cursors = cursors ?? SyncCursorRepository(coreDataStack: stack)
        let importer = ListeningHistoryImporter(
            history: history, cursors: cursors, defaults: defaults ?? makeDefaults(), now: { now }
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

/// Serves the given pages in order, then optionally fails; it is both a history source and a connector.
private final class StubHistoryProvider: MusicSourceConnector, MusicSourceListeningHistoryProviding, @unchecked Sendable {
    struct Request { let since: Date?; let offset: Int }

    private let lock = NSLock()
    private var remaining: [ListeningHistoryPage]
    private let thenFails: Bool
    private var recorded: [Request] = []
    var requests: [Request] { lock.withLock { recorded } }

    var sourceIdentifier: MusicSourceIdentifier { MusicSourceIdentifier(type: .plex, accountId: "acct", serverId: "srv", libraryId: "3") }

    init(pages: [ListeningHistoryPage], thenFails: Bool = false) {
        remaining = pages
        self.thenFails = thenFails
    }

    func fetchListeningHistory(since: Date?, offset: Int, limit: Int) async throws -> ListeningHistoryPage {
        try lock.withLock {
            recorded.append(Request(since: since, offset: offset))
            if remaining.isEmpty {
                if thenFails { throw PlexAPIError.invalidResponse }
                return ListeningHistoryPage(entries: [], nextOffset: nil, coveredThrough: nil)
            }
            return remaining.removeFirst()
        }
    }

    func fetchLibrary(plan: LibrarySyncPlan) async throws -> LibraryBatch { fatalError("unused") }
    func fetchPlaylistHeaders() async throws -> PlaylistHeaderList { fatalError("unused") }
    func fetchPlaylistBodies(for headers: [PlaylistUpsertInput]) async throws -> [PlaylistEntry] { fatalError("unused") }
    func getArtworkURL(path: String?, size: Int) async throws -> URL? { nil }
}
