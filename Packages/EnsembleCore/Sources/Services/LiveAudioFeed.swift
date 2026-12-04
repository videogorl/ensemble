import Accelerate
import AVFoundation
import Foundation
import os
import QuartzCore

/// Recent mixed playback output for full-screen visualizers.
///
/// The playback engine taps its main mixer only while at least one reader is
/// active, so the feed costs nothing when no visualizer is on screen. Tap
/// buffers arrive in chunks of 100 ms or more; readers play them out on the
/// host clock, one chunk behind, so motion stays smooth between deliveries.
public final class LiveAudioFeed: @unchecked Sendable {
    private struct State {
        /// Left and right rings; a mono source, or a layout wider than stereo
        /// (mixed down as before), writes the same samples to both.
        var left: [Float] = []
        var right: [Float] = []
        /// Total frames written since capture started.
        var writtenCount = 0
        var sampleRate: Double = 44_100
        /// Host time, in seconds, at which `writtenCount` is heard.
        var writtenEndHostSeconds: Double = 0
        var chunkDuration: Double = 0.1
        var outputLatency: Double = 0
        var lastIngestSeconds: Double = -.infinity
        var mixBuffer: [Float] = []
    }

    /// About 2.7 s at 48 kHz, enough to cover AirPlay output latency.
    static let capacity = 1 << 17
    private static let silenceTimeout: Double = 0.35

    private let state = OSAllocatedUnfairLock(initialState: State())
    private var activeReaders = Set<UUID>()

    /// Called on the main actor when capture should start or stop.
    var onCaptureChanged: ((Bool) -> Void)?

    public init() {}

    @MainActor
    public var isCapturing: Bool { !activeReaders.isEmpty }

    /// Registers or removes an on-screen reader. Capture runs while any reader is active.
    @MainActor
    public func setReader(_ id: UUID, isActive: Bool) {
        let wasCapturing = isCapturing
        if isActive {
            activeReaders.insert(id)
        } else {
            activeReaders.remove(id)
        }
        let capturing = isCapturing
        guard wasCapturing != capturing else { return }
        state.withLockUnchecked { state in
            state = State()
            if capturing {
                state.left = [Float](repeating: 0, count: Self.capacity)
                state.right = [Float](repeating: 0, count: Self.capacity)
            }
        }
        onCaptureChanged?(capturing)
    }

    func setOutputLatency(_ latency: TimeInterval) {
        state.withLockUnchecked { $0.outputLatency = max(0, latency) }
    }

    /// Appends a tap buffer, keeping left and right apart. Called on the engine's tap thread.
    func ingest(_ buffer: AVAudioPCMBuffer, at time: AVAudioTime) {
        guard let channels = buffer.floatChannelData else { return }
        let frameCount = Int(buffer.frameLength)
        let channelCount = Int(buffer.format.channelCount)
        guard frameCount > 0, channelCount > 0 else { return }
        let sampleRate = buffer.format.sampleRate
        let now = CACurrentMediaTime()
        let chunkDuration = Double(frameCount) / sampleRate
        let startHostSeconds = time.isHostTimeValid
            ? AVAudioTime.seconds(forHostTime: time.hostTime)
            : now - chunkDuration

        state.withLockUnchecked { state in
            guard state.left.count == Self.capacity else { return }
            let writeStart = state.writtenCount % Self.capacity
            if channelCount <= 2 {
                Self.write(channels[0], count: frameCount, into: &state.left, at: writeStart)
                Self.write(channels[channelCount - 1], count: frameCount, into: &state.right, at: writeStart)
            } else {
                // Wider layouts keep the all-channel average in both rings, so mono readers see what they always did.
                if state.mixBuffer.count < frameCount {
                    state.mixBuffer = [Float](repeating: 0, count: frameCount)
                }
                state.mixBuffer.withUnsafeMutableBufferPointer { mix in
                    let mixBase = mix.baseAddress!
                    memcpy(mixBase, channels[0], frameCount * MemoryLayout<Float>.size)
                    for channel in 1..<channelCount {
                        vDSP_vadd(mixBase, 1, channels[channel], 1, mixBase, 1, vDSP_Length(frameCount))
                    }
                    var scale = 1 / Float(channelCount)
                    vDSP_vsmul(mixBase, 1, &scale, mixBase, 1, vDSP_Length(frameCount))
                    Self.write(mixBase, count: frameCount, into: &state.left, at: writeStart)
                    Self.write(mixBase, count: frameCount, into: &state.right, at: writeStart)
                }
            }
            state.writtenCount += frameCount
            state.sampleRate = sampleRate
            state.chunkDuration = chunkDuration
            state.writtenEndHostSeconds = startHostSeconds + chunkDuration
            state.lastIngestSeconds = now
        }
    }

