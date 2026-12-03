import XCTest
@testable import EnsembleCore

#if os(iOS) || os(macOS)
@MainActor
final class ReelAudioTests: XCTestCase {
    // MARK: Fakes

    final class FakeHost: ReelPlaybackHosting {
        var playbackState: PlaybackState
        var began = 0
        /// `resume` for each `endExternalPreview`; a stale claim (`accepts` false) does nothing.
        var ended: [Bool] = []
        var accepts = true
        /// Whether the claim still describes the queue.
        var claimLive = true
        var log: [String] = []
        /// Another preview (a second reel window) holds the queue.
        var heldByOther = false
        private var onReleased: (@MainActor () -> Void)?
        private var continuation: AsyncStream<PlaybackState>.Continuation?
        init(state: PlaybackState) { playbackState = state }
        /// As the service decides: refused while a track loads or another preview holds the queue.
        func beginExternalPreview(onReleased: @escaping @MainActor () -> Void) -> PlaybackService.ExternalPreviewClaim {
            began += 1
            log.append("host.begin")
            if heldByOther || playbackState == .loading { return .refused }
            guard playbackState == .playing || playbackState == .buffering else { return .idle }
            playbackState = .paused
            self.onReleased = onReleased
            return .granted(UUID())
        }
        /// A transport intent (a remote Pause) taking the claim without any change of state.
        func revoke() {
            claimLive = false
            onReleased?()
        }
        func isExternalPreviewLive(_ token: UUID) -> Bool { claimLive }
        func endExternalPreview(_ token: UUID, resume: Bool) -> Bool {
            ended.append(resume)
            guard resume && accepts else { return false }
            playbackState = .playing
            return true
        }
        func playbackStates() -> AsyncStream<PlaybackState> {
            AsyncStream { continuation in
                self.continuation = continuation
                // The real service has paused the queue by the time anyone listens.
                continuation.yield(.paused)
            }
        }
        func emit(_ state: PlaybackState) { continuation?.yield(state) }
    }

    final class FakeSession: ReelAudioSessionManaging {
        var began = 0
        var overrides = 0
        /// `restorePrevious` for each `end`; the session is never deactivated.
        var ended: [Bool] = []
        var onVolumeUp: (@MainActor () -> Void)?
        var onDisturbed: (@MainActor () -> Void)?
        var host: FakeHost?
        func begin(onVolumeUp: @escaping @MainActor () -> Void, onDisturbed: @escaping @MainActor () -> Void) {
            began += 1
            host?.log.append("session.begin")
            self.onVolumeUp = onVolumeUp
            self.onDisturbed = onDisturbed
        }
        var silent: Bool?
        func silentSwitchIsOn() async -> Bool? { silent }
        func allowOverSilentSwitch() { overrides += 1 }
        func end(restorePrevious: Bool) { ended.append(restorePrevious) }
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
        /// While true, `start` waits (a slow load) until the player is stopped.
        var slowStart = false
        var playing = false
        func start(_ clip: ReelClip) async -> Bool {
            started = clip
            while slowStart && !stopped { await Task.yield() }
            guard !stopped else { return false }
            playing = true
            return true
        }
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

    private func rig(queuePlaying: Bool, known: Set<String> = ["a", "b"], slowStart: Bool = false) -> Rig {
        rig(state: queuePlaying ? .playing : .paused, known: known, slowStart: slowStart)
    }

    private func rig(state: PlaybackState, known: Set<String> = ["a", "b"], slowStart: Bool = false) -> Rig {
        let host = FakeHost(state: state)
        let session = FakeSession()
        session.host = host
        var made: [FakePlayer] = []
        let controller = ReelAudioController(
            host: host, session: session, resolver: FakeResolver(known: known),
            makePlayer: { let player = FakePlayer(); player.slowStart = slowStart; made.append(player); return player }
        )
        return Rig(controller: controller, host: host, session: session, players: { made })
    }

