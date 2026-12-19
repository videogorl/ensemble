import Accelerate
import AudioToolbox
import AVFoundation
import Foundation
import os

/// Recent mixed playback output for visualizers.
///
/// While at least one reader is active, the playback engine registers a `Writer` as a
/// render notification on its output unit, so every render quantum (about 5 to 12 ms)
/// lands here as it is rendered, ahead of being heard by the output latency. Nothing
/// is captured when no visualizer is on screen.
public final class LiveAudioFeed: @unchecked Sendable {
    private struct State {
        /// Left and right samples; nil while not capturing.
        var ring: Ring?
        /// Changes whenever capture starts, stops or gets a new writer, so a superseded writer cannot publish.
        var generation = 0
        /// Total frames written into `ring`.
        var writtenCount = 0
        /// Frames before this count are off the current timeline: capture began, rendering
        /// stopped and restarted, or the output latency changed after them.
        var runStartCount = 0
        var sampleRate: Double = 44_100
        /// Host time, in seconds, at which the frame after the newest one is rendered.
        var writtenEndHostSeconds: Double = 0
        /// Host time, in seconds, of the newest delivery.
        var lastDeliverySeconds: Double = -.infinity
        var outputLatency: Double = 0
    }

    /// Where a window read sat on the audible timeline, for timing diagnostics.
    struct WindowRead {
        var sampleRate: Double
        /// Window centre minus the audible playhead; positive is in the audible future.
        var centreOffset: TimeInterval
        /// How long ago the newest sample was delivered.
        var newestSampleAge: TimeInterval
        /// Newest sample minus the audible playhead: how far ahead of the sound the feed can see.
        var lookahead: TimeInterval
        var outputLatency: TimeInterval
    }

