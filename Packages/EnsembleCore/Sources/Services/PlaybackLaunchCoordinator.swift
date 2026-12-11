import AVFoundation
import EnsembleSupport
import Foundation

/// Owns the success path after a playable source has been resolved.
/// Keeps engine load, recovery seek, and gapless prefetch
/// out of PlaybackService's request/retry loop.
final class PlaybackLaunchCoordinator {
    struct PreparedSource {
        let source: PlaybackSource
        let file: AVAudioFile?
    }

    struct Dependencies {
        let loadAndPlay: @MainActor (PreparedSource, Track, UInt64, Bool) async throws -> Bool
        let seek: @MainActor (TimeInterval, UInt64) -> Bool
        let prefetchNext: @Sendable () async -> Void
    }

    private let dependencies: Dependencies
    @MainActor private var pressureRelieved: Broadcast<Void>?

    @MainActor
    func waitForNetworkCapacity(in service: PlaybackService) async {
        guard service.networkWorkDeferred else { return }
        if pressureRelieved == nil {
            let signal = Broadcast<Void>()
            pressureRelieved = signal
            let notify = service.onNetworkWorkPressureChanged
            service.onNetworkWorkPressureChanged = { deferred in
                notify?(deferred)
                if !deferred { signal.send(()) }
            }
        }
        guard let pressureRelieved else { return }
        for await _ in pressureRelieved.stream() {
            if !service.networkWorkDeferred { return }
        }
    }

    init(dependencies: Dependencies) {
        self.dependencies = dependencies
    }

    @MainActor
    func completeLaunch(
        for track: Track,
        source: PlaybackSource,
        file: AVAudioFile? = nil,
        recoverySeekTime: TimeInterval?,
        generation: UInt64,
        shouldStartPlayback: Bool = true
    ) async throws {
        let prepared = PreparedSource(source: source, file: file)
        guard try await dependencies.loadAndPlay(prepared, track, generation, shouldStartPlayback) else { return }

        if source.fileURL != nil, let recoverySeekTime, recoverySeekTime > 0 {
            guard dependencies.seek(recoverySeekTime, generation) else { return }
            EnsembleLogger.debug("[playCurrentQueueItem] Recovered position at \(recoverySeekTime)s")
        }

        // Prefetch does not need the main actor; keep it off main as before.
        let prefetchNext = dependencies.prefetchNext
        Task.detached { await prefetchNext() }
    }
}