    /// Copies the samples being heard right now into `destination`, oldest first,
    /// as the average of left and right.
    /// Returns false, leaving `destination` untouched, when output is silent or stalled.
    func copyCurrentWindow(into destination: inout [Float]) -> Bool {
        let length = destination.count
        return readCurrentWindow(length: length) { state, start in
            destination.withUnsafeMutableBufferPointer { output in
                let base = output.baseAddress!
                state.left.withUnsafeBufferPointer { left in
                    state.right.withUnsafeBufferPointer { right in
                        Self.forEachRun(start: start, length: length) { ringIndex, outputIndex, count in
                            memcpy(base + outputIndex, left.baseAddress! + ringIndex, count * MemoryLayout<Float>.size)
                            vDSP_vadd(base + outputIndex, 1, right.baseAddress! + ringIndex, 1, base + outputIndex, 1, vDSP_Length(count))
                        }
                    }
                }
                var half: Float = 0.5
                vDSP_vsmul(base, 1, &half, base, 1, vDSP_Length(length))
            }
        }
    }

    /// Copies the left and right samples being heard right now, oldest first.
    /// Both arrays must have the same length. Returns false, leaving them untouched,
    /// when output is silent or stalled.
    func copyCurrentWindow(left: inout [Float], right: inout [Float]) -> Bool {
        let length = left.count
        guard right.count == length else { return false }
        return readCurrentWindow(length: length) { state, start in
            Self.copy(state.left, start: start, into: &left)
            Self.copy(state.right, start: start, into: &right)
        }
    }

    var sampleRate: Double {
        state.withLockUnchecked { $0.sampleRate }
    }

    /// Finds, under the lock, the ring index where the `length` samples being heard begin.
    private func readCurrentWindow(length: Int, _ read: (inout State, Int) -> Void) -> Bool {
        guard length > 0, length <= Self.capacity else { return false }
        let now = CACurrentMediaTime()
        return state.withLockUnchecked { state in
            guard state.left.count == Self.capacity,
                  state.writtenCount >= length,
                  now - state.lastIngestSeconds < Self.silenceTimeout else { return false }

            // Play out one chunk behind the newest delivery so reads never run dry.
            let heardSeconds = now - state.outputLatency - state.chunkDuration
            let offsetFromEnd = Int(((state.writtenEndHostSeconds - heardSeconds) * state.sampleRate).rounded())
            let oldestEnd = max(length, state.writtenCount - Self.capacity + length)
            let endIndex = min(state.writtenCount, max(oldestEnd, state.writtenCount - offsetFromEnd))
            read(&state, (endIndex - length) % Self.capacity)
            return true
        }
    }

    /// Calls `body` for each contiguous run of a ring read that may wrap around.
    private static func forEachRun(start: Int, length: Int, _ body: (_ ringIndex: Int, _ outputIndex: Int, _ count: Int) -> Void) {
        var ringIndex = start
        var outputIndex = 0
        while outputIndex < length {
            let run = min(length - outputIndex, capacity - ringIndex)
            body(ringIndex, outputIndex, run)
            outputIndex += run
            ringIndex = (ringIndex + run) % capacity
        }
    }

    private static func copy(_ ring: [Float], start: Int, into destination: inout [Float]) {
        ring.withUnsafeBufferPointer { ring in
            destination.withUnsafeMutableBufferPointer { output in
                forEachRun(start: start, length: output.count) { ringIndex, outputIndex, count in
                    memcpy(output.baseAddress! + outputIndex, ring.baseAddress! + ringIndex, count * MemoryLayout<Float>.size)
                }
            }
        }
    }

    private static func write(_ source: UnsafePointer<Float>, count: Int, into ring: inout [Float], at start: Int) {
        ring.withUnsafeMutableBufferPointer { ring in
            var remaining = count
            var source = source
            var writeIndex = start
            while remaining > 0 {
                let run = min(remaining, capacity - writeIndex)
                memcpy(ring.baseAddress! + writeIndex, source, run * MemoryLayout<Float>.size)
                remaining -= run
                source += run
                writeIndex = (writeIndex + run) % capacity
            }
        }
    }
}

/// Turns the feed's current window into a waveform and a log-spaced spectrum.
/// Owned by one renderer and used from one thread.
public final class LiveAudioAnalyzer {
    public static let waveformLength = 512
    public static let spectrumBandCount = 64