    /// Opens the reel and, over music that is playing, taps the speaker: the reel then holds the queue's claim.
    private func openReel(_ rig: Rig) {
        rig.controller.begin()
        if rig.controller.awaitsTap { rig.controller.toggleMute() }
    }

    /// Lets the controller's tasks run.
    private func settle() async { for _ in 0..<20 { await Task.yield() } }

    // MARK: Queue

    func testTheQueueIsResumedOnlyWhenItWasPlayingAndNothingElseResumedIt() async {
        let playing = rig(queuePlaying: true)
        openReel(playing)
        await playing.controller.end()
        XCTAssertEqual(playing.host.ended, [true])
        XCTAssertEqual(playing.session.ended, [false], "the resuming queue configures the session itself")
        XCTAssertTrue(playing.controller.summary.queueWasPlaying && playing.controller.summary.queueResumed)

        let idle = rig(queuePlaying: false)
        openReel(idle)
        await idle.controller.end()
        XCTAssertEqual(idle.host.ended, [], "a queue that was not playing is left alone")
        XCTAssertEqual(idle.session.ended, [true], "with the queue idle, the app's own category is put back")

        let again = rig(queuePlaying: true)
        openReel(again)
        await again.controller.end()
        await again.controller.end()
        XCTAssertEqual(again.host.ended.count, 1, "ending twice resumes once")
        XCTAssertEqual(again.host.began, 1)
        XCTAssertEqual(again.session.ended.count, 1)
    }

    func testAStaleClaimIsNotReportedAsAResume() async {
        let rig = rig(queuePlaying: true)
        rig.host.accepts = false  // the queue changed under the reel (Clear Queue, a skip, a source removed)
        openReel(rig)
        await rig.controller.end()
        XCTAssertEqual(rig.host.ended, [true], "the resume was requested")
        XCTAssertFalse(rig.controller.summary.queueResumed, "but it is not logged as having happened")
        XCTAssertEqual(rig.session.ended, [true], "the app's own category goes back when nothing resumed")
    }

    func testTheQueuePausesBeforeTheSessionChangesCategory() {
        let rig = rig(queuePlaying: true)
        openReel(rig)
        XCTAssertEqual(rig.host.log, ["host.begin", "session.begin"])
    }

    func testThePlayingQueueTakesOverFromTheReel() async {
        let rig = rig(queuePlaying: true)
        openReel(rig)
        rig.controller.show(track("a"))
        await settle()
        XCTAssertEqual(rig.players().count, 1)

        rig.host.emit(.paused)   // the queue is paused for the reel
        await settle()
        rig.host.claimLive = false  // the play released the host's claim
        rig.host.emit(.playing)  // lock screen or AirPods
        await settle()
        XCTAssertTrue(rig.controller.queueTookOver)
        XCTAssertFalse(rig.controller.canPlaySound)
        XCTAssertEqual(rig.players().first?.stopped, true, "the clip stops")
        XCTAssertEqual(rig.session.ended, [false], "the reel lets go of the session at once, leaving the queue's category")

        rig.controller.show(track("b"))
        await settle()
        XCTAssertEqual(rig.players().count, 1, "no new clip starts")
        await rig.controller.end()
        XCTAssertEqual(rig.host.ended, [false], "it does not resume a queue the user already resumed")
        XCTAssertEqual(rig.session.ended, [false], "closing neither restores the category nor deactivates the session")
    }

    func testAnythingUnusualSilencesTheReelAndGivesUpTheResume() async {
        let rig = rig(queuePlaying: true)
        openReel(rig)
        rig.controller.show(track("a"))
        await settle()
        rig.session.onDisturbed?()  // an interruption beginning or a route change
        await settle()
        XCTAssertFalse(rig.controller.canPlaySound)
        XCTAssertEqual(rig.players().first?.stopped, true)
        XCTAssertEqual(rig.session.ended, [false], "the audio session is let go of, not restored")

        rig.controller.show(track("b"))
        await settle()
        XCTAssertEqual(rig.players().count, 1, "no new clip")
        await rig.controller.end()
        XCTAssertEqual(rig.host.ended, [false], "closing resumes nothing")
        XCTAssertEqual(rig.session.ended, [false])
    }

