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
    struct Context: Codable, Equatable {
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
        var movedFrom: Date?
        var wasCompletedBeforeRelaunch = false

        var unfinished: UnfinishedListen {
            UnfinishedListen(
                id: id, trackIdentity: track.playbackIdentity, startedAt: startedAt, context: context,
                position: lastPosition, furthestPosition: furthestPosition, secondsHeard: secondsHeard,
                savedAsCompleted: savedAsCompleted
            )
        }

        var isCompleted: Bool {
            duration > 0 && furthestPosition / duration >= PlaybackReportingController.scrobbleCompletionThreshold
        }
    }

    private struct UnfinishedListen: Codable {
        let id: String
        let trackIdentity: String
        let startedAt: Date
        let context: Context?
        let position: TimeInterval
        let furthestPosition: TimeInterval
        let secondsHeard: TimeInterval
        let savedAsCompleted: Bool

        func wasWritten(by deviceID: String?) -> Bool {
            guard let deviceID, id.contains(ListenRecord.authorSeparator) else { return true }
            return id.hasPrefix(deviceID + ListenRecord.authorSeparator)
        }

        func startAfterResuming(at date: Date) -> Date {
            savedAsCompleted ? startedAt : max(startedAt, date.addingTimeInterval(-secondsHeard))
        }

        func resumes(_ track: Track, at time: TimeInterval, duration: TimeInterval, clearedAt: Date?) -> Bool {
            trackIdentity == track.playbackIdentity
                && startedAt > clearedAt ?? .distantPast
                && time >= min(position - 1, ListeningRecorder.startOverWindow(duration: duration))
        }
    }

    private static let unfinishedListenKey = "listeningRecorderUnfinishedListen"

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

    private var unfinished: UnfinishedListen? {
        get {
            defaults.data(forKey: Self.unfinishedListenKey)
                .flatMap { try? JSONDecoder().decode(UnfinishedListen.self, from: $0) }
        }
        set {
            guard newValue != nil || defaults.object(forKey: Self.unfinishedListenKey) != nil else { return }
            defaults.set(newValue.flatMap { try? JSONEncoder().encode($0) }, forKey: Self.unfinishedListenKey)
        }
    }

    private func begin(_ track: Track, at time: TimeInterval, duration: TimeInterval) -> Active {
        let tickAt = now()
        let clearedAt = SettingsManager.listeningHistoryClearedAt(in: defaults)
        guard let unfinished, unfinished.wasWritten(by: sync?.deviceID),
            unfinished.resumes(track, at: time, duration: duration, clearedAt: clearedAt)
        else {
            unfinished = nil
            return Active(
                id: ListenRecord.makeID(deviceID: sync?.deviceID),
                track: track, startedAt: tickAt, context: context, duration: duration,
                lastPosition: time, lastTickAt: tickAt, furthestPosition: time
            )
        }
        let startedAt = unfinished.startAfterResuming(at: tickAt)
        return Active(
            id: unfinished.id, track: track, startedAt: startedAt, context: unfinished.context,
            duration: duration, lastPosition: time, lastTickAt: tickAt,
            furthestPosition: max(unfinished.furthestPosition, time), secondsHeard: unfinished.secondsHeard,
            savedAsCompleted: unfinished.savedAsCompleted, savedSeconds: unfinished.secondsHeard,
            movedFrom: startedAt == unfinished.startedAt ? nil : unfinished.startedAt,
            wasCompletedBeforeRelaunch: unfinished.savedAsCompleted
        )
    }

    var continuesAPlayCompletedBeforeRelaunch: Bool { active?.wasCompletedBeforeRelaunch == true }

    private var isEnabled: Bool { SettingsManager.isListeningHistoryEnabled(in: defaults) }

    /// A progress tick of the playing track. A different track than the last tick ends that listen.
    func observe(track: Track, time: TimeInterval, duration: TimeInterval) {
        // Turned off: drop the listen in progress, so time heard now is never saved later.
        guard isEnabled else {
            active = nil
            unfinished = nil
            return
        }
        let duration = duration > 0 ? duration : track.duration
        if let current = active,
           current.track.playbackIdentity != track.playbackIdentity || Self.isRestart(of: current, at: time) {
            finish()
        }
        let tickAt = now()
        var listen = active ?? begin(track, at: time, duration: duration)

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
            unfinished = listen.unfinished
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
        unfinished = nil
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
        unfinished = listen.unfinished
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
        unfinished = nil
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
                try await repository.record(
                    record,
                    clearedAt: {
                        let cutoff = SettingsManager.listeningHistoryClearedAt(in: defaults)
                        guard let cutoff, let movedFrom = listen.movedFrom, movedFrom <= cutoff else { return cutoff }
                        return .distantFuture
                    })
                await sync?.recorded(record)
                if let movedFrom = listen.movedFrom { await sync?.reupload(days: [movedFrom]) }
            } catch {
                EnsembleLogger.error("Listening history write failed: \(error.localizedDescription)")
            }
        }
    }

    private static func startOverWindow(duration: TimeInterval) -> TimeInterval { min(5, duration / 4) }

    /// A finished track played again from its start (repeat one). Rewinding after ninety
    /// percent to somewhere in the track is the same listen.
    private static func isRestart(of listen: Active, at time: TimeInterval) -> Bool {
        listen.isCompleted && time < listen.lastPosition && time < startOverWindow(duration: listen.duration)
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
