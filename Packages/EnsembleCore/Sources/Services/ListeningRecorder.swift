import EnsemblePersistence
import Foundation
#if canImport(UIKit)
import UIKit
#endif

/// Writes one `CDListen` row for each track the user plays, when it ends, is skipped or is
/// replaced. It sits above the engines and sees only progress ticks, so every provider shares it.
/// Not isolated; like `PlaybackReportingController`, it is driven from the playback owner.
final class ListeningRecorder {
    struct Context: Equatable {
        let kind: String
        let id: String?
    }

    struct Device {
        let name: String
        let platform: String
    }

    /// Hearing less than this is not a listen at all.
    static let minimumListenSeconds: TimeInterval = 2
    /// A position change bigger than this between ticks is a seek, not listening.
    static let maximumTickGapSeconds: TimeInterval = 5

    private struct Active {
        let track: Track
        let startedAt: Date
        let context: Context?
        var duration: TimeInterval
        var lastPosition: TimeInterval
        var furthestPosition: TimeInterval
        var secondsHeard: TimeInterval = 0
    }

    private let defaults: UserDefaults
    private let repository: ListeningHistoryRepositoryProtocol
    private let device: Device
    private let now: () -> Date
    /// Where the current queue came from; each listen takes it when it begins.
    var context: Context?
    private var active: Active?

    init(
        repository: ListeningHistoryRepositoryProtocol,
        device: Device,
        defaults: UserDefaults = .standard,
        now: @escaping () -> Date = Date.init
    ) {
        self.repository = repository
        self.device = device
        self.defaults = defaults
        self.now = now
    }

    /// A progress tick of the playing track. A different track than the last tick ends that listen.
    func observe(track: Track, time: TimeInterval, duration: TimeInterval) {
        let duration = duration > 0 ? duration : track.duration
        if let current = active, current.track.playbackIdentity != track.playbackIdentity
            || Self.isRestart(of: current, at: time) {
            finish()
        }
        guard var listen = active ?? begin(track, time: time, duration: duration) else { return }

        let step = time - listen.lastPosition
        if step > 0, step <= Self.maximumTickGapSeconds { listen.secondsHeard += step }
        listen.lastPosition = time
        listen.furthestPosition = max(listen.furthestPosition, time)
        listen.duration = duration
        active = listen
    }

    /// The listen ended: the track stopped, finished, or was replaced.
    func finish() {
        guard let listen = active else { return }
        active = nil
        guard SettingsManager.isListeningHistoryEnabled(in: defaults),
              listen.secondsHeard >= Self.minimumListenSeconds else { return }

        let completed = listen.duration > 0
            && listen.furthestPosition / listen.duration >= PlaybackReportingController.scrobbleCompletionThreshold
        let track = listen.track
        let record = ListenRecord(
            id: UUID().uuidString,
            sourceCompositeKey: track.sourceCompositeKey ?? "",
            trackKey: track.id,
            title: track.title,
            artistName: track.artistName ?? track.albumArtistName,
            albumName: track.albumName,
            genreNames: track.genres,
            duration: listen.duration,
            startedAt: listen.startedAt,
            secondsListened: listen.secondsHeard,
            completed: completed,
            skipped: !completed,
            contextKind: listen.context?.kind,
            contextID: listen.context?.id,
            deviceName: device.name,
            devicePlatform: device.platform,
            origin: .ensemble
        )
        let repository = self.repository
        Task.detached(priority: .utility) {
            do {
                try await repository.record(record)
            } catch {
                EnsembleLogger.error("Listening history write failed: \(error.localizedDescription)")
            }
        }
    }

    private func begin(_ track: Track, time: TimeInterval, duration: TimeInterval) -> Active? {
        guard SettingsManager.isListeningHistoryEnabled(in: defaults) else { return nil }
        return Active(
            track: track,
            startedAt: now(),
            context: context,
            duration: duration,
            lastPosition: time,
            furthestPosition: time
        )
    }

    /// A finished track whose position falls back to the start played again (repeat one).
    private static func isRestart(of listen: Active, at time: TimeInterval) -> Bool {
        listen.duration > 0
            && listen.furthestPosition / listen.duration >= PlaybackReportingController.scrobbleCompletionThreshold
            && time < listen.lastPosition - maximumTickGapSeconds
    }
}

extension ListeningRecorder.Context {
    /// The collection a playback start came from, when the app knows it.
    init?(_ start: PlaybackStartContext) {
        switch start.source {
        case .playlist: self.init(kind: "playlist", id: start.reference?.id)
        case .album: self.init(kind: "album", id: start.reference?.id)
        case .artist: self.init(kind: "artist", id: start.reference?.id)
        case .radio: self.init(kind: "station", id: start.reference?.id)
        case .track, .downloads, .unknown: return nil
        }
    }
}

extension ListeningRecorder.Device {
    @MainActor
    static func current() -> Self {
        #if os(iOS)
        let platform = UIDevice.current.userInterfaceIdiom == .pad ? "iPadOS" : "iOS"
        return Self(name: UIDevice.current.name, platform: platform)
        #elseif os(macOS)
        return Self(name: Host.current().localizedName ?? "Mac", platform: "macOS")
        #elseif os(watchOS)
        return Self(name: "Apple Watch", platform: "watchOS")
        #elseif os(tvOS)
        return Self(name: UIDevice.current.name, platform: "tvOS")
        #else
        return Self(name: "Unknown Device", platform: "Unknown")
        #endif
    }
}
