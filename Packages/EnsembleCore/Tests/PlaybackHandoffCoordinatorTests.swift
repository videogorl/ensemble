import Foundation
import XCTest
@testable import EnsembleCore

final class PlaybackHandoffCoordinatorTests: XCTestCase {
    func testSystemPauseKeepsPlaybackSuppressedUntilExplicitResume() {
        let now = Date()
        let sequences: [[PlaybackHandoffCoordinator.Signal]] = [
            [.interruptionBegan(now: now), .interruptionEnded(shouldResume: false)],
            [.routeChanged(reason: .oldDeviceUnavailable, now: now, settleUntil: nil)]
        ]
        for signals in sequences {
            var coordinator = PlaybackHandoffCoordinator()
            for (index, signal) in signals.enumerated() {
                _ = coordinator.handle(signal, playbackState: index == 0 ? .playing : .paused)
            }
            XCTAssertTrue(coordinator.shouldSuppressAutomaticAdvance)
            XCTAssertFalse(coordinator.remoteSkipCommandsEnabled(playbackState: .paused))

            _ = coordinator.handle(.resumeRequested(.user), playbackState: .paused)

            XCTAssertFalse(coordinator.shouldSuppressAutomaticAdvance)
            XCTAssertTrue(coordinator.remoteSkipCommandsEnabled(playbackState: .playing))
        }
    }

    func testPauseCancelsLoadingAndBufferingLikePlaying() {
        for playbackState: PlaybackState in [.loading, .buffering, .playing] {
            var coordinator = PlaybackHandoffCoordinator()
            let outcome = coordinator.handle(.pauseRequested(.system), playbackState: playbackState)
            XCTAssertEqual(outcome.actions, [.pausePlayback(.system)])
        }
    }

    func testDisconnectRouteChangePausesAndMarksDisconnectPauseReason() {
        var coordinator = PlaybackHandoffCoordinator()
        let now = Date()

        let outcome = coordinator.handle(
            .routeChanged(reason: .oldDeviceUnavailable, now: now, settleUntil: nil),
            playbackState: .playing
        )

        XCTAssertEqual(outcome.category, .audioSessionRouteChange)
        XCTAssertEqual(coordinator.state.pauseReason, .disconnect)
        XCTAssertEqual(coordinator.state.interruption, .none)
        XCTAssertEqual(outcome.actions, [
            .refreshPresentationLatency,
            .pausePlayback(.disconnect)
        ])
        XCTAssertEqual(outcome.summary, "disconnect route change")

        guard case .disconnecting(let startedAt) = coordinator.state.routeTransition else {
            return XCTFail("Expected disconnecting route transition")
        }
        XCTAssertEqual(startedAt, now)
    }

    func testDisconnectWhileUserPausedKeepsUserPauseReason() {
        var coordinator = PlaybackHandoffCoordinator()
        _ = coordinator.handle(.pauseRequested(.user), playbackState: .playing)

        let outcome = coordinator.handle(
            .routeChanged(reason: .oldDeviceUnavailable, now: Date(), settleUntil: nil),
            playbackState: .paused
        )

        XCTAssertEqual(coordinator.state.pauseReason, .user)
        XCTAssertEqual(outcome.actions, [
            .refreshPresentationLatency,
        ])
        XCTAssertEqual(outcome.summary, "disconnect route change while already paused")
    }

    func testInterruptionBeganImmediatelyAfterDisconnectIsSuppressed() {
        var coordinator = PlaybackHandoffCoordinator()
        let disconnectAt = Date()

        _ = coordinator.handle(
            .routeChanged(reason: .oldDeviceUnavailable, now: disconnectAt, settleUntil: nil),
            playbackState: .playing
        )

        let outcome = coordinator.handle(
            .interruptionBegan(now: disconnectAt.addingTimeInterval(0.5)),
            playbackState: .paused
        )

        XCTAssertEqual(outcome.actions, [])
        XCTAssertEqual(outcome.summary, "interruption suppressed as disconnect duplicate")
        XCTAssertEqual(coordinator.state.pauseReason, .disconnect)
    }

