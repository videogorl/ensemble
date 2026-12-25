import XCTest
@testable import EnsembleCore

@MainActor
final class PlaybackLaunchCoordinatorTests: XCTestCase {

    func testCompleteLaunchLoadsTrackAtOffsetAndPrefetches() async throws {
        let track = Track(id: "1", key: "/library/metadata/1", title: "Test", duration: 200)
        let url = URL(fileURLWithPath: "/tmp/test.mp3")

        let loadedTrackID = LockedTestBox<String?>(nil)
        let loadedURL = LockedTestBox<URL?>(nil)
        let fileStartTime = LockedTestBox<TimeInterval?>(nil)
        let prefetchCount = LockedTestBox(0)
        let loadedGeneration = LockedTestBox<UInt64?>(nil)

        let coordinator = PlaybackLaunchCoordinator(
            dependencies: .init(
                loadAndPlay: { source, track, generation, _ in
                    loadedURL.set(source.source.fileURL)
                    fileStartTime.set(source.fileStartTime)
                    loadedTrackID.set(track.id)
                    loadedGeneration.set(generation)
                    return true
                },
                prefetchNext: {
                    prefetchCount.set(prefetchCount.withValue { $0 + 1 })
                }
            )
        )

        try await coordinator.completeLaunch(
            for: track,
            source: .localFile(url),
            recoverySeekTime: 42,
            generation: 7
        )
        // Prefetch runs in a detached task, so wait for the call rather than yielding once.
        await waitUntil(timeout: 5) { prefetchCount.withValue { $0 } == 1 }

        XCTAssertEqual(loadedTrackID.withValue { $0 }, "1")
        XCTAssertEqual(loadedURL.withValue { $0 }, url)
        XCTAssertEqual(loadedGeneration.withValue { $0 }, 7)
        XCTAssertEqual(fileStartTime.withValue { $0 } ?? 0, 42, accuracy: 0.001)
        XCTAssertEqual(prefetchCount.withValue { $0 }, 1)
    }

    func testCompleteLaunchDoesNotPostSeekStreamingSources() async throws {
        let track = Track(id: "1", key: "/library/metadata/1", title: "Test", duration: 200)
        let loadedTrackID = LockedTestBox<String?>(nil)
        let fileStartTime = LockedTestBox<TimeInterval?>(nil)
        let prefetchCount = LockedTestBox(0)
        let source = PlaybackSource.transcodedHTTP(
            URLRequest(url: URL(string: "https://example.test/start.mp3")!),
            metadata: PlaybackSourceMetadata(
                trackId: track.playbackIdentity,
                ratingKey: track.id,
                estimatedContentLength: nil,
                duration: track.duration,
                startTime: 42,
                isSeekable: false,
                cacheFileExtension: "mp3"
            )
        )

        let coordinator = PlaybackLaunchCoordinator(
            dependencies: .init(
                loadAndPlay: { prepared, track, _, _ in
                    fileStartTime.set(prepared.fileStartTime)
                    loadedTrackID.set(track.id)
                    return true
                },
                prefetchNext: {
                    prefetchCount.set(prefetchCount.withValue { $0 + 1 })
                }
            )
        )

        try await coordinator.completeLaunch(
            for: track,
            source: source,
            recoverySeekTime: 42,
            generation: 7
        )
        // Prefetch runs in a detached task, so wait for the call rather than yielding once.
        await waitUntil(timeout: 5) { prefetchCount.withValue { $0 } == 1 }

        XCTAssertEqual(loadedTrackID.withValue { $0 }, "1")
        XCTAssertEqual(fileStartTime.withValue { $0 }, 0)
        XCTAssertEqual(prefetchCount.withValue { $0 }, 1)
    }

    func testSupersededLaunchDoesNotPrefetch() async throws {
        let prefetchCount = LockedTestBox(0)
        let coordinator = PlaybackLaunchCoordinator(
            dependencies: .init(
                loadAndPlay: { _, _, _, _ in false },
                prefetchNext: {
                    prefetchCount.set(prefetchCount.withValue { $0 + 1 })
                }
            )
        )

        try await coordinator.completeLaunch(
            for: Track(id: "1", key: "/library/metadata/1", title: "Test", duration: 200),
            source: .localFile(URL(fileURLWithPath: "/tmp/test.mp3")),
            recoverySeekTime: 42,
            generation: 7
        )
        await Task.yield()

        XCTAssertEqual(prefetchCount.withValue { $0 }, 0)
    }

    func testSeekReloadPreservesTransportIntentForStreamingAndCachedSources() async throws {
        let track = Track(id: "seek", key: "/library/metadata/seek", title: "Seek", duration: 200)
        let streamingSource = PlaybackSource.transcodedHTTP(
            URLRequest(url: URL(string: "https://example.test/start.mp3")!),
            metadata: PlaybackSourceMetadata(
                trackId: track.playbackIdentity,
                ratingKey: track.id,
                estimatedContentLength: nil,
                duration: track.duration,
                startTime: 42,
                isSeekable: false,
                cacheFileExtension: "mp3"
            )
        )
        let cachedSource = PlaybackSource.cachedFile(
            URL(fileURLWithPath: "/tmp/seek.mp3"), origin: .streamCache
        )
        for source in [streamingSource, cachedSource] {
            for shouldStartPlayback in [false, true] {
                var loadedIntent: Bool?
                var fileStartTime: TimeInterval?
                let coordinator = PlaybackLaunchCoordinator(
                    dependencies: .init(
                        loadAndPlay: { prepared, _, _, intent in
                            fileStartTime = prepared.fileStartTime
                            loadedIntent = intent
                            return true
                        },
                        prefetchNext: {}
                    )
                )
                try await coordinator.completeLaunch(
                    for: track,
                    source: source,
                    recoverySeekTime: 42,
                    generation: 7,
                    shouldStartPlayback: shouldStartPlayback
                )
                XCTAssertEqual(loadedIntent, shouldStartPlayback)
                XCTAssertEqual(fileStartTime, source.fileURL == nil ? 0 : 42)
            }
        }
    }
}
