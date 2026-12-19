import EnsembleDomain
import EnsemblePersistence
import XCTest
@testable import EnsembleCore

@MainActor
final class StatsViewModelTests: XCTestCase {
    private let plex = "plex:acct:srv:3"
    private let apple = "appleMusic:device:system:library"

    private func makeModel(
        connected: @escaping @MainActor () -> Set<String>,
        failing: FailingTotalsReader.Failure? = nil
    ) async throws -> StatsViewModel {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let repository = ListeningHistoryRepository(
            coreDataStack: .onDisk(at: directory.appendingPathComponent("Stats.sqlite"))
        )
        for (index, source) in [plex, apple].enumerated() {
            try await repository.record(ListenRecord(
                id: "l\(index)", sourceCompositeKey: source, trackKey: "t\(index)", title: "Song \(index)",
                artistName: "Artist", albumName: "Album", duration: 200, startedAt: Date(),
                secondsListened: 120, completed: true, skipped: false, origin: .ensemble
            ))
        }
        let suite = UserDefaults(suiteName: UUID().uuidString)!
        failing?.wrapped = repository
        return StatsViewModel(
            service: StatsService(reader: failing.map { FailingTotalsReader(failure: $0) } ?? repository),
            libraryRepository: EmptyLibraryRepository(),
            hiddenMediaStore: HiddenMediaStore(defaults: suite),
            connectedSources: connected
        )
    }

    func testASelectedSourceThatDisconnectsResetsToAllSources() async throws {
        var connected: Set<String> = [plex, apple]
        let model = try await makeModel { connected }
        await model.select(sourceCompositeKey: apple)
        XCTAssertEqual(model.snapshot?.totalSeconds, 120)

        connected = [plex]
        await model.reload()

        XCTAssertNil(model.sourceCompositeKey)
        XCTAssertEqual(model.snapshot?.totalSeconds, 120)
    }

    func testAHiddenSourcesListensLeaveTheSnapshotAndReturnWhenItIsShown() async throws {
        var counted: Set<String> = [plex, apple]
        let model = try await makeModel { counted }
        await model.reload()
        XCTAssertEqual(model.snapshot?.totalSeconds, 240)

        counted = [plex]   // the visibility profile or Focus hides Apple Music
        await model.reloadIfNeeded()
        XCTAssertEqual(model.snapshot?.totalSeconds, 120)

        counted = [plex, apple]
        await model.reloadIfNeeded()
        XCTAssertEqual(model.snapshot?.totalSeconds, 240)
    }

    /// A chosen source with no listening in the period is its own state, not "0 minutes"; every source is not.
    func testAChosenSourceWithNoListeningIsEmptyUntilEverySourceIsShown() async throws {
        let quiet = "plex:acct:srv:9"
        let model = try await makeModel { [self.plex, self.apple, quiet] }
        await model.reload()
        XCTAssertFalse(model.chosenSourceIsEmpty)
        await model.select(sourceCompositeKey: apple)
        XCTAssertFalse(model.chosenSourceIsEmpty)
        await model.select(sourceCompositeKey: quiet)
        XCTAssertTrue(model.chosenSourceIsEmpty)
        await model.select(sourceCompositeKey: nil)
        XCTAssertFalse(model.chosenSourceIsEmpty)
    }

    func testRowsResolvedForAnEarlierSnapshotAreNotCurrent() async throws {
        let model = try await makeModel { [self.plex, self.apple] }
        await model.reload()
        let before = model.revision
        await model.select(sourceCompositeKey: plex)
        XCTAssertGreaterThan(model.revision, before)

        let stale = await model.libraryItems(for: model.overviewCandidates, key: "\(before)")
        XCTAssertNotEqual(stale.key, "\(model.revision)")
    }

    func testReloadIfNeededSkipsWorkWhenNothingChanged() async throws {
        let model = try await makeModel { [self.plex, self.apple] }
        await model.reloadIfNeeded()
        let revision = model.revision
        await model.reloadIfNeeded()
        XCTAssertEqual(model.revision, revision)
    }

