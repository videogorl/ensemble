import XCTest
@testable import EnsembleUI

final class ReelPageTimerTests: XCTestCase {
    func testAPageUsesItsTimeOnlyWhileRunning() {
        var timer = ReelPageTimer()
        XCTAssertFalse(timer.advance(by: 4, isRunning: true))
        // A hold (not running) of any length does not move the page.
        XCTAssertFalse(timer.advance(by: 30, isRunning: false))
        XCTAssertEqual(timer.progress, 4 / ReelPageTimer.pageDuration, accuracy: 0.0001)
        XCTAssertTrue(timer.advance(by: 4, isRunning: true))
        timer.reset()
        XCTAssertEqual(timer.progress, 0)
    }

    func testAPageLastsEightSeconds() {
        XCTAssertEqual(ReelPageTimer.pageDuration, 8)
    }
}
