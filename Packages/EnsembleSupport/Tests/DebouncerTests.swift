import Foundation
import XCTest

@testable import EnsembleSupport

@MainActor
final class DebouncerTests: XCTestCase {
    func testCancellationAtTheEndOfSleepPreventsScheduledWork() async {
        let sleepEnded = expectation(description: "clock reaches its deadline")
        let workRan = expectation(description: "cancelled work runs")
        workRan.isInverted = true
        let debouncer = Debouncer(delay: .zero, clock: CancellingClock { sleepEnded.fulfill() })

        debouncer.schedule { workRan.fulfill() }

        await fulfillment(of: [sleepEnded], timeout: 2)
        await fulfillment(of: [workRan], timeout: 0.1)
    }
}

private struct CancellingClock: Clock {
    let sleepEnded: @Sendable () -> Void

    var now: ContinuousClock.Instant { ContinuousClock.now }
    var minimumResolution: Duration { .zero }

    func sleep(until deadline: ContinuousClock.Instant, tolerance: Duration?) async throws {
        withUnsafeCurrentTask { $0?.cancel() }
        sleepEnded()
    }
}
