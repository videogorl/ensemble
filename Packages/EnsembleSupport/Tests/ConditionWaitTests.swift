import XCTest

@testable import EnsembleSupport

@MainActor
final class ConditionWaitTests: XCTestCase {
    func testLateConditionIsMet() async throws {
        var polls = 0
        let isMet = try await ConditionWait.until(
            timeout: .seconds(2), pollInterval: .milliseconds(50), clock: ImmediateClock()
        ) {
            polls += 1
            return polls == 4
        }

        XCTAssertTrue(isMet)
        XCTAssertEqual(polls, 4)
    }

    func testTimesOutAfterCheckingAtTheDeadline() async throws {
        let clock = ImmediateClock()
        let start = clock.now
        let isMet = try await ConditionWait.until(
            timeout: .seconds(2), pollInterval: .milliseconds(50), clock: clock
        ) { false }

        XCTAssertFalse(isMet)
        XCTAssertEqual(start.duration(to: clock.now), .seconds(2))
    }

    func testCancellationEndsTheWait() async {
        let waiting = Task { @MainActor in
            try await ConditionWait.until(
                timeout: .seconds(30), pollInterval: .milliseconds(50), clock: ContinuousClock()
            ) { false }
        }
        waiting.cancel()

        do {
            _ = try await waiting.value
            XCTFail("Expected the cancelled wait to throw")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
    }
}
