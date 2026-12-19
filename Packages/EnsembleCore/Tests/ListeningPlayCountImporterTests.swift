import EnsemblePersistence
import XCTest
@testable import EnsembleCore

final class ListeningPlayCountImporterTests: XCTestCase {
    private let source = MusicSourceIdentifier.appleMusic
    private let t0 = Date(timeIntervalSince1970: 1_000_000)

    private struct Fixture {
        let importer: ListeningPlayCountImporter
        let history: ListeningHistoryRepository
        let defaults: UserDefaults
    }

    private func makeFixture(history failing: ((ListeningHistoryRepository) -> ListeningHistoryRepositoryProtocol)? = nil) -> Fixture {
        let history = ListeningHistoryRepository(coreDataStack: .inMemory())
        let suite = "ListeningPlayCountImporterTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        addTeardownBlock {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        return Fixture(
            importer: ListeningPlayCountImporter(history: failing?(history) ?? history, directory: directory, defaults: defaults),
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

    /// One full library pass the way the connector reports it; `unread` songs carry no count.
    private func sync(_ fixture: Fixture, _ tracks: [TrackUpsertInput], unread: Set<String> = [], at offset: TimeInterval) async {
        var batch = LibraryBatch(tracks: tracks, queryStartedAt: t0.addingTimeInterval(offset))
        batch.isFullMetadataPass = true
        batch.tracksWithoutPlayHistory = unread
        await fixture.importer.recordChanges(in: batch, source: source, provider: FakeCountSource())
    }

    private func appleRows(_ fixture: Fixture) async throws -> [ListenRecord] {
        try await fixture.history.fetchListens(limit: 1000).filter { $0.origin == .appleCountDelta }
    }

    func testFirstPassOnlyBaselinesAndLaterRisesWriteOnePlayEach() async throws {
        let f = makeFixture()
        await sync(f, [track("a", count: 5), track("b", count: 2)], at: 0)
        var rows = try await appleRows(f)
        XCTAssertTrue(rows.isEmpty, "counts that predate the feature are not plays")

        // "a" rose by two, "b" is unchanged, "c" is new with a count of its own.
        await sync(f, [track("a", count: 7, lastPlayed: 5_000), track("b", count: 2), track("c", count: 9)], at: 100)
        rows = try await appleRows(f)
        XCTAssertEqual(rows.map(\.trackKey), ["a", "a"])
        XCTAssertEqual(rows.map(\.startedAt), [Date(timeIntervalSince1970: 5_000), Date(timeIntervalSince1970: 5_000)])
        XCTAssertTrue(rows.allSatisfy { $0.completed && $0.title == "Song a" && $0.deviceName == nil })

        // The same counts again change nothing.
        await sync(f, [track("a", count: 7, lastPlayed: 5_000), track("c", count: 9)], at: 200)
        let again = try await appleRows(f)
        XCTAssertEqual(again.count, 2)
    }

    func testAnEnsemblePlayAndAnOutsidePlayCloseTogetherAreBothCountedOnce() async throws {
        let f = makeFixture()
        await sync(f, [track("a", count: 1), track("b", count: 1)], at: 0)
        let key = source.compositeKey
        for (index, trackKey) in ["a", "b", "b", "b"].enumerated() {
            try await f.history.record(ListenRecord(
                id: "e\(index)", sourceCompositeKey: key, trackKey: trackKey, title: "t",
                startedAt: t0.addingTimeInterval(10 + Double(index) * 300), completed: true, origin: .ensemble
            ))
        }
        // An Ensemble skip and an earlier play are not plays of this window.
        try await f.history.record(ListenRecord(
            id: "skip", sourceCompositeKey: key, trackKey: "a", title: "t", startedAt: t0.addingTimeInterval(20), completed: false, skipped: true, origin: .ensemble
        ))
        try await f.history.record(ListenRecord(
            id: "old", sourceCompositeKey: key, trackKey: "a", title: "t", startedAt: t0.addingTimeInterval(-500), completed: true, origin: .ensemble
        ))

        // "a" rose by 2 (one Ensemble play, so one outside it, dated seconds after the Ensemble play);
        // "b" rose by 2 but Ensemble made 3, so none are outside.
        await sync(f, [track("a", count: 3, lastPlayed: 1_000_015), track("b", count: 3, lastPlayed: 9_000)], at: 5_000)
        let rows = try await appleRows(f)
        XCTAssertEqual(rows.map(\.trackKey), ["a"])
    }

    func testFailedChunkKeepsItsBaselineAndRetryAddsEachPlayOnce() async throws {
        let failing = FailingOnce()
        let f = makeFixture { FailingHistory(wrapping: $0, failing: failing) }
        await sync(f, [track("a", count: 1)], at: 0)
        await sync(f, [track("a", count: 3, lastPlayed: 500)], at: 100)
        var rows = try await appleRows(f)
        XCTAssertTrue(rows.isEmpty)

        await sync(f, [track("a", count: 3, lastPlayed: 500)], at: 200)
        rows = try await appleRows(f)
        XCTAssertEqual(rows.count, 2)
        await sync(f, [track("a", count: 3, lastPlayed: 500)], at: 300)
        let again = try await appleRows(f)
        XCTAssertEqual(again.count, 2)
    }

    func testUnreadSongsKeepTheirBaselineAndAFirstRealCountIsOnlyABaseline() async throws {
        let f = makeFixture()
        await sync(f, [track("a", count: 8), track("b", count: 4), track("n", count: nil)], unread: ["n"], at: 0)
        // "b" is not read this pass and "a" dropped (a reset); "n" gets its first real count.
        await sync(f, [track("a", count: 2), track("b", count: nil), track("n", count: 6)], unread: ["b"], at: 100)
        var rows = try await appleRows(f)
        XCTAssertTrue(rows.isEmpty)

        // "a" re-baselined at 2, "b" still compares against its old 4, "n" against 6.
        await sync(f, [track("a", count: 3, lastPlayed: 300), track("b", count: 5, lastPlayed: 300), track("n", count: 6)], at: 200)
        rows = try await appleRows(f)
        XCTAssertEqual(rows.map(\.trackKey).sorted(), ["a", "b"])
    }

    func testWindowsSpanningAClearOrASwitchOffAreReBaselinedNotImported() async throws {
        let f = makeFixture()
        await sync(f, [track("a", count: 1), track("b", count: 1)], at: 0)

        // A Clear and a switch-off both fall inside this window: nothing is imported.
        SettingsManager.setListeningHistoryClearedAt(t0.addingTimeInterval(40), in: f.defaults)
        f.defaults.set(t0.addingTimeInterval(60).timeIntervalSince1970, forKey: SettingsManager.listeningHistoryDisabledAtKey)
        await sync(f, [track("a", count: 11, lastPlayed: 1_000_080), track("b", count: 4, lastPlayed: 1_000_080)], at: 100)
        var rows = try await appleRows(f)
        XCTAssertTrue(rows.isEmpty)

        // The next window starts after both, so its plays count.
        await sync(f, [track("a", count: 12, lastPlayed: 1_000_150), track("b", count: 4)], at: 200)
        rows = try await appleRows(f)
        XCTAssertEqual(rows.map(\.trackKey), ["a"])

        // While the switch is off the baseline still moves, so turning it on does not dump the gap.
        f.defaults.set(false, forKey: SettingsManager.listeningHistoryEnabledKey)
        await sync(f, [track("a", count: 15, lastPlayed: 1_000_250), track("b", count: 4)], at: 300)
        f.defaults.removeObject(forKey: SettingsManager.listeningHistoryEnabledKey)
        await sync(f, [track("a", count: 15), track("b", count: 4)], at: 400)
        rows = try await appleRows(f)
        XCTAssertEqual(rows.count, 1)
    }

    func testHiddenSongsAreRemovedFromReplayInAppleOrder() {
        func song(_ id: String, artist: String?) -> Track {
            Track(id: id, key: "apple-catalog", title: "Song \(id)", artistRatingKey: artist, sourceCompositeKey: source.compositeKey)
        }
        let hiddenArtist = HiddenMediaIdentity(kind: .artist, itemID: "apple-artist:9", sourceCompositeKey: source.compositeKey)
        let hiddenTrack = HiddenMediaIdentity(kind: .track, itemID: "3", sourceCompositeKey: source.compositeKey)
        let snapshot = HiddenMediaSnapshot(identities: [hiddenArtist, hiddenTrack])
        let library = ["2": song("i.2", artist: "apple-artist:9")]
        let visible = AppleMusicReplay.visible(
            [song("1", artist: nil), song("2", artist: "catalog-artist"), song("3", artist: nil), song("4", artist: nil)],
            inLibrary: library, hidden: snapshot
        )
        XCTAssertEqual(visible.map(\.id), ["1", "4"])
    }
}

private actor FailingOnce {
    private var failed = false
    func shouldFail() -> Bool { defer { failed = true }; return !failed }
}

/// Fails the first import it is asked for, like a store that was briefly unavailable.
private struct FailingHistory: ListeningHistoryRepositoryProtocol {
    let wrapping: ListeningHistoryRepository
    let failing: FailingOnce
    struct Unavailable: Error {}

