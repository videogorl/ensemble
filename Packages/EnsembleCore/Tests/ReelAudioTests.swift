import XCTest
@testable import EnsembleCore

#if os(iOS) || os(macOS)
@MainActor
final class ReelAudioTests: XCTestCase {
    // MARK: Fakes

    final class FakeHost: ReelPlaybackHosting {
        var wasPlaying: Bool
        var began = 0
        var ended: [Bool] = []
        private var continuation: AsyncStream<PlaybackState>.Continuation?
        init(wasPlaying: Bool) { self.wasPlaying = wasPlaying }
        func beginExternalPreview() -> Bool { began += 1; return wasPlaying }
        func endExternalPreview(resume: Bool) { ended.append(resume) }
        func playbackStates() -> AsyncStream<PlaybackState> {
            AsyncStream { continuation in
                self.continuation = continuation
                continuation.yield(self.wasPlaying ? .playing : .paused)
            }
        }
        func emit(_ state: PlaybackState) { continuation?.yield(state) }
    }

    final class FakeSession: ReelAudioSessionManaging {
        var began = 0
        var overrides = 0
        var ended: [Bool] = []
        var onVolumeUp: (@MainActor () -> Void)?
        func begin(onVolumeUp: @escaping @MainActor () -> Void) { began += 1; self.onVolumeUp = onVolumeUp }
        func allowOverSilentSwitch() { overrides += 1 }
        func end(deactivate: Bool) { ended.append(deactivate) }
    }

    struct FakeResolver: ReelClipResolving {
        let known: Set<String>
        func clip(for track: Track) async -> ReelClip? {
            known.contains(track.id) ? ReelClip(url: URL(string: "https://example.com/\(track.id).mp3")!, startFraction: 0.35) : nil
        }
    }

    final class FakePlayer: ReelClipPlaying {
        let clip: ReelClip? = nil
        var started: ReelClip?
        var volume: Float = 0
        var paused = false
        var stopped = false
        func start(_ clip: ReelClip) async -> Bool { started = clip; return true }
        func fade(to volume: Float, over seconds: TimeInterval) async { self.volume = volume }
        func pause() { paused = true }
        func resume() { paused = false }
        func stop() { stopped = true }
    }

    private func track(_ id: String) -> Track { Track(id: id, key: id, title: id) }

    private struct Rig {
        let controller: ReelAudioController
        let host: FakeHost
        let session: FakeSession
        let players: () -> [FakePlayer]
    }

    private func rig(queuePlaying: Bool, known: Set<String> = ["a", "b"]) -> Rig {
        let host = FakeHost(wasPlaying: queuePlaying)
        let session = FakeSession()
        var made: [FakePlayer] = []
        let controller = ReelAudioController(
            host: host, session: session, resolver: FakeResolver(known: known),
            makePlayer: { let player = FakePlayer(); made.append(player); return player }
        )
        return Rig(controller: controller, host: host, session: session, players: { made })
    }

    /// Lets the controller's tasks run.
    private func settle() async { for _ in 0..<20 { await Task.yield() } }

    // MARK: Queue

    func testTheQueueIsResumedOnlyWhenItWasPlayingAndNothingElseResumedIt() async {
        let playing = rig(queuePlaying: true)
        playing.controller.begin()
        await playing.controller.end()
        XCTAssertEqual(playing.host.ended, [true])
        XCTAssertEqual(playing.session.ended, [false], "the queue plays on, so the session is not deactivated")
        XCTAssertTrue(playing.controller.summary.queueWasPlaying && playing.controller.summary.queueResumed)

        let idle = rig(queuePlaying: false)
        idle.controller.begin()
        await idle.controller.end()
        XCTAssertEqual(idle.host.ended, [false], "a queue that was not playing is left alone")
        XCTAssertEqual(idle.session.ended, [true])

        let again = rig(queuePlaying: true)
        again.controller.begin()
        await again.controller.end()
        await again.controller.end()
        XCTAssertEqual(again.host.ended.count, 1, "ending twice resumes once")
        XCTAssertEqual(again.host.began, 1)
    }