    private static let fftLog2 = 11
    private static let fftSize = 1 << fftLog2
    private static let lowestFrequency: Double = 40
    private static let highestFrequency: Double = 16_000
    private static let floorDecibels: Float = -72
    /// Loud mastered music sits well above a lone sine in each band; keep it below the top.
    private static let headroomDecibels: Float = 12

    /// Mono samples in -1...1, oldest first.
    public private(set) var waveform = [Float](repeating: 0, count: waveformLength)
    /// Band levels in 0...1, bass first.
    public private(set) var spectrum = [Float](repeating: 0, count: spectrumBandCount)
    /// Overall loudness in 0...1.
    public private(set) var level: Float = 0

    private let feed: LiveAudioFeed
    private let fft = vDSP.FFT(log2n: vDSP_Length(fftLog2), radix: .radix2, ofType: DSPSplitComplex.self)
    private let window = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized, count: fftSize, isHalfWindow: false)
    private var samples = [Float](repeating: 0, count: fftSize)
    private var windowed = [Float](repeating: 0, count: fftSize)
    private var real = [Float](repeating: 0, count: fftSize / 2)
    private var imaginary = [Float](repeating: 0, count: fftSize / 2)
    private var power = [Float](repeating: 0, count: fftSize / 2)
    private var bandBins: [Range<Int>] = []
    private var bandSampleRate: Double = 0

    public init(feed: LiveAudioFeed) {
        self.feed = feed
    }

    /// Refreshes the waveform and spectrum. Returns false when there is no live audio.
    @discardableResult
    public func update() -> Bool {
        guard feed.copyCurrentWindow(into: &samples), let fft else {
            vDSP.fill(&waveform, with: 0)
            vDSP.fill(&spectrum, with: 0)
            level = 0
            return false
        }

        let stride = Self.fftSize / Self.waveformLength
        for index in 0..<Self.waveformLength {
            waveform[index] = samples[index * stride]
        }
        level = min(1, vDSP.rootMeanSquare(samples) * 2.5)

        vDSP.multiply(samples, window, result: &windowed)
        real.withUnsafeMutableBufferPointer { realPointer in
            imaginary.withUnsafeMutableBufferPointer { imaginaryPointer in
                var split = DSPSplitComplex(realp: realPointer.baseAddress!, imagp: imaginaryPointer.baseAddress!)
                windowed.withUnsafeBufferPointer { input in
                    input.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: Self.fftSize / 2) {
                        vDSP_ctoz($0, 2, &split, 1, vDSP_Length(Self.fftSize / 2))
                    }
                }
                let input = split
                fft.forward(input: input, output: &split)
                vDSP.squareMagnitudes(split, result: &power)
            }
        }

        refreshBandBins(sampleRate: feed.sampleRate)
        // A full-scale sine peaks at (N/2)^2 in this packed, Hann-windowed FFT.
        let fullScalePower = Float(Self.fftSize / 2) * Float(Self.fftSize / 2)
        for (band, bins) in bandBins.enumerated() {
            var peak: Float = 0
            for bin in bins { peak = max(peak, power[bin]) }
            // Tilt +3 dB per octave so cymbals and vocals register next to the bass.
            let tilt = 3 * log2(Float(band + 1) / Float(Self.spectrumBandCount) * 8 + 1)
            let decibels = 10 * log10(max(peak / fullScalePower, 1e-12)) + tilt - Self.headroomDecibels
            spectrum[band] = max(0, min(1, 1 - decibels / Self.floorDecibels))
        }
        return true
    }

    private func refreshBandBins(sampleRate: Double) {
        guard sampleRate != bandSampleRate, sampleRate > 0 else { return }
        bandSampleRate = sampleRate
        let binWidth = sampleRate / Double(Self.fftSize)
        let maxBin = Self.fftSize / 2 - 1
        let ratio = Self.highestFrequency / Self.lowestFrequency
        bandBins = (0..<Self.spectrumBandCount).map { band in
            let low = Self.lowestFrequency * pow(ratio, Double(band) / Double(Self.spectrumBandCount))
            let high = Self.lowestFrequency * pow(ratio, Double(band + 1) / Double(Self.spectrumBandCount))
            let lowBin = min(maxBin, max(1, Int(low / binWidth)))
            let highBin = min(maxBin, max(lowBin + 1, Int(high / binWidth)))
            return lowBin..<highBin
        }
    }
}