    func testOnlyARealTakeoverAbandonsTheReel() async {
        // A queue near its end can blink on its own: paused, buffering, paused again. That is not a takeover.
        let blink = rig(queuePlaying: true)
        openReel(blink)
        await settle()
        blink.host.emit(.buffering)
        blink.host.emit(.paused)
        await settle()
        XCTAssertTrue(blink.controller.canPlaySound, "paused and buffering blips of the same song change nothing")
        await blink.controller.end()
        XCTAssertEqual(blink.host.ended, [true], "so the queue still resumes")
        XCTAssertTrue(blink.controller.summary.queueResumed)

        // MusicKit publishing `playing` for a moment after the reel's own pause, with the claim still live.
        let blip = rig(queuePlaying: true)
        openReel(blip)
        blip.controller.show(track("a"))
        await settle()
        blip.host.emit(.playing)
        blip.host.emit(.paused)
        await settle()
        XCTAssertTrue(blip.controller.canPlaySound, "a published state alone is not a takeover")
        XCTAssertEqual(blip.players().first?.playing, true, "the clip plays")
        blip.controller.backgrounded()
        XCTAssertEqual(blip.host.ended, [true], "and backgrounding still resumes the queue")

        // With no claim (the queue was not playing), the queue starting to play is a takeover.
        for change in [PlaybackState.playing, .loading] {
            let idle = rig(queuePlaying: false)
            openReel(idle)
            await settle()
            idle.host.emit(change)
            await settle()
            XCTAssertFalse(idle.controller.canPlaySound, "\(change)")
        }

        // The claim going (another song or session, a skip, a seek, Clear Queue) is a takeover too.
        let gone = rig(queuePlaying: true)
        openReel(gone)
        await settle()
        gone.host.claimLive = false
        gone.host.emit(.paused)
        await settle()
        XCTAssertFalse(gone.controller.canPlaySound)
    }

    func testBackgroundingEndsTheAudioResumesTheQueueAndAwaitsATap() async {
        let r = rig(queuePlaying: true)
        openReel(r)
        r.controller.show(track("a"))
        await settle()
        r.controller.backgrounded()
        XCTAssertEqual(r.players().first?.stopped, true, "the clip stops before the queue is handed back, with no fade")
        await settle()
        XCTAssertTrue(r.controller.awaitsTap, "back on screen the reel is silent, as when opened over music")
        XCTAssertTrue(r.controller.canPlaySound, "and the speaker can start it again")
        XCTAssertEqual(r.host.ended, [true], "the queue carries on")
        XCTAssertEqual(r.session.ended, [false], "the resumed queue configures the session itself")

        r.controller.show(track("b"))
        await settle()
        XCTAssertEqual(r.players().count, 1, "no clip starts before the tap")
        r.controller.toggleMute()
        await settle()
        XCTAssertEqual(r.host.began, 2, "the tap claims the queue again")
        XCTAssertEqual(r.session.began, 2)
        XCTAssertEqual(r.players().count, 2)
        XCTAssertEqual(r.players().last?.volume, 1, "and plays the page's song")
        await r.controller.end()
        XCTAssertEqual(r.host.ended, [true, true], "closing resumes the queue the second claim paused")

        let idle = rig(queuePlaying: false)
        idle.controller.begin()
        idle.controller.backgrounded()
        XCTAssertEqual(idle.host.ended, [], "a queue that was not playing stays as it was")
        XCTAssertEqual(idle.session.ended, [true])
    }

