import EnsembleSupport
import Foundation

protocol AppleMusicStationPlaybackStarting: AnyObject {
    func prepareToPlay() async throws
    func skipToNextEntry() async throws
    func play() async throws
}

enum AppleMusicScanStep {
    static func destination(
        from position: TimeInterval,
        duration: TimeInterval?,
        direction: PlaybackScanDirection
    ) -> TimeInterval? {
        guard position.isFinite, position >= 0 else { return nil }
        switch direction {
        case .forward:
            guard let duration else { return position + 1 }
            guard duration.isFinite, duration - position > 2 else { return nil }
            return min(position + 1, duration - 2)
        case .backward:
            return max(0, position - 1.25)
        }
    }
}

enum AppleMusicPlaybackStartPolicy {
    static func isTransientPrepareFailure(_ error: Error) -> Bool {
        let error = error as NSError
        return error.domain == "MPMusicPlayerControllerErrorDomain" && error.code == 6
    }
}

enum AppleMusicPlaybackEndPolicy {
    static func isFinalEntry(
        hasQueuedSuccessor: Bool,
        isStationActive: Bool,
        isRepeatOneEnabled: Bool = false
    ) -> Bool {
        !isStationActive && !hasQueuedSuccessor && !isRepeatOneEnabled
    }

    static func shouldReportEnd(
        playbackTime: TimeInterval,
        duration: TimeInterval,
        isFinalEntry: Bool
    ) -> Bool {
        isFinalEntry && duration > 0 && playbackTime >= duration - 0.05
    }

    static func shouldObserveStalledEnd(
        playbackTime: TimeInterval,
        duration: TimeInterval,
        isFinalEntry: Bool
    ) -> Bool {
        isFinalEntry && duration > 0 && playbackTime >= duration - 0.25
    }

    static func shouldReportPausedAtEnd(
        playbackTime: TimeInterval,
        duration: TimeInterval,
        isFinalEntry: Bool,
        wasPlaying: Bool,
        isEndSuppressed: Bool = false
    ) -> Bool {
        wasPlaying
            && !isEndSuppressed
            && isFinalEntry
            && duration > 0
            && playbackTime >= duration - 0.5
    }

    static func shouldConfirmInactiveState(
        wasPlaying: Bool,
        isEndSuppressed: Bool
    ) -> Bool {
        wasPlaying && !isEndSuppressed
    }

    static func shouldReportFinalEntryReset(
        playbackTime: TimeInterval,
        lastPlayingTime: TimeInterval?,
        duration: TimeInterval,
        isFinalEntry: Bool,
        wasPlaying: Bool,
        isEndSuppressed: Bool = false
    ) -> Bool {
        wasPlaying
            && !isEndSuppressed
            && isFinalEntry
            && duration > 0
            && playbackTime < 0.5
            && (lastPlayingTime ?? 0) >= duration - 0.5
    }

    static func shouldReportFinalEntrySkipReset(
        playbackTime: TimeInterval,
        lastPlayingTime: TimeInterval?,
        isFinalEntry: Bool,
        isEndSuppressed: Bool = false
    ) -> Bool {
        guard let lastPlayingTime else { return false }
        return !isEndSuppressed
            && isFinalEntry
            && playbackTime < 0.5
            && lastPlayingTime >= playbackTime + 0.05
    }
}

enum AppleMusicPlaybackItemMatchingPolicy {
    static func matches(
        currentTitle: String,
        currentArtistName: String,
        currentDuration: TimeInterval?,
        submittedTrack: Track
    ) -> Bool {
        guard DisplayPlaylist.normalizedTitle(currentTitle)
            == DisplayPlaylist.normalizedTitle(submittedTrack.title) else { return false }
        if let artistName = submittedTrack.artistName,
           DisplayPlaylist.normalizedTitle(currentArtistName)
            != DisplayPlaylist.normalizedTitle(artistName) {
            return false
        }
        if let currentDuration,
           currentDuration > 0,
           submittedTrack.duration > 0,
           abs(currentDuration - submittedTrack.duration) > 1 {
            return false
        }
        return true
    }
}

struct AppleMusicPlaybackEndStallTracker {
    private var lastPlaybackTime: TimeInterval?
    private var stationarySamples = 0

    mutating func shouldReportStalledEnd(
        playbackTime: TimeInterval,
        duration: TimeInterval,
        isFinalEntry: Bool
    ) -> Bool {
        guard AppleMusicPlaybackEndPolicy.shouldObserveStalledEnd(
            playbackTime: playbackTime,
            duration: duration,
            isFinalEntry: isFinalEntry
        ) else {
            reset()
            return false
        }

        if let lastPlaybackTime,
           abs(playbackTime - lastPlaybackTime) < 0.02 {
            stationarySamples += 1
        } else {
            stationarySamples = 0
        }
        lastPlaybackTime = playbackTime
        return stationarySamples >= 2
    }

    mutating func reset() {
        lastPlaybackTime = nil
        stationarySamples = 0
    }
}

enum AppleMusicStationStartSequence {
    static func startAfterSeed(
        on player: AppleMusicStationPlaybackStarting,
        validate: () throws -> Void = {}
    ) async throws {
        try await player.prepareToPlay()
        try validate()
        try await player.skipToNextEntry()
        try validate()
        try await player.play()
        try validate()
    }
}

enum AppleMusicPlaybackOperationDisposition: Equatable {
    case apply
    case ignore
    case pausePlayer
    case stopPlayer
}

final class AppleMusicPlaybackOperationCoordinator: @unchecked Sendable {
    private enum Intent {
        case preparingQueue
        case playing
        case paused
        case stopped
    }

    private let lock = NSLock()
    private var generation: UInt64 = 0
    private var intent: Intent = .stopped
    private var cancellation: (() -> Void)?

