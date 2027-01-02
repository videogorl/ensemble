import AVFoundation
@testable import EnsembleCore
import EnsemblePersistence
import Foundation
import XCTest

/// Drives a real PlaybackService offline, with in-memory stores, local audio
/// files, and a real AVAudioEngine.
@MainActor
final class PlaybackServiceFlowTests: XCTestCase {
    private var temporaryURLs: [URL] = []

    override func tearDown() {
        temporaryURLs.forEach { try? FileManager.default.removeItem(at: $0) }
        temporaryURLs = []
        super.tearDown()
    }

    func testRestoreDefersAudioUntilResumeAndUsesCurrentPausedPosition() async throws {
        let service = await makeService()
        defer { service.audioEngine?.stop() }
        let restored = try makeTrack("restored")
        let next = try makeTrack("next")
        service.queueStore.save(
            queue: [QueueItem(track: restored), QueueItem(track: next)], history: [], currentIndex: 0, currentTime: 6
        )
        service.queueStore.flush()
        await service.restorePlaybackState()
        XCTAssertEqual(service.playbackState, .paused)
        XCTAssertEqual(service.currentTime, 6, accuracy: 0.01)
        XCTAssertNil(service.audioEngine)

        service.selectQueueItemWhilePaused(at: 1, caller: "test")
        XCTAssertEqual(service.currentTime, 0, accuracy: 0.01)
        service.seek(to: 0.75)
        await service.handleHealthCheckCompletion()
        XCTAssertNil(service.audioEngine)
        service.resume()
        await waitUntil(timeout: 3) { service.playbackState == .playing }
        XCTAssertEqual(service.audioEngine?.currentTrackId, next.playbackIdentity)
        XCTAssertEqual(service.audioEngine?.currentTimeSubject.value.time ?? -1, 0.75, accuracy: 0.1)
    }

    /// The reel's pause holds a token that only that pause's own end can use; an interruption giving it up leaves
    /// closing the reel with nothing to resume.
    func testExternalPreviewPauseHoldsATokenAnInterruptionReleases() async throws {
        let service = await makeService()
        let track = try makeTrack("previewed")
        service.queue = [QueueItem(track: track)]
        service.currentQueueIndex = 0
        service.currentTrack = track
        service.playbackState = .playing

        let token = try XCTUnwrap(service.beginExternalPreview().token)
        XCTAssertEqual(service.playbackState, .paused)
        XCTAssertEqual(service.currentPauseReason, .system)
        XCTAssertEqual(service.externalPreviewPause?.trackIdentity, track.playbackIdentity)
        XCTAssertFalse(service.endExternalPreview(UUID(), resume: true), "a token that is not the claim's does nothing")
        XCTAssertEqual(service.playbackState, .paused)

        #if os(iOS)
        // A call or Siri beginning is unusual: the reel's claim is given up, so closing resumes nothing.
        service.handleAudioSessionInterruption(Notification(name: AVAudioSession.interruptionNotification, userInfo: [
            AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.began.rawValue,
        ]))
        XCTAssertNil(service.externalPreviewPause)
        #else
        service.releaseExternalPreview()
        #endif
        XCTAssertFalse(service.endExternalPreview(token, resume: true))
        XCTAssertEqual(service.playbackState, .paused)
    }

    /// One reel owns the queue's pause at a time, and any transport intent or queue change takes the claim away,
    /// so closing the reel resumes only a queue nothing else has touched.
    func testExternalPreviewClaimHasOneOwnerAndEveryIntentReleasesIt() async throws {
        let service = await makeService()
        let a = try makeTrack("a")
        let b = try makeTrack("b")
        func startPaused() -> UUID? {
            service.queue = [QueueItem(track: a), QueueItem(track: b)]
            service.currentQueueIndex = 0
            service.currentTrack = a
            service.playbackState = .playing
            return service.beginExternalPreview().token
        }

        let first = try XCTUnwrap(startPaused())
        XCTAssertEqual(service.beginExternalPreview(), .refused, "a second reel does not own the pause")
        XCTAssertEqual(service.externalPreviewPause?.token, first, "and does not overwrite the first reel's record")

        // Clear Queue keeps the current item and its session, so only the explicit release protects it.
        service.clearQueue()
        XCTAssertFalse(service.endExternalPreview(first, resume: true), "Clear Queue ends the claim")
        XCTAssertEqual(service.playbackState, .paused)

        let second = try XCTUnwrap(startPaused())
        service.seek(to: 1)
        XCTAssertFalse(service.endExternalPreview(second, resume: true), "a seek ends the claim")

        let third = try XCTUnwrap(startPaused())
        service.pause()
        XCTAssertFalse(service.endExternalPreview(third, resume: true), "a user pause ends the claim")

        // Taking over (play from the lock screen) then closing the reel.
        let fourth = try XCTUnwrap(startPaused())
        service.releaseExternalPreview()  // what any resume does first
        service.playbackState = .playing
        XCTAssertFalse(service.endExternalPreview(fourth, resume: true), "takeover, then dismiss: nothing to resume")
        XCTAssertEqual(service.playbackState, .playing)
    }

    /// The claim, not the published state, decides: MusicKit can publish `playing` just after the reel's pause, and
    /// closing then must still resume. Anything that takes the claim tells its holder at once, even a Pause that
    /// changes no state, and while the reel holds the pause an edited queue is protected as if it played.
    func testExternalPreviewClaimDecidesTheResumeAndTellsItsHolderWhenTaken() async throws {
        let service = await makeService()
        // The resume below starts real playback; it must not run on into the next test.
        defer { service.stop() }
        let track = try makeTrack("claimed")
        func startPlaying() {
            service.queue = [QueueItem(track: track)]
            service.currentQueueIndex = 0
            service.currentTrack = track
            service.playbackState = .playing
        }

        startPlaying()
        let stale = try XCTUnwrap(service.beginExternalPreview().token)
        service.playbackState = .playing  // the stale MusicKit report
        XCTAssertTrue(service.endExternalPreview(stale, resume: true), "a live claim resumes whatever was published")

        startPlaying()
        var released = 0
        let held = try XCTUnwrap(service.beginExternalPreview(onReleased: { released += 1 }).token)
        service.setQueueProtection(true, reason: "test")
        XCTAssertTrue(service.shouldConfirmQueueReplacement(), "the reel's pause protects an edited queue like playing")
        service.pause()
        XCTAssertEqual(released, 1, "a Pause while already paused still tells the holder")
        XCTAssertFalse(service.shouldConfirmQueueReplacement(), "a user's own pause does not")
        XCTAssertFalse(service.endExternalPreview(held, resume: true))

        startPlaying()
        let ended = try XCTUnwrap(service.beginExternalPreview(onReleased: { released += 1 }).token)
        service.endExternalPreview(ended, resume: false)
        XCTAssertEqual(released, 1, "the holder ending its own claim is not told")

        for state in [PlaybackState.loading] {
            service.playbackState = state
            XCTAssertEqual(service.beginExternalPreview(), .refused, "\(state): a starting track is not claimed")
        }
        for state in [PlaybackState.paused, .stopped] {
            service.playbackState = state
            XCTAssertEqual(service.beginExternalPreview(), .idle, "\(state): nothing to claim")
        }
        service.setQueueProtection(false, reason: "test")
    }

