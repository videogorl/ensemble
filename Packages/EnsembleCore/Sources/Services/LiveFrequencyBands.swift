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
///
/// Capture outlives its last surface by `captureGracePeriod`, so a surface that replaces
/// another (a tab switch, Now Playing opening) finds a full output latency of history and
/// draws on its first tick, even on AirPlay.
@MainActor
final class LiveFrequencyBands {
    private static let timingLogInterval: TimeInterval = 5

    private let feed: LiveAudioFeed
    private let captureGracePeriod: Duration
    private let analyzer = StereoSpectrumAnalyzer()
    private let readerID = UUID()
    /// Each mounted surface by its own ID: two surfaces of one kind overlap while one replaces
    /// the other, and the one leaving must not unregister the one arriving.
    private var visibleSurfaces: [UUID: VisualizationConsumer] = [:]
    private var isBackgrounded = false
    private var isCapturing = false
    private var stopCaptureTask: Task<Void, Never>?
    private var leftSamples = [Float](repeating: 0, count: StereoSpectrumAnalyzer.fftSize)
    private var rightSamples = [Float](repeating: 0, count: StereoSpectrumAnalyzer.fftSize)
    private var lastTimingLog: TimeInterval = -.infinity

    init(feed: LiveAudioFeed, captureGracePeriod: Duration = .seconds(3)) {
        self.feed = feed
        self.captureGracePeriod = captureGracePeriod
    }

    func setSurface(_ id: UUID, consumer: VisualizationConsumer, isVisible: Bool) {
        visibleSurfaces[id] = isVisible ? consumer : nil
        refresh()
    }

    func setBackgrounded(_ backgrounded: Bool) {
        isBackgrounded = backgrounded
        refresh()
    }

    /// The bands for the audio being heard now: Zune's analysis of a 2048-sample window that
    /// starts at the audible playhead. Silent when nothing is playing or no surface is visible.
    func stereoBands() -> StereoSpectrumBands {
        guard isCapturing,
              let read = feed.copyWindowFromPlayhead(left: &leftSamples, right: &rightSamples) else { return .silent }
        logTimingIfDue(read)
        return analyzer.analyze(left: leftSamples, right: rightSamples, sampleRate: read.sampleRate)
    }

    /// Captures while a surface is visible, stops at once when backgrounded, and otherwise
    /// stops only after `captureGracePeriod` without a surface.
    private func refresh() {
        if !isBackgrounded, !visibleSurfaces.isEmpty {
            stopCaptureTask?.cancel()
            stopCaptureTask = nil
            setCapturing(true)
        } else if isBackgrounded {
            stopCaptureTask?.cancel()
            stopCaptureTask = nil
            setCapturing(false)
        } else if isCapturing, stopCaptureTask == nil {
            stopCaptureTask = Task { [weak self, captureGracePeriod] in
                try? await Task.sleep(for: captureGracePeriod)
                guard !Task.isCancelled, let self else { return }
                stopCaptureTask = nil
                setCapturing(false)
            }
        }
    }

    private func setCapturing(_ capturing: Bool) {
        guard capturing != isCapturing else { return }
        isCapturing = capturing
        feed.setReader(readerID, isActive: capturing)
        if capturing {
            EnsembleLogger.info("[Visualizer] Aurora reading live PCM (consumers=\(Set(visibleSurfaces.values).map(\.rawValue).sorted()))")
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
