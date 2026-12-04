import XCTest
@testable import EnsembleCore

final class StatsInsightMinimumsTests: XCTestCase {
    func testAPeriodIsThinBelowEitherMinimum() {
        let cases: [(seconds: TimeInterval, plays: Int, thin: Bool)] = [
            (10 * 60, 3, true),     // the sparse fixture
            (29 * 60, 50, true),
            (300 * 60, 4, true),
            (30 * 60, 5, false),
            (600 * 60, 200, false),
        ]
        for test in cases {
            XCTAssertEqual(StatsInsightMinimums.isThin(seconds: test.seconds, plays: test.plays), test.thin, "\(test)")
        }
    }

    func testComparisonsSayTimesOrHalfInsteadOfLargePercentages() {
        let cases: [(change: Double, words: String)] = [
            (0.12, "12% more than"),
            (-0.08, "8% less than"),
            (0.99, "99% more than"),
            (1.0, "twice as much as"),
            (1.4, "twice as much as"),
            (8.74, "about 10 times as much as"),
            (7.6, "about 9 times as much as"),
            (11.0, "more than 10 times as much as"),
            (-0.49, "49% less than"),
            (-0.5, "less than half as much as"),
            (-1.0, "less than half as much as"),
        ]
        for test in cases {
            XCTAssertEqual(StatsInsightMinimums.comparisonWords(change: test.change), test.words, "\(test.change)")
        }
    }

    /// Three plays and ten minutes keep the cards that state facts and leave out patterns and shares.
    func testAThinPeriodLeavesOutPatternAndShareCards() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let repository = ListeningHistoryRepository(coreDataStack: .onDisk(at: directory.appendingPathComponent("Stats.sqlite")))
        let now = Date()
        for (index, platform) in ["iOS", "macOS", "iOS"].enumerated() {
            try await repository.record(ListenRecord(
                id: "l\(index)", sourceCompositeKey: "plex:acct:srv:3", trackKey: "t\(index)", title: "Song \(index)",
                artistName: "Artist \(index)", albumName: "Album \(index)", genreNames: ["Genre \(index)"], year: 1990 + index * 10,
                duration: 200, startedAt: now.addingTimeInterval(TimeInterval(-60 * (index + 1))), secondsListened: 200,
                completed: true, skipped: false, deviceName: platform, devicePlatform: platform, origin: .ensemble
            ))
        }
        let stats = StatsService(reader: repository)
        let snapshot = try await stats.snapshot(for: StatsPeriod(range: .week), sources: nil, now: now)
        XCTAssertTrue(StatsInsightMinimums.isThin(snapshot))
        let gated = Set(try await stats.insights(for: snapshot, now: now).map(\.kind))
        let all = Set(try await stats.allInsights(
            for: snapshot, sources: nil, sourceLabels: [:], now: now, playlists: { _ in [:] }, hiddenIDs: { _ in [] }
        ).map(\.kind))

        XCTAssertTrue(all.isSuperset(of: [.listeningClock, .devices, .genres, .decades, .topAlbum]), "\(all)")
        XCTAssertTrue(gated.isDisjoint(with: StatsInsightMinimums.patternKinds), "\(gated)")
        XCTAssertTrue(gated.contains(.listeningTime))
    }
}
