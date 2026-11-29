import Combine
import Foundation
import os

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

/// Publishes Aurora's 24 frequency bands from the audio actually playing.
///
/// Reads the playback engine's live PCM tap (`LiveAudioFeed`), so it behaves the
/// same for streams, cached files, seeks and first play. The tap and the 30 Hz
/// timer run only while an Aurora surface is visible.
@MainActor
final class LiveFrequencyBands {
    static let bandCount = 24
    /// Lifts the live spectrum to the level Aurora's shaping was tuned for.
    private static let responseExponent = 0.7
    private static let gain = 1.35
    private static let framesPerSecond = 30.0
    private static let lowestFrequency = 60.0
    private static let highestFrequency = 16_000.0

    let subject = CurrentValueSubject<[Double], Never>([])

    private let feed: LiveAudioFeed
    private let analyzer: LiveAudioAnalyzer
    private let readerID = UUID()
    private var visibleConsumers = Set<VisualizationConsumer>()
    private var isBackgrounded = false
    private var timer: Timer?
    /// For each Aurora band, the live spectrum bands it summarises.
    private let sourceRanges: [Range<Int>]

    init(feed: LiveAudioFeed) {
        self.feed = feed
        analyzer = LiveAudioAnalyzer(feed: feed)
        let sourceCount = Double(LiveAudioAnalyzer.spectrumBandCount)
        let sourceLow = 40.0, sourceHigh = 16_000.0
        let sourceSpan = log(sourceHigh / sourceLow)
        let ratio = Self.highestFrequency / Self.lowestFrequency
        sourceRanges = (0..<Self.bandCount).map { band in
            let low = Self.lowestFrequency * pow(ratio, Double(band) / Double(Self.bandCount))
            let high = Self.lowestFrequency * pow(ratio, Double(band + 1) / Double(Self.bandCount))
            let first = Int((log(low / sourceLow) / sourceSpan * sourceCount).rounded(.down))
            let last = Int((log(high / sourceLow) / sourceSpan * sourceCount).rounded(.up))
            let lower = min(Int(sourceCount) - 1, max(0, first))
            return lower..<min(Int(sourceCount), max(lower + 1, last))
        }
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

    private func refresh() {
        let shouldRun = !visibleConsumers.isEmpty && !isBackgrounded
        feed.setReader(readerID, isActive: shouldRun)
        if shouldRun, timer == nil {
            let timer = Timer(timeInterval: 1 / Self.framesPerSecond, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.tick() }
            }
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
            EnsembleLogger.info("[Visualizer] Aurora reading live PCM (consumers=\(visibleConsumers.map(\.rawValue).sorted()))")
        } else if !shouldRun, timer != nil {
            timer?.invalidate()
            timer = nil
            EnsembleLogger.info("[Visualizer] Aurora stopped reading live PCM (backgrounded=\(isBackgrounded))")
            publish([Double](repeating: 0, count: Self.bandCount))
        }
    }

    private func tick() {
        analyzer.update()
        let spectrum = analyzer.spectrum
        let bands = sourceRanges.map { range in
            min(1, pow(Double(spectrum[range].max() ?? 0), Self.responseExponent) * Self.gain)
        }
        publish(bands)
    }

    private func publish(_ bands: [Double]) {
        let current = subject.value
        if current.count == bands.count,
           zip(bands, current).allSatisfy({ abs($0 - $1) < 0.003 }) { return }
        subject.send(bands)
    }
}
