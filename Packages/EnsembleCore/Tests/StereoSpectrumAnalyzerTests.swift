import AVFoundation
import XCTest
@testable import EnsembleCore

final class StereoSpectrumAnalyzerTests: XCTestCase {
    private let displayed = StereoSpectrumBands.displayedBands

    /// Expected levels are Zune's measured and modelled values
    /// (docs/investigations/2026-12-04-zune-aurora-reverse-engineering.md).
    func testTonesLightTheirBandAtZuneLevels() {
        struct Case {
            var hz: Double
            var dBFS: Double
            var band: Int
            var level: ClosedRange<Float>
            /// Neighbouring displayed bands that may leak, and their ceiling.
            var leak: (bands: Set<Int>, ceiling: Float) = ([], 0.05)
        }
        let cases = [
            Case(hz: 958, dBFS: 0, band: 10, level: 0.86...0.92),
            Case(hz: 958, dBFS: -20, band: 10, level: 0.61...0.67),
            Case(hz: 958, dBFS: -40, band: 10, level: 0.36...0.42),
            Case(hz: 183, dBFS: -6, band: 1, level: 0.75...0.9, leak: ([2], 0.3)),
            Case(hz: 5609, dBFS: -6, band: 64, level: 0.75...0.9),
            Case(hz: 11122, dBFS: -6, band: 128, level: 0.75...0.9),
            // Band 255 has one real bin below Nyquist and three empty slots.
            Case(hz: 22028, dBFS: 0, band: 255, level: 0.15...0.25),
        ]
        let analyzer = StereoSpectrumAnalyzer()
        for test in cases {
            let tone = sine(test.hz, dBFS: test.dBFS, rate: 44_100)
            let bands = analyzer.analyze(left: tone, right: tone, sampleRate: 44_100)
            XCTAssertEqual(bands.left, bands.right, "\(test.hz) Hz")
            for (index, band) in displayed.enumerated() {
                let level = bands.left[index]
                if band == test.band {
                    XCTAssertTrue(test.level.contains(level), "\(test.hz) Hz at \(test.dBFS) dBFS: band \(band) = \(level)")
                } else {
                    let ceiling = test.leak.bands.contains(band) ? test.leak.ceiling : 0.05
                    XCTAssertLessThanOrEqual(level, ceiling, "\(test.hz) Hz at \(test.dBFS) dBFS: band \(band)")
                }
            }
        }
    }

    func testUndisplayedBandsAndOtherRates() {
        let analyzer = StereoSpectrumAnalyzer()
        // 700 Hz is band 7, which is not shown. Band 6 ends 43 Hz below it and catches the window's
        // main lobe; the top row cubes that to an opacity under 0.004, which Zune also shows as nothing.
        let undisplayed = analyzer.analyze(left: sine(700, dBFS: -6, rate: 44_100), right: sine(700, dBFS: -6, rate: 44_100), sampleRate: 44_100)
        for (index, band) in displayed.enumerated() {
            XCTAssertLessThanOrEqual(undisplayed.left[index], band == 6 ? 0.25 : 0.05, "700 Hz: band \(band)")
        }

        // Bands are defined in Hz, so 48 kHz audio lights the same bands.
        for (hz, band) in [(958.0, 10), (183.0, 1), (5609.0, 64)] {
            let tone = sine(hz, dBFS: -6, rate: 48_000)
            let bands = analyzer.analyze(left: tone, right: tone, sampleRate: 48_000)
            let loudest = bands.left.indices.max { bands.left[$0] < bands.left[$1] }!
            XCTAssertEqual(displayed[loudest], band, "\(hz) Hz at 48 kHz")
            XCTAssertGreaterThan(bands.left[loudest], 0.75, "\(hz) Hz at 48 kHz")
        }
    }

    func testChannelsStayApartAndSilenceIsZero() {
        let analyzer = StereoSpectrumAnalyzer()
        let silence = [Float](repeating: 0, count: StereoSpectrumAnalyzer.fftSize)
        let leftOnly = analyzer.analyze(left: sine(958, dBFS: 0, rate: 44_100), right: silence, sampleRate: 44_100)
        XCTAssertGreaterThan(leftOnly.left[displayed.firstIndex(of: 10)!], 0.85)
        XCTAssertEqual(leftOnly.right, StereoSpectrumBands.silent.right)
        XCTAssertEqual(analyzer.analyze(left: silence, right: silence, sampleRate: 44_100), .silent)
    }