    func begin(replacingQueue: Bool = false) -> UInt64 {
        lock.lock()
        let previousCancellation = cancellation
        cancellation = nil
        generation &+= 1
        intent = replacingQueue ? .preparingQueue : .playing
        let nextGeneration = generation
        lock.unlock()
        previousCancellation?()
        return nextGeneration
    }

    func registerCancellation(_ cancellation: @escaping () -> Void, for generation: UInt64) {
        lock.lock()
        let isCurrent = self.generation == generation
            && (intent == .preparingQueue || intent == .playing)
        if isCurrent { self.cancellation = cancellation }
        lock.unlock()
        if !isCurrent { cancellation() }
    }

    func stop() {
        lock.lock()
        let previousCancellation = cancellation
        cancellation = nil
        generation &+= 1
        intent = .stopped
        lock.unlock()
        previousCancellation?()
    }

    func pause() {
        lock.lock()
        let previousCancellation = cancellation
        cancellation = nil
        generation &+= 1
        intent = .paused
        lock.unlock()
        previousCancellation?()
    }

    func finish(_ generation: UInt64) {
        lock.lock()
        if self.generation == generation { cancellation = nil }
        lock.unlock()
    }

    func markPlaying(_ generation: UInt64) {
        lock.lock()
        if self.generation == generation { intent = .playing }
        lock.unlock()
    }

    func markPaused(_ generation: UInt64) {
        lock.lock()
        if self.generation == generation { intent = .paused }
        lock.unlock()
    }

    func markStopped(_ generation: UInt64) {
        lock.lock()
        if self.generation == generation { intent = .stopped }
        lock.unlock()
    }

    func disposition(for generation: UInt64) -> AppleMusicPlaybackOperationDisposition {
        lock.lock()
        defer { lock.unlock() }
        guard self.generation == generation else {
            return switch intent {
            case .preparingQueue, .playing: .ignore
            case .paused: .pausePlayer
            case .stopped: .stopPlayer
            }
        }
        return .apply
    }

    func acceptCompletion(
        for generation: UInt64,
        reassertPause: () -> Void,
        reassertStop: () -> Void
    ) -> Bool {
        switch disposition(for: generation) {
        case .apply:
            return true
        case .ignore:
            return false
        case .pausePlayer:
            reassertPause()
            return false
        case .stopPlayer:
            reassertStop()
            return false
        }
    }
}

@available(iOS 18, *)
final class MainThreadTaskExecutor: TaskExecutor {
    static let shared = MainThreadTaskExecutor()

    func enqueue(_ job: consuming ExecutorJob) {
        let job = UnownedJob(job)
        let executor = asUnownedTaskExecutor()
        DispatchQueue.main.async { job.runSynchronously(on: executor) }
    }
}

#if os(iOS) || os(tvOS)
import Combine
import MusicKit
import UIKit

extension ApplicationMusicPlayer: AppleMusicStationPlaybackStarting {}

private struct AppleMusicPlaybackEndSnapshot {
    let playbackTime: TimeInterval
    let duration: TimeInterval
    let isFinalEntry: Bool
}

@MainActor
protocol AppleMusicPlaybackControlling: AnyObject {
    var isStationActive: Bool { get }
    var isRepeatOneEnabled: Bool { get }
    var isSeeking: Bool { get }
    var scanStatus: PlaybackScanStatus? { get }
    var hasQueuedSuccessor: Bool { get }
    var activeQueueGeneration: UInt64? { get }
    var onTrackChanged: ((String, UInt64) -> Void)? { get set }
    var onTimeChanged: ((TimeInterval, UInt64) -> Void)? { get set }
    var onEnded: ((UInt64) -> Void)? { get set }
    var onPaused: ((UInt64) -> Void)? { get set }
    var onResumed: ((UInt64) -> Void)? { get set }
    var onDynamicTrack: ((Track, UInt64) -> Void)? { get set }
    var onTrackMetadataChanged: ((Track, UInt64) -> Void)? { get set }
    var onDynamicQueueChanged: (([Track], UInt64) -> Void)? { get set }
    func play(
        track: Track,
        startTime: TimeInterval?,
        repeatOneEnabled: Bool
    ) async throws
    func pause()
    func resume() async throws
    func stop()
    func seek(to time: TimeInterval)
    func beginScanning(_ direction: PlaybackScanDirection) -> Bool
    func endScanning()
    func setRepeatOneEnabled(_ enabled: Bool)
    func setInterruptionActive(_ isActive: Bool)
    func startStation(
        seed: Track,
        smartMixEnabled: Bool,
        repeatOneEnabled: Bool
    ) async throws
    func skipToNextEntry() async throws
    func discardUpcomingEntries() -> Bool
    func removeFirstUpcomingEntry(catalogID: String) -> Bool
}

@available(iOS 18, *)
@MainActor
final class AppleMusicPlaybackController: AppleMusicPlaybackControlling {
    private let player = ApplicationMusicPlayer.shared
    private let clock: any Clock<Duration>
    private var cancellables = Set<AnyCancellable>()
    private var endMonitorTask: Task<Void, Never>?
    private var lastEndMonitorDiagnosticAt = Date.distantPast
    private var lastPlayingEndSnapshot: AppleMusicPlaybackEndSnapshot?
    private var trackIdentityByMusicID: [String: String] = [:]
    private var trackByMusicID: [String: Track] = [:]
    private var submittedTracks: [Track] = []
    private var wasPlaying = false
    private var scan: (direction: PlaybackScanDirection, entryID: MusicPlayer.Queue.Entry.ID)?
    private var hasReportedEnd = false
    private var endStallTracker = AppleMusicPlaybackEndStallTracker()
    private var pausedEndTask: Task<Void, Never>?
    /// Our own pause has not landed: MusicKit can still publish `.playing` for a moment after `pause()`, which is not
    /// a resume. Cleared when MusicKit reports paused or stopped, when we play again, or when `.playing` lasts.
    private var pauseLandingTask: Task<Void, Never>?
    private var isPauseLanding = false
    private var suppressPausedEndUntilPlaybackResumes = false
    private var isInterrupted = false
    private var isPreparingQueue = false
    private var artworkRequestMusicID: String?
    private var enrichedArtwork: (musicID: String, url: String)?
    private var lastPublishedEntryID: String?
    private let operations = AppleMusicPlaybackOperationCoordinator()
    /// The track whose first `.playing` state is still owed to its playback journey.
    private var journeyTrackIdAwaitingPlaying: String?

