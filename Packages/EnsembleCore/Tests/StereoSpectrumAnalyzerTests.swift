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

    /// Mono readers (the 64-band spectrum, waveform, level and the standard Aurora) keep reading
    /// the average of every channel, bit for bit, while stereo readers get left and right.
    @MainActor
    func testFeedKeepsMonoAverageAndSplitsStereo() throws {
        let cases: [(channels: [Float], left: Float, right: Float, mono: Float)] = [
            ([0.25], 0.25, 0.25, 0.25),
            ([0.3, -0.1], 0.3, -0.1, (0.3 + -0.1) * 0.5),
            ([0.3, -0.1, 0.4], 0.2, 0.2, (0.3 + -0.1 + 0.4) * (1 / Float(3))),
        ]
        for test in cases {
            let feed = LiveAudioFeed()
            let reader = UUID()
            feed.setReader(reader, isActive: true)
            defer { feed.setReader(reader, isActive: false) }
            let buffer = try constantBuffer(test.channels, frames: 4096)
            feed.ingest(buffer, at: AVAudioTime(sampleTime: 0, atRate: 44_100))
            feed.ingest(buffer, at: AVAudioTime(sampleTime: 4096, atRate: 44_100))

            var mono = [Float](repeating: .nan, count: 2048)
            var left = mono, right = mono
            XCTAssertTrue(feed.copyCurrentWindow(into: &mono))
            XCTAssertTrue(feed.copyCurrentWindow(left: &left, right: &right))
            XCTAssertEqual(Set(mono), [test.mono], "\(test.channels.count) channels: mono")
            XCTAssertEqual(Set(left), [test.channels.count > 2 ? test.mono : test.left], "\(test.channels.count) channels: left")
            XCTAssertEqual(Set(right), [test.channels.count > 2 ? test.mono : test.right], "\(test.channels.count) channels: right")
        }
    }

    private func sine(_ hz: Double, dBFS: Double, rate: Double) -> [Float] {
        let amplitude = pow(10, dBFS / 20)
        return (0..<StereoSpectrumAnalyzer.fftSize).map { Float(amplitude * sin(2 * .pi * hz * Double($0) / rate + 0.3)) }
    }

    private func constantBuffer(_ values: [Float], frames: Int) throws -> AVAudioPCMBuffer {
        let layout = try XCTUnwrap(AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | AudioChannelLayoutTag(values.count)))
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 44_100, interleaved: false, channelLayout: layout)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)))
        buffer.frameLength = AVAudioFrameCount(frames)
        let channels = try XCTUnwrap(buffer.floatChannelData)
        for (channel, value) in values.enumerated() {
            for frame in 0..<frames { channels[channel][frame] = value }
        }
        return buffer
    }
}