    /// A source prune that empties the queue while a start is waiting on the engine abandons the start;
    /// it used to subscript the queue at index -1 and trap.
    func testPruneDuringStartAbandonsTheStart() async throws {
        let service = await makeService()
        let track = try makeTrack("pruned")
        service.queue = [QueueItem(track: track)]
        service.currentQueueIndex = 0

        let start = Task { @MainActor in await service.playCurrentQueueItem(caller: "test") }
        await Task.yield()  // the start is now suspended on the engine hop
        service.clearPlaybackAfterSourcePrune()
        await start.value

        XCTAssertTrue(service.queue.isEmpty)
        XCTAssertEqual(service.currentQueueIndex, -1)
        XCTAssertNil(service.currentTrack)
        XCTAssertEqual(service.playbackState, .stopped)
    }

    func testSourcePruneWhilePausedSelectsTheNextSongWithoutStartingIt() async throws {
        for interruptedState in [PlaybackState.paused, .loading] {
            let service = await makeService()
            defer { service.audioEngine?.stop() }
            let removed = Track(
                id: "removed", key: "/library/metadata/removed", title: "removed", duration: 10,
                sourceCompositeKey: "plex:account-1:server-gone:1"
            )
            let next = try makeTrack("next")
            service.queue = [QueueItem(track: removed), QueueItem(track: next)]
            service.currentQueueIndex = 0
            service.currentTrack = removed
            service.playbackPreparationShouldStart = false
            service.playbackState = interruptedState
            var states: [PlaybackState] = []
            let snapshots = service.snapshots()
            let observer = Task { @MainActor in
                for await snapshot in snapshots { states.append(snapshot.playbackState) }
            }
            defer { observer.cancel() }

            await service.handleAccountSourcesChanged(
                configuration: service.syncCoordinator.accountManager.sourceConfigurationSnapshot
            )
            for _ in 0..<20 { await Task.yield() }

            XCTAssertEqual(service.queue.map(\.track.id), ["next"])
            XCTAssertEqual(service.currentTrack?.id, "next")
            XCTAssertEqual(service.playbackState, .paused)
            XCTAssertFalse(states.contains(.playing), "the next song never plays")
            XCTAssertNil(service.audioEngine, "nor loads")

            service.resume()
            await waitUntil(timeout: 3) { service.playbackState == .playing }
            XCTAssertEqual(service.audioEngine?.currentTrackId, next.playbackIdentity)
        }
    }

    func testSongsAddedWhileAStartPreparesJoinItsQueue() async throws {
        let tracks = try ["old", "a", "b", "next", "last", "gone"].map { try makeTrack($0, seconds: 1) }
        for shuffled in [false, true] {
            let service = await makeService()
            defer { service.audioEngine?.stop() }
            service.queue = [QueueItem(track: tracks[0])]
            service.currentQueueIndex = 0
            service.currentTrack = tracks[0]

            let start = Task { @MainActor in
                if shuffled {
                    await service.shufflePlay(tracks: [tracks[1], tracks[2]], context: .userInitiated)
                } else {
                    await service.play(tracks: [tracks[1], tracks[2]], startingAt: 0)
                }
            }
            await Task.yield()
            XCTAssertEqual(service.queue.map(\.track.id), ["old"], "the start is still preparing")
            service.playNext([tracks[3], tracks[5]])
            service.playLast(tracks[4])
            service.removeFromQueue(at: try XCTUnwrap(service.queue.firstIndex { $0.track.id == "gone" }))
            await start.value

            let ids = service.queue.map(\.track.id)
            XCTAssertEqual(ids.count, 4)
            XCTAssertEqual(Set([ids[0], ids[2]]), ["a", "b"])
            XCTAssertEqual([ids[1], ids[3]], ["next", "last"])
            XCTAssertTrue(service.hasUserQueueEdits)
            if shuffled {
                XCTAssertEqual(Set(service.originalQueue.map(\.id)), Set(service.queue.map(\.id)))
            } else {
                XCTAssertEqual(ids[0], "a")
            }

            await service.play(tracks: [tracks[0]], startingAt: 0)
            XCTAssertEqual(service.queue.map(\.track.id), ["old"])
            XCTAssertFalse(service.hasUserQueueEdits)
        }
    }

    func testSongsAddedToAnEmptyQueueInQuickSuccessionAllStay() async throws {
        let service = await makeService()
        defer { service.audioEngine?.stop() }
        let tracks = try ["a", "b", "c"].map { try makeTrack($0) }

        service.playNext(tracks[0])
        service.playLast(tracks[2])
        service.playNext(tracks[1])
        await waitUntil(timeout: 3) { service.playbackState == .playing }

        XCTAssertEqual(service.queue.map(\.track.id), ["a", "b", "c"])
        XCTAssertEqual(service.currentTrack?.id, "a")
    }

    func testSongsAddedWhileAStartFailsStayBehindTheFailedSong() async throws {
        let service = await makeService()
        let start = Task { @MainActor in await service.play(tracks: [makeStreamingTrack("streamed")], startingAt: 0) }
        await Task.yield()
        service.playNext(try makeTrack("next"))
        await start.value

        XCTAssertEqual(service.queue.map(\.track.id), ["streamed", "next"])
        guard case .failed = service.playbackState else {
            return XCTFail("nothing could play: \(service.playbackState)")
        }
    }

    /// An intent cancelled while waiting for the launch restore stops waiting with an error, but the restore it
    /// started still finishes for the next caller.
    func testCancelledStartupRestorationWaitThrowsAndRestorationStillFinishes() async throws {
        let service = await makeService()
        let waiter = Task { try await service.waitForStartupRestoration(timeout: .seconds(5)) }
        waiter.cancel()
        do {
            try await waiter.value
            XCTFail("a cancelled wait must throw")
        } catch is CancellationError {}

        try await service.waitForStartupRestoration(timeout: .seconds(5))
        if case .notAttempted = service.startupRestoreStatus { XCTFail("restoration never finished") }
    }

    /// Starting, shuffling and adding a playlist's songs keep the playlist each came from; songs added on
    /// their own carry none; and clearing one playlist's origin for a song leaves another playlist's.
    func testPlaylistOriginsStayWithTheirSongsThroughPlayShuffleAndAdds() async throws {
        let service = await makeService()
        let a = try makeTrack("a", seconds: 1)
        let b = try makeTrack("b", seconds: 1)
        let key = "plex:account-1:server-1"
        func playlist(_ id: String) -> Playlist {
            Playlist(id: id, key: "/playlists/\(id)", title: id, trackCount: 2, sourceCompositeKey: key)
        }
        func origins(_ id: String) -> PlaylistQueueOrigins {
            PlaylistQueueOrigins(title: id, playlists: [(playlist(id), [
                PlaylistItem(id: "\(id)1", playlistItemID: "\(id)1", track: a),
                PlaylistItem(id: "\(id)2", playlistItemID: "\(id)2", track: b),
            ])])
        }
        func playlists(_ items: [QueueItem]) -> [String] { items.map { "\($0.track.id):\($0.playlistOrigin?.playlistID ?? "-")" } }

        await service.play(tracks: [a, b], startingAt: 0, context: PlaybackStartContext(playlistOrigins: origins("p1")))
        XCTAssertEqual(playlists(service.queue), ["a:p1", "b:p1"])

        await service.shufflePlay(tracks: [a, b], context: PlaybackStartContext(playlistOrigins: origins("p1")))
        XCTAssertEqual(Set(playlists(service.queue)), ["a:p1", "b:p1"])
        XCTAssertEqual(playlists(service.originalQueue), ["a:p1", "b:p1"])

        service.playLast([a])
        service.playNext([a], playlistOrigins: origins("p2"))
        XCTAssertEqual(service.queue.filter { $0.source == .upNext }.map { $0.playlistOrigin?.playlistID }, ["p2"])
        XCTAssertNil(service.queue.last?.playlistOrigin, "a song added on its own has none")

        // Removing `a` from p1 ends only p1's offer for `a`: the queue, its order and p2's origin stay.
        let before = service.queue.map(\.id)
        let p1Origin = try XCTUnwrap(origins("p1").origin(for: a))
        service.clearPlaylistOrigin(p1Origin, for: a)
        XCTAssertEqual(service.queue.map(\.id), before)
        XCTAssertEqual(Set(playlists(service.queue)), ["a:p2", "a:-", "b:p1"])
        XCTAssertFalse(playlists(service.originalQueue).contains("a:p1"))
        XCTAssertTrue(playlists(service.originalQueue).contains("b:p1"))
        service.audioEngine?.stop()
    }

