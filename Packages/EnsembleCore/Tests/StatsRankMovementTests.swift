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
        guard let previous = try await stats.previousRanking(for: snapshot, now: now) else { return nil }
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
}
