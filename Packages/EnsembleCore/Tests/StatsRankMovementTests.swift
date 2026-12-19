import XCTest
@testable import EnsembleCore

/// Rank movement against the previous period. Monday 2026-11-30 is "now": the week is 24 to 30 November,
/// the one before it 17 to 23 November.
extension StatsInsightsTests {
    private func movements(
        _ rows: [ListenRecord],
        range: StatsRange = .week,
        by metric: StatsMetric = .minutes
    ) async throws -> [String: RankMovement]? {
        let stats = try await makeService(rows)
        let snapshot = try await stats.snapshot(for: StatsPeriod(range: range), now: now)
        guard let previous = try await stats.previousRanking(for: snapshot) else { return nil }
        return Dictionary(uniqueKeysWithValues: snapshot.topSongs(by: metric).enumerated().map { index, entry in
            (entry.title, previous.movement(of: entry, rank: index + 1, by: metric))
        })
    }

    private func song(_ title: String, _ day: String, seconds: TimeInterval, completed: Bool = true) -> ListenRecord {
        listen("\(title)-\(day)", track: title, title: title, at: "2026-11-\(day)T09:00", seconds: seconds, completed: completed)
    }

    func testMovementIsUpDownSameOrNew() async throws {
        let found = try await movements([
            song("Alpha", "18", seconds: 600), song("Beta", "18", seconds: 300), song("Gamma", "18", seconds: 100),
            song("Beta", "25", seconds: 700), song("Alpha", "25", seconds: 400),
            song("Delta", "25", seconds: 200), song("Gamma", "25", seconds: 100),
        ])
        XCTAssertEqual(found?["Beta"], .up(places: 1, from: 2))
        XCTAssertEqual(found?["Alpha"], .down(places: 1, from: 1))
        XCTAssertEqual(found?["Delta"], .new)
        XCTAssertEqual(found?["Gamma"], .down(places: 1, from: 3))

        let same = try await movements([
            song("Alpha", "18", seconds: 600), song("Beta", "18", seconds: 300),
            song("Alpha", "25", seconds: 500), song("Beta", "25", seconds: 200),
        ])
        XCTAssertEqual(same?["Alpha"], RankMovement.same)
        XCTAssertEqual(same?["Beta"], RankMovement.same)
    }

    func testMovementFollowsTheMeasureTheListIsRankedBy() async throws {
        // By plays Beta (two plays) leads Alpha last week; this week Alpha does.
        let found = try await movements([
            song("Alpha", "18", seconds: 900), song("Beta", "18", seconds: 60), song("Beta", "19", seconds: 60),
            song("Alpha", "25", seconds: 60), song("Alpha", "26", seconds: 60), song("Alpha", "27", seconds: 60),
            song("Beta", "25", seconds: 60),
        ], by: .plays)
        XCTAssertEqual(found?["Alpha"], .up(places: 1, from: 2))
        XCTAssertEqual(found?["Beta"], .down(places: 1, from: 1))
    }

    func testNoMarkersWithoutAPreviousPeriodOrForAllTime() async throws {
        let first = try await movements([song("Alpha", "25", seconds: 300), song("Beta", "26", seconds: 200)])
        XCTAssertNil(first, "nothing listened to the week before: no entry is flagged new")
        let allTime = try await movements([song("Alpha", "18", seconds: 300), song("Beta", "25", seconds: 200)], range: .allTime)
        XCTAssertNil(allTime)
    }

    func testAnEntryRankedBeyondTheCapMovedUpAndOneHeardButUnrankedShowsNothing() {
        let entry = StatsEntry(kind: .song, id: "song:x", title: "X", subtitle: nil, seconds: 60, plays: 1, sourceCompositeKey: "s", trackKey: "x")
        let previous = StatsPreviousRanking(
            ranks: ["song|minutes": ["song:x": 150], "song|plays": [:]],
            heard: ["song:x"]
        )
        XCTAssertEqual(previous.movement(of: entry, rank: 60, by: .minutes), .up(places: 90, from: 150))
        // Heard last period but without a completed play: not ranked by plays, so no "new" marker either.
        XCTAssertEqual(previous.movement(of: entry, rank: 60, by: .plays), RankMovement.same)
    }

    func testHeardCountsEitherMeasure() {
        func entry(_ id: String, seconds: TimeInterval, plays: Int) -> StatsEntry {
            StatsEntry(kind: .song, id: id, title: id, subtitle: nil, seconds: seconds, plays: plays, sourceCompositeKey: "s", trackKey: id)
        }
        // Heard last period for a completed play of unknown length: unranked by minutes, but not "new".
        let unknownLength = entry("song:u", seconds: 0, plays: 2)
        let previous = StatsPreviousRanking(StatsSnapshot(
            period: StatsPeriod(range: .week), interval: nil, totalSeconds: 60, previousSeconds: nil,
            songCount: 2, artistCount: 0, buckets: [], songs: [unknownLength, entry("song:k", seconds: 60, plays: 1)],
            artists: [], albums: [], sources: nil, previousInterval: nil, artistNames: ArtistNameResolver(names: [String?]())
        ))
        XCTAssertEqual(previous?.movement(of: unknownLength, rank: 3, by: .minutes), RankMovement.same)
    }