    /// Removing items before the current one must keep the index on the current item.
    func testQueueRemovalsKeepTheCurrentItemCurrent() async throws {
        let service = await makeService()
        let tracks = try ["a", "b", "c", "d"].map { try makeTrack($0, seconds: 1) }
        service.queue = tracks.map { QueueItem(track: $0) }
        service.currentQueueIndex = 2
        service.currentTrack = tracks[2]
        service.playbackState = .paused

        service.removeDeletedTracks([tracks[0].playbackIdentity])

        XCTAssertEqual(service.queue.map(\.track.id), ["b", "c", "d"])
        XCTAssertEqual(service.currentQueueIndex, 1)

        // Autoplay off removes autoplay items, but not the one playing.
        let autoplay = try ["auto1", "auto2"].map { try makeTrack($0, seconds: 1) }
        service.queue = [QueueItem(track: tracks[0])] + autoplay.map { QueueItem(track: $0, source: .autoplay) }
        service.currentQueueIndex = 2
        service.currentTrack = autoplay[1]
        service.isAutoplayEnabled = true

        service.toggleAutoplay()

        XCTAssertEqual(service.queue.map(\.track.id), ["a", "auto2"])
        XCTAssertEqual(service.currentQueueIndex, 1)
    }

    /// A stream that keeps dropping after it loaded is retried for the engine's 30 s no-audio
    /// limit, however many times it drops, then the item-failure contract: skip once while
    /// playing, halt if the skipped-to item fails too. Invalid audio data (e.g. a truncated
    /// transcode) fails the item without a retry.
    func testPostStartupStreamFailureIsRetriedForThirtySecondsThenFailsTheItem() async throws {
        let toasts = ToastCenter()
        let service = await makeService(toastCenter: toasts)
        let tracks = try ["a", "b", "c"].map { try makeTrack($0) }
        service.queue = tracks.map { QueueItem(track: $0) }
        service.currentQueueIndex = 0
        service.currentTrack = tracks[0]
        service.playbackState = .playing
        var error: Error = URLError(.networkConnectionLost)

        func recover() async {
            service.recoverCurrentStream(after: error)
            await service.stallRecoveryTask?.value
        }

        for _ in 0 ..< 5 {
            service.playbackState = .playing
            await recover()
            XCTAssertEqual(service.currentQueueIndex, 0, "drops inside the window keep retrying the same item")
        }
        service.playbackState = .playing
        recoveryClock.now = service.streamRecovery.map { $0.startedAt + AudioPlaybackEngine.maximumRebufferSeconds } ?? 0
        await recover()
        XCTAssertEqual(service.currentQueueIndex, 1, "the spent window fails the item, which is skipped")
        XCTAssertEqual(toasts.currentToast?.title, "Skipped a")
        XCTAssertNil(toasts.currentToast?.action, "a skip offers no Retry")

        // The item reached by that skip gets invalid audio data: halt on the error, with no retry.
        service.playbackState = .playing
        error = ProgressiveStreamError.invalidPayload(bytesReceived: 2_864_498)
        await recover()
        XCTAssertEqual(service.currentQueueIndex, 1)
        guard case .failed = service.playbackState else {
            return XCTFail("expected halt, got \(service.playbackState)")
        }
        XCTAssertEqual(toasts.currentToast?.action?.title, "Retry", "the halt replaces the skip toast with one that offers Retry")
        XCTAssertTrue(toasts.currentToast?.isPersistent == true)
        service.playbackState = .paused
        XCTAssertNil(toasts.currentToast, "leaving the failed state dismisses the halt toast")
        service.audioEngine?.stop()
    }

    /// A damaged original falls back once to a forced transcode, from the startup path and from a
    /// stream that failed after it loaded, and only for damage in the media itself:
    /// - the fallback plays, tells the user quietly, and happens once;
    /// - a transcode that is also invalid, or that Plex refuses (400), fails the item as without a
    ///   fallback: skipped while playing, halted if the skipped-to item fails too;
    /// - a refused original (400) and a failure that is not media damage never fall back;
    /// - found while paused, nothing plays.
    func testDamagedOriginalFallsBackOnceToATranscodeAndOtherFailuresDoNot() async throws {
        let damaged = ProgressiveStreamError.damagedOriginal(reason: "test")
        enum Forced { case plays, invalid, refused }
        let rows: [(name: String, first: Error, forced: Forced, paused: Bool, fallbacks: Int)] = [
            ("damaged original plays as a transcode", damaged, .plays, false, 1),
            ("damaged original and invalid transcode fail", damaged, .invalid, false, 1),
            ("damaged original and refused transcode fail", damaged, .refused, false, 1),
            ("refused original does not fall back", ProgressiveStreamError.httpError(statusCode: 400, bodySnippet: nil), .plays, false, 0),
            ("damage found while paused starts nothing", damaged, .plays, true, 1),
        ]
        for row in rows {
            let toasts = ToastCenter()
            let service = await makeService(toastCenter: toasts)
            let audio = try makeTrack("fb")
            let track = Track(
                id: "fb", key: "/library/metadata/fb", title: "fb", duration: 10,
                streamKey: "/library/parts/fb/file.flac", sourceCompositeKey: Self.sourceCompositeKey
            )
            let next = try makeTrack("next")
            let forcedCalls = ForcedDecisionCount()
            let playable = URL(fileURLWithPath: try XCTUnwrap(audio.localFilePath))
            service.transportCoordinator = PlaybackTransportCoordinator(
                dependencies: .init(
                    networkState: { .online(.wifi) },
                    preparedLocalPlaybackURL: { URL(fileURLWithPath: $0) },
                    isClearlyInvalidLocalPayload: { _ in false },
                    ensureServerConnection: { _ in },
                    serverFailureMessage: { _ in nil },
                    makeStreamDecision: { track, _, _, force in
                        if force { forcedCalls.increment() }
                        return force
                            ? .progressiveTranscode(TranscodeStreamDecision(
                                path: "/music/:/transcode/universal/start.mp3", queryItems: [], ratingKey: track.id,
                                estimatedContentLength: 1_024, metadataDuration: track.duration
                            ))
                            : .directStream(partKey: "/library/parts/fb/file.flac")
                    },
                    assembleStreamResolution: { _, decision in
                        switch decision {
                        case .directStream: throw row.first
                        case .progressiveTranscode:
                            switch row.forced {
                            case .plays: return .directStream(playable)
                            case .invalid: throw ProgressiveStreamError.invalidPayload(bytesReceived: 9)
                            case .refused: throw ProgressiveStreamError.httpError(statusCode: 400, bodySnippet: nil)
                            }
                        }
                    },
                    refreshConnection: { _ in },
                    shouldRetryStreamURLRequest: { _ in false },
                    mapToPlaybackError: { .unknown($0) }
                ),
                streamingQuality: { "original" }
            )
            service.queue = [QueueItem(track: track), QueueItem(track: next)]
            service.currentQueueIndex = 0
            service.currentTrack = track

            await service.playCurrentQueueItem(shouldStartPlayback: !row.paused, caller: "test")
            for _ in 0 ..< 20 { await Task.yield() }
            await service.stallRecoveryTask?.value

            XCTAssertEqual(forcedCalls.value, row.fallbacks, "\(row.name): forced decisions")
            XCTAssertEqual(service.transportCoordinator.hasFallenBackToTranscode(trackId: track.playbackIdentity), row.fallbacks == 1, row.name)
            switch (row.forced, row.fallbacks, row.paused) {
            case (.plays, 1, false):
                await waitUntil(timeout: 3) { service.playbackState == .playing }
                XCTAssertEqual(service.currentQueueIndex, 0, "\(row.name): stays on the item")
                await waitUntil(timeout: 3) { toasts.currentToast?.title == "Playing at reduced quality" }
                XCTAssertEqual(toasts.currentToast?.title, "Playing at reduced quality", row.name)
                XCTAssertNil(toasts.currentToast?.action, "\(row.name): a notice offers no Retry")
                XCTAssertFalse(toasts.currentToast?.isPersistent ?? true, row.name)
            case (.plays, 1, true):
                XCTAssertEqual(service.currentQueueIndex, 0, row.name)
                XCTAssertNotEqual(service.playbackState, .playing, row.name)
            default:
                await waitUntil(timeout: 3) { service.currentQueueIndex == 1 }
                XCTAssertEqual(service.currentQueueIndex, 1, "\(row.name): the failed item is skipped")
                XCTAssertNotEqual(toasts.currentToast?.title, "Playing at reduced quality", row.name)
            }
            service.audioEngine?.stop()
        }
    }

