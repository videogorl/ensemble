import XCTest
@testable import EnsembleCore

final class PlaybackStartupCoordinatorTests: XCTestCase {
    func testRestorationOwnershipProtectsPendingAndFailedStateAndHonorsNewMutations() {
        for succeeds in [true, false] {
            let coordinator = PlaybackStartupCoordinator()
            XCTAssertFalse(coordinator.canPersist)
            XCTAssertTrue(coordinator.beginRestoration())
            XCTAssertFalse(coordinator.beginRestoration())
            XCTAssertFalse(coordinator.canPersist)
            coordinator.finishRestoration(succeeded: succeeds)
            XCTAssertEqual(coordinator.canPersist, succeeds)
            coordinator.recordMutation() // Includes an intentional empty queue.
            XCTAssertTrue(coordinator.canPersist)
            XCTAssertFalse(coordinator.beginRestoration())
        }
        let coordinator = PlaybackStartupCoordinator()
        XCTAssertTrue(coordinator.beginRestoration())
        coordinator.recordMutation()
        XCTAssertNotEqual(coordinator.restorationState, .restoring)
        coordinator.finishRestoration(succeeded: false) // Stale read completion.
        XCTAssertTrue(coordinator.canPersist)
    }

    func testRestoreDecisionSkipsWhenPlaybackAlreadyActive() {
        let coordinator = PlaybackStartupCoordinator()
        let snapshot = PlaybackQueueSnapshot(
            queue: [QueueItem(track: makeTrack(id: "track-1"))],
            history: [],
            currentIndex: 0,
            currentTime: 42
        )

        let decision = coordinator.makeRestoreDecision(
            snapshot: snapshot,
            resolvedTrack: makeTrack(id: "track-1"),
            playbackState: .playing,
            existingQueueCount: 1,
            isShuffleEnabled: false
        )

        XCTAssertNil(decision)
    }

    func testRestoreDecisionPreservesLocalPlayheadAndShuffle() {
        let coordinator = PlaybackStartupCoordinator()
        let localTrack = makeTrack(id: "track-1", localFilePath: "/tmp/local.mp3")
        let snapshot = PlaybackQueueSnapshot(
            queue: [QueueItem(track: localTrack)],
            history: [],
            currentIndex: 0,
            currentTime: 88
        )

        let decision = coordinator.makeRestoreDecision(
            snapshot: snapshot,
            resolvedTrack: localTrack,
            playbackState: .stopped,
            existingQueueCount: 0,
            isShuffleEnabled: true
        )

        XCTAssertEqual(decision?.restoredTime, 88)
        XCTAssertEqual(decision?.shuffleEnabled, true)
    }

    func testRestoreDecisionPreservesAppleMusicTrack() {
        let coordinator = PlaybackStartupCoordinator()
        let track = makeTrack(
            id: "apple-track",
            sourceCompositeKey: MusicSourceIdentifier.appleMusic.compositeKey
        )
        let snapshot = PlaybackQueueSnapshot(
            queue: [QueueItem(track: track)],
            history: [],
            currentIndex: 0,
            currentTime: 12
        )

        let decision = coordinator.makeRestoreDecision(
            snapshot: snapshot,
            resolvedTrack: track,
            playbackState: .stopped,
            existingQueueCount: 0,
            isShuffleEnabled: false
        )

        XCTAssertEqual(decision?.track, track)
        XCTAssertEqual(decision?.restoredTime, 12)
    }

    private func makeTrack(
        id: String,
        localFilePath: String? = nil,
        sourceCompositeKey: String? = nil
    ) -> Track {
        Track(
            id: id,
            key: "/library/metadata/\(id)",
            title: "Track \(id)",
            duration: 180,
            localFilePath: localFilePath,
            sourceCompositeKey: sourceCompositeKey
        )
    }
}