    /// Mono readers (the classic visualizer's spectrum, waveform and level) keep reading the
    /// average of every channel, while the stereo glow gets left and right, whatever layout and
    /// sample format the output unit renders in.
    @MainActor
    func testFeedKeepsMonoAverageAndSplitsStereo() throws {
        struct Case {
            var channels: [Float]
            var left: Float
            var right: Float
            var mono: Float
            var sample: AVAudioCommonFormat = .pcmFormatFloat32
            var interleaved = false
        }
        let average: Float = (0.3 + -0.1 + 0.4) * (1 / Float(3))
        let cases = [
            Case(channels: [0.25], left: 0.25, right: 0.25, mono: 0.25),
            Case(channels: [0.3, -0.1], left: 0.3, right: -0.1, mono: (0.3 + -0.1) * 0.5),
            Case(channels: [0.3, -0.1], left: 0.3, right: -0.1, mono: (0.3 + -0.1) * 0.5, interleaved: true),
            Case(channels: [0.25, -0.125], left: 0.25, right: -0.125, mono: 0.0625, sample: .pcmFormatInt16, interleaved: true),
            // Wider layouts keep the all-channel average on both sides.
            Case(channels: [0.3, -0.1, 0.4], left: average, right: average, mono: average),
        ]
        for test in cases {
            let label = "\(test.channels.count) channels, \(test.sample.rawValue), interleaved \(test.interleaved)"
            let feed = LiveAudioFeed()
            let reader = UUID()
            feed.setReader(reader, isActive: true)
            defer { feed.setReader(reader, isActive: false) }
            let buffer = try constantBuffer(test.channels, frames: 4096, sample: test.sample, interleaved: test.interleaved)
            let writer = try XCTUnwrap(feed.makeWriter(format: buffer.format.streamDescription.pointee), label)
            // Two unbroken quanta, the second rendering now.
            let start = Self.hostTicks(secondsFromNow: -4096 / 44_100)
            for index in 0..<2 {
                write(buffer, frames: 4096, to: writer, hostTicks: start + UInt64(index) * Self.ticks(seconds: 4096 / 44_100))
            }

            var mono = [Float](repeating: .nan, count: 2048)
            var left = mono, right = mono
            XCTAssertTrue(feed.copyCurrentWindow(into: &mono), label)
            let read = try XCTUnwrap(feed.copyWindowFromPlayhead(left: &left, right: &right), label)
            XCTAssertEqual(Set(mono), [test.mono], "\(label): mono")
            XCTAssertEqual(Set(left), [test.left], "\(label): left")
            XCTAssertEqual(Set(right), [test.right], "\(label): right")
            // The newest quantum plays 4096 frames from now, so the whole window fits ahead of the playhead.
            XCTAssertEqual(read.lookahead, 4096 / 44_100, accuracy: 0.005, label)
            XCTAssertEqual(read.centreOffset, 1024 / 44_100, accuracy: 0.005, label)
        }
    }

    /// A window starts at the playhead for the glow and ends there for mono readers, moving back
    /// to end at the newest frame. It is never moved later, into sound not heard yet: without
    /// frames from the current run back to where it should start, there is no window.
    func testWindowPlacement() {
        let cases: [(written: Int, runStart: Int, playhead: Int, startsAtPlayhead: Bool, end: Int?)] = [
            (100_000, 0, 90_000, true, 92_048),
            (100_000, 0, 99_000, true, 100_000),
            (100_000, 0, 99_000, false, 99_000),
            (100_000, 0, 101_000, false, 100_000),
            // AirPlay, 50 ms after capture starts: the sound being heard was rendered 2 s before it.
            (2205, 0, 2205 - 88_200, true, nil),
            (3000, 0, 500, false, nil),
            // Resumed 20 ms ago with 15 ms latency: the playhead is still in sound from before the pause.
            (100_960, 100_000, 100_300, true, nil),
            (102_000, 100_000, 101_200, true, nil),
            (104_000, 100_000, 101_200, true, 103_248),
            // A latency longer than the ring holds.
            (200_000, 0, 10_000, false, nil),
        ]
        for test in cases {
            XCTAssertEqual(
                LiveAudioFeed.windowEnd(
                    length: 2048,
                    writtenCount: test.written,
                    runStartCount: test.runStart,
                    playheadIndex: test.playhead,
                    startsAtPlayhead: test.startsAtPlayhead
                ),
                test.end,
                "written \(test.written), run start \(test.runStart), playhead \(test.playhead), starts at playhead \(test.startsAtPlayhead)"
            )
        }
    }