    /// After it loaded, a damaged original reloads as a forced transcode, once; a network drop is not
    /// damage and keeps the recovery window; a second damage fails the item at once.
    func testDamagedOriginalAfterStartupReloadsOnceAndNetworkDropsDoNotFallBack() async throws {
        let service = await makeService()
        let tracks = try ["a", "b"].map { try makeTrack($0) }
        service.queue = tracks.map { QueueItem(track: $0) }
        service.currentQueueIndex = 0
        service.currentTrack = tracks[0]
        let id = tracks[0].playbackIdentity

        service.playbackState = .playing
        service.recoverCurrentStream(after: URLError(.networkConnectionLost))
        await service.stallRecoveryTask?.value
        XCTAssertFalse(service.transportCoordinator.hasFallenBackToTranscode(trackId: id), "a drop is not damage")

        service.playbackState = .playing
        service.recoverCurrentStream(after: ProgressiveStreamError.damagedOriginal(reason: "test"))
        XCTAssertTrue(service.transportCoordinator.hasFallenBackToTranscode(trackId: id))
        XCTAssertEqual(service.playbackState, .buffering, "the reload is the fallback, not a failure")
        XCTAssertEqual(service.currentQueueIndex, 0)
        await service.stallRecoveryTask?.value

        // A prefetch of this track took the decision first (the race): the played track reaching the
        // damage still reloads as the transcode, it is not treated as invalid audio.
        service.playbackState = .playing
        service.recoverCurrentStream(after: ProgressiveStreamError.damagedOriginal(reason: "again"))
        XCTAssertEqual(service.playbackState, .buffering)
        await service.stallRecoveryTask?.value
        XCTAssertEqual(service.currentQueueIndex, 0, "the fallback reload is not a failure")
        service.audioEngine?.stop()
    }

    /// Damage found while paused is taken before the refresh flag is set, so Play reloads the forced
    /// transcode, and nothing starts meanwhile. The notice shows once per track.
    func testDamageFoundWhilePausedMarksTheTrackAndTheNoticeShowsOnce() async throws {
        let toasts = ToastCenter()
        let service = await makeService(toastCenter: toasts)
        let track = try makeTrack("p")
        service.queue = [QueueItem(track: track)]
        service.currentQueueIndex = 0
        service.currentTrack = track
        service.playbackState = .paused

        service.handlePausedStreamFailure(ProgressiveStreamError.damagedOriginal(reason: "test"))
        XCTAssertTrue(service.pausedStreamNeedsRefresh)
        XCTAssertEqual(service.playbackState, .paused, "damage found while paused starts nothing")
        XCTAssertTrue(service.transportCoordinator.hasFallenBackToTranscode(trackId: track.playbackIdentity))

        service.noteReducedQuality(trackID: track.playbackIdentity)
        XCTAssertEqual(toasts.currentToast?.title, "Playing at reduced quality")
        XCTAssertFalse(toasts.currentToast?.message?.contains("damaged") ?? true, "the notice never says damaged")
        toasts.dismissCurrent()
        service.noteReducedQuality(trackID: track.playbackIdentity)
        XCTAssertNil(toasts.currentToast, "the notice shows once per track")
        service.audioEngine?.stop()
    }