    func importListens(_ listens: [ListenRecord], clearedAt: @escaping @Sendable () -> Date?) async throws -> Int {
        try await wrapping.importListens(listens, clearedAt: clearedAt)
    }
    func importCountDeltas(sourceCompositeKey: String, _ deltas: [CountDelta], clearedAt: @escaping @Sendable () -> Date?) async throws -> Int {
        if !deltas.isEmpty, await failing.shouldFail() { throw Unavailable() }
        return try await wrapping.importCountDeltas(sourceCompositeKey: sourceCompositeKey, deltas, clearedAt: clearedAt)
    }
    func record(_ listen: ListenRecord) async throws { try await wrapping.record(listen) }
    func upsertSyncedListens(_ listens: [ListenRecord], clearedAt: @escaping @Sendable () -> Date?) async throws -> Int {
        try await wrapping.upsertSyncedListens(listens, clearedAt: clearedAt)
    }
    func fetchOwnSyncableListens(deviceID: String, from: Date, to: Date) async throws -> [ListenRecord] {
        try await wrapping.fetchOwnSyncableListens(deviceID: deviceID, from: from, to: to)
    }
    func ownSyncableDayStarts(deviceID: String, calendar: Calendar) async throws -> Set<Date> {
        try await wrapping.ownSyncableDayStarts(deviceID: deviceID, calendar: calendar)
    }
    func count() async throws -> Int { try await wrapping.count() }
    func fetchListens(limit: Int) async throws -> [ListenRecord] { try await wrapping.fetchListens(limit: limit) }
    func deleteAll() async throws { try await wrapping.deleteAll() }
    func deleteListens(startedThrough cutoff: Date) async throws { try await wrapping.deleteListens(startedThrough: cutoff) }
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