    func testInterruptionBeganPausesPlaybackInsteadOfLeavingBuffering() {
        var coordinator = PlaybackHandoffCoordinator()

        let outcome = coordinator.handle(
            .interruptionBegan(now: Date()),
            playbackState: .playing
        )

        XCTAssertEqual(outcome.category, .audioSessionInterruption)
        XCTAssertEqual(outcome.actions, [
            .pausePlayback(.interruption)
        ])
        XCTAssertEqual(coordinator.state.pauseReason, .interruption)
        XCTAssertEqual(coordinator.state.interruption, .began)
    }

    func testNewDeviceAvailableStartsSettleWindowWithoutAutoResume() {
        var coordinator = PlaybackHandoffCoordinator()
        let now = Date()
        let settleUntil = now.addingTimeInterval(2)

        let outcome = coordinator.handle(
            .routeChanged(reason: .newDeviceAvailable, now: now, settleUntil: settleUntil),
            playbackState: .paused
        )

        XCTAssertEqual(outcome.actions.count, 2)
        XCTAssertEqual(outcome.actions[0], .refreshPresentationLatency)

        guard case .scheduleSettleWindow(let actualUntil) = outcome.actions[1] else {
            return XCTFail("Expected settle window scheduling action")
        }
        XCTAssertEqual(actualUntil, settleUntil)
        XCTAssertFalse(outcome.actions.contains { action in
            if case .resumePlayback = action {
                return true
            }
            return false
        })

        guard case .settlingNewDevice(let actualUntil) = coordinator.state.routeTransition else {
            return XCTFail("Expected settle-window route transition")
        }
        XCTAssertEqual(actualUntil, settleUntil)
    }

    func testSettleWindowFinishesWithoutResumeWhenPaused() {
        var coordinator = PlaybackHandoffCoordinator()
        let now = Date()
        let settleUntil = now.addingTimeInterval(2)

        _ = coordinator.handle(
            .routeChanged(reason: .newDeviceAvailable, now: now, settleUntil: settleUntil),
            playbackState: .paused
        )

        let outcome = coordinator.handle(
            .settleWindowFinished(now: settleUntil),
            playbackState: .paused
        )

        XCTAssertEqual(outcome.actions, [
            .refreshPresentationLatency,
        ])
        XCTAssertEqual(coordinator.state.routeTransition, .idle)
    }

    func testSettleWindowFinishesWithResumeWhenBufferingAfterHandoff() {
        var coordinator = PlaybackHandoffCoordinator()
        let now = Date()
        let settleUntil = now.addingTimeInterval(2)

        _ = coordinator.handle(
            .routeChanged(reason: .newDeviceAvailable, now: now, settleUntil: settleUntil),
            playbackState: .playing
        )

        let outcome = coordinator.handle(
            .settleWindowFinished(now: settleUntil),
            playbackState: .buffering
        )

        XCTAssertEqual(outcome.actions, [
            .refreshPresentationLatency,
            .resumePlayback(.system)
        ])
        XCTAssertEqual(coordinator.state.routeTransition, .idle)
    }

    func testResumeRequestWhileDisconnectPausedClearsHandoffState() {
        var coordinator = PlaybackHandoffCoordinator()

        _ = coordinator.handle(
            .routeChanged(reason: .oldDeviceUnavailable, now: Date(), settleUntil: nil),
            playbackState: .playing
        )

        let outcome = coordinator.handle(
            .resumeRequested(.system),
            playbackState: .paused
        )

        XCTAssertEqual(outcome.actions, [
            .resumePlayback(.system)
        ])
        XCTAssertNil(coordinator.state.pauseReason)
        XCTAssertEqual(coordinator.state.routeTransition, .idle)
        XCTAssertEqual(coordinator.state.interruption, .none)
    }

    func testSystemResumeRequestClearsStaleInterruptionState() {
        var coordinator = PlaybackHandoffCoordinator()

        _ = coordinator.handle(
            .interruptionBegan(now: Date()),
            playbackState: .playing
        )

        let outcome = coordinator.handle(
            .resumeRequested(.system),
            playbackState: .paused
        )

        XCTAssertEqual(outcome.actions, [
            .resumePlayback(.system)
        ])
        XCTAssertNil(coordinator.state.pauseReason)
        XCTAssertEqual(coordinator.state.routeTransition, .idle)
        XCTAssertEqual(coordinator.state.interruption, .none)
    }

