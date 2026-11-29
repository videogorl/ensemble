import Foundation

/// Owns the success path after a playable source has been resolved.
/// Keeps engine load, recovery seek, and gapless prefetch
/// out of PlaybackService's request/retry loop.
final class PlaybackLaunchCoordinator {
    struct Dependencies {
        let loadAndPlay: @MainActor (PlaybackSource, Track, UInt64, Bool) async throws -> Bool
        let seek: @MainActor (TimeInterval, UInt64) -> Bool
        let prefetchNext: @Sendable () async -> Void
    }

    private let dependencies: Dependencies

    init(dependencies: Dependencies) {
        self.dependencies = dependencies
    }

    @MainActor
    func completeLaunch(
        for track: Track,
        source: PlaybackSource,
        recoverySeekTime: TimeInterval?,
        generation: UInt64,
        shouldStartPlayback: Bool = true
    ) async throws {
        guard try await dependencies.loadAndPlay(source, track, generation, shouldStartPlayback) else { return }

        if source.fileURL != nil, let recoverySeekTime, recoverySeekTime > 0 {
            guard await dependencies.seek(recoverySeekTime, generation) else { return }
            EnsembleLogger.debug("[playCurrentQueueItem] Recovered position at \(recoverySeekTime)s")
        }

        // Prefetch does not need the main actor; keep it off main as before.
        let prefetchNext = dependencies.prefetchNext
        Task.detached { await prefetchNext() }
    }
}
