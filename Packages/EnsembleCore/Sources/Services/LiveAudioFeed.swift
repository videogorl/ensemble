import Accelerate
import AVFoundation
import Foundation
import os
import QuartzCore

/// Recent mixed playback output for full-screen visualizers.
///
/// The playback engine copies each render cycle of its output (10 to 20 ms) only
/// while at least one reader is active, so the feed costs nothing when no
/// visualizer is on screen. Readers get the window centred on the sample being
/// heard, on the host clock. A mixer tap would deliver 100 ms chunks and leave
/// visuals a tenth of a second late.
public final class LiveAudioFeed: @unchecked Sendable {
    private struct State {
        var samples: [Float] = []
        /// Total mono samples written since capture started.
        var writtenCount = 0
        var sampleRate: Double = 44_100
        /// Host time, in seconds, at which `writtenCount` is heard.
        var writtenEndHostSeconds: Double = 0
        var outputLatency: Double = 0
        var lastIngestSeconds: Double = -.infinity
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
                state.samples = [Float](repeating: 0, count: Self.capacity)
            }
        }
        onCaptureChanged?(capturing)
    }

    /// Describes the output the render notifications deliver: its sample rate and how long after
    /// a render cycle's timestamp it is heard.
    func setOutput(sampleRate: Double, latency: TimeInterval) {
        state.withLockUnchecked { state in
            state.sampleRate = sampleRate
            state.outputLatency = max(0, latency)
        }
    }

    /// Appends one render cycle of Float32 output, mixed to mono. Called on the audio render
    /// thread, so it neither allocates nor waits on anything but the brief state lock.
    func ingest(_ bufferList: UnsafeMutableAudioBufferListPointer, frameCount: Int, hostTime: UInt64?) {
        guard frameCount > 0, frameCount <= Self.capacity else { return }
        var channelCount = 0
        for buffer in bufferList {
            let channels = Int(buffer.mNumberChannels)
            guard buffer.mData != nil,
                  Int(buffer.mDataByteSize) >= frameCount * channels * MemoryLayout<Float>.size else { return }
            channelCount += channels
        }
        guard channelCount > 0 else { return }
        let now = CACurrentMediaTime()

        state.withLockUnchecked { state in
            guard state.samples.count == Self.capacity else { return }
            let chunkDuration = Double(frameCount) / state.sampleRate
            state.samples.withUnsafeMutableBufferPointer { ring in
                var written = 0
                var writeIndex = state.writtenCount % Self.capacity
                while written < frameCount {
                    let run = min(frameCount - written, Self.capacity - writeIndex)
                    let destination = ring.baseAddress! + writeIndex
                    vDSP_vclr(destination, 1, vDSP_Length(run))
                    // Interleaved buffers hold several channels each; planar ones hold one.
                    for buffer in bufferList {
                        let stride = Int(buffer.mNumberChannels)
                        let samples = buffer.mData!.assumingMemoryBound(to: Float.self) + written * stride
                        for channel in 0..<stride {
                            vDSP_vadd(destination, 1, samples + channel, vDSP_Stride(stride), destination, 1, vDSP_Length(run))
                        }
                    }
                    var scale = 1 / Float(channelCount)
                    vDSP_vsmul(destination, 1, &scale, destination, 1, vDSP_Length(run))
                    written += run
                    writeIndex = (writeIndex + run) % Self.capacity
                }
            }
            state.writtenCount += frameCount
            let startHostSeconds = hostTime.map { AVAudioTime.seconds(forHostTime: $0) } ?? now
            state.writtenEndHostSeconds = startHostSeconds + chunkDuration
            state.lastIngestSeconds = now
        }
    }

    /// Copies the samples being heard right now into `destination`, oldest first.
    /// Returns false, leaving `destination` untouched, when output is silent or stalled.
    func copyCurrentWindow(into destination: inout [Float]) -> Bool {
        let length = destination.count
        guard length > 0, length <= Self.capacity else { return false }
        let now = CACurrentMediaTime()
        return state.withLockUnchecked { state in
            guard state.samples.count == Self.capacity,
                  state.writtenCount >= length,
                  now - state.lastIngestSeconds < Self.silenceTimeout else { return false }

            // Centre the window on the sample being heard now. Output is rendered ahead of being
            // heard, so those samples are usually here; when they aren't, read the newest ones.
            let windowEndSeconds = now - state.outputLatency + Double(length) / 2 / state.sampleRate
            let offsetFromEnd = Int(((state.writtenEndHostSeconds - windowEndSeconds) * state.sampleRate).rounded())
            let oldestEnd = max(length, state.writtenCount - Self.capacity + length)
            let endIndex = min(state.writtenCount, max(oldestEnd, state.writtenCount - offsetFromEnd))

            state.samples.withUnsafeBufferPointer { ring in
                destination.withUnsafeMutableBufferPointer { output in
                    var readIndex = (endIndex - length) % Self.capacity
                    var copied = 0
                    while copied < length {
                        let run = min(length - copied, Self.capacity - readIndex)
                        memcpy(output.baseAddress! + copied, ring.baseAddress! + readIndex, run * MemoryLayout<Float>.size)
                        copied += run
                        readIndex = (readIndex + run) % Self.capacity
                    }
                }
            }
            return true
        }
    }

    var sampleRate: Double {
        state.withLockUnchecked { $0.sampleRate }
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
