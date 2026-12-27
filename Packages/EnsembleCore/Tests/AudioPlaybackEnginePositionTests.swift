import AVFoundation
import Combine
import Foundation
@testable import EnsembleCore
import XCTest

/// File-backed playhead tests that drive a real AVAudioEngine.
@MainActor
final class AudioPlaybackEnginePositionTests: XCTestCase {
    private var fileURLs: [URL] = []

    override func tearDown() {
        fileURLs.forEach { try? FileManager.default.removeItem(at: $0) }
        fileURLs = []
        super.tearDown()
    }

    /// Paused Next then Previous stops the engine; Play must reload, not resume
    /// an empty player that still claims the old item.
    func testStopUnloadsTheCurrentItem() throws {
        let engine = AudioPlaybackEngine()
        try engine.setup()
        try engine.load(fileURL: makeSilentFile(seconds: 1), trackId: "first", playbackGeneration: 1)
        XCTAssertEqual(engine.currentTrackId, "first")

        engine.stop()

        XCTAssertNil(engine.currentTrackId)
        XCTAssertNil(engine.currentPlaybackFileURL)
        XCTAssertEqual(engine.fileDuration, 0)
    }

    func testHoldToScanStepsRateAndStaysWithinTheCurrentTrack() async throws {
        let engine = AudioPlaybackEngine()
        try engine.setup()
        defer { engine.stop() }
        let file = try makeSilentFile(seconds: 12)
        try engine.load(fileURL: file, startTime: 0.4, trackId: "first", playbackGeneration: 1)
        XCTAssertFalse(engine.beginScanning(.forward))
        XCTAssertFalse(engine.beginScanning(.backward))
        try engine.playLoadedSource()
        XCTAssertFalse(engine.endScanning())
        XCTAssertTrue(engine.beginScanning(.forward))
        XCTAssertEqual(engine.scanPlaybackRate, 2)

        let accelerated = expectation(description: "forward scan reaches 4×")
        let acceleration = engine.currentTimeSubject
            .filter { _ in engine.scanPlaybackRate == 4 }
            .first()
            .sink { _ in accelerated.fulfill() }
        await fulfillment(of: [accelerated], timeout: 4)
        acceleration.cancel()
        XCTAssertTrue(engine.endScanning())
        XCTAssertNil(engine.scanPlaybackRate)
        XCTAssertFalse(engine.endScanning())

        try engine.seek(to: 3)
        let rewound = expectation(description: "backward scan publishes an intermediate seek")
        rewound.assertForOverFulfill = false
        let clamped = expectation(description: "backward scan clamps to the start")
        clamped.assertForOverFulfill = false
        let adapter = NativePlaybackEngineAdapter(engine: engine)
        adapter.willLoad(trackID: "first")
        adapter.onEvent = { envelope in
            guard case let .progress(trackID, position) = envelope.event, trackID == "first" else { return }
            if position == 0 {
                clamped.fulfill()
            } else if position < 2 {
                rewound.fulfill()
            }
        }
        XCTAssertTrue(engine.beginScanning(.backward))
        await fulfillment(of: [rewound, clamped], timeout: 2, enforceOrder: true)
        adapter.onEvent = nil
        XCTAssertEqual(engine.currentTrackId, "first")

        try engine.load(fileURL: file, startTime: 9.3, trackId: "second", playbackGeneration: 2)
        XCTAssertNil(engine.scanPlaybackRate)
        XCTAssertFalse(engine.endScanning())
        try engine.playLoadedSource()
        XCTAssertTrue(engine.beginScanning(.forward))
        let slowed = expectation(description: "forward scan ends before the track boundary")
        let deceleration = engine.currentTimeSubject
            .filter { _ in engine.scanPlaybackRate == nil }
            .first()
            .sink { _ in slowed.fulfill() }
        await fulfillment(of: [slowed], timeout: 2)
        deceleration.cancel()
        XCTAssertEqual(engine.currentTrackId, "second")
        XCTAssertFalse(engine.beginScanning(.forward))
    }