    /// About 2.7 s at 48 kHz, enough to cover AirPlay output latency.
    static let capacity = 1 << 17
    /// Reads keep this far from the oldest frame, so the writer's next quantum cannot overwrite them.
    private static let overwriteMargin = 8192
    private static let silenceTimeout: Double = 0.35
    /// Render gaps and latency changes up to this long keep the timeline; they shift a window by at most this much.
    private static let timelineTolerance: Double = 0.02
    static let secondsPerHostTick: Double = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return Double(info.numer) / Double(info.denom) / 1_000_000_000
    }()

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
            state = State(generation: state.generation + 1)
        }
        onCaptureChanged?(capturing)
    }

    func setOutputLatency(_ latency: TimeInterval) {
        let latency = max(0, latency)
        state.withLockUnchecked { state in
            // Frames rendered before a route's latency changed were heard on the old schedule.
            if abs(latency - state.outputLatency) > Self.timelineTolerance {
                state.runStartCount = state.writtenCount
            }
            state.outputLatency = latency
        }
    }

    /// Starts a fresh capture for audio in `format`, the output unit's output-scope stream format.
    /// Returns nil for a sample format the writer cannot read.
    func makeWriter(format: AudioStreamBasicDescription) -> Writer? {
        guard let layout = Writer.Layout(format) else { return nil }
        let ring = Ring()
        let generation = state.withLockUnchecked { state in
            state = State(ring: ring, generation: state.generation + 1, sampleRate: format.mSampleRate, outputLatency: state.outputLatency)
            return state.generation
        }
        return Writer(feed: self, ring: ring, generation: generation, layout: layout, sampleRate: format.mSampleRate)
    }

    /// Copies the samples being heard right now into `destination`, oldest first,
    /// as the average of left and right: the window ends at the audible playhead.
    /// Returns false, leaving `destination` untouched, when output is silent or stalled.
    func copyCurrentWindow(into destination: inout [Float]) -> Bool {
        let length = destination.count
        return read(length: length, startsAtPlayhead: false) { ring, start in
            destination.withUnsafeMutableBufferPointer { output in
                let base = output.baseAddress!
                Self.forEachRun(start: start, length: length) { ringIndex, outputIndex, count in
                    vDSP_vadd(ring.left + ringIndex, 1, ring.right + ringIndex, 1, base + outputIndex, 1, vDSP_Length(count))
                }
                var half: Float = 0.5
                vDSP_vsmul(base, 1, &half, base, 1, vDSP_Length(length))
            }
        } != nil
    }

    /// Copies left and right samples for a window that starts at the audible playhead and runs
    /// forward, as Zune places its analysis frame, ending no later than the newest sample.
    /// Both arrays must have the same length. Returns nil, leaving them untouched, when output
    /// is silent or stalled.
    func copyWindowFromPlayhead(left: inout [Float], right: inout [Float]) -> WindowRead? {
        let length = left.count
        guard right.count == length else { return nil }
        return read(length: length, startsAtPlayhead: true) { ring, start in
            Self.copy(ring.left, start: start, into: &left)
            Self.copy(ring.right, start: start, into: &right)
        }
    }

    var sampleRate: Double {
        state.withLockUnchecked { $0.sampleRate }
    }

    /// The ring end index of a `length`-frame window ending at the playhead, or starting there,
    /// moved back to end at the newest frame when it would run past it. Nil when the window
    /// needs frames from before `runStartCount` or that the writer may be overwriting: moving
    /// it later instead would show sound the listener has not heard yet.
    static func windowEnd(length: Int, writtenCount: Int, runStartCount: Int, playheadIndex: Int, startsAtPlayhead: Bool) -> Int? {
        let end = min(writtenCount, startsAtPlayhead ? playheadIndex + length : playheadIndex)
        let oldestStart = max(runStartCount, writtenCount - capacity + overwriteMargin)
        return end - length >= oldestStart ? end : nil
    }

    /// Places the window under the lock and copies it out of the ring there.
    private func read(length: Int, startsAtPlayhead: Bool, _ copy: (Ring, Int) -> Void) -> WindowRead? {
        guard length > 0, length <= Self.capacity - Self.overwriteMargin else { return nil }
        let now = Double(mach_absolute_time()) * Self.secondsPerHostTick
        return state.withLockUnchecked { state in
            guard let ring = state.ring, now - state.lastDeliverySeconds < Self.silenceTimeout else { return nil }

            // The frame being heard now was rendered one output latency ago.
            let framesAhead = (state.writtenEndHostSeconds - (now - state.outputLatency)) * state.sampleRate
            let playheadIndex = state.writtenCount - Int(framesAhead.rounded())
            guard let endIndex = Self.windowEnd(
                length: length,
                writtenCount: state.writtenCount,
                runStartCount: state.runStartCount,
                playheadIndex: playheadIndex,
                startsAtPlayhead: startsAtPlayhead
            ) else { return nil }
            copy(ring, (endIndex - length) % Self.capacity)
            return WindowRead(
                sampleRate: state.sampleRate,
                centreOffset: (Double(endIndex - length / 2) - Double(playheadIndex)) / state.sampleRate,
                newestSampleAge: now - state.lastDeliverySeconds,
                lookahead: framesAhead / state.sampleRate,
                outputLatency: state.outputLatency
            )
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

    private static func copy(_ ring: UnsafeMutablePointer<Float>, start: Int, into destination: inout [Float]) {
        destination.withUnsafeMutableBufferPointer { output in
            forEachRun(start: start, length: output.count) { ringIndex, outputIndex, count in
                memcpy(output.baseAddress! + outputIndex, ring + ringIndex, count * MemoryLayout<Float>.size)
            }
        }
    }

    /// Fixed left and right sample storage, shared by one writer and the feed's readers.
    final class Ring: @unchecked Sendable {
        let left = UnsafeMutablePointer<Float>.allocate(capacity: LiveAudioFeed.capacity)
        let right = UnsafeMutablePointer<Float>.allocate(capacity: LiveAudioFeed.capacity)

        init() {
            left.initialize(repeating: 0, count: LiveAudioFeed.capacity)
            right.initialize(repeating: 0, count: LiveAudioFeed.capacity)
        }

        deinit {
            left.deallocate()
            right.deallocate()
        }
    }

    /// Render notification for the engine's output unit; `refcon` is an unretained `Writer`.
    static let renderNotify: AURenderCallback = { refcon, flags, timeStamp, bus, frameCount, ioData in
        let action = flags.pointee
        guard action.contains(.unitRenderAction_PostRender), !action.contains(.unitRenderAction_PostRenderError),
              bus == 0, let ioData else { return noErr }
        Unmanaged<Writer>.fromOpaque(refcon).takeUnretainedValue().write(
            ioData,
            frameCount: Int(frameCount),
            timeStamp: timeStamp.pointee,
            isSilent: action.contains(.unitRenderAction_OutputIsSilence)
        )
        return noErr
    }

    /// Copies each rendered quantum into the ring on the audio render thread. It never
    /// allocates, blocks or sends Objective-C messages: when a reader holds the lock, the
    /// new frames are published with the next quantum instead.
    final class Writer: @unchecked Sendable {
        /// How the output unit lays out its samples.
        struct Layout {
            enum Sample { case float32, int16, int32 }
            var sample: Sample
            var channelCount: Int
            var isInterleaved: Bool

            init?(_ format: AudioStreamBasicDescription) {
                let flags = format.mFormatFlags
                guard format.mFormatID == kAudioFormatLinearPCM,
                      format.mChannelsPerFrame > 0, format.mSampleRate > 0,
                      flags & kAudioFormatFlagIsBigEndian == 0,
                      flags & kLinearPCMFormatFlagsSampleFractionMask == 0 else { return nil }
                switch (flags & kAudioFormatFlagIsFloat != 0, format.mBitsPerChannel) {
                case (true, 32): sample = .float32
                case (false, 16): sample = .int16
                case (false, 32): sample = .int32
                default: return nil
                }
                let bytesPerSample = Int(format.mBitsPerChannel) / 8
                channelCount = Int(format.mChannelsPerFrame)
                isInterleaved = flags & kAudioFormatFlagIsNonInterleaved == 0 && channelCount > 1
                let expectedBytesPerFrame = bytesPerSample * (isInterleaved ? channelCount : 1)
                guard Int(format.mBytesPerFrame) == expectedBytesPerFrame else { return nil }
            }

            var bytesPerSample: Int { sample == .int16 ? 2 : 4 }
        }

        let layout: Layout
        private let feed: LiveAudioFeed
        private let ring: Ring
        private let generation: Int
        private let sampleRate: Double
        private let secondsPerHostTick = LiveAudioFeed.secondsPerHostTick
        // Touched only on the render thread.
        private var writtenCount = 0
        private var runStartCount = 0
        /// Host time, in seconds, at which the next quantum renders while rendering is unbroken.
        private var nextRenderSeconds: Double?

        fileprivate init(feed: LiveAudioFeed, ring: Ring, generation: Int, layout: Layout, sampleRate: Double) {
            self.feed = feed
            self.ring = ring
            self.generation = generation
            self.layout = layout
            self.sampleRate = sampleRate
        }

        func write(_ ioData: UnsafeMutablePointer<AudioBufferList>, frameCount: Int, timeStamp: AudioTimeStamp, isSilent: Bool) {
            guard frameCount > 0, frameCount <= LiveAudioFeed.overwriteMargin else { return }
            let buffers = UnsafeMutableAudioBufferListPointer(ioData)
            guard isSilent || hasExpectedShape(buffers, frameCount: frameCount) else { return }

            let renderHostTicks = timeStamp.mFlags.contains(.hostTimeValid) ? timeStamp.mHostTime : mach_absolute_time()
            let renderSeconds = Double(renderHostTicks) * secondsPerHostTick
            if let nextRenderSeconds, abs(renderSeconds - nextRenderSeconds) > LiveAudioFeed.timelineTolerance {
                // Rendering stopped and restarted (a pause, an engine restart): the frames before
                // were heard, or dropped, on a schedule the ring no longer knows.
                runStartCount = writtenCount
            }

            var frameOffset = 0
            var ringIndex = writtenCount % LiveAudioFeed.capacity
            while frameOffset < frameCount {
                let count = min(frameCount - frameOffset, LiveAudioFeed.capacity - ringIndex)
                writeRun(buffers, isSilent: isSilent, frameOffset: frameOffset, count: count, ringIndex: ringIndex)
                frameOffset += count
                ringIndex = (ringIndex + count) % LiveAudioFeed.capacity
            }
            writtenCount += frameCount

            let endHostSeconds = renderSeconds + Double(frameCount) / sampleRate
            nextRenderSeconds = endHostSeconds
            let deliverySeconds = Double(mach_absolute_time()) * secondsPerHostTick
            let writtenCount = writtenCount
            let runStartCount = runStartCount
            let generation = generation
            let sampleRate = sampleRate
            feed.state.withLockIfAvailableUnchecked { state in
                guard state.generation == generation else { return }
                state.writtenCount = writtenCount
                // A latency change may have moved the start later than the writer knows.
                state.runStartCount = max(state.runStartCount, runStartCount)
                state.sampleRate = sampleRate
                state.writtenEndHostSeconds = endHostSeconds
                state.lastDeliverySeconds = deliverySeconds
            }
        }

        private func hasExpectedShape(_ buffers: UnsafeMutableAudioBufferListPointer, frameCount: Int) -> Bool {
            let bytes = frameCount * layout.bytesPerSample
            if layout.isInterleaved {
                guard buffers.count >= 1 else { return false }
                let buffer = buffers[0]
                return buffer.mData != nil && Int(buffer.mNumberChannels) == layout.channelCount
                    && Int(buffer.mDataByteSize) >= bytes * layout.channelCount
            }
            guard buffers.count >= layout.channelCount else { return false }
            for channel in 0..<layout.channelCount {
                let buffer = buffers[channel]
                guard buffer.mData != nil, Int(buffer.mDataByteSize) >= bytes else { return false }
            }
            return true
        }

        /// Writes one non-wrapping run: stereo stays apart, mono goes to both sides, and wider
        /// layouts keep the all-channel average on both sides.
        private func writeRun(_ buffers: UnsafeMutableAudioBufferListPointer, isSilent: Bool, frameOffset: Int, count: Int, ringIndex: Int) {
            let left = ring.left + ringIndex
            let right = ring.right + ringIndex
            let length = vDSP_Length(count)
            if isSilent {
                vDSP_vclr(left, 1, length)
                vDSP_vclr(right, 1, length)
                return
            }
            let channels = layout.channelCount
            convert(buffers, channel: 0, frameOffset: frameOffset, count: count, into: left)
            guard channels > 2 else {
                convert(buffers, channel: channels - 1, frameOffset: frameOffset, count: count, into: right)
                return
            }
            for channel in 1..<channels {
                convert(buffers, channel: channel, frameOffset: frameOffset, count: count, into: right)
                vDSP_vadd(left, 1, right, 1, left, 1, length)
            }
            var scale = 1 / Float(channels)
            vDSP_vsmul(left, 1, &scale, left, 1, length)
            memcpy(right, left, count * MemoryLayout<Float>.size)
        }

        /// Converts `count` frames of one channel to floats in -1...1.
        private func convert(_ buffers: UnsafeMutableAudioBufferListPointer, channel: Int, frameOffset: Int, count: Int, into destination: UnsafeMutablePointer<Float>) {
            let stride = layout.isInterleaved ? layout.channelCount : 1
            let data = layout.isInterleaved ? buffers[0].mData! : buffers[channel].mData!
            let firstSample = frameOffset * stride + (layout.isInterleaved ? channel : 0)
            let length = vDSP_Length(count)
            var scale: Float
            switch layout.sample {
            case .float32:
                scale = 1
                vDSP_vsmul(data.assumingMemoryBound(to: Float.self) + firstSample, stride, &scale, destination, 1, length)
                return
            case .int16:
                scale = 1 / 32_768
                vDSP_vflt16(data.assumingMemoryBound(to: Int16.self) + firstSample, stride, destination, 1, length)
            case .int32:
                scale = 1 / 2_147_483_648
                vDSP_vflt32(data.assumingMemoryBound(to: Int32.self) + firstSample, stride, destination, 1, length)
            }
            vDSP_vsmul(destination, 1, &scale, destination, 1, length)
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