    /// After rendering stops and restarts (pause and resume), the glow never shows sound from
    /// before the gap: on the speaker it reads only the new run, and on AirPlay it waits until
    /// the new run is being heard.
    @MainActor
    func testReadsStayWithinTheRunSinceARenderGap() throws {
        for (latency, expectsWindow) in [(0.015, true), (2.0, false)] {
            let feed = LiveAudioFeed()
            let reader = UUID()
            feed.setReader(reader, isActive: true)
            defer { feed.setReader(reader, isActive: false) }
            let beforePause = try constantBuffer([0.5, 0.5], frames: 4096, sample: .pcmFormatFloat32, interleaved: false)
            let afterResume = try constantBuffer([0.25, 0.25], frames: 4096, sample: .pcmFormatFloat32, interleaved: false)
            let writer = try XCTUnwrap(feed.makeWriter(format: beforePause.format.streamDescription.pointee))
            feed.setOutputLatency(latency)

            let quantum = Self.ticks(seconds: 4096 / 44_100)
            let paused = Self.hostTicks(secondsFromNow: -10)
            for index in 0..<4 {
                write(beforePause, frames: 4096, to: writer, hostTicks: paused + UInt64(index) * quantum)
            }
            // Resumed 0.28 s ago and rendering steadily since.
            let resumed = Self.hostTicks(secondsFromNow: -3 * 4096 / 44_100)
            for index in 0..<3 {
                write(afterResume, frames: 4096, to: writer, hostTicks: resumed + UInt64(index) * quantum)
            }

            var left = [Float](repeating: .nan, count: 2048)
            var right = left
            var mono = left
            let read = feed.copyWindowFromPlayhead(left: &left, right: &right)
            XCTAssertEqual(read != nil, expectsWindow, "latency \(latency)")
            XCTAssertEqual(feed.copyCurrentWindow(into: &mono), expectsWindow, "latency \(latency)")
            if expectsWindow {
                XCTAssertEqual(Set(left), [0.25], "latency \(latency)")
                XCTAssertEqual(Set(mono), [0.25], "latency \(latency)")
            }
        }
    }

    /// One surface replacing another of the same kind keeps capture running whichever
    /// registers first; capture outlives the last surface by the grace period, and stops at
    /// once in the background.
    @MainActor
    func testCaptureSurvivesSurfaceHandoffs() async throws {
        let feed = LiveAudioFeed()
        let bands = LiveFrequencyBands(feed: feed, captureGracePeriod: .milliseconds(100))
        let outgoing = UUID(), incoming = UUID()

        bands.setSurface(outgoing, consumer: .phoneOverlay, isVisible: true)
        bands.setSurface(incoming, consumer: .phoneOverlay, isVisible: true)
        bands.setSurface(outgoing, consumer: .phoneOverlay, isVisible: false)
        XCTAssertTrue(feed.isCapturing, "the incoming tab's overlay is still registered")

        bands.setSurface(incoming, consumer: .phoneOverlay, isVisible: false)
        bands.setSurface(outgoing, consumer: .nowPlayingSheet, isVisible: true)
        XCTAssertTrue(feed.isCapturing, "Now Playing took over without a gap")

        bands.setSurface(outgoing, consumer: .nowPlayingSheet, isVisible: false)
        XCTAssertTrue(feed.isCapturing, "within the grace period")
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertFalse(feed.isCapturing, "after the grace period")

        bands.setSurface(incoming, consumer: .phoneOverlay, isVisible: true)
        bands.setBackgrounded(true)
        XCTAssertFalse(feed.isCapturing, "backgrounded")
    }

    private func write(_ buffer: AVAudioPCMBuffer, frames: Int, to writer: LiveAudioFeed.Writer, hostTicks: UInt64) {
        var timeStamp = AudioTimeStamp()
        timeStamp.mFlags = .hostTimeValid
        timeStamp.mHostTime = hostTicks
        writer.write(buffer.mutableAudioBufferList, frameCount: frames, timeStamp: timeStamp, isSilent: false)
    }

    private static func ticks(seconds: Double) -> UInt64 {
        UInt64((seconds / LiveAudioFeed.secondsPerHostTick).rounded())
    }

    private static func hostTicks(secondsFromNow seconds: Double) -> UInt64 {
        let now = mach_absolute_time()
        return seconds < 0 ? now - ticks(seconds: -seconds) : now + ticks(seconds: seconds)
    }

    private func sine(_ hz: Double, dBFS: Double, rate: Double) -> [Float] {
        let amplitude = pow(10, dBFS / 20)
        return (0..<StereoSpectrumAnalyzer.fftSize).map { Float(amplitude * sin(2 * .pi * hz * Double($0) / rate + 0.3)) }
    }

    private func constantBuffer(_ values: [Float], frames: Int, sample: AVAudioCommonFormat, interleaved: Bool) throws -> AVAudioPCMBuffer {
        let layout = try XCTUnwrap(AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | AudioChannelLayoutTag(values.count)))
        let format = AVAudioFormat(commonFormat: sample, sampleRate: 44_100, interleaved: interleaved, channelLayout: layout)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)))
        buffer.frameLength = AVAudioFrameCount(frames)
        for (bufferIndex, audioBuffer) in UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList).enumerated() {
            let channelsInBuffer = Int(audioBuffer.mNumberChannels)
            for frame in 0..<frames {
                for slot in 0..<channelsInBuffer {
                    let value = values[interleaved ? slot : bufferIndex]
                    let index = frame * channelsInBuffer + slot
                    if sample == .pcmFormatInt16 {
                        audioBuffer.mData!.assumingMemoryBound(to: Int16.self)[index] = Int16(value * 32_768)
                    } else {
                        audioBuffer.mData!.assumingMemoryBound(to: Float.self)[index] = value
                    }
                }
            }
        }
        return buffer
    }
}