    /// Relaunch restore loads the item paused, then resume plays it; the gapless
    /// advance must still reach the service under the restored session.
    func testRestoredPausedLoadReportsGaplessAdvanceAfterResume() async throws {
        let engine = AudioPlaybackEngine()
        try engine.setup()
        defer { engine.stop() }
        let adapter = NativePlaybackEngineAdapter(engine: engine)
        let advanced = expectation(description: "item changed")
        adapter.onEvent = { envelope in
            if case let .itemChanged(trackID, via) = envelope.event {
                XCTAssertEqual(trackID, "second")
                XCTAssertEqual(via, .gapless)
                XCTAssertEqual(envelope.session.rawValue, 7)
                advanced.fulfill()
            }
        }

        adapter.willLoad(trackID: "first")
        try engine.load(fileURL: makeSilentFile(seconds: 0.4), trackId: "first", playbackGeneration: 7)
        try engine.scheduleNext(fileURL: makeSilentFile(seconds: 2), trackId: "second")
        engine.adoptPlaybackGeneration(7)
        try engine.resume()

        await fulfillment(of: [advanced], timeout: 5)
    }

    func testFileChangesAndEndingsAreReportedWhenTheAudioGetsThere() async throws {
        let engine = AudioPlaybackEngine()
        try engine.setup()
        defer { engine.stop() }
        let advanced = expectation(description: "advanced")
        let ended = expectation(description: "ended")
        var advancedAt = Date.distantPast
        var endedAt = Date.distantPast
        var positionAtAdvance = -1.0
        engine.onTrackAdvance = { _, _ in
            advancedAt = Date()
            positionAtAdvance = engine.currentTime()
            advanced.fulfill()
        }
        engine.onPlaybackComplete = { _ in
            endedAt = Date()
            ended.fulfill()
        }

        try engine.load(fileURL: makeSilentFile(seconds: 2), trackId: "first", playbackGeneration: 7)
        try engine.scheduleNext(fileURL: makeSilentFile(seconds: 2), trackId: "second")
        try engine.playLoadedSource()
        try await Task.sleep(for: .milliseconds(1000))
        let sampledAt = Date()
        let sampledPosition = engine.currentTime()

        await fulfillment(of: [advanced, ended], timeout: 8, enforceOrder: true)
        XCTAssertEqual(advancedAt.timeIntervalSince(sampledAt), 2 - sampledPosition, accuracy: 0.15)
        XCTAssertEqual(positionAtAdvance, 0, accuracy: 0.15)
        XCTAssertGreaterThan(endedAt.timeIntervalSince(advancedAt), 1.85)
    }

    func testSongScheduledAfterTheLastOneFinishedBecomesCurrent() async throws {
        let engine = AudioPlaybackEngine()
        try engine.setup()
        defer { engine.stop() }
        let advanced = expectation(description: "advanced")
        engine.onTrackAdvance = { _, _ in advanced.fulfill() }
        engine.onPlaybackComplete = { _ in XCTFail("ended although a song was scheduled") }

        try engine.load(fileURL: makeSilentFile(seconds: 1), trackId: "first", playbackGeneration: 7)
        try engine.playLoadedSource()
        while !engine.isFinishingLastSegment { await Task.yield() }
        engine.pause()
        try engine.scheduleNext(fileURL: makeSilentFile(seconds: 2), trackId: "second")
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(engine.currentTrackId, "first")
        try engine.resume()

        await fulfillment(of: [advanced], timeout: 3)
        XCTAssertEqual(engine.currentTrackId, "second")
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(engine.currentTime(), 0.5, accuracy: 0.25)
    }