    func testExplicitPlaybackStartClearsStaleInterruptionState() {
        var coordinator = PlaybackHandoffCoordinator()

        _ = coordinator.handle(
            .interruptionBegan(now: Date()),
            playbackState: .playing
        )

        let outcome = coordinator.handle(
            .explicitPlaybackStart,
            playbackState: .paused
        )

        XCTAssertEqual(outcome.actions, [])
        XCTAssertNil(coordinator.state.pauseReason)
        XCTAssertEqual(coordinator.state.routeTransition, .idle)
        XCTAssertEqual(coordinator.state.interruption, .none)
    }

    func testInterruptionEndWithShouldResumeOnlyResumesTrueInterruptionPause() {
        var coordinator = PlaybackHandoffCoordinator()

        _ = coordinator.handle(
            .interruptionBegan(now: Date()),
            playbackState: .playing
        )

        let outcome = coordinator.handle(
            .interruptionEnded(shouldResume: true),
            playbackState: .buffering
        )

        XCTAssertEqual(outcome.actions, [
            .resumePlayback(.system)
        ])
        XCTAssertNil(coordinator.state.pauseReason)
        XCTAssertEqual(coordinator.state.interruption, .none)
    }

    func testInterruptionDoesNotResumeAUserPausedTrack() {
        var coordinator = PlaybackHandoffCoordinator()
        _ = coordinator.handle(.pauseRequested(.user), playbackState: .playing)
        let began = coordinator.handle(.interruptionBegan(now: Date()), playbackState: .paused)
        let ended = coordinator.handle(.interruptionEnded(shouldResume: true), playbackState: .paused)

        XCTAssertEqual(began.actions, [])
        XCTAssertEqual(ended.actions, [])
        XCTAssertEqual(coordinator.state.pauseReason, .user)
        XCTAssertTrue(coordinator.remoteSkipCommandsEnabled(playbackState: .paused))
    }

    func testInterruptionEndWithoutResumeMovesBufferingToPausedState() {
        var coordinator = PlaybackHandoffCoordinator()

        _ = coordinator.handle(
            .interruptionBegan(now: Date()),
            playbackState: .playing
        )

        let outcome = coordinator.handle(
            .interruptionEnded(shouldResume: false),
            playbackState: .buffering
        )

        XCTAssertEqual(outcome.actions, [
            .pausePlayback(.interruption)
        ])
        XCTAssertEqual(coordinator.state.pauseReason, .interruption)
        XCTAssertEqual(coordinator.state.interruption, .none)
    }

    func testInterruptionEndDoesNotResumeDisconnectPause() {
        var coordinator = PlaybackHandoffCoordinator()

        _ = coordinator.handle(
            .routeChanged(reason: .oldDeviceUnavailable, now: Date(), settleUntil: nil),
            playbackState: .playing
        )

        let outcome = coordinator.handle(
            .interruptionEnded(shouldResume: true),
            playbackState: .paused
        )

        XCTAssertEqual(outcome.actions, [])
        XCTAssertEqual(coordinator.state.pauseReason, .disconnect)
        XCTAssertEqual(
            coordinator.state.interruption,
            .ended(shouldResume: true)
        )
    }

    func testSystemManagedPauseSuppressesAutomaticAdvance() {
        var coordinator = PlaybackHandoffCoordinator()

        _ = coordinator.handle(
            .routeChanged(reason: .oldDeviceUnavailable, now: Date(), settleUntil: nil),
            playbackState: .playing
        )

        XCTAssertTrue(
            coordinator.shouldSuppressAutomaticAdvance
        )
    }

    func testRemoteSkipCommandsDisabledDuringInterruptionSignal() {
        var coordinator = PlaybackHandoffCoordinator()

        _ = coordinator.handle(
            .interruptionBegan(now: Date()),
            playbackState: .playing
        )

        XCTAssertFalse(
            coordinator.remoteSkipCommandsEnabled(playbackState: .paused)
        )
    }
}
