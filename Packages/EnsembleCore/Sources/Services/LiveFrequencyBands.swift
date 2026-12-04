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

/// Turns every band down together while the recent average is too loud, so dense
/// masters keep moving instead of pinning at the top. Never turns quiet music up.
struct AuroraLevelBalancer {
    private static let highestAverage = 0.2
    private static let averagingSeconds = 3.0
    /// Aurora doesn't draw the bass bands below these.
    private static let drawnBands = 8..<LiveFrequencyBands.bandCount
    private static let smoothing = 1 - exp(-1 / (LiveFrequencyBands.framesPerSecond * averagingSeconds))

    private var average: Double?

    /// Call once per frame with decibel-scaled levels, where subtracting acts as a volume change.
    mutating func balance(_ levels: [Double]) -> [Double] {
        let level = levels[Self.drawnBands].reduce(0, +) / Double(Self.drawnBands.count)
        let average = average.map { $0 + (level - $0) * Self.smoothing } ?? level
        self.average = average
        let reduction = max(0, average - Self.highestAverage)
        return levels.map { max(0, $0 - reduction) }
    }
}

/// Publishes Aurora's frequency data from the audio actually playing: the 24 bands
/// the standard style draws, and the stereo bands the stereo glow draws.
///
/// Reads the playback engine's live PCM tap (`LiveAudioFeed`), so it behaves the
/// same for streams, cached files, seeks and first play. The tap and the 30 Hz
/// timer run only while an Aurora surface is visible, and each output is computed
/// only while a visible surface draws that style.
@MainActor
final class LiveFrequencyBands {
    nonisolated static let bandCount = 24
    nonisolated static let framesPerSecond = 30.0
    /// Lifts the live spectrum to the level Aurora's shaping was tuned for.
    private static let responseExponent = 0.7
    private static let gain = 1.35
    private static let lowestFrequency = 60.0
    private static let highestFrequency = 16_000.0

    let subject = CurrentValueSubject<[Double], Never>([])
    let stereoSubject = CurrentValueSubject<StereoSpectrumBands, Never>(.silent)

    private let feed: LiveAudioFeed
    private let analyzer: LiveAudioAnalyzer
    private let stereoAnalyzer = StereoSpectrumAnalyzer()
    private let readerID = UUID()
    private var visibleConsumers: [VisualizationConsumer: AuroraStyle] = [:]
    /// The styles being computed on each tick.
    private var activeStyles = Set<AuroraStyle>()
    private var isBackgrounded = false
    private var timer: Timer?
    private var balancer = AuroraLevelBalancer()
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

    func setConsumer(_ consumer: VisualizationConsumer, isVisible: Bool, style: AuroraStyle) {
        visibleConsumers[consumer] = isVisible ? style : nil
        refresh()
    }

    func setBackgrounded(_ backgrounded: Bool) {
        isBackgrounded = backgrounded
        refresh()
    }

    private func refresh() {
        let styles = isBackgrounded ? [] : Set(visibleConsumers.values)
        if styles.contains(.standard), !activeStyles.contains(.standard) {
            balancer = AuroraLevelBalancer()
        }
        // An output nobody draws any more goes to zero, as everything does on stop.
        if activeStyles.contains(.standard), !styles.contains(.standard) {
            publish([Double](repeating: 0, count: Self.bandCount))
        }
        if activeStyles.contains(.stereoGlow), !styles.contains(.stereoGlow) {
            publishStereo(.silent)
        }
        activeStyles = styles

        let shouldRun = !styles.isEmpty
        feed.setReader(readerID, isActive: shouldRun)
        if shouldRun, timer == nil {
            let timer = Timer(timeInterval: 1 / Self.framesPerSecond, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.tick() }
            }
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
            EnsembleLogger.info("[Visualizer] Aurora reading live PCM (consumers=\(visibleConsumers.keys.map(\.rawValue).sorted()) styles=\(styles.map(\.rawValue).sorted()))")
        } else if !shouldRun, timer != nil {
            timer?.invalidate()
            timer = nil
            EnsembleLogger.info("[Visualizer] Aurora stopped reading live PCM (backgrounded=\(isBackgrounded))")
        }
    }

    private func tick() {
        if activeStyles.contains(.standard) { tickStandard() }
        if activeStyles.contains(.stereoGlow) { publishStereo(stereoAnalyzer.update(from: feed)) }
    }

    private func tickStandard() {
        let hasAudio = analyzer.update()
        let spectrum = analyzer.spectrum
        let levels = sourceRanges.map { Double(spectrum[$0].max() ?? 0) }
        // A stall or pause says nothing about how loud the music is.
        let balanced = hasAudio ? balancer.balance(levels) : levels
        publish(balanced.map { min(1, pow($0, Self.responseExponent) * Self.gain) })
    }

    private func publish(_ bands: [Double]) {
        let current = subject.value
        if current.count == bands.count,
           zip(bands, current).allSatisfy({ abs($0 - $1) < 0.003 }) { return }
        subject.send(bands)
    }

    private func publishStereo(_ bands: StereoSpectrumBands) {
        guard bands != stereoSubject.value else { return }
        stereoSubject.send(bands)
    }
}