    private final class ForcedDecisionCount: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        var value: Int { lock.lock(); defer { lock.unlock() }; return count }
        func increment() { lock.lock(); count += 1; lock.unlock() }
    }

    /// Reloads of a stream that was playing stay inside its recovery window and are paced. Each case
    /// ends with the item skipped or the next item recovering, never with a failure dropped:
    /// - a reload that fails at resolution (offline), or starts and drops again, comes back for another
    ///   try no sooner than a second apart, and none launches later than 3 s before the 30 s window
    ///   ends; only then is the item skipped. A failing reload returning by itself also proves the
    ///   playback slot is freed across the reload.
    /// - a pacing wait that overruns the window skips the item instead of launching a reload.
    /// - a replacement stream that fails during the old recovery's wait gets its own recovery.
    /// The worst case before the item fails is the last launch, at most 27 s into the window, plus
    /// one attempt: resolving the source (15 s request timeout) and the engine's 15 s startup timeout.
    func testReloadsStayInsideTheRecoveryWindowAndArePaced() async throws {
        enum Scenario { case reloadFails, reloadDrops, sleepOverruns, replacementFailsDuringSleep }
        let lastLaunch = AudioPlaybackEngine.maximumRebufferSeconds - PlaybackService.streamRecoveryMinRemaining
        for scenario in [Scenario.reloadFails, .reloadDrops, .sleepOverruns, .replacementFailsDuringSleep] {
            let name = "\(scenario)"
            let clock = recoveryClock
            clock.sleeps = []
            let start = clock.now
            let service = await makeService()
            let first = scenario == .reloadFails ? makeStreamingTrack("a") : try makeTrack("a", seconds: 200)
            let tracks = [first, try makeTrack("b", seconds: 200)]
            service.queue = tracks.map { QueueItem(track: $0) }
            service.currentQueueIndex = 0
            service.currentTrack = tracks[0]
            let failure = URLError(.networkConnectionLost)
            var replacementRecovery: (pending: Bool, bound: Bool)?
            service.streamRecoverySleep = { [unowned service] seconds in
                XCTAssertEqual(service.currentQueueIndex, 0, "\(name): not skipped inside the window")
                switch scenario {
                case .sleepOverruns:
                    clock.sleep(seconds + 40)
                case .replacementFailsDuringSleep:
                    // The queue moves on (a gapless handoff) without cancelling the sleeping recovery, and the
                    // replacement stream fails before that wait ends.
                    service.currentQueueIndex = 1
                    service.currentTrack = tracks[1]
                    service.beginSession()
                    service.recoverCurrentStream(after: failure)
                    replacementRecovery = (service.stallRecoveryTask != nil, service.stallRecoveryBinding == service.currentRetryBinding)
                    clock.sleep(seconds)
                default:
                    XCTAssertLessThanOrEqual(clock.now + seconds - start, lastLaunch + 0.001, "\(name): no reload launches in the last 3 s of the window")
                    clock.sleep(seconds)
                }
            }
            if scenario == .sleepOverruns || scenario == .replacementFailsDuringSleep {
                service.streamRecovery = .init(itemID: service.queue[0].id, startedAt: clock.now, fromTime: 0, lastReloadAt: clock.now)
            }

            var starts = 0
            let maxStarts = scenario == .reloadDrops ? 60 : 1
            while service.currentQueueIndex == 0, starts < maxStarts {
                service.playbackState = .playing
                service.recoverCurrentStream(after: failure)
                starts += 1
                while let task = service.stallRecoveryTask { await task.value }
            }

            switch scenario {
            case .reloadFails, .reloadDrops, .sleepOverruns:
                XCTAssertEqual(service.currentQueueIndex, 1, "\(name): the spent window skips the item")
                if scenario != .sleepOverruns {
                    XCTAssertGreaterThanOrEqual(clock.now - start, lastLaunch - PlaybackService.streamRecoveryMinInterval, name)
                    XCTAssertTrue(clock.sleeps.allSatisfy { $0 >= PlaybackService.streamRecoveryMinInterval - 0.001 }, "\(name): reloads are at least a second apart")
                    XCTAssertLessThanOrEqual(clock.sleeps.count + 1, 28, "\(name): about one reload a second within the window")
                }
            case .replacementFailsDuringSleep:
                XCTAssertEqual(replacementRecovery?.pending, true, "\(name): the replacement's failure is not dropped")
                XCTAssertEqual(replacementRecovery?.bound, true, name)
                XCTAssertEqual(service.currentQueueIndex, 1, name)
                XCTAssertEqual(service.audioEngine?.currentTrackId, tracks[1].playbackIdentity, "\(name): the replacement was reloaded")
            }
            service.audioEngine?.stop()
        }
    }

    /// A retry scheduled for one session and queue item is dropped once the user moves on,
    /// whether to another track or to a second copy of the same track, and it keeps the
    /// play intent: Pause during the wait stays paused, and a paused load stays paused.
    func testPendingStreamRecoveryFollowsItsSessionItemAndIntent() async throws {
        let a = try makeTrack("a", seconds: 200)
        let b = try makeTrack("b", seconds: 200)
        func failMidStream(queue: [Track], state: PlaybackState = .playing) async -> PlaybackService {
            let service = await makeService()
            service.queue = queue.map { QueueItem(track: $0) }
            service.currentQueueIndex = 0
            service.currentTrack = queue[0]
            service.playbackState = state
            service.playbackPreparationShouldStart = state != .loading
            service.updatePlaybackTimes(rawTime: 114)
            service.recoverCurrentStream(after: URLError(.networkConnectionLost))
            return service
        }

        for (name, other) in [("next", b), ("duplicate", a)] {
            let service = await failMidStream(queue: [a, other])
            // The user selects the other item before the retry runs.
            service.currentQueueIndex = 1
            service.beginSession()
            await service.stallRecoveryTask?.value
            XCTAssertNil(service.audioEngine?.currentTrackId, "\(name): the stale retry loads nothing")
            service.audioEngine?.stop()
        }

        let paused = await failMidStream(queue: [a])
        paused.pauseInternally(source: .user)
        await paused.stallRecoveryTask?.value
        XCTAssertEqual(paused.playbackState, .paused, "Pause during the wait is kept")
        XCTAssertTrue(paused.pausedStreamNeedsRefresh, "Play restarts the dead stream")
        paused.audioEngine?.stop()

        // A paused load (selecting an item while paused) fails mid-stream.
        let pausedLoad = await failMidStream(queue: [a], state: .loading)
        await pausedLoad.stallRecoveryTask?.value
        XCTAssertEqual(pausedLoad.playbackState, .paused, "a failed paused load is retried paused")
        XCTAssertEqual(pausedLoad.currentTime, 114, accuracy: 0.5, "the retry resumes from the playhead")
        pausedLoad.audioEngine?.stop()
    }

    /// The item reached by skipping a failure keeps that mark after it starts playing, so its
    /// own failure halts instead of skipping on through the queue (G11). Another item that
    /// starts clears it.
    func testItemReachedBySkipStillHaltsAfterItPlayedBriefly() async throws {
        let service = await makeService()
        let tracks = try ["a", "b", "c"].map { try makeTrack($0) }
        service.queue = tracks.map { QueueItem(track: $0) }
        service.currentQueueIndex = 0
        service.currentTrack = tracks[0]
        service.playbackState = .playing

        await service.handleItemFailure("a failed", binding: service.currentRetryBinding!, cause: nil)
        XCTAssertEqual(service.currentQueueIndex, 1)
        service.handleEngineStarted(trackID: tracks[1].playbackIdentity, session: service.activeEngineSession)
        service.playbackState = .playing
        await service.handleItemFailure("b failed", binding: service.currentRetryBinding!, cause: nil)
        XCTAssertEqual(service.currentQueueIndex, 1, "no cascade to c")
        guard case .failed = service.playbackState else {
            return XCTFail("expected halt, got \(service.playbackState)")
        }

        // A different item starting clears a leftover mark.
        service.failureSkipItemID = service.queue[1].id
        service.currentQueueIndex = 2
        service.currentTrack = tracks[2]
        service.handleEngineStarted(trackID: tracks[2].playbackIdentity, session: service.activeEngineSession)
        XCTAssertNil(service.failureSkipItemID)
        service.audioEngine?.stop()
    }

    /// The halt toast shows ahead of an unrelated persistent toast, which returns after it, and
    /// its Retry acts only on the item and session that halted.
    func testHaltToastShowsFirstAndRetriesOnlyTheHaltedItem() async throws {
        let toasts = ToastCenter()
        let service = await makeService(toastCenter: toasts)
        let tracks = try ["a", "b"].map { try makeTrack($0) }
        service.queue = tracks.map { QueueItem(track: $0) }
        service.currentQueueIndex = 0
        service.currentTrack = tracks[0]
        service.playbackState = .loading
        service.playbackPreparationShouldStart = false
        toasts.show(ToastPayload(style: .info, iconSystemName: "arrow.down", title: "Downloading", isPersistent: true))

        func halt() async throws -> ToastAction {
            await service.handleItemFailure("a failed", binding: service.currentRetryBinding!, cause: nil)
            XCTAssertEqual(toasts.currentToast?.title, "Playback stopped", "the halt is not queued behind another toast")
            return try XCTUnwrap(toasts.currentToast?.action)
        }

        // Retry after the user moved to another item does nothing.
        let staleRetry = try await halt()
        service.selectQueueItemWhilePaused(at: 1, caller: "test")
        XCTAssertEqual(toasts.currentToast?.title, "Downloading", "the displaced toast returns")
        staleRetry.handler()
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(service.currentQueueIndex, 1)
        XCTAssertEqual(service.playbackState, .paused, "the stale Retry starts nothing")

        // Retry on the halted item retries it.
        service.currentQueueIndex = 0
        service.currentTrack = tracks[0]
        service.playbackState = .playing
        let retry = try await halt()
        retry.handler()
        await waitUntil(timeout: 3) { service.playbackState == .playing }
        service.audioEngine?.stop()
    }

    /// A returning server retries only a halt that a server outage caused; a media or delivery
    /// failure waits for the user. The automatic retry is not a new listen: if it fails, the
    /// item halts again instead of skipping on through the queue (G11).
    func testHealthCheckRetriesOnlyAHaltCausedByAnUnreachableServer() async throws {
        let causes: [(String, Error, Bool)] = [
            ("delivery", ProgressiveStreamError.invalidPayload(bytesReceived: 300), false),
            ("http", ProgressiveStreamError.httpError(statusCode: 503, bodySnippet: nil), false),
            ("server", URLError(.timedOut), true),
            ("dns", URLError(.cannotFindHost), true),
        ]
        for (cause, error, retries) in causes {
            let service = await makeService()
            service.syncCoordinator.serverHealthChecker.setServerStateForTesting(
                .connected(url: "https://example.com"), accountId: "account-1", serverId: "server-1"
            )
            // c is downloaded, so the offline test device could skip on to it.
            let tracks = ["a", "b"].map(makeStreamingTrack) + [try makeTrack("c")]
            service.queue = tracks.map { QueueItem(track: $0) }
            service.currentQueueIndex = 1
            service.currentTrack = tracks[1]
            service.playbackState = .playing
            service.playbackPreparationShouldStart = true
            // b was reached by skipping a, and its retries are spent.
            service.failureSkipItemID = service.queue[1].id
            service.streamRecovery = spentRecovery(for: service.queue[1].id, service)
            service.recoverCurrentStream(after: error)
            await service.stallRecoveryTask?.value
            guard case .failed = service.playbackState else {
                XCTFail("\(cause): expected a halt, got \(service.playbackState)")
                continue
            }

            let generation = service.sessionGeneration
            await service.handleHealthCheckCompletion()
            XCTAssertEqual(service.sessionGeneration > generation, retries, "\(cause): retried on health")
            XCTAssertEqual(service.currentQueueIndex, 1, "\(cause): never skips on to c")
            guard case .failed = service.playbackState else {
                XCTFail("\(cause): expected to stay halted, got \(service.playbackState)")
                continue
            }
            service.audioEngine?.stop()
        }
    }

    /// Pause while a halted item's Retry is still waiting wins: the retry stops and nothing starts.
    func testPauseDuringAPendingHaltRetryStaysPaused() async throws {
        let service = await makeService()
        let track = makeStreamingTrack("a")
        service.queue = [QueueItem(track: track)]
        service.currentQueueIndex = 0
        service.currentTrack = track
        service.playbackState = .failed("a failed")

        let retry = Task { await service.retryHaltedItem(service.currentRetryBinding) }
        await Task.yield()
        service.pauseInternally(source: .user)
        await retry.value

        XCTAssertEqual(service.playbackState, .paused)
        XCTAssertEqual(service.playbackPreparationCount, 0, "no load is left running")
        service.audioEngine?.stop()
    }

    /// The mark on an item reached by skipping a failure lasts only while that item stays
    /// current: moving away and back, finishing it, or Stop ends it, so a later failure of the
    /// item is a new first failure and skips.
    func testFailureSkipMarkEndsWhenTheItemChangesOrFinishes() async throws {
        let routes: [(String, @MainActor (PlaybackService) -> Void)] = [
            ("away and back while paused", { service in
                service.selectQueueItemWhilePaused(at: 2, caller: "test")
                service.selectQueueItemWhilePaused(at: 1, caller: "test")
            }),
            ("Repeat One seek to end while paused", { service in
                service.repeatMode = .one
                service.finishCurrentItemWhilePaused()
            }),
            ("stop", { service in service.stop() }),
        ]
        for (route, perform) in routes {
            let service = await makeService()
            let tracks = try ["a", "b", "c"].map { try makeTrack($0) }
            service.queue = tracks.map { QueueItem(track: $0) }
            service.currentQueueIndex = 0
            service.currentTrack = tracks[0]
            service.playbackState = .playing
            service.playbackPreparationShouldStart = true
            await service.handleItemFailure("a failed", binding: service.currentRetryBinding!, cause: nil)
            XCTAssertEqual(service.failureSkipItemID, service.queue[1].id, "\(route): b is reached by a skip")
            service.pauseInternally(source: .user)

            perform(service)
            XCTAssertNil(service.failureSkipItemID, "\(route): the mark ends")

            if service.currentTrack != nil {
                service.repeatMode = .off
                service.playbackState = .playing
                service.playbackPreparationShouldStart = true
                await service.handleItemFailure("b failed", binding: service.currentRetryBinding!, cause: nil)
                XCTAssertEqual(service.currentQueueIndex, 2, "\(route): a new first failure skips")
            }
            service.audioEngine?.stop()
        }
    }

    /// A queue edit that keeps the item reached by a skip current keeps its mark, even when the
    /// edit moves that item's index: its failure still halts instead of skipping on (G11).
    func testQueueEditsKeepTheCurrentItemsFailureSkipMark() async throws {
        let edits: [(String, @MainActor (PlaybackService) -> Void)] = [
            ("remove an earlier item", { $0.removeFromQueue(at: 0) }),
            ("shuffle", { $0.toggleShuffle() }),
            ("move a later item before it", { $0.moveQueueItem(byId: $0.queue[3].id, from: 3, to: 0) }),
        ]
        for (edit, perform) in edits {
            let service = await makeService()
            let tracks = try ["a", "b", "c", "d"].map { try makeTrack($0) }
            service.queue = tracks.map { QueueItem(track: $0) }
            service.currentQueueIndex = 0
            service.currentTrack = tracks[0]
            service.isShuffleEnabled = false
            service.playbackState = .playing
            service.playbackPreparationShouldStart = true
            await service.handleItemFailure("a failed", binding: service.currentRetryBinding!, cause: nil)
            let marked = service.queue[1].id
            XCTAssertEqual(service.failureSkipItemID, marked, "\(edit): b is reached by a skip")

            perform(service)
            XCTAssertEqual(service.currentQueueItemID, marked, "\(edit): b stays current")
            XCTAssertEqual(service.failureSkipItemID, marked, "\(edit): b keeps its mark")

            service.playbackState = .playing
            service.playbackPreparationShouldStart = true
            await service.handleItemFailure("b failed", binding: service.currentRetryBinding!, cause: nil)
            if case .failed = service.playbackState {} else {
                XCTFail("\(edit): b's failure halts, got \(service.playbackState) at \(service.currentQueueIndex)")
            }
            service.audioEngine?.stop()
        }
    }

    /// A health check retries an outage halt only once the current track's server has passed it,
    /// and only once per recovery: if that retry plays and then halts again before sustained
    /// progress, later checks leave it to the user.
    func testHealthCheckRetriesAnOutageHaltOnceItsServerIsBack() async throws {
        let service = await makeService()
        // The queue item is downloaded so the offline test device can play the retry; the current
        // track reads as streaming, so the health check treats the halt as its server's.
        let downloaded = try makeTrack("a")
        service.queue = [QueueItem(track: downloaded)]
        service.currentQueueIndex = 0
        service.currentTrack = makeStreamingTrack("a")
        service.playbackState = .playing
        service.playbackPreparationShouldStart = true
        func failOnAnOutage() async {
            service.streamRecovery = spentRecovery(for: service.queue[0].id, service)
            service.recoverCurrentStream(after: URLError(.timedOut))
            await service.stallRecoveryTask?.value
        }
        await failOnAnOutage()
        guard case .failed = service.playbackState else {
            return XCTFail("expected an outage halt, got \(service.playbackState)")
        }
        func healthCheckRetries() async -> Bool {
            let generation = service.sessionGeneration
            await service.handleHealthCheckCompletion()
            return service.sessionGeneration > generation
        }

        let whileDown = await healthCheckRetries()
        XCTAssertFalse(whileDown, "a check that did not find the server retries nothing")

        service.syncCoordinator.serverHealthChecker.setServerStateForTesting(
            .connected(url: "https://example.com"), accountId: "account-1", serverId: "server-1"
        )
        let onceBack = await healthCheckRetries()
        XCTAssertTrue(onceBack, "the server is back")
        await waitUntil(timeout: 3) { service.playbackState == .playing }
        XCTAssertEqual(service.playbackState, .playing, "the retry started audio")

        await failOnAnOutage()
        guard case .failed = service.playbackState else {
            return XCTFail("expected the retry to halt, got \(service.playbackState)")
        }
        XCTAssertFalse(service.haltWaitsForServer, "one automatic retry per recovery, audio or not")
        service.audioEngine?.stop()
    }

    func testNetworkMonitoringOutlastsTheSceneWhilePlaybackNeedsIt() async {
        let service = await makeService()
        let monitor = service.networkMonitor
        let needingStates: [PlaybackState] = [.loading, .buffering, .playing, .failed("No internet connection")]
        monitor.startMonitoring()
        service.playbackState = .loading
        monitor.stopMonitoring()
        for state in needingStates {
            service.playbackState = state
            XCTAssertTrue(monitor.isMonitoringForTesting, "\(state)")
        }
        XCTAssertEqual(monitor.monitorGeneration, 1, "moving between these states never restarts the monitor")
        for state in [PlaybackState.paused, .stopped] {
            service.playbackState = .playing
            service.playbackState = state
            XCTAssertFalse(monitor.isMonitoringForTesting, "\(state)")
        }
    }

    /// A failure handled after a delay applies only to the item and session it came from: if the
    /// item changed first, it is dropped; if the user paused first, playback stays paused.
    func testDeferredItemFailureYieldsToANewerItemOrAPause() async throws {
        let triggers: [(String, (PlaybackService) -> Void)] = [
            ("engine failure", { $0.handleEngineFailure(URLError(.badServerResponse), session: $0.activeEngineSession) }),
            ("spent stream retries", { service in
                service.streamRecovery = .init(
                    itemID: service.queue[0].id,
                    startedAt: service.streamRecoveryClock() - AudioPlaybackEngine.maximumRebufferSeconds, fromTime: 0
                )
                service.recoverCurrentStream(after: URLError(.timedOut))
            }),
        ]
        let interruptions: [(String, (PlaybackService) -> Void)] = [
            ("item changed", { service in
                service.currentQueueIndex = 1
                service.currentTrack = service.queue[1].track
            }),
            ("paused", { $0.pauseInternally(source: .user) }),
        ]
        for (trigger, fail) in triggers {
            for (interruption, interrupt) in interruptions {
                let row = "\(trigger), \(interruption)"
                let service = await makeService()
                let tracks = try ["a", "b", "c"].map { try makeTrack($0) }
                service.queue = tracks.map { QueueItem(track: $0) }
                service.currentQueueIndex = 0
                service.currentTrack = tracks[0]
                service.playbackState = .playing
                service.playbackPreparationShouldStart = true
                let expectedIndex = interruption == "paused" ? 0 : 1

                fail(service)
                interrupt(service)
                await service.stallRecoveryTask?.value
                for _ in 0..<20 { await Task.yield() }

                XCTAssertEqual(service.currentQueueIndex, expectedIndex, "\(row): no skip")
                XCTAssertNil(service.failureSkipItemID, "\(row): no skip mark")
                if interruption == "paused" {
                    XCTAssertEqual(service.playbackState, .paused, "\(row): stays paused")
                } else if case .failed = service.playbackState {
                    XCTFail("\(row): the newer item must not halt on the older failure")
                }
                service.audioEngine?.stop()
            }
        }
    }

    /// The failure-skip mark ends when another item becomes current, even if that item's load is
    /// cancelled before it runs: returning to the marked item is a new listen.
    func testCancelledNavigationAwayStillEndsTheFailureSkipMark() async throws {
        let service = await makeService()
        let tracks = try ["a", "b", "c"].map { try makeTrack($0) }
        service.queue = tracks.map { QueueItem(track: $0) }
        service.currentQueueIndex = 1
        service.currentTrack = tracks[1]
        service.failureSkipItemID = service.queue[1].id
        service.playbackState = .playing
        service.playbackPreparationShouldStart = true

        service.navigateToPreviousQueueItemWhilePlaying(at: 0)
        service.pauseInternally(source: .user)
        XCTAssertNil(service.failureSkipItemID, "a became current")

        service.navigateToNextQueueItemWhilePaused()
        for _ in 0..<20 { await Task.yield() }
        XCTAssertEqual(service.currentQueueIndex, 1)
        service.playbackState = .playing
        service.playbackPreparationShouldStart = true
        await service.handleItemFailure("b failed", binding: service.currentRetryBinding!, cause: nil)
        XCTAssertEqual(service.currentQueueIndex, 2, "b's first failure in the new listen skips")
        service.audioEngine?.stop()
    }

    func testAutoplaySeedIsTheLastContinuePlayingItemEvenWhenUpNextPlays() async {
        let service = await makeService()
        let played = QueueItem(track: makeStreamingTrack("played"))
        let upNext = QueueItem(track: makeStreamingTrack("upNext"), source: .upNext)
        service.queue = [played, upNext]
        service.currentQueueIndex = 1
        XCTAssertEqual(service.autoplaySeed?.id, played.id)

        service.queue = [upNext]
        service.currentQueueIndex = 0
        XCTAssertEqual(service.autoplaySeed?.id, upNext.id)
    }

    /// A failure skip stops being pending once it has decided, so the item it skipped to can fail
    /// (and halt, being reached by a skip) while the skip still waits on autoplay work.
    func testSkippedToItemFailsWhileTheSkipStillRefreshesAutoplay() async throws {
        let service = await makeService()
        let radio = HeldRadioProvider()
        service.syncCoordinator.setSyncProvidersForTesting([radio.sourceIdentifier.compositeKey: radio])
        service.isAutoplayEnabled = true
        let tracks = try ["a", "b", "c"].map { try makeTrack($0) }
        service.queue = tracks.map { QueueItem(track: $0) }
        service.currentQueueIndex = 0
        service.currentTrack = tracks[0]
        service.playbackState = .playing
        service.playbackPreparationShouldStart = true

        service.handleEngineFailure(URLError(.badServerResponse), session: service.activeEngineSession)
        await waitUntil(timeout: 3) { radio.wasAsked }
        XCTAssertEqual(service.currentQueueIndex, 1, "the skip reached b and now waits on autoplay")

        service.handleEngineFailure(URLError(.badServerResponse), session: service.activeEngineSession)
        await waitUntil(timeout: 2) {
            if case .failed = service.playbackState { return true }
            return false
        }
        XCTAssertEqual(service.currentQueueIndex, 1, "b halts instead of skipping on")
        radio.release()
        await service.stallRecoveryTask?.value
        service.audioEngine?.stop()
    }

    /// Selecting another queue item ends the failure-skip mark even when Pause cancels that
    /// item's load during its download lookup, before its track is shown.
    func testSelectionCancelledDuringItsLookupStillEndsTheFailureSkipMark() async throws {
        let service = await makeService()
        let tracks = try ["a", "b", "c"].map { try makeTrack($0) }
        service.queue = tracks.map { QueueItem(track: $0) }
        service.currentQueueIndex = 1
        service.currentTrack = tracks[1]
        service.failureSkipItemID = service.queue[1].id
        service.playbackState = .loading
        service.playbackPreparationShouldStart = true

        let selection = Task { await service.playQueueIndex(0) }
        while service.currentQueueIndex != 0 { await Task.yield() }
        service.pauseInternally(source: .user)
        await selection.value
        XCTAssertEqual(service.currentTrack?.id, "b", "a's load was cancelled before its track showed")
        XCTAssertNil(service.failureSkipItemID, "a became current")

        service.navigateToNextQueueItemWhilePaused()
        for _ in 0..<20 { await Task.yield() }
        XCTAssertEqual(service.currentQueueIndex, 1)
        service.playbackState = .playing
        service.playbackPreparationShouldStart = true
        await service.handleItemFailure("b failed", binding: service.currentRetryBinding!, cause: nil)
        XCTAssertEqual(service.currentQueueIndex, 2, "b's first failure in the new listen skips")
        service.audioEngine?.stop()
    }

    // MARK: - Harness

    private static let sourceCompositeKey = "plex:account-1:server-1:1"

    /// A fake uptime for the recovery pacing: sleeping advances it, so nothing waits for real.
    private final class RecoveryClock {
        var now: TimeInterval = 1_000
        var sleeps: [TimeInterval] = []
        func sleep(_ seconds: TimeInterval) { sleeps.append(seconds); now += seconds }
    }
    private let recoveryClock = RecoveryClock()

    private func spentRecovery(for itemID: String, _ service: PlaybackService) -> PlaybackService.StreamRecovery {
        .init(itemID: itemID, startedAt: service.streamRecoveryClock() - AudioPlaybackEngine.maximumRebufferSeconds, fromTime: 0)
    }

    private func makeService(toastCenter: ToastCenter? = nil) async -> PlaybackService {
        let accountManager = AccountManager(keychain: TestKeychain())
        accountManager.addPlexAccount(
            PlexAccountConfig(
                id: "account-1",
                displayTitle: "tester",
                authToken: "auth",
                servers: [
                    PlexServerConfig(
                        id: "server-1",
                        name: "Server",
                        url: "https://example.com",
                        token: "token",
                        libraries: [PlexLibraryConfig(id: "library-1", key: "1", title: "Music", isEnabled: true)]
                    ),
                ]
            )
        )
        let networkMonitor = NetworkMonitor.isolated()
        networkMonitor.injectNetworkStateForTesting(.offline, debounced: false)
        let stack = CoreDataStack.inMemory()
        let syncCoordinator = SyncCoordinator(
            accountManager: accountManager,
            libraryRepository: LibraryRepository(coreDataStack: stack),
            playlistRepository: PlaylistRepository(coreDataStack: stack),
            artworkDownloadManager: EmptyArtworkDownloadManager(),
            networkMonitor: networkMonitor,
            serverHealthChecker: ServerHealthChecker(accountManager: accountManager, networkMonitor: networkMonitor)
        )
        syncCoordinator.refreshProviders()
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("playback-flow-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        temporaryURLs.append(directory)
        let queueStore = PlaybackQueueStore(
            defaults: .isolated(),
            snapshotURL: directory.appendingPathComponent("queue.json"),
            progressURL: directory.appendingPathComponent("progress.json")
        )
        let service = PlaybackService(
            syncCoordinator: syncCoordinator,
            networkMonitor: networkMonitor,
            artworkLoader: ArtworkLoader(syncCoordinator: syncCoordinator, artworkDownloadManager: EmptyArtworkDownloadManager()),
            downloadManager: DownloadManager(coreDataStack: stack),
            queueStore: queueStore,
            trackRatingLocalStore: TrackRatingLocalStore(coreDataStack: stack),
            toastCenter: toastCenter
        )
        let clock = recoveryClock
        service.streamRecoveryClock = { clock.now }
        service.streamRecoverySleep = { clock.sleep($0) }
        return service
    }

    /// A track that only streams; the test service is offline, so loading it fails.
    private func makeStreamingTrack(_ id: String) -> Track {
        Track(
            id: id, key: "/library/metadata/\(id)", title: id, duration: 200,
            streamKey: "/library/parts/\(id)/file.mp3", sourceCompositeKey: Self.sourceCompositeKey
        )
    }

    /// A downloaded track backed by a silent local WAV file.
    private func makeTrack(_ id: String, seconds: Double = 10) throws -> Track {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("playback-flow-\(id)-\(UUID().uuidString)")
            .appendingPathExtension("wav")
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 8_000, channels: 1))
        let frameCount = AVAudioFrameCount(seconds * format.sampleRate)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount))
        buffer.frameLength = frameCount
        let file = try AVAudioFile(forWriting: url, settings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: format.sampleRate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
        ])
        try file.write(from: buffer)
        temporaryURLs.append(url)
        return Track(
            id: id,
            key: "/library/metadata/\(id)",
            title: id,
            duration: seconds,
            localFilePath: url.path,
            sourceCompositeKey: Self.sourceCompositeKey
        )
    }
}