    private var currentEntry: MusicPlayer.Queue.Entry? {
        player.queue.currentEntry
    }

    private(set) var isStationActive = false
    private(set) var isRepeatOneEnabled = false
    var isSeeking: Bool { scan != nil }
    var scanStatus: PlaybackScanStatus? {
        switch scan?.direction {
        case .forward: .forward4x
        case .backward: .rewinding
        case nil: nil
        }
    }
    var hasQueuedSuccessor: Bool {
        guard let currentEntry else { return false }
        let entries = player.queue.entries
        guard let currentIndex = entries.firstIndex(where: { $0.id == currentEntry.id }) else {
            return false
        }
        return entries.indices.contains(currentIndex + 1)
    }
    private(set) var activeQueueGeneration: UInt64?
    var onTrackChanged: ((String, UInt64) -> Void)?
    var onTimeChanged: ((TimeInterval, UInt64) -> Void)?
    var onEnded: ((UInt64) -> Void)?
    var onPaused: ((UInt64) -> Void)?
    var onResumed: ((UInt64) -> Void)?
    var onDynamicTrack: ((Track, UInt64) -> Void)?
    var onTrackMetadataChanged: ((Track, UInt64) -> Void)?
    var onDynamicQueueChanged: (([Track], UInt64) -> Void)?

