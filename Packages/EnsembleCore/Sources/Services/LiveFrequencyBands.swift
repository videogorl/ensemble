import Foundation

/// Aurora surfaces that can ask for live frequency data.
public enum VisualizationConsumer: String, CaseIterable, Sendable {
    case phoneOverlay
    case nowPlayingSheet
    case nowPlayingViewport
    case stageFlow
    case externalDisplay
    case rootBackdrop
    case tvNowPlaying
}

/// Aurora's stereo spectrum, read from the audio actually playing.
///
/// Keeps the playback engine's live capture (`LiveAudioFeed`) running while an Aurora
/// surface is visible and the app is in the foreground, so it behaves the same for
/// streams, cached files, seeks and first play. Analysis runs on demand, once for each
/// row tick that consumes it, so a tick never draws a value older than its own read.
@MainActor
final class LiveFrequencyBands {
    private static let timingLogInterval: TimeInterval = 5

    private let feed: LiveAudioFeed
    private let analyzer = StereoSpectrumAnalyzer()
    private let readerID = UUID()
    private var visibleConsumers = Set<VisualizationConsumer>()
    private var isBackgrounded = false
    private var isReading = false
    private var leftSamples = [Float](repeating: 0, count: StereoSpectrumAnalyzer.fftSize)
    private var rightSamples = [Float](repeating: 0, count: StereoSpectrumAnalyzer.fftSize)
    private var lastTimingLog: TimeInterval = -.infinity

    init(feed: LiveAudioFeed) {
        self.feed = feed
    }

    func setConsumer(_ consumer: VisualizationConsumer, isVisible: Bool) {
        if isVisible {
            visibleConsumers.insert(consumer)
        } else {
            visibleConsumers.remove(consumer)
        }
        refresh()
    }

    func setBackgrounded(_ backgrounded: Bool) {
        isBackgrounded = backgrounded
        refresh()
    }

    /// The bands for the audio being heard now: Zune's analysis of a 2048-sample window that
    /// starts at the audible playhead. Silent when nothing is playing or no surface is visible.
    func stereoBands() -> StereoSpectrumBands {
        guard isReading,
              let read = feed.copyWindowFromPlayhead(left: &leftSamples, right: &rightSamples) else { return .silent }
        logTimingIfDue(read)
        return analyzer.analyze(left: leftSamples, right: rightSamples, sampleRate: read.sampleRate)
    }

    private func refresh() {
        let shouldRead = !isBackgrounded && !visibleConsumers.isEmpty
        guard shouldRead != isReading else { return }
        isReading = shouldRead
        feed.setReader(readerID, isActive: shouldRead)
        if shouldRead {
            EnsembleLogger.info("[Visualizer] Aurora reading live PCM (consumers=\(visibleConsumers.map(\.rawValue).sorted()))")
        } else {
            EnsembleLogger.info("[Visualizer] Aurora stopped reading live PCM (backgrounded=\(isBackgrounded))")
        }
    }

    /// Where the analysis sat against the sound, every few seconds, so latency is a number.
    private func logTimingIfDue(_ read: LiveAudioFeed.WindowRead) {
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastTimingLog >= Self.timingLogInterval else { return }
        lastTimingLog = now
        func milliseconds(_ seconds: TimeInterval) -> String { String(format: "%+.1f", seconds * 1000) }
        EnsembleLogger.debug(
            "[Visualizer] Aurora timing: windowCentre=\(milliseconds(read.centreOffset))ms"
            + " newestSampleAge=\(milliseconds(read.newestSampleAge))ms"
            + " lookahead=\(milliseconds(read.lookahead))ms"
            + " outputLatency=\(milliseconds(read.outputLatency))ms"
        )
    }
}