    func testOpeningOverPlayingMusicLeavesItAloneUntilTheSpeakerIsTapped() async {
        // Opened and closed without a tap: the queue and the session are never touched.
        let untouched = rig(queuePlaying: true)
        untouched.controller.begin()
        untouched.controller.show(track("a"))
        await settle()
        XCTAssertTrue(untouched.controller.awaitsTap)
        XCTAssertEqual(untouched.host.began, 0, "the queue is not paused")
        XCTAssertEqual(untouched.session.began, 0, "nor its audio session changed")
        XCTAssertNil(untouched.session.onVolumeUp, "the volume buttons stay with the music")
        XCTAssertEqual(untouched.players().count, 0, "no clip loads")
        await untouched.controller.end()
        XCTAssertEqual(untouched.host.ended, [])
        XCTAssertEqual(untouched.session.ended, [])

        // The tap does what opening over a quiet queue does, then plays over the switch.
        let tapped = rig(queuePlaying: true)
        tapped.controller.begin()
        tapped.controller.show(track("a"))
        tapped.controller.toggleMute()
        await settle()
        XCTAssertFalse(tapped.controller.awaitsTap)
        XCTAssertEqual(tapped.host.log, ["host.begin", "session.begin"], "the queue pauses before the session changes")
        XCTAssertEqual(tapped.session.overrides, 1)
        XCTAssertEqual(tapped.players().first?.volume, 1, "the page's song plays")

        // Muting again does not hand the music back mid-reel; closing does.
        tapped.controller.toggleMute()
        await settle()
        XCTAssertTrue(tapped.controller.isMuted)
        XCTAssertEqual(tapped.host.ended, [], "no resume mid-reel")
        await tapped.controller.end()
        XCTAssertEqual(tapped.host.ended, [true], "closing resumes the queue")
        XCTAssertTrue(tapped.controller.summary.queueWasPlaying && tapped.controller.summary.queueResumed)
    }

    func testThePageSaysWhenItHasNoSong() async {
        let rig = rig(queuePlaying: false, known: ["a"])
        rig.controller.begin()
        for (tracks, quiet) in [([track("a")], false), ([], true), ([track("missing")], true), ([track("a")], false)] {
            rig.controller.show(tracks)
            await settle()
            XCTAssertEqual(rig.controller.pageIsQuiet, quiet, "\(tracks.map(\.id))")
        }
    }

    func testTheReelPlaysOnlyOverAQueueThatIsIdleOrGrantsItsClaim() async {
        // (state at open, held by another reel, sounds at open, sounds after a tap)
        let cases: [(PlaybackState, Bool, Bool, Bool, String)] = [
            (.paused, false, true, true, "a quiet queue: the reel plays at once"),
            (.playing, false, false, true, "music playing: silent until the tap, which pauses it"),
            (.buffering, false, false, true, "music about to play: the same"),
            (.loading, false, false, false, "a track loading: the tap is refused until it has started"),
            (.paused, true, false, false, "another reel holds the queue: this one stays silent"),
        ]
        for (state, heldByOther, soundsAtOpen, soundsAfterTap, name) in cases {
            let r = rig(state: state)
            r.host.heldByOther = heldByOther
            r.controller.begin()
            r.controller.show(track("a"))
            await settle()
            XCTAssertEqual(!r.controller.awaitsTap, soundsAtOpen, name)
            XCTAssertEqual(r.session.began, soundsAtOpen ? 1 : 0, "\(name): the session starts only with sound")
            if !soundsAtOpen {
                r.controller.toggleMute()
                await settle()
                XCTAssertEqual(!r.controller.awaitsTap, soundsAfterTap, "\(name), after the tap")
                XCTAssertEqual(r.players().count, soundsAfterTap ? 1 : 0, "\(name): a clip loads only with sound")
            }
            await r.controller.end()
        }
    }

