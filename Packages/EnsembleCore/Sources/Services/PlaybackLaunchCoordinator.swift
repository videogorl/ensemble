import AVFoundation
import EnsembleSupport
import Foundation

/// Owns the success path after a playable source has been resolved.
final class PlaybackLaunchCoordinator {
    struct PreparedSource {
        let source: PlaybackSource
        let file: AVAudioFile?
        let fileStartTime: TimeInterval
    }

    struct Dependencies {
        let loadAndPlay: @MainActor (PreparedSource, Track, UInt64, Bool) async throws -> Bool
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
        let prepared = PreparedSource(
            source: source, file: file, fileStartTime: source.fileURL == nil ? 0 : recoverySeekTime ?? 0
        )
        guard try await dependencies.loadAndPlay(prepared, track, generation, shouldStartPlayback) else { return }

        // Prefetch does not need the main actor; keep it off main as before.
        let prefetchNext = dependencies.prefetchNext
        Task.detached { await prefetchNext() }
    }
}