/// An autoplay source whose recommendation request waits until released.
private final class HeldRadioProvider: MusicSourceConnector, MusicSourceRadioProviding, @unchecked Sendable {
    let sourceIdentifier = MusicSourceIdentifier(type: .plex, accountId: "account-1", serverId: "server-1", libraryId: "1")
    private let lock = NSLock()
    private var asked = false
    private var isReleased = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    var wasAsked: Bool { lock.withLock { asked } }

    func getRecommendedTracks(basedOn track: Track, limit: Int) async -> [Track]? {
        await withCheckedContinuation { continuation in
            let resumeNow = lock.withLock {
                asked = true
                if !isReleased { waiting.append(continuation) }
                return isReleased
            }
            if resumeNow { continuation.resume() }
        }
        return []
    }

    func release() {
        let continuations = lock.withLock {
            isReleased = true
            defer { waiting = [] }
            return waiting
        }
        continuations.forEach { $0.resume() }
    }

    func fetchLibrary(plan: LibrarySyncPlan) async throws -> LibraryBatch { LibraryBatch(queryStartedAt: Date()) }
    func fetchPlaylistHeaders() async throws -> PlaylistHeaderList { PlaylistHeaderList(headers: [], inventory: nil, queryStartedAt: Date()) }
    func fetchPlaylistBodies(for headers: [PlaylistUpsertInput]) async throws -> [PlaylistEntry] { [] }
    func getArtworkURL(path: String?, size: Int) async throws -> URL? { nil }
}