    func testAClaimTakenWithoutAStateChangeStillSilencesTheReel() async {
        let r = rig(queuePlaying: true)
        openReel(r)
        r.controller.show(track("a"))
        await settle()
        r.host.revoke()  // a lock-screen Pause: the queue is already paused, so no new state is published
        XCTAssertFalse(r.controller.canPlaySound, "the reel hears of it at once")
        XCTAssertEqual(r.players().first?.stopped, true, "and its clip stops")
        XCTAssertEqual(r.session.ended, [false])
        await r.controller.end()
        XCTAssertEqual(r.host.ended, [false], "closing resumes nothing")
    }

    func testAStalePlayingAfterThePauseDoesNotCostTheResume() async {
        // MusicKit can publish `playing` just after the reel's pause while the claim stays live; closing at once
        // (before the clip has even loaded) still resumes the queue.
        let r = rig(queuePlaying: true, slowStart: true)
        openReel(r)
        r.controller.show(track("a"))
        r.host.emit(.playing)
        await settle()
        XCTAssertTrue(r.controller.canPlaySound, "a published state is not a takeover")
        await r.controller.end()
        XCTAssertEqual(r.host.ended, [true], "the claim decides the resume")
    }

    func testNothingPlaysAfterTheReelIsTornDownMidLoad() async {
        let rig = rig(queuePlaying: false, slowStart: true)
        rig.controller.begin()
        rig.controller.show(track("a"))
        await settle()
        XCTAssertEqual(rig.players().count, 1, "the clip is still loading")
        await rig.controller.end()
        await settle()
        XCTAssertEqual(rig.players().first?.stopped, true, "the pending player is stopped with the reel")
        XCTAssertEqual(rig.players().first?.playing, false, "and never starts")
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

    func testASilentSwitchShowsTheSpeakerOffAndATapPlaysOverIt() async {
        let quiet = rig(queuePlaying: false)
        quiet.session.silent = true
        quiet.controller.begin()
        await settle()
        XCTAssertTrue(quiet.controller.isSilencedBySwitch, "the icon shows crossed out")
        XCTAssertEqual(quiet.session.overrides, 0)
        quiet.controller.toggleMute()
        XCTAssertFalse(quiet.controller.isSilencedBySwitch, "the tap flips it")
        XCTAssertFalse(quiet.controller.isMuted)
        XCTAssertEqual(quiet.session.overrides, 1)

        let loud = rig(queuePlaying: false)
        loud.session.silent = false
        loud.controller.begin()
        await settle()
        XCTAssertFalse(loud.controller.isSilencedBySwitch)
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

    func testInactivePausesTheClipAndActiveResumesIt() async {
        let rig = rig(queuePlaying: false)
        rig.controller.begin()
        rig.controller.show(track("a"))
        await settle()
        rig.controller.setSuspended(true)
        XCTAssertEqual(rig.players().first?.paused, true)
        rig.controller.show(track("b"))
        await settle()
        XCTAssertEqual(rig.players().last?.paused, true, "a clip that starts while inactive waits")
        rig.controller.setSuspended(false)
        XCTAssertEqual(rig.players().last?.paused, false)
        XCTAssertEqual(rig.controller.phase, .active, "inactive does not end the viewing")
    }

    // MARK: Resolver

    func testOnlyFormatsThePlayerCanReadAsItArrivesAreStreamed() {
        func streamKey(_ key: String?) -> Track {
            Track(id: "t", key: "t", title: "t", streamKey: key)
        }
        for (key, expected) in [
            ("/library/parts/1/2/file.flac", true), ("/library/parts/1/2/file.mp3", true), ("/library/parts/1/2/file.m4a", true),
            ("/library/parts/1/2/file.ogg", false), ("/library/parts/1/2/file.opus", false), ("/library/parts/1/2/file", false),
            ("", false),
        ] {
            XCTAssertEqual(ReelClipResolver.isDirectPlayable(streamKey(key)), expected, key)
        }
        XCTAssertFalse(ReelClipResolver.isDirectPlayable(streamKey(nil)))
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