    func testThePreviousPeriodIsTheSnapshotsOwnAndIdentitiesComeFromBothPeriods() async throws {
        // Last week holds "June"; this week "Jane" and a damaged "J\u{FFFD}ne". Read alone, this week would fold the
        // damaged name into Jane; with last week's June in the union it matches two clean names and stays apart.
        let stats = try await makeService([
            listen("a", artist: "June", at: "2026-11-18T09:00"),
            listen("b", track: "t2", artist: "Jane", at: "2026-11-25T09:00"),
            listen("c", track: "t3", artist: "J\u{FFFD}ne", at: "2026-11-26T09:00"),
        ])
        let snapshot = try await stats.snapshot(for: StatsPeriod(range: .week), now: now)
        XCTAssertEqual(snapshot.previousInterval, DateInterval(start: date("2026-11-17T00:00"), end: date("2026-11-24T00:00")))
        XCTAssertEqual(snapshot.artistCount, 2)
        let previous = try await stats.previousRanking(for: snapshot)
        let jane = try XCTUnwrap(snapshot.topArtists(by: .minutes).first { $0.title == "Jane" })
        XCTAssertEqual(previous?.movement(of: jane, rank: 1, by: .minutes), .new)
    }

    func testMovementComparesRanksAmongTheSameVisibleEntries() async throws {
        // "Top" is hidden in both weeks. Beta is the first visible song now and was last week too: no move.
        let stats = try await makeService([
            song("Top", "18", seconds: 900), song("Beta", "18", seconds: 300), song("Gamma", "18", seconds: 200),
            song("Top", "25", seconds: 900), song("Beta", "25", seconds: 400), song("Gamma", "25", seconds: 300),
        ])
        let snapshot = try await stats.snapshot(for: StatsPeriod(range: .week), now: now)
        let previous = try await stats.previousRanking(for: snapshot, hiddenIDs: { Set($0.filter { $0.title == "Top" }.map(\.id)) })
        let visible = snapshot.topSongs(by: .minutes).filter { $0.title != "Top" }
        let found = Dictionary(uniqueKeysWithValues: visible.enumerated().map {
            ($1.title, previous?.movement(of: $1, rank: $0 + 1, by: .minutes))
        })
        XCTAssertEqual(found["Beta"], RankMovement.same)
        XCTAssertEqual(found["Gamma"], RankMovement.same)
    }

    /// "New" marks nothing while it would mark nearly everything: against a previous list under ten entries, or
    /// in a period's first three days. Moves up and down still show.
    func testNewIsLeftOutAgainstAShortListOrInAPeriodsFirstDays() async throws {
        func entry(_ id: String) -> StatsEntry {
            StatsEntry(kind: .song, id: id, title: id, subtitle: nil, seconds: 60, plays: 1, sourceCompositeKey: "s", trackKey: id)
        }
        func ranking(_ count: Int, early: Bool) -> StatsPreviousRanking {
            let ids = (1...count).map { "song:\($0)" }
            var ranking = StatsPreviousRanking(
                ranks: ["song|minutes": Dictionary(uniqueKeysWithValues: ids.enumerated().map { ($1, $0 + 1) })], heard: Set(ids)
            )
            ranking.isEarly = early
            return ranking
        }
        let cases: [(count: Int, early: Bool, new: RankMovement)] = [
            (10, false, .new),
            (9, false, .same),
            (10, true, .same),
        ]
        for test in cases {
            let previous = ranking(test.count, early: test.early)
            XCTAssertEqual(previous.marker(of: entry("song:x"), rank: 1, by: .minutes), test.new, "\(test)")
            XCTAssertEqual(previous.marker(of: entry("song:2"), rank: 1, by: .minutes), .up(places: 1, from: 2), "\(test)")
        }

        // Against November's ten songs, December's second day is early and its fourth is not.
        let stats = try await makeService((1...10).map { song("S\($0)", "1\($0 - 1)", seconds: 60) })
        for (at, early) in [(date("2026-12-02T12:00"), true), (date("2026-12-04T12:00"), false)] {
            let snapshot = try await stats.snapshot(for: StatsPeriod(range: .month), now: at)
            let previous = try await stats.previousRanking(for: snapshot, now: at)
            XCTAssertEqual(previous?.isEarly, early, "\(at)")
        }
    }

    func testAPreviousPeriodOfPlaysWithoutDurationStillHasARanking() {
        let entry = StatsEntry(kind: .song, id: "song:u", title: "U", subtitle: nil, seconds: 0, plays: 1, sourceCompositeKey: "s", trackKey: "u")
        let previous = StatsPreviousRanking(StatsSnapshot(
            period: StatsPeriod(range: .week), interval: nil, totalSeconds: 0, previousSeconds: nil,
            songCount: 1, artistCount: 0, buckets: [], songs: [entry], artists: [], albums: [],
            sources: nil, previousInterval: nil, artistNames: ArtistNameResolver(names: [String?]())
        ))
        XCTAssertNotNil(previous)
    }
}