    func testThePlayingQueueTakesOverFromTheReel() async {
        let rig = rig(queuePlaying: true)
        rig.controller.begin()
        rig.controller.show(track("a"))
        await settle()
        XCTAssertEqual(rig.players().count, 1)

        rig.host.emit(.paused)   // the queue is paused for the reel
        await settle()
        rig.host.emit(.playing)  // lock screen or AirPods
        await settle()
        XCTAssertTrue(rig.controller.queueTookOver)
        XCTAssertFalse(rig.controller.canPlaySound)
        XCTAssertEqual(rig.players().first?.volume, 0, "the clip fades out")

        rig.controller.show(track("b"))
        await settle()
        XCTAssertEqual(rig.players().count, 1, "no new clip starts")
        await rig.controller.end()
        XCTAssertEqual(rig.host.ended, [false], "it does not resume a queue the user already resumed")
    }

    func testTheStateBeforeTheReelsOwnPauseIsNotATakeover() async {
        let rig = rig(queuePlaying: true)
        rig.controller.begin()
        await settle()
        XCTAssertFalse(rig.controller.queueTookOver, "the first, still-playing state is from before the pause")
    }

    // MARK: Sound

    func testItStartsUnmutedAndTheSpeakerIsAPlainToggle() async {
        let rig = rig(queuePlaying: false)
        rig.controller.begin()
        XCTAssertFalse(rig.controller.isMuted)
        XCTAssertEqual(rig.session.overrides, 0, "the silent switch is obeyed at first")
        rig.controller.show(track("a"))
        await settle()
        XCTAssertEqual(rig.players().first?.volume, 1)

        rig.controller.toggleMute()
        await settle()
        XCTAssertEqual(rig.players().first?.volume, 0)
        XCTAssertEqual(rig.session.overrides, 0, "muting does not touch the session")

        rig.controller.toggleMute()
        await settle()
        XCTAssertEqual(rig.players().first?.volume, 1)
        XCTAssertEqual(rig.session.overrides, 1, "unmuting plays through the silent switch")
    }

    func testVolumeUpUnmutesAndPlaysThroughTheSilentSwitch() async {
        let rig = rig(queuePlaying: false)
        rig.controller.begin()
        rig.controller.show(track("a"))
        await settle()
        rig.controller.toggleMute()
        rig.session.onVolumeUp?()
        await settle()
        XCTAssertFalse(rig.controller.isMuted)
        XCTAssertEqual(rig.session.overrides, 1)
        XCTAssertEqual(rig.players().first?.volume, 1)
    }

    // MARK: Clips

    func testPagesCrossFadeAndTheSameSongKeepsPlaying() async {
        let rig = rig(queuePlaying: false)
        rig.controller.begin()
        rig.controller.show(track("a"))
        await settle()
        rig.controller.show(track("a"))
        await settle()
        XCTAssertEqual(rig.players().count, 1, "the same song on the next page is not restarted")
        rig.controller.show(track("b"))
        await settle()
        XCTAssertEqual(rig.players().count, 2)
        XCTAssertEqual(rig.players()[0].volume, 0)
        XCTAssertTrue(rig.players()[0].stopped, "the first song fades out and stops")
        XCTAssertEqual(rig.players()[1].volume, 1)
    }

    func testAClipThatCannotBeResolvedLeavesTheReelQuiet() async {
        let rig = rig(queuePlaying: false, known: ["a"])
        rig.controller.begin()
        rig.controller.show(track("a"))
        await settle()
        rig.controller.show(track("missing"))
        await settle()
        XCTAssertEqual(rig.controller.summary.clipsAttempted, 2)
        XCTAssertEqual(rig.controller.summary.clipsPlayed, 1)
        XCTAssertEqual(rig.controller.summary.clipsFailed, 1)
        XCTAssertEqual(rig.players().first?.volume, 0, "the last page's song does not carry on under the wrong page")
        XCTAssertEqual(rig.controller.phase, .active)
    }

    func testHoldingPausesTheClipAndReleasingResumesIt() async {
        let rig = rig(queuePlaying: false)
        rig.controller.begin()
        rig.controller.show(track("a"))
        await settle()
        rig.controller.setHolding(true)
        XCTAssertEqual(rig.players().first?.paused, true)
        rig.controller.setHolding(false)
        XCTAssertEqual(rig.players().first?.paused, false)
    }

    // MARK: Isolation

    func testReelAudioNeverTouchesNowPlayingOrRemoteCommands() throws {
        let file = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/Services/ReelAudio.swift")
        let source = try String(contentsOf: file, encoding: .utf8)
        for forbidden in ["MediaPlayer", "MPNowPlayingInfoCenter", "MPRemoteCommandCenter", "listeningRecorder", "reportState"] {
            XCTAssertFalse(source.contains(forbidden), "ReelAudio.swift must not reference \(forbidden)")
        }
    }
}
#endif
