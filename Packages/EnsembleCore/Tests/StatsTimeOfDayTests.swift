import XCTest
@testable import EnsembleCore

final class StatsTimeOfDayTests: XCTestCase {
    func testHoursFallInTheirPartOfTheDay() {
        let table: [(hour: Int, part: StatsTimeOfDay)] = [
            (0, .night), (4, .night), (5, .dawn), (6, .dawn), (7, .morning), (10, .morning),
            (11, .midday), (15, .midday), (16, .evening), (18, .evening), (19, .dusk), (21, .dusk),
            (22, .night), (23, .night),
        ]
        for row in table {
            XCTAssertEqual(StatsTimeOfDay.part(forHour: row.hour), row.part, "hour \(row.hour)")
        }
        XCTAssertEqual(Set((0..<24).map(StatsTimeOfDay.part(forHour:))), Set(StatsTimeOfDay.allCases))
    }

    func testTheClockCardNamesItsPeakHour() {
        var minutes = [Double](repeating: 0, count: 7 * 24)
        minutes[2 * 24 + 17] = 30
        minutes[4 * 24 + 9] = 12
        let card = InsightCard(kind: .listeningClock, headline: "", number: "", numberCaption: "", facts: [], chart: .clock(minutes: minutes, firstWeekday: 2))
        XCTAssertEqual(card.peakHour, 17)
        XCTAssertNil(InsightCard(kind: .discovery, headline: "", number: "", numberCaption: "", facts: [], chart: .orbit([])).peakHour)
    }
}
