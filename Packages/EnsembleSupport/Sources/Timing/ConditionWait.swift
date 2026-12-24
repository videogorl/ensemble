import Foundation

public enum ConditionWait {
    @MainActor
    public static func until(
        timeout: Duration,
        pollInterval: Duration,
        clock: any Clock<Duration>,
        isMet: @MainActor () -> Bool
    ) async throws -> Bool {
        var remaining = timeout
        while !isMet() {
            guard remaining > .zero else { return false }
            try await clock.sleep(for: pollInterval)
            remaining -= pollInterval
        }
        return true
    }
}
