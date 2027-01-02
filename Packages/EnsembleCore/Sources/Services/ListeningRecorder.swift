import Combine
import EnsemblePersistence
import Foundation
#if os(macOS)
import AppKit
#elseif os(watchOS)
import WatchKit
#elseif canImport(UIKit)
import UIKit
#endif

/// Writes one `CDListen` row for each track the user plays, when it ends, is skipped or is
/// replaced. It sits above the engines and sees only progress ticks, so every provider shares it.
/// Not isolated as a type, because its tests drive it from anywhere; in the app every call comes from the
/// main-actor playback owner, and `clearHistory` is main-actor isolated so it touches `active` there too.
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
    private static let quitWriteTimeout: DispatchTimeInterval = .seconds(1)

    static var backgroundNotification: Notification.Name? {
        #if os(macOS)
        nil
        #elseif os(watchOS)
        WKApplication.didEnterBackgroundNotification
        #else
        UIApplication.didEnterBackgroundNotification
        #endif
    }

    static var quitNotification: Notification.Name? {
        #if os(macOS)
        NSApplication.willTerminateNotification
        #elseif os(watchOS)
        nil
        #else
        UIApplication.willTerminateNotification
        #endif
    }

    private struct Active {
        let id: String
        let track: Track
        let startedAt: Date
        let context: Context?
        var duration: TimeInterval
        var lastPosition: TimeInterval
        var lastTickAt: Date
        var furthestPosition: TimeInterval
        var secondsHeard: TimeInterval = 0
        /// Whether the row was already written at ninety percent, so a quit cannot lose it.
        var savedAsCompleted = false
        var savedSeconds: TimeInterval = 0

        var isCompleted: Bool {
            duration > 0 && furthestPosition / duration >= PlaybackReportingController.scrobbleCompletionThreshold
        }
    }

    private let defaults: UserDefaults
    private let repository: ListeningHistoryRepositoryProtocol
    private let device: Device
    private let sync: ListeningSyncService?
    private let now: () -> Date
    /// Where the current queue came from; each listen takes it when it begins.
    var context: Context?
    private var active: Active?
    /// Writes run one after another so a later update of a row never lands before its first save.
    private var lastWrite: Task<Void, Never>?
    private var lifecycleObservers: Set<AnyCancellable> = []

    init(
        repository: ListeningHistoryRepositoryProtocol,
        device: Device,
        sync: ListeningSyncService? = nil,
        defaults: UserDefaults = .standard,
        now: @escaping () -> Date = Date.init
    ) {
        self.repository = repository
        self.device = device
        self.sync = sync
        self.defaults = defaults
        self.now = now
        if let name = Self.backgroundNotification {
            NotificationCenter.default.publisher(for: name)
                .sink { [weak self] _ in self?.saveProgress() }
                .store(in: &lifecycleObservers)
        }
        if let name = Self.quitNotification {
            NotificationCenter.default.publisher(for: name)
                .sink { [weak self] _ in self?.saveBeforeQuitting() }
                .store(in: &lifecycleObservers)
        }
    }

    private var isEnabled: Bool { SettingsManager.isListeningHistoryEnabled(in: defaults) }

    /// A progress tick of the playing track. A different track than the last tick ends that listen.
    func observe(track: Track, time: TimeInterval, duration: TimeInterval) {
        // Turned off: drop the listen in progress, so time heard now is never saved later.
        guard isEnabled else {
            active = nil
            return
        }
        let duration = duration > 0 ? duration : track.duration
        if let current = active,
           current.track.playbackIdentity != track.playbackIdentity || Self.isRestart(of: current, at: time) {
            finish()
        }
        let tickAt = now()
        var listen = active ?? Active(
            id: ListenRecord.makeID(deviceID: sync?.deviceID),
            track: track, startedAt: tickAt, context: context, duration: duration,
            lastPosition: time, lastTickAt: tickAt, furthestPosition: time
        )

        // Heard time is the position moved, but never more than the clock allows: a short
        // forward seek moves the position without time passing.
        let moved = time - listen.lastPosition
        if moved > 0, moved <= Self.maximumTickGapSeconds {
            listen.secondsHeard += min(moved, tickAt.timeIntervalSince(listen.lastTickAt))
        }
        listen.lastPosition = time
        listen.lastTickAt = tickAt
        listen.furthestPosition = max(listen.furthestPosition, time)
        listen.duration = duration
        if !listen.savedAsCompleted, listen.isCompleted, listen.secondsHeard >= Self.minimumListenSeconds {
            listen.savedAsCompleted = true
            save(listen)
        }
        active = listen
    }

    /// Starts the log over from now: the listen in progress is dropped (the next tick begins a new
    /// one), writes already queued land first, then every row goes. Plays at or before this moment
    /// are never imported again.
    @MainActor
    func clearHistory() async throws {
        // The cutoff and the dropped listen change together, before the first suspension, so no play
        // that began before the cutoff can be recorded after it: the writer refuses those too.
        let cutoff = SettingsManager.setListeningHistoryClearedAt(now(), in: defaults)
        active = nil
        await lastWrite?.value
        // Published before the rows go, so a quit in between still tells the other devices.
        await sync?.cleared(at: cutoff)
        try await repository.deleteListens(startedThrough: cutoff)
    }

    func saveProgress() {
        guard isEnabled, let listen = active, listen.secondsHeard >= Self.minimumListenSeconds,
            listen.secondsHeard != listen.savedSeconds
        else { return }
        active?.savedSeconds = listen.secondsHeard
        save(listen)
    }

    private func saveBeforeQuitting() {
        saveProgress()
        guard let lastWrite else { return }
        let written = DispatchSemaphore(value: 0)
        Task.detached {
            await lastWrite.value
            written.signal()
        }
        _ = written.wait(timeout: .now() + Self.quitWriteTimeout)
    }

    /// The listen ended: the track stopped, finished, or was replaced.
    func finish() {
        guard let listen = active else { return }
        active = nil
        guard isEnabled, listen.secondsHeard >= Self.minimumListenSeconds else { return }
        save(listen)
    }

    private func save(_ listen: Active) {
        let track = listen.track
        let record = ListenRecord(
            id: listen.id,
            sourceCompositeKey: track.sourceCompositeKey ?? "",
            trackKey: track.id,
            title: track.title,
            // Every play is credited to the album artist; a compilation counts under its own name.
            artistName: track.albumArtistName ?? track.artistName,
            albumName: track.albumName,
            genreNames: track.genres,
            duration: listen.duration,
            startedAt: listen.startedAt,
            secondsListened: listen.secondsHeard,
            completed: listen.isCompleted,
            skipped: !listen.isCompleted,
            contextKind: listen.context?.kind,
            contextID: listen.context?.id,
            deviceName: device.name,
            devicePlatform: device.platform,
            origin: .ensemble
        )
        let repository = self.repository
        let sync = self.sync
        let defaults = self.defaults
        let previous = lastWrite
        lastWrite = Task {
            await previous?.value
            do {
                try await repository.record(record, clearedAt: { SettingsManager.listeningHistoryClearedAt(in: defaults) })
                await sync?.recorded(record)
            } catch {
                EnsembleLogger.error("Listening history write failed: \(error.localizedDescription)")
            }
        }
    }

    /// A finished track played again from its start (repeat one). Rewinding after ninety
    /// percent to somewhere in the track is the same listen.
    private static func isRestart(of listen: Active, at time: TimeInterval) -> Bool {
        listen.isCompleted && time < listen.lastPosition && time < min(5, listen.duration / 4)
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
