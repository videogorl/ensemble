import XCTest
@testable import EnsembleCore

final class AppleMusicCatalogRequestBoundaryTests: XCTestCase {
    func testRequestReturnsBeforeTimeout() async throws {
        let value = try await AppleMusicCatalogRequestBoundary.run(
            timeoutNanoseconds: 1_000_000_000
        ) {
            42
        }

        XCTAssertEqual(value, 42)
    }

    func testTimeoutDoesNotWaitForCancellationResistantRequest() async throws {
        let gate = EntryGate()
        let lateCompletion = AsyncSignal()
        let startedAt = Date()

        do {
            _ = try await AppleMusicCatalogRequestBoundary.run(
                timeoutNanoseconds: 20_000_000
            ) {
                await gate.enterAndWait()
                await lateCompletion.signal()
                return 42
            }
            XCTFail("Expected the request to time out")
        } catch let error as AppleMusicCatalogSearchRequestError {
            XCTAssertEqual(error, .timedOut)
        }

        XCTAssertLessThan(Date().timeIntervalSince(startedAt), 0.5)
        await gate.release()
        await lateCompletion.wait()
    }

    func testCancellationDoesNotWaitForCancellationResistantRequest() async throws {
        let gate = EntryGate()
        let request = Task {
            try await AppleMusicCatalogRequestBoundary.run(
                timeoutNanoseconds: 5_000_000_000
            ) {
                await gate.enterAndWait()
                return 42
            }
        }
        await gate.waitUntilEntered()

        let startedAt = Date()
        request.cancel()
        do {
            _ = try await request.value
            XCTFail("Expected the request to be cancelled")
        } catch is CancellationError {
            // Expected.
        }

        XCTAssertLessThan(Date().timeIntervalSince(startedAt), 0.5)
        await gate.release()
    }

    func testAlreadyCancelledCallerReturnsWithoutStartingARequest() async throws {
        let startGate = EntryGate()
        let didStartRequest = AsyncSignal()
        let request = Task {
            await startGate.enterAndWait()
            return try await AppleMusicCatalogRequestBoundary.run(
                timeoutNanoseconds: 5_000_000_000
            ) {
                await didStartRequest.signal()
                return 42
            }
        }
        await startGate.waitUntilEntered()
        request.cancel()
        await startGate.release()

        do {
            _ = try await request.value
            XCTFail("Expected the request to be cancelled")
        } catch is CancellationError {
            // Expected.
        }

        let didStart = await didStartRequest.isSignaled
        XCTAssertFalse(didStart)
    }
}

private actor AsyncSignal {
    private var signaled = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    var isSignaled: Bool { signaled }

    func signal() {
        signaled = true
        waiters.forEach { $0.resume() }
        waiters.removeAll()
    }

    func wait() async {
        guard !signaled else { return }
        await withCheckedContinuation { waiters.append($0) }
    }
}
