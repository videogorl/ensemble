#if !os(tvOS)
import Foundation

@MainActor
final class NowPlayingBackdropClock {
    private var timeAtResume: TimeInterval = 0
    private var resumedAt: Date?
    private var renderedTime: TimeInterval = 0

    var currentTime: TimeInterval { renderedTime }

    func setRunning(_ isRunning: Bool) {
        timeAtResume = renderedTime
        resumedAt = isRunning ? .now : nil
    }

    func reset(isRunning: Bool) {
        timeAtResume = 0
        renderedTime = 0
        resumedAt = isRunning ? .now : nil
    }

    func time(at date: Date, isRunning: Bool) -> TimeInterval {
        guard isRunning, let resumedAt else { return renderedTime }
        return timeAtResume + max(0, date.timeIntervalSince(resumedAt))
    }

    func recordFrame(at time: TimeInterval) {
        renderedTime = time
    }
}
#endif
