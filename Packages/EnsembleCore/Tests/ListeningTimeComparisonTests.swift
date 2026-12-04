import XCTest
@testable import EnsembleCore

final class ListeningTimeComparisonTests: XCTestCase {
    private let hour: TimeInterval = 3600
    private let day: TimeInterval = 86_400

    func testCountsRoundToAboutFiguresWithinARange() {
        let cases: [(Double, Int?)] = [(1.9, nil), (2.4, 2), (26.4, 26), (99.6, 100), (333, 330), (998, 1_000), (1_000, nil)]
        for (count, expected) in cases {
            XCTAssertEqual(ListeningTimeComparison.rounded(count), expected, "\(count)")
        }
    }

    func testEachMeasureIsSaidOnlyWithASensibleNumber() {
        let cases: [(String, TimeInterval, TimeInterval?, [String?])] = [
            ("400 hours over a year", 400 * hour, 365 * day, [
                "That’s about 200 feature films.",
                nil, // 1,091 sitcom episodes is past the cap
                "That’s about 36 flights from London to Los Angeles.",
                "That’s about 10 drives from New York to Los Angeles.",
                "That’s about 17 full days.",
                nil, // 1,200 naps
                "That’s about 7% of your waking hours this year.",
            ]),
            ("90 minutes over a week", 90 * 60, 7 * day, [
                nil, "That’s about 4 sitcom episodes.", nil, nil, nil, "That’s about 5 twenty-minute naps.",
                "That’s about 1% of your waking hours this year.",
            ]),
            ("30 minutes, all time", 30 * 60, nil, [nil, nil, nil, nil, nil, nil, nil]),
            ("10 hours over a day so far", 10 * hour, day / 2, [
                "That’s about 5 feature films.", "That’s about 27 sitcom episodes.", nil, nil, nil,
                "That’s about 30 twenty-minute naps.", nil, // more than the waking hours that have passed
            ]),
        ]
        for (name, seconds, elapsed, expected) in cases {
            XCTAssertEqual(ListeningTimeComparison.sentences(seconds: seconds, elapsed: elapsed, periodPhrase: "this year"), expected, name)
        }
    }

    func testTheSentenceIsStableForAPeriodAndVariesBetweenPeriods() {
        func sentence(_ seed: String) -> String? {
            ListeningTimeComparison.sentence(seconds: 400 * hour, elapsed: 365 * day, periodPhrase: "this year", seed: seed)
        }
        XCTAssertEqual(sentence("year|1767225600|24000"), sentence("year|1767225600|24000"))
        let months = Set((0..<12).compactMap { sentence("month|\($0 * 2_678_400)|24000") })
        XCTAssertGreaterThan(months.count, 1, "different periods say different things")
        XCTAssertNil(ListeningTimeComparison.sentence(seconds: 60, elapsed: nil, periodPhrase: "", seed: "x"))
    }
}