    func testResumingAFilePlaysEverythingThatWasLeft() async throws {
        let engine = AudioPlaybackEngine()
        try engine.setup()
        defer { engine.stop() }
        let advanced = expectation(description: "advanced")
        engine.onTrackAdvance = { _, _ in advanced.fulfill() }

        try engine.load(fileURL: makeSilentFile(seconds: 4), trackId: "first", playbackGeneration: 7)
        try engine.scheduleNext(fileURL: makeSilentFile(seconds: 1), trackId: "second")
        try engine.playLoadedSource()
        try await Task.sleep(for: .milliseconds(1000))
        engine.pause()
        let remaining = 4 - engine.currentTime()
        try await Task.sleep(for: .milliseconds(500))
        let resumedAt = Date()
        try engine.resume()

        await fulfillment(of: [advanced], timeout: 6)
        XCTAssertEqual(Date().timeIntervalSince(resumedAt), remaining, accuracy: 0.3)
    }

    func testStreamHandsOffToTheScheduledFileWithoutEndingPlayback() async throws {
        let engine = AudioPlaybackEngine()
        try engine.setup()
        defer { engine.stop() }
        let advanced = expectation(description: "advanced to the scheduled file")
        engine.onTrackAdvance = { trackID, generation in
            XCTAssertEqual(trackID, "second")
            XCTAssertEqual(generation, 7)
            advanced.fulfill()
        }
        engine.onPlaybackComplete = { _ in XCTFail("the stream ended playback instead of handing off") }

        try await loadStream(seconds: 1.5, trackId: "first", into: engine)
        try engine.scheduleNext(fileURL: makeSilentFile(seconds: 3), trackId: "second")
        try engine.playLoadedSource()

        await fulfillment(of: [advanced], timeout: 5)
        XCTAssertFalse(engine.isStreamingSourceActive)
        XCTAssertTrue(engine.isRunningForDiagnostics)
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(engine.currentTime(), 0.5, accuracy: 0.25)
    }

    func testPausedStreamHandoffWaitsForResume() async throws {
        let engine = AudioPlaybackEngine()
        try engine.setup()
        defer { engine.stop() }
        var advances: [String] = []
        let advanced = expectation(description: "advanced after resume")
        engine.onTrackAdvance = { trackID, _ in
            advances.append(trackID)
            advanced.fulfill()
        }

        try await loadStream(seconds: 1.5, trackId: "first", into: engine)
        try engine.scheduleNext(fileURL: makeSilentFile(seconds: 3), trackId: "second")
        try engine.playLoadedSource()
        try await Task.sleep(for: .milliseconds(600))
        engine.pause()
        try await Task.sleep(for: .milliseconds(1500))
        XCTAssertEqual(advances, [])
        XCTAssertEqual(engine.scheduledTrackIdsInOrder, ["second"])

        try engine.resume()
        await fulfillment(of: [advanced], timeout: 5)
        XCTAssertEqual(advances, ["second"])
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(engine.currentTime(), 0.5, accuracy: 0.25)
    }

    func testClearingTheScheduleCancelsAnArmedStreamHandoff() async throws {
        let engine = AudioPlaybackEngine()
        try engine.setup()
        defer { engine.stop() }
        let ended = expectation(description: "stream ended with nothing scheduled")
        engine.onPlaybackComplete = { _ in ended.fulfill() }
        engine.onTrackAdvance = { trackID, _ in XCTFail("advanced to removed track \(trackID)") }

        try await loadStream(seconds: 1.5, trackId: "first", into: engine)
        try engine.scheduleNext(fileURL: makeSilentFile(seconds: 3), trackId: "second")
        try engine.playLoadedSource()
        try await Task.sleep(for: .milliseconds(600))
        engine.clearScheduledFiles()

        await fulfillment(of: [ended], timeout: 5)
    }