    /// A ranked artist opens its page whenever the library has it in a counted source, whichever copy the
    /// ranking happened to keep: a song the library no longer has (as on a week where that song led), its own
    /// song, or the artist's copy in a source that is not counted.
    func testARankedArtistResolvesByNameWhenItsCopyIsNotInTheLibrary() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let library = LibraryRepository(coreDataStack: .onDisk(at: directory.appendingPathComponent("Library.sqlite")))
        let hiddenLibrary = "plex:acct:srv:4"
        for (source, artist) in [(plex, "p1"), (apple, "a1"), (hiddenLibrary, "h1")] {
            let parts = source.split(separator: ":").map(String.init)
            _ = try await library.upsertMusicSource(
                compositeKey: source, type: parts[0], accountId: parts[1], serverId: parts[2], libraryId: parts[3],
                displayName: nil, accountName: nil
            )
            let name = artist == "h1" ? "Only Hidden" : "Aurora Vale"
            try await library.batchUpsertArtists(
                [ArtistUpsertInput(ratingKey: artist, key: "/artist/\(artist)", name: name, summary: nil, thumbPath: nil, artPath: nil, dateAdded: nil, dateModified: nil)],
                sourceCompositeKey: source
            )
        }
        let model = StatsViewModel(
            service: StatsService(reader: ListeningHistoryRepository(coreDataStack: .onDisk(at: directory.appendingPathComponent("Stats.sqlite")))),
            libraryRepository: library,
            hiddenMediaStore: HiddenMediaStore(defaults: UserDefaults(suiteName: UUID().uuidString)!),
            connectedSources: { [self.plex, self.apple] }
        )
        func artist(_ name: String, copyIn source: String) -> StatsEntry {
            StatsEntry(kind: .artist, id: "artist:\(name)|\(source)", title: name, subtitle: nil, seconds: 60, plays: 1, sourceCompositeKey: source, trackKey: "gone")
        }
        // The sources the found artist may come from; nil when it must not resolve.
        let cases: [(entry: StatsEntry, sources: Set<String>?)] = [
            (artist("Aurora Vale", copyIn: plex), [plex]),
            (artist("aurora vale", copyIn: apple), [apple]),
            (artist("Aurora Vale", copyIn: hiddenLibrary), [plex, apple]),
            (artist("Only Hidden", copyIn: hiddenLibrary), nil),
            (artist("Ghost Signal", copyIn: plex), nil),
        ]
        let items = await model.libraryItems(for: cases.map(\.entry), key: "")
        for (entry, sources) in cases {
            let found = items.artists[entry.id]?.sourceCompositeKey
            XCTAssertEqual(found.map { sources?.contains($0) ?? false }, sources.map { _ in true }, entry.id)
        }
    }

    /// A failed read is never shown as "no listening": loading, failure and empty stay three states, a retry
    /// recovers, and a failure after the snapshot landed keeps it on screen and fails only the insight cards.
    func testAFailedLoadIsNeitherEmptyNorStuckAndKeepsWhatLoaded() async throws {
        let failure = FailingTotalsReader.Failure()
        let model = try await makeModel(connected: { [self.plex, self.apple] }, failing: failure)
        XCTAssertEqual(model.phase, .loading)

        failure.everything = true
        await model.reload(includingInsights: true)
        XCTAssertEqual(model.phase, .failed)
        XCTAssertNil(model.hasListens, "a failed read must not read as an empty log")
        XCTAssertNil(model.snapshot)
        XCTAssertEqual(model.insightsPhase, .failed)

        failure.everything = false
        await model.reload()
        XCTAssertEqual(model.phase, .loaded)
        XCTAssertEqual(model.insightsPhase, .loaded)
        XCTAssertEqual(model.snapshot?.totalSeconds, 240)
        let cards = model.insights.count
        XCTAssertGreaterThan(cards, 0)

        failure.insightsOnly = true
        await model.select(range: .month)
        XCTAssertEqual(model.phase, .loaded)
        XCTAssertNotNil(model.snapshot)
        XCTAssertEqual(model.insightsPhase, .failed)
        XCTAssertEqual(model.insights.count, cards, "the earlier cards stay rather than flash empty")
    }
}

/// Reads through to a real repository, throwing on demand: every read, or only the time profile the insight
/// cards need (the snapshot never reads it).
private struct FailingTotalsReader: ListeningTotalsReading {
    final class Failure: @unchecked Sendable {
        var everything = false
        var insightsOnly = false
        var wrapped: ListeningTotalsReading?
    }

    struct ReadError: Error {}

    let failure: Failure
    private var base: ListeningTotalsReading { failure.wrapped! }

    private func check() throws { if failure.everything { throw ReadError() } }

    var changeGeneration: Int { base.changeGeneration }

    func trackTotals(in interval: DateInterval, sources: Set<String>?) async throws -> [ListenTrackTotal] {
        try check()
        return try await base.trackTotals(in: interval, sources: sources)
    }

    func secondsTotals(in intervals: [DateInterval], sources: Set<String>?) async throws -> [TimeInterval] {
        try check()
        return try await base.secondsTotals(in: intervals, sources: sources)
    }

    func earliestListen(sources: Set<String>?) async throws -> Date? {
        try check()
        return try await base.earliestListen(sources: sources)
    }

    func groups(by keys: [String], matching filter: ListenFilter, in interval: DateInterval, sources: Set<String>?) async throws -> [ListenGroup] {
        try check()
        return try await base.groups(by: keys, matching: filter, in: interval, sources: sources)
    }

    func firstListens(before end: Date, sources: Set<String>?) async throws -> [String: Date] {
        try check()
        return try await base.firstListens(before: end, sources: sources)
    }

    func timeProfile(in interval: DateInterval, sources: Set<String>?, calendar: Calendar) async throws -> ListenTimeProfile {
        try check()
        if failure.insightsOnly { throw ReadError() }
        return try await base.timeProfile(in: interval, sources: sources, calendar: calendar)
    }

    func reduceCompletedDays<State: Sendable>(
        in interval: DateInterval,
        sources: Set<String>?,
        calendar: Calendar,
        initial: State,
        _ step: @escaping @Sendable (inout State, Date, [CompletedSongCount]) -> Void
    ) async throws -> State {
        try check()
        return try await base.reduceCompletedDays(in: interval, sources: sources, calendar: calendar, initial: initial, step)
    }
}