    init(clock: any Clock<Duration>) {
        self.clock = clock
        observe(
            queue: player.queue.objectWillChange,
            state: player.state.objectWillChange
        )
        endMonitorTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                do {
                    try await Task.sleep(nanoseconds: 250_000_000)
                } catch {
                    return
                }
                guard let self else { return }
                self.pollPlaybackEnd()
            }
        }
    }

    private func pollPlaybackEnd() {
        guard let queueGeneration = activeQueueGeneration else { return }
        publishCurrentEntry(allowsArtworkRetry: false)
        let playbackTime = player.playbackTime
        if scan != nil {
            advanceScan(from: playbackTime, queueGeneration: queueGeneration)
            return
        }
        let now = Date()
        if UIApplication.shared.applicationState != .active,
           now.timeIntervalSince(lastEndMonitorDiagnosticAt) >= 10 {
            lastEndMonitorDiagnosticAt = now
            let currentSong = resolvedOrTransientSong(from: currentEntry)
            let currentMusicID = currentSong.map { String(describing: $0.id) } ?? "none"
            EnsembleLogger.debug(
                "[MusicKitHeartbeat] generation=\(queueGeneration)"
                    + " status=\(player.state.playbackStatus) time=\(playbackTime)"
                    + " currentID=\(currentMusicID) hasSuccessor=\(hasQueuedSuccessor)"
                    + " duration=\(currentSong?.duration ?? 0)"
                    + " snapshotTime=\(lastPlayingEndSnapshot?.playbackTime ?? 0)"
                    + " snapshotFinal=\(lastPlayingEndSnapshot?.isFinalEntry == true)"
            )
        }
        publishState()
        guard player.state.playbackStatus == .playing else {
            if !hasReportedEnd,
               AppleMusicPlaybackEndPolicy.shouldReportFinalEntrySkipReset(
                   playbackTime: playbackTime,
                   lastPlayingTime: lastPlayingEndSnapshot?.playbackTime,
                   isFinalEntry: lastPlayingEndSnapshot?.isFinalEntry == true,
                   isEndSuppressed: isInterrupted || suppressPausedEndUntilPlaybackResumes
               ) {
                reportEnded()
            }
            endStallTracker.reset()
            return
        }
        let isFinalEntry = AppleMusicPlaybackEndPolicy.isFinalEntry(
            hasQueuedSuccessor: hasQueuedSuccessor,
            isStationActive: isStationActive,
            isRepeatOneEnabled: isRepeatOneEnabled
        )
        let isEndSuppressed = isInterrupted || suppressPausedEndUntilPlaybackResumes
        let isFinalEntryReset = AppleMusicPlaybackEndPolicy.shouldReportFinalEntryReset(
            playbackTime: playbackTime,
            lastPlayingTime: lastPlayingEndSnapshot?.playbackTime,
            duration: resolvedOrTransientSong(from: currentEntry)?.duration ?? 0,
            isFinalEntry: isFinalEntry,
            wasPlaying: wasPlaying,
            isEndSuppressed: isEndSuppressed
        )
        onTimeChanged?(playbackTime, queueGeneration)
        guard !hasReportedEnd,
              let song = resolvedOrTransientSong(from: currentEntry),
              let duration = song.duration else {
            endStallTracker.reset()
            return
        }
        if !isFinalEntryReset {
            lastPlayingEndSnapshot = AppleMusicPlaybackEndSnapshot(
                playbackTime: playbackTime,
                duration: duration,
                isFinalEntry: isFinalEntry
            )
        }
        if AppleMusicPlaybackEndPolicy.shouldReportEnd(
            playbackTime: playbackTime,
            duration: duration,
            isFinalEntry: isFinalEntry
        ) || endStallTracker.shouldReportStalledEnd(
            playbackTime: playbackTime,
            duration: duration,
            isFinalEntry: isFinalEntry
        ) {
            reportEnded()
        }
    }

    func play(
        track: Track,
        startTime: TimeInterval?,
        repeatOneEnabled: Bool
    ) async throws {
        try await runOperation(
            staleResult: (),
            replacingQueue: true,
            onFailure: { generation in
                self.failQueuePreparation(generation: generation)
            }
        ) { generation in
            try await self.performPlay(
                track: track,
                startTime: startTime,
                repeatOneEnabled: repeatOneEnabled,
                generation: generation
            )
        }
    }

    @MainActor
    private func performPlay(
        track: Track,
        startTime: TimeInterval?,
        repeatOneEnabled: Bool,
        generation: UInt64
    ) async throws {
        beginQueuePreparation()
        let journeyId = track.playbackIdentity
        journeyTrackIdAwaitingPlaying = nil
        PlaybackJourneyLogger.mark("songLookupStarted", trackId: journeyId)
        let song = try await resolveSong(for: track)
        PlaybackJourneyLogger.mark("songLookupCompleted", trackId: journeyId)
        try Task.checkCancellation()
        guard acceptCompletion(for: generation) else { return }

        let ids = musicIDs(for: track, song: song)
        trackIdentityByMusicID = Dictionary(uniqueKeysWithValues: ids.map { ($0, track.playbackIdentity) })
        trackByMusicID = Dictionary(uniqueKeysWithValues: ids.map { ($0, track) })
        submittedTracks = [track]
        isStationActive = false
        artworkRequestMusicID = nil
        enrichedArtwork = nil
        lastPublishedEntryID = nil
        activeQueueGeneration = generation
        #if !os(tvOS)   // `transition` (crossfade) is unavailable in tvOS MusicKit.
        player.transition = .none
        #endif
        isRepeatOneEnabled = repeatOneEnabled
        player.state.repeatMode = repeatOneEnabled ? .one : MusicPlayer.RepeatMode.none
        player.state.shuffleMode = .off
        publishMetadata(for: song, track: track, queueGeneration: generation)
        do {
            try await startQueue(song: song, startTime: startTime, journeyId: journeyId, generation: generation)
        } catch AppleMusicSourceError.playbackDidNotStart {
            try Task.checkCancellation()
            guard acceptCompletion(for: generation) else { throw CancellationError() }
            EnsembleLogger.playback("[MusicKitQueue] '\(track.title)' did not start; rebuilding the queue once")
            isPreparingQueue = true
            player.stop()
            player.queue.entries = []
            try await startQueue(song: song, startTime: startTime, journeyId: journeyId, generation: generation)
        }
        operations.markPlaying(generation)
        pausedEndTask?.cancel()
        pausedEndTask = nil
        wasPlaying = true
        endStallTracker.reset()
        publishCurrentEntry()
    }

    private func startQueue(
        song: Song,
        startTime: TimeInterval?,
        journeyId: String,
        generation: UInt64
    ) async throws {
        player.queue = ApplicationMusicPlayer.Queue(for: [song], startingAt: song)
        PlaybackJourneyLogger.mark("prepareToPlayStarted", trackId: journeyId)
        do {
            try await onMainThread { try await player.prepareToPlay() }
        } catch  where AppleMusicPlaybackStartPolicy.isTransientPrepareFailure(error) {
            EnsembleLogger.playback("[MusicKitQueue] prepareToPlay() failed: \(error)")
            throw AppleMusicSourceError.playbackDidNotStart
        }
        PlaybackJourneyLogger.mark("prepareToPlayCompleted", trackId: journeyId)
        try Task.checkCancellation()
        guard acceptCompletion(for: generation) else { throw CancellationError() }
        player.playbackTime = startTime ?? 0
        journeyTrackIdAwaitingPlaying = journeyId
        try await onMainThread { try await player.play() }
        PlaybackJourneyLogger.mark("playCompleted", trackId: journeyId, detail: "status=\(player.state.playbackStatus)")
        try Task.checkCancellation()
        guard acceptCompletion(for: generation) else { throw CancellationError() }
        hasReportedEnd = false
        isPreparingQueue = false
        try await confirmPlaybackStarted()
        guard acceptCompletion(for: generation) else { throw CancellationError() }
    }

    private func onMainThread(_ operation: () async throws -> Void) async throws {
        try await withTaskExecutorPreference(MainThreadTaskExecutor.shared, operation: operation)
    }

    private func confirmPlaybackStarted() async throws {
        let didStart = try await ConditionWait.until(
            timeout: .seconds(2),
            pollInterval: .milliseconds(50),
            clock: clock
        ) {
            let status = self.player.state.playbackStatus
            return self.isInterrupted || (status != .paused && status != .stopped)
        }
        guard didStart else {
            EnsembleLogger.playback(
                "[MusicKitQueue] play() returned but playback never started; status=\(player.state.playbackStatus)"
            )
            throw AppleMusicSourceError.playbackDidNotStart
        }
    }

    private func musicIDs(for track: Track, song: Song) -> Set<String> {
        var ids = Set([String(describing: song.id), track.id])
        if let catalogID = track.appleMusicCatalogID { ids.insert(catalogID) }
        if let libraryID = track.appleMusicLibraryID { ids.insert(libraryID) }
        return ids
    }

    private func matches(_ song: Song, track: Track) -> Bool {
        AppleMusicPlaybackItemMatchingPolicy.matches(
            currentTitle: song.title,
            currentArtistName: song.artistName,
            currentDuration: song.duration,
            submittedTrack: track
        )
    }

    /// Finds the MusicKit song for a track: the catalog first, then the user's
    /// library when the catalog has no match. A lookup error is thrown as is so
    /// the caller can retry; a clean miss means the track cannot play.
    private func resolveSong(for track: Track) async throws -> Song {
        var lookupError: Error?
        var catalogSong: Song?
        if case .catalog(let id) = track.appleMusicPlaybackIdentifier {
            do {
                let request = MusicCatalogResourceRequest<Song>(matching: \.id, equalTo: MusicItemID(id))
                catalogSong = try await request.response().items.first
                PlaybackJourneyLogger.mark("catalogLookupCompleted", trackId: track.playbackIdentity, detail: "found=\(catalogSong != nil)")
                try Task.checkCancellation()
            } catch {
                try Task.checkCancellation()
                lookupError = error
            }
        }
        if let catalogSong { return catalogSong }

        if let id = track.appleMusicLibraryID {
            do {
                var request = MusicLibraryRequest<Song>()
                request.limit = 1
                request.filter(matching: \.id, equalTo: MusicItemID(id))
                let response = try await request.response()
                PlaybackJourneyLogger.mark("libraryLookupCompleted", trackId: track.playbackIdentity, detail: "found=\(!response.items.isEmpty)")
                try Task.checkCancellation()
                if let song = response.items.first {
                    if track.appleMusicCatalogID != nil {
                        EnsembleLogger.debug("[MusicKitQueue] Resolved '\(track.title)' through library fallback")
                    }
                    return song
                }
            } catch {
                try Task.checkCancellation()
                lookupError = lookupError ?? error
            }
        }
        throw lookupError ?? AppleMusicSourceError.musicKitPlaybackRequired
    }

    func pause() {
        endScanning()
        let wasPreparingQueue = isPreparingQueue
        let wasAlreadyInactive = player.state.playbackStatus == .paused
            || player.state.playbackStatus == .stopped
        operations.pause()
        pausedEndTask?.cancel()
        pausedEndTask = nil
        if wasPreparingQueue || !wasAlreadyInactive {
            lastPlayingEndSnapshot = nil
        }
        isPreparingQueue = false
        if wasPreparingQueue {
            activeQueueGeneration = nil
            isStationActive = false
            wasPlaying = false
            hasReportedEnd = true
            player.stop()
            player.queue.entries = []
        } else {
            wasPlaying = false
            endStallTracker.reset()
            if !wasAlreadyInactive { player.pause() }
            isPauseLanding = !wasAlreadyInactive
        }
    }
    func resume() async throws {
        try await runOperation(
            staleResult: (),
            onFailure: { generation in self.operations.markPaused(generation) }
        ) { generation in
            try await self.onMainThread { try await self.player.play() }
            try Task.checkCancellation()
            guard self.acceptCompletion(for: generation) else { return }
            try await self.confirmPlaybackStarted()
            guard self.acceptCompletion(for: generation) else { return }
            self.operations.markPlaying(generation)
            self.wasPlaying = true
            self.endStallTracker.reset()
        }
    }
    func stop() {
        endScanning()
        endPauseLanding()
        operations.stop()
        pausedEndTask?.cancel()
        pausedEndTask = nil
        lastPlayingEndSnapshot = nil
        wasPlaying = false
        hasReportedEnd = true
        endStallTracker.reset()
        isPreparingQueue = false
        isStationActive = false
        isRepeatOneEnabled = false
        activeQueueGeneration = nil
        player.stop()
        player.queue.entries = []
        trackIdentityByMusicID = [:]
        trackByMusicID = [:]
        submittedTracks = []
        artworkRequestMusicID = nil
        enrichedArtwork = nil
        lastPublishedEntryID = nil
    }

    func setInterruptionActive(_ isActive: Bool) {
        isInterrupted = isActive
        if isActive {
            endScanning()
            suppressPausedEndUntilPlaybackResumes = true
            pausedEndTask?.cancel()
            pausedEndTask = nil
        }
    }
    func seek(to time: TimeInterval) {
        endScanning()
        player.playbackTime = time
    }

    func beginScanning(_ direction: PlaybackScanDirection) -> Bool {
        guard let queueGeneration = activeQueueGeneration, let currentEntry,
            direction != scan?.direction || currentEntry.id != scan?.entryID
        else { return false }
        scan = (direction, currentEntry.id)
        return advanceScan(from: player.playbackTime, queueGeneration: queueGeneration)
    }

    func endScanning() {
        scan = nil
    }

    @discardableResult
    private func advanceScan(from position: TimeInterval, queueGeneration: UInt64) -> Bool {
        guard let scan, let currentEntry, currentEntry.id == scan.entryID,
            player.state.playbackStatus == .playing
        else {
            endScanning()
            return false
        }
        let duration = scan.direction == .forward ? resolvedOrTransientSong(from: currentEntry)?.duration : nil
        guard
            let destination = AppleMusicScanStep.destination(
                from: position, duration: duration, direction: scan.direction)
        else {
            endScanning()
            return false
        }
        lastPlayingEndSnapshot = nil
        endStallTracker.reset()
        if destination != position { player.playbackTime = destination }
        if scan.direction == .forward, let duration, destination >= duration - 2 {
            endScanning()
        }
        onTimeChanged?(destination, queueGeneration)
        return true
    }

    func setRepeatOneEnabled(_ enabled: Bool) {
        isRepeatOneEnabled = enabled
        player.state.repeatMode = enabled ? .one : MusicPlayer.RepeatMode.none
        if enabled {
            pausedEndTask?.cancel()
            pausedEndTask = nil
            lastPlayingEndSnapshot = nil
            endStallTracker.reset()
        }
    }

    func startStation(
        seed: Track,
        smartMixEnabled: Bool,
        repeatOneEnabled: Bool
    ) async throws {
        try await runOperation(
            staleResult: (),
            replacingQueue: true,
            onFailure: { generation in
                self.failQueuePreparation(generation: generation)
            }
        ) { generation in
            try await self.performStartStation(
                seed: seed,
                smartMixEnabled: smartMixEnabled,
                repeatOneEnabled: repeatOneEnabled,
                generation: generation
            )
        }
    }

    @MainActor
    private func performStartStation(
        seed: Track,
        smartMixEnabled: Bool,
        repeatOneEnabled: Bool,
        generation: UInt64
    ) async throws {
        beginQueuePreparation()
        guard let catalogID = seed.appleMusicCatalogID else {
            throw AppleMusicSourceError.musicKitPlaybackRequired
        }
        let request = MusicCatalogResourceRequest<Song>(matching: \.id, equalTo: MusicItemID(catalogID))
        guard let song = try await request.response().items.first else {
            throw AppleMusicSourceError.musicKitPlaybackRequired
        }
        try Task.checkCancellation()
        guard acceptCompletion(for: generation) else { return }
        let detailed = try await song.with([.station])
        try Task.checkCancellation()
        guard acceptCompletion(for: generation) else { return }
        guard let station = detailed.station else { throw AppleMusicSourceError.musicKitPlaybackRequired }
        trackIdentityByMusicID = [:]
        trackByMusicID = [:]
        submittedTracks = []
        isStationActive = true
        artworkRequestMusicID = nil
        enrichedArtwork = nil
        lastPublishedEntryID = nil
        #if !os(tvOS)
        player.transition = smartMixEnabled ? .crossfade : .none
        #endif
        isRepeatOneEnabled = repeatOneEnabled
        player.state.repeatMode = repeatOneEnabled ? .one : MusicPlayer.RepeatMode.none
        activeQueueGeneration = generation
        player.queue = ApplicationMusicPlayer.Queue(for: [station])
        try await onMainThread {
            try await AppleMusicStationStartSequence.startAfterSeed(on: player) { [weak self] in
                try Task.checkCancellation()
                guard self?.operations.disposition(for: generation) == .apply else {
                    throw CancellationError()
                }
            }
        }
        operations.markPlaying(generation)
        pausedEndTask?.cancel()
        pausedEndTask = nil
        hasReportedEnd = false
        wasPlaying = true
        endStallTracker.reset()
        isPreparingQueue = false
        publishCurrentEntry()
    }

    func skipToNextEntry() async throws {
        endScanning()
        try await runOperation(staleResult: ()) { generation in
            try await self.onMainThread { try await self.player.skipToNextEntry() }
            try Task.checkCancellation()
            guard self.acceptCompletion(for: generation) else { return }
        }
    }

    func discardUpcomingEntries() -> Bool {
        guard !isPreparingQueue,
              !isStationActive,
              let currentEntry else { return false }
        var entries = player.queue.entries
        guard let currentIndex = entries.firstIndex(where: { $0.id == currentEntry.id }) else {
            return false
        }
        let futureStart = entries.index(after: currentIndex)
        if futureStart < entries.endIndex {
            entries.removeSubrange(futureStart...)
            player.queue.entries = entries
        }
        if let song = resolvedOrTransientSong(from: currentEntry),
           let currentTrack = trackByMusicID[String(describing: song.id)]
            ?? submittedTracks.first(where: { matches(song, track: $0) }) {
            submittedTracks = [currentTrack]
        }
        return true
    }

    func removeFirstUpcomingEntry(catalogID: String) -> Bool {
        guard isStationActive,
              let currentEntry = player.queue.currentEntry else { return false }
        var entries = player.queue.entries
        guard let currentIndex = entries.firstIndex(where: { $0.id == currentEntry.id }),
              let index = entries.indices.first(where: { index in
                  guard index > currentIndex,
                        let song = resolvedOrTransientSong(from: entries[index]) else { return false }
                  return String(describing: song.id) == catalogID
              }) else { return false }
        entries.remove(at: index)
        player.queue.entries = entries
        return true
    }

    @MainActor
    private func runOperation<Result: Sendable>(
        staleResult: Result,
        replacingQueue: Bool = false,
        onFailure: @escaping @MainActor (UInt64) -> Void = { _ in },
        operation: @escaping @MainActor (UInt64) async throws -> Result
    ) async throws -> Result {
        let generation = operations.begin(replacingQueue: replacingQueue)
        let task = Task { @MainActor in try await operation(generation) }
        operations.registerCancellation({ task.cancel() }, for: generation)

        return try await withTaskCancellationHandler {
            do {
                let result = try await task.value
                self.operations.finish(generation)
                return result
            } catch {
                guard self.acceptCompletion(for: generation) else {
                    self.operations.finish(generation)
                    return staleResult
                }
                onFailure(generation)
                self.operations.finish(generation)
                throw error
            }
        } onCancel: {
            task.cancel()
        }
    }

    private func beginQueuePreparation() {
        endScanning()
        pausedEndTask?.cancel()
        pausedEndTask = nil
        lastPlayingEndSnapshot = nil
        isPreparingQueue = true
        activeQueueGeneration = nil
        isRepeatOneEnabled = false
        wasPlaying = false
        hasReportedEnd = true
        player.stop()
        player.queue.entries = []
        isStationActive = false
        submittedTracks = []
        artworkRequestMusicID = nil
        enrichedArtwork = nil
        lastPublishedEntryID = nil
    }

    private func failQueuePreparation(generation: UInt64) {
        guard operations.disposition(for: generation) == .apply else { return }
        pausedEndTask?.cancel()
        pausedEndTask = nil
        player.stop()
        player.queue.entries = []
        activeQueueGeneration = nil
        isPreparingQueue = false
        isStationActive = false
        isRepeatOneEnabled = false
        submittedTracks = []
        artworkRequestMusicID = nil
        enrichedArtwork = nil
        lastPublishedEntryID = nil
        wasPlaying = false
        hasReportedEnd = true
        operations.markStopped(generation)
    }

    private func acceptCompletion(for generation: UInt64) -> Bool {
        operations.acceptCompletion(
            for: generation,
            reassertPause: {
                if activeQueueGeneration == nil {
                    player.stop()
                } else {
                    player.pause()
                }
            },
            reassertStop: { player.stop() }
        )
    }

    private func publishCurrentEntry(allowsArtworkRetry: Bool = true) {
        guard !isPreparingQueue else { return }
        guard let queueGeneration = activeQueueGeneration else { return }
        guard let currentEntry,
              let song = resolvedOrTransientSong(from: currentEntry) else { return }
        let id = String(describing: song.id)
        let entryID = String(describing: currentEntry.id)
        guard lastPublishedEntryID != entryID else {
            if allowsArtworkRetry {
                if artworkRequestMusicID != id {
                    let track = trackByMusicID[id]
                        ?? submittedTracks.first(where: { matches(song, track: $0) })
                        ?? track(from: song)
                    enrichCurrentArtworkIfNeeded(
                        for: song,
                        track: track,
                        queueGeneration: queueGeneration
                    )
                }
                publishStationQueue(queueGeneration: queueGeneration)
            }
            return
        }
        if scan?.entryID != currentEntry.id { endScanning() }
        lastPublishedEntryID = entryID
        if let identity = trackIdentityByMusicID[id] {
            onTrackChanged?(identity, queueGeneration)
            if let track = trackByMusicID[id] {
                publishMetadata(for: song, track: track, queueGeneration: queueGeneration)
            }
            return
        }
        if let track = submittedTracks.first(where: { matches(song, track: $0) }) {
            trackIdentityByMusicID[id] = track.playbackIdentity
            trackByMusicID[id] = track
            onTrackChanged?(track.playbackIdentity, queueGeneration)
            publishMetadata(for: song, track: track, queueGeneration: queueGeneration)
            return
        }
        let dynamicTrack = track(from: song)
        onDynamicTrack?(dynamicTrack, queueGeneration)
        enrichCurrentArtworkIfNeeded(
            for: song,
            track: dynamicTrack,
            queueGeneration: queueGeneration
        )
        publishStationQueue(queueGeneration: queueGeneration)
    }

    private func enrichCurrentArtworkIfNeeded(
        for song: Song,
        track: Track,
        queueGeneration: UInt64
    ) {
        let id = String(describing: song.id)
        guard artworkRequestMusicID != id else { return }
        artworkRequestMusicID = id
        Task { @MainActor [weak self] in
            guard let self else { return }
            var artworkURL: String?
            if let catalogID = track.appleMusicCatalogID {
                let request = MusicCatalogResourceRequest<Song>(
                    matching: \.id,
                    equalTo: MusicItemID(catalogID)
                )
                artworkURL = try? await request.response().items.first?.artwork?.ensembleResolvableURL()
            }
            let artist = DisplayPlaylist.normalizedTitle(song.artistName)
            let album = DisplayPlaylist.normalizedTitle(song.albumTitle ?? "")
            if artworkURL == nil {
                var albumRequest = MusicCatalogSearchRequest(
                    term: "\(song.artistName) \(song.albumTitle ?? "")",
                    types: [MusicKit.Album.self]
                )
                albumRequest.limit = 10
                let albumResponse = try? await albumRequest.response()
                artworkURL = albumResponse?.albums.first {
                    DisplayPlaylist.normalizedTitle($0.title) == album
                        && DisplayPlaylist.normalizedTitle($0.artistName) == artist
                }?.artwork?.ensembleResolvableURL()
            }
            if artworkURL == nil {
                var songRequest = MusicCatalogSearchRequest(
                    term: "\(song.artistName) \(song.title)",
                    types: [Song.self]
                )
                songRequest.limit = 10
                let songResponse = try? await songRequest.response()
                let title = DisplayPlaylist.normalizedTitle(song.title)
                artworkURL = songResponse?.songs.first {
                    DisplayPlaylist.normalizedTitle($0.title) == title
                        && DisplayPlaylist.normalizedTitle($0.artistName) == artist
                }?.artwork?.ensembleResolvableURL()
            }
            guard let artworkURL else {
                if self.artworkRequestMusicID == id { self.artworkRequestMusicID = nil }
                return
            }
            guard self.activeQueueGeneration == queueGeneration,
                  let currentSong = self.resolvedOrTransientSong(from: self.currentEntry),
                  String(describing: currentSong.id) == id else {
                if self.artworkRequestMusicID == id { self.artworkRequestMusicID = nil }
                return
            }
            self.enrichedArtwork = (id, artworkURL)
            self.onTrackMetadataChanged?(
                track.withThumbPath(artworkURL),
                queueGeneration
            )
        }
    }

    private func publishMetadata(
        for song: Song,
        track: Track,
        queueGeneration: UInt64
    ) {
        let resolvedTrack = track.withThumbPath(
            song.artwork?.ensembleResolvableURL() ?? track.thumbPath
        )
        if resolvedTrack != track {
            onTrackMetadataChanged?(resolvedTrack, queueGeneration)
        }
        enrichCurrentArtworkIfNeeded(
            for: song,
            track: track,
            queueGeneration: queueGeneration
        )
    }

    private func publishStationQueue(queueGeneration: UInt64) {
        guard isStationActive,
              activeQueueGeneration == queueGeneration,
              let currentEntry = player.queue.currentEntry else { return }
        let entries = Array(player.queue.entries)
        guard let currentIndex = entries.firstIndex(where: { $0.id == currentEntry.id }) else { return }
        let tracks = entries.dropFirst(currentIndex + 1).compactMap { entry -> Track? in
            guard let song = resolvedOrTransientSong(from: entry) else { return nil }
            return track(from: song)
        }
        onDynamicQueueChanged?(tracks, queueGeneration)
    }

    private func track(from song: Song) -> Track {
        let id = String(describing: song.id)
        let artworkURL = enrichedArtwork?.musicID == id
            ? enrichedArtwork?.url
            : song.artwork?.ensembleResolvableURL()
        return Track(
            id: id,
            key: song.libraryAddedDate == nil ? "apple-catalog" : "apple-catalog-library",
            title: song.title,
            artistName: song.artistName,
            albumArtistName: song.artistName,
            albumName: song.albumTitle,
            trackNumber: song.trackNumber ?? 0,
            discNumber: song.discNumber ?? 1,
            duration: song.duration ?? 0,
            thumbPath: artworkURL,
            streamKey: song.url?.absoluteString,
            genres: song.genreNames,
            sourceCompositeKey: MusicSourceIdentifier.appleMusic.compositeKey
        )
    }

    private func endPauseLanding() {
        isPauseLanding = false
        pauseLandingTask?.cancel()
        pauseLandingTask = nil
    }

    /// A `.playing` while our pause lands is reported only if it is still `.playing` 300 ms later: a real resume.
    private func confirmPlayingAfterPause() {
        guard pauseLandingTask == nil else { return }
        pauseLandingTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard let self, !Task.isCancelled else { return }
            self.pauseLandingTask = nil
            guard self.isPauseLanding, self.player.state.playbackStatus == .playing else { return }
            self.isPauseLanding = false
            self.publishState()
        }
    }

    private func publishState() {
        guard !isPreparingQueue, activeQueueGeneration != nil else { return }
        let playbackStatus = player.state.playbackStatus
        // Our own play since the pause (`wasPlaying`) means the pause is over, not landing.
        if playbackStatus == .playing, isPauseLanding, !wasPlaying {
            confirmPlayingAfterPause()
            return
        }
        endPauseLanding()
        if (playbackStatus == .stopped || playbackStatus == .paused),
           AppleMusicPlaybackEndPolicy.shouldConfirmInactiveState(
               wasPlaying: wasPlaying,
               isEndSuppressed: isInterrupted || suppressPausedEndUntilPlaybackResumes
           ) {
            scheduleEndConfirmation()
        } else if playbackStatus == .playing {
            if let journeyId = journeyTrackIdAwaitingPlaying {
                journeyTrackIdAwaitingPlaying = nil
                PlaybackJourneyLogger.mark("firstPlayingState", trackId: journeyId)
            }
            let shouldReportResume = !wasPlaying && !hasReportedEnd
            pausedEndTask?.cancel()
            pausedEndTask = nil
            wasPlaying = true
            isInterrupted = false
            suppressPausedEndUntilPlaybackResumes = false
            if shouldReportResume, let queueGeneration = activeQueueGeneration {
                onResumed?(queueGeneration)
            }
        } else {
            pausedEndTask?.cancel()
            pausedEndTask = nil
        }
    }

    private func scheduleEndConfirmation() {
        guard pausedEndTask == nil, let queueGeneration = activeQueueGeneration else { return }
        pausedEndTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(nanoseconds: 300_000_000)
            } catch {
                return
            }
            guard let self, !Task.isCancelled else { return }
            defer { self.pausedEndTask = nil }
            let player = self.player
            let playbackStatus = player.state.playbackStatus
            guard self.activeQueueGeneration == queueGeneration,
                  playbackStatus == .stopped || playbackStatus == .paused,
                  !self.isInterrupted,
                  !self.suppressPausedEndUntilPlaybackResumes else { return }
            let reachedFinalEntryBoundary = self.hasReachedFinalEntryBoundary()
            if reachedFinalEntryBoundary {
                self.reportEnded()
            } else if self.wasPlaying {
                self.wasPlaying = false
                self.onPaused?(queueGeneration)
            }
        }
    }

    private func hasReachedFinalEntryBoundary() -> Bool {
        if hasReachedFinalEntryEnd() { return true }
        let isEndSuppressed = isInterrupted || suppressPausedEndUntilPlaybackResumes
        return AppleMusicPlaybackEndPolicy.shouldReportFinalEntryReset(
            playbackTime: player.playbackTime,
            lastPlayingTime: lastPlayingEndSnapshot?.playbackTime,
            duration: lastPlayingEndSnapshot?.duration ?? 0,
            isFinalEntry: lastPlayingEndSnapshot?.isFinalEntry == true,
            wasPlaying: wasPlaying,
            isEndSuppressed: isEndSuppressed
        )
    }

    private func hasReachedFinalEntryEnd() -> Bool {
        let isEndSuppressed = isInterrupted || suppressPausedEndUntilPlaybackResumes
        if let song = resolvedOrTransientSong(from: currentEntry),
           let duration = song.duration,
           AppleMusicPlaybackEndPolicy.shouldReportPausedAtEnd(
               playbackTime: player.playbackTime,
               duration: duration,
               isFinalEntry: AppleMusicPlaybackEndPolicy.isFinalEntry(
                   hasQueuedSuccessor: hasQueuedSuccessor,
                   isStationActive: isStationActive,
                   isRepeatOneEnabled: isRepeatOneEnabled
               ),
               wasPlaying: wasPlaying,
               isEndSuppressed: isEndSuppressed
           ) {
            return true
        }
        guard let snapshot = lastPlayingEndSnapshot else { return false }
        return AppleMusicPlaybackEndPolicy.shouldReportPausedAtEnd(
            playbackTime: snapshot.playbackTime,
            duration: snapshot.duration,
            isFinalEntry: snapshot.isFinalEntry,
            wasPlaying: wasPlaying,
            isEndSuppressed: isEndSuppressed
        )
    }

    private func reportEnded() {
        guard !hasReportedEnd, let queueGeneration = activeQueueGeneration else { return }
        pausedEndTask?.cancel()
        pausedEndTask = nil
        hasReportedEnd = true
        wasPlaying = false
        lastPlayingEndSnapshot = nil
        endStallTracker.reset()
        onEnded?(queueGeneration)
    }

    private func resolvedOrTransientSong(from entry: MusicPlayer.Queue.Entry?) -> Song? {
        if case let .song(song)? = entry?.item { return song }
        return entry?.transientItem as? Song
    }

    private func observe(
        queue: AnyPublisher<Void, Never>,
        state: AnyPublisher<Void, Never>
    ) {
        queue
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in DispatchQueue.main.async { self?.publishCurrentEntry() } }
            .store(in: &cancellables)
        state
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in DispatchQueue.main.async { self?.publishState() } }
            .store(in: &cancellables)
    }
}

#endif