    func testMP3BoundsExcludeCodecSizedSilenceAtBothEdges() throws {
        let headerlessEncoderDelay = 576
        for (leading, trailing, expectedLeading, expectedTrailing) in [(500, 1000, 500, 1000), (5000, 5000, 0, 0)] {
            let audible = 20000
            let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 1))
            let total = headerlessEncoderDelay + leading + audible + trailing
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(total)))
            buffer.frameLength = buffer.frameCapacity
            let samples = try XCTUnwrap(buffer.floatChannelData)[0]
            samples.update(repeating: 0, count: total)
            (samples + headerlessEncoderDelay + leading).update(repeating: 0.5, count: audible)
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("padding-\(UUID().uuidString)")
            let caf = url.appendingPathExtension("caf")
            let renamed = url.appendingPathExtension("audio")
            fileURLs += [caf, renamed]
            try AVAudioFile(forWriting: caf, settings: format.settings).write(from: buffer)
            try FileManager.default.moveItem(at: caf, to: renamed)

            let bounds = AudioPlaybackEngine.readContentBounds(for: try AVAudioFile(forReading: renamed))
            XCTAssertEqual(Int(bounds.contentStartFrame), headerlessEncoderDelay + expectedLeading)
            XCTAssertEqual(
                Int(bounds.contentFrameCount), total - headerlessEncoderDelay - expectedLeading - expectedTrailing
            )
        }
    }

    private func loadStream(seconds: Double, trackId: String, into engine: AudioPlaybackEngine) async throws {
        try await engine.load(
            source: .directHTTP(
                URLRequest(url: makeSilentFile(seconds: seconds)),
                metadata: PlaybackSourceMetadata(
                    trackId: trackId, duration: seconds, isSeekable: true, cacheFileExtension: "caf"
                )
            ),
            trackId: trackId,
            playbackGeneration: 7
        )
    }

    func testRenderClockIsTrustedOnlyNearTheObservedPlayhead() {
        let cases: [(render: TimeInterval?, observed: TimeInterval, expected: TimeInterval?)] = [
            (nil, 10, nil),
            (10.5, 10, 10.5),
            (8.1, 10, 8.1),
            (856.45, 305.47, nil),
            (2.6, 0.3, nil),
        ]
        for testCase in cases {
            XCTAssertEqual(
                AudioPlaybackEngine.trustedRenderClockPosition(
                    testCase.render,
                    observedPosition: testCase.observed
                ),
                testCase.expected,
                "render=\(String(describing: testCase.render)) observed=\(testCase.observed)"
            )
        }
    }

    func testRouteRecoverySnapshotAppliesOnlyToItsItemBriefly() {
        let snapshot = AudioPlaybackEngine.RouteRecoverySnapshot(position: 42, trackId: "a", capturedAt: 100)
        let lifetime = AudioPlaybackEngine.routeRecoverySnapshotLifetime
        let cases: [(snapshot: AudioPlaybackEngine.RouteRecoverySnapshot?, trackId: String?, now: TimeInterval, expected: TimeInterval?)] = [
            (snapshot, "a", 101, 42),
            (snapshot, "a", 100 + lifetime, 42),
            (snapshot, "a", 100 + lifetime + 0.1, nil),
            (snapshot, "b", 101, nil),
            (snapshot, nil, 101, nil),
            (nil, "a", 101, nil),
        ]
        for testCase in cases {
            XCTAssertEqual(
                AudioPlaybackEngine.usableRouteRecoveryPosition(
                    testCase.snapshot,
                    currentTrackId: testCase.trackId,
                    now: testCase.now
                ),
                testCase.expected,
                "track=\(testCase.trackId ?? "nil") now=\(testCase.now)"
            )
        }
    }

    private func makeSilentFile(seconds: Double) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("engine-position-\(UUID().uuidString)")
            .appendingPathExtension("caf")
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2))
        let frameCount = AVAudioFrameCount(seconds * format.sampleRate)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount))
        buffer.frameLength = frameCount
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        try file.write(from: buffer)
        fileURLs.append(url)
        return url
    }
}
