import Foundation

@MainActor
public final class Debouncer {
    private let delay: Duration
    private let clock: any Clock<Duration>
    private var task: Task<Void, Never>?

    public init(delay: Duration, clock: any Clock<Duration>) {
        self.delay = delay
        self.clock = clock
    }

    public func schedule(after customDelay: Duration? = nil, _ work: @escaping @MainActor () async -> Void) {
        task?.cancel()
        task = Task { [delay = customDelay ?? delay, clock] in
            do { try await clock.sleep(for: delay) } catch { return }
            guard !Task.isCancelled else { return }
            await work()
        }
    }

    public func cancel() {
        task?.cancel()
        task = nil
    }
}
