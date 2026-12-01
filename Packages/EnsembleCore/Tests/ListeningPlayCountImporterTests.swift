import EnsemblePersistence
import XCTest
@testable import EnsembleCore

final class ListeningPlayCountImporterTests: XCTestCase {
    private let source = MusicSourceIdentifier.appleMusic
    private let t0 = Date(timeIntervalSince1970: 1_000_000)

    private struct Fixture {
        let importer: ListeningPlayCountImporter
        let writer: LibraryWriter
        let history: ListeningHistoryRepository
        let defaults: UserDefaults
    }

    private func makeFixture() -> Fixture {
        let stack = CoreDataStack.inMemory()
        let library = LibraryRepository(coreDataStack: stack)
        let cursors = SyncCursorRepository(coreDataStack: stack)
        let history = ListeningHistoryRepository(coreDataStack: stack)
        let suite = "ListeningPlayCountImporterTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        return Fixture(
            importer: ListeningPlayCountImporter(history: history, library: library, cursors: cursors, defaults: defaults),
            writer: LibraryWriter(
                libraryRepository: library, playlistRepository: PlaylistRepository(coreDataStack: stack),
                syncCursorRepository: cursors, pendingMutationRepository: nil
            ),
            history: history,
            defaults: defaults
        )
    }

    private func track(_ id: String, count: Int?, lastPlayed: TimeInterval? = nil) -> TrackUpsertInput {
        TrackUpsertInput(
            ratingKey: id, key: id, title: "Song \(id)", artistName: "Artist", albumName: "Album", albumRatingKey: nil,
            trackNumber: 1, discNumber: 1, duration: 200_000, thumbPath: nil, streamKey: nil, dateAdded: nil,
            dateModified: nil, lastPlayed: lastPlayed.map(Date.init(timeIntervalSince1970:)), rating: nil,
            playCount: count
        )
    }

    /// One library pass the way the connector reports it, run the way the sync coordinator runs it.
    private func sync(
        _ fixture: Fixture,
        _ tracks: [TrackUpsertInput],
        unread: Set<String> = [],
        at offset: TimeInterval
    ) async throws {
        var batch = LibraryBatch(tracks: tracks, queryStartedAt: t0.addingTimeInterval(offset))
        batch.isFullMetadataPass = true
        batch.tracksWithoutPlayHistory = unread
        let baseline = await fixture.importer.recordChanges(in: batch, source: source, provider: FakeCountSource())
        try await fixture.writer.apply(batch, to: source)
        if let baseline { await fixture.importer.commitBaseline(for: source, at: baseline) }
    }

    private func appleRows(_ fixture: Fixture) async throws -> [ListenRecord] {
        try await fixture.history.fetchListens(limit: 1000).filter { $0.origin == .appleCountDelta }
    }

    func testFirstPassOnlyBaselinesAndLaterRisesWriteOnePlayEach() async throws {
        let f = makeFixture()
        try await sync(f, [track("a", count: 5), track("b", count: 2)], at: 0)
        var rows = try await appleRows(f)
        XCTAssertTrue(rows.isEmpty, "counts that predate the feature are not plays")

        // "a" rose by two, "b" is unchanged, "c" is new with a count of its own.
        try await sync(f, [track("a", count: 7, lastPlayed: 5_000), track("b", count: 2), track("c", count: 9)], at: 100)
        rows = try await appleRows(f)
        XCTAssertEqual(rows.map(\.trackKey), ["a", "a"])
        XCTAssertEqual(rows.map(\.startedAt), [Date(timeIntervalSince1970: 5_000), Date(timeIntervalSince1970: 5_000)])
        XCTAssertTrue(rows.allSatisfy { $0.completed && $0.title == "Song a" && $0.deviceName == nil && $0.duration == 200 })

        // The same counts again change nothing.
        try await sync(f, [track("a", count: 7, lastPlayed: 5_000), track("c", count: 9)], at: 200)
        let again = try await appleRows(f)
        XCTAssertEqual(again.count, 2)
    }

    func testPassThatFailedToApplyDoesNotDuplicateWhenRepeated() async throws {
        let f = makeFixture()
        try await sync(f, [track("a", count: 1)], at: 0)
        var batch = LibraryBatch(tracks: [track("a", count: 3, lastPlayed: 500)], queryStartedAt: t0.addingTimeInterval(50))
        batch.isFullMetadataPass = true
        // Rows were written, then the apply never happened, so the baseline stayed put.
        _ = await f.importer.recordChanges(in: batch, source: source, provider: FakeCountSource())
        try await sync(f, [track("a", count: 3, lastPlayed: 500)], at: 60)
        let rows = try await appleRows(f)
        XCTAssertEqual(rows.count, 2)
    }

    func testEnsemblePlaysAreSubtractedAndNeverGoNegative() async throws {
        let f = makeFixture()
        try await sync(f, [track("a", count: 1), track("b", count: 1)], at: 0)
        let key = source.compositeKey
        for (index, trackKey) in ["a", "a", "b", "b", "b"].enumerated() {
            try await f.history.record(ListenRecord(
                id: "e\(index)", sourceCompositeKey: key, trackKey: trackKey, title: "t",
                startedAt: t0.addingTimeInterval(10 + Double(index) * 300), completed: true, origin: .ensemble
            ))
        }
        // An Ensemble skip is not a play Apple counted as one, and an earlier play is outside the span.
        try await f.history.record(ListenRecord(
            id: "skip", sourceCompositeKey: key, trackKey: "a", title: "t", startedAt: t0.addingTimeInterval(20), completed: false, skipped: true, origin: .ensemble
        ))
        try await f.history.record(ListenRecord(
            id: "old", sourceCompositeKey: key, trackKey: "a", title: "t", startedAt: t0.addingTimeInterval(-500), completed: true, origin: .ensemble
        ))

        // "a" rose by 3 (2 Ensemble plays: 1 outside), "b" rose by 2 (3 Ensemble plays: none outside).
        try await sync(f, [track("a", count: 4, lastPlayed: 9_000), track("b", count: 3, lastPlayed: 9_000)], at: 5_000)
        let rows = try await appleRows(f)
        XCTAssertEqual(rows.map(\.trackKey), ["a"])
    }

    func testCountDropAndUnreadSongsWriteNothingAndKeepTheirBaselines() async throws {
        let f = makeFixture()
        try await sync(f, [track("a", count: 8), track("b", count: 4)], at: 0)
        // "a" dropped (a reset) and "b" was not read; neither writes rows.
        try await sync(f, [track("a", count: 2), track("b", count: nil)], unread: ["b"], at: 100)
        var rows = try await appleRows(f)
        XCTAssertTrue(rows.isEmpty)

        // "a" is re-baselined at 2, and "b" still compares against its old 4.
        try await sync(f, [track("a", count: 3, lastPlayed: 300), track("b", count: 5, lastPlayed: 300)], at: 200)
        rows = try await appleRows(f)
        XCTAssertEqual(rows.map(\.trackKey).sorted(), ["a", "b"])
    }

    func testSwitchOffKeepsBaselinesCurrentAndClearDropsOlderPlays() async throws {
        let f = makeFixture()
        try await sync(f, [track("a", count: 1), track("b", count: 1)], at: 0)

        f.defaults.set(false, forKey: SettingsManager.listeningHistoryEnabledKey)
        try await sync(f, [track("a", count: 4, lastPlayed: 500), track("b", count: 1)], at: 100)
        f.defaults.removeObject(forKey: SettingsManager.listeningHistoryEnabledKey)
        // Turned back on: the gap is not dumped as plays.
        try await sync(f, [track("a", count: 4, lastPlayed: 500), track("b", count: 1)], at: 200)
        var rows = try await appleRows(f)
        XCTAssertTrue(rows.isEmpty)

        // A play dated at or before the Clear is dropped; a later one is kept.
        SettingsManager.setListeningHistoryClearedAt(Date(timeIntervalSince1970: 1_000), in: f.defaults)
        try await sync(f, [track("a", count: 5, lastPlayed: 1_000), track("b", count: 2, lastPlayed: 1_001)], at: 300)
        rows = try await appleRows(f)
        XCTAssertEqual(rows.map(\.trackKey), ["b"])
    }
}

private final class FakeCountSource: MusicSourceConnector, MusicSourcePlayCountReporting, @unchecked Sendable {
    var sourceIdentifier: MusicSourceIdentifier { .appleMusic }
    func fetchLibrary(plan: LibrarySyncPlan) async throws -> LibraryBatch { fatalError("unused") }
    func fetchPlaylistHeaders() async throws -> PlaylistHeaderList { fatalError("unused") }
    func fetchPlaylistBodies(for headers: [PlaylistUpsertInput]) async throws -> [PlaylistEntry] { fatalError("unused") }
    func getHomeHubs(limit: Int) async throws -> [Hub] { [] }
    func getHomeHubResult(limit: Int) async throws -> MusicSourceHubFetchResult { fatalError("unused") }
    func getArtworkURL(path: String?, size: Int) async throws -> URL? { nil }
}
