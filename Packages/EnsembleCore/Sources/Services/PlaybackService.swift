import AVFoundation
import AsyncAlgorithms
import Combine
import EnsembleAPI
import EnsemblePersistence
import EnsembleSiriShared
import EnsembleSupport
import Foundation
import EnsembleDomain
import MediaPlayer
import Nuke
#if canImport(QuartzCore)
    import QuartzCore
#endif
#if canImport(UIKit)
    import UIKit
#endif
#if os(macOS)
    import AppKit
#endif

// MARK: - Playback State

public enum PlaybackState: Equatable, Sendable {
    case stopped
    case loading
    case buffering // Waiting for buffer to fill (mid-playback stall)
    case playing
    case paused
    case failed(String)
}

// MARK: - Playback Error

public enum PlaybackError: Error, LocalizedError {
    case offline
    case cellularStreamingDisabled
    case corruptLocalFile
    case serverUnavailable(message: String?)
    case streamURLUnavailable
    case networkError(Error)
    case unknown(Error)

    public var errorDescription: String? {
        switch self {
        case .offline:
            return "No internet connection"
        case .cellularStreamingDisabled:
            return "Streaming on cellular is disabled"
        case .corruptLocalFile:
            return "Downloaded file is corrupt"
        case let .serverUnavailable(message):
            return message ?? "Server is unavailable"
        case .streamURLUnavailable:
            return "Could not build stream URL"
        case let .networkError(error):
            return "Network error: \(error.localizedDescription)"
        case let .unknown(error):
            return error.localizedDescription
        }
    }
}

public enum RepeatMode: Int, CaseIterable, Sendable {
    case off = 0
    case all = 1
    case one = 2

    public var icon: String {
        switch self {
        case .off: return "repeat"
        case .all: return "repeat"
        case .one: return "repeat.1"
        }
    }

    public var isActive: Bool {
        self != .off
    }

    var queueRepeat: EnsembleQueueRepeat {
        switch self {
        case .off: return .off
        case .all: return .all
        case .one: return .one
        }
    }
}

// MARK: - Queue Item Source

/// iPhone name for the shared queue-source contract.
public typealias QueueItemSource = EnsembleQueueItemSource

// MARK: - Queue Item

public struct QueueItem: Identifiable, Equatable, Sendable, Codable {
    public let id: String
    public let track: Track
    public var source: QueueItemSource
    /// The streaming quality active when this item was queued (nil for downloaded tracks)
    public var streamingQuality: String?
    /// The playlist this item was queued from; nil for songs added individually, for autoplay, and for songs
    /// the playlist holds more than once.
    /// Optional so queues saved before it existed still decode.
    public var playlistOrigin: PlaylistQueueOrigin?

    public init(
        id: String,
        track: Track,
        source: QueueItemSource = .continuePlaying,
        streamingQuality: String? = nil,
        playlistOrigin: PlaylistQueueOrigin? = nil
    ) {
        self.id = id
        self.track = track
        self.source = source
        self.streamingQuality = streamingQuality
        self.playlistOrigin = playlistOrigin
    }

    public init(
        track: Track,
        source: QueueItemSource = .continuePlaying,
        streamingQuality: String? = nil,
        playlistOrigin: PlaylistQueueOrigin? = nil
    ) {
        self.init(
            id: UUID().uuidString,
            track: track,
            source: source,
            streamingQuality: streamingQuality,
            playlistOrigin: playlistOrigin
        )
    }

    /// The same queue item holding a refreshed copy of its track.
    func withTrack(_ track: Track, streamingQuality: String?) -> QueueItem {
        QueueItem(id: id, track: track, source: source, streamingQuality: streamingQuality, playlistOrigin: playlistOrigin)
    }
}

// MARK: - Playback Service Protocol

public enum PlaybackScanDirection: Equatable, Sendable {
    case forward
    case backward
}

public protocol PlaybackServiceProtocol: AnyObject {
    /// The current playback snapshot, then each change; views and view models render from it.
    @MainActor func snapshots() -> AsyncStream<PlaybackSnapshot>
    var currentTrack: Track? { get }
    var playbackState: PlaybackState { get }
    var duration: TimeInterval { get }
    var queue: [QueueItem] { get }
    @MainActor var currentQueueIndex: Int { get }
    var isShuffleEnabled: Bool { get }
    var repeatMode: RepeatMode { get }
    var isAutoplayEnabled: Bool { get }
    var currentTimePublisher: AnyPublisher<TimeInterval, Never> { get }
    var currentTimeValue: TimeInterval { get }
    var presentationTimePublisher: AnyPublisher<TimeInterval, Never> { get }
    var presentationTimeValue: TimeInterval { get }
    var bufferedProgressValue: Double { get }
    var bufferedProgressPublisher: AnyPublisher<Double, Never> { get }
    var waveformPublisher: AnyPublisher<[Double], Never> { get }
    /// Aurora's band levels for the audio being heard now, analysed on each call; silent unless a
    /// registered Aurora surface is visible in the foreground.
    @MainActor func currentStereoSpectrumBands() -> StereoSpectrumBands
    func play(track: Track, context: PlaybackStartContext) async
    func play(tracks: [Track], startingAt index: Int, context: PlaybackStartContext) async
    func shufflePlay(tracks: [Track], context: PlaybackStartContext) async
    @MainActor var playbackRequestRevision: UInt64 { get }
    @MainActor var queueStateRevision: Int { get }
    @MainActor @discardableResult func beginPlaybackRequest() -> UInt64
    func shouldConfirmQueueReplacement() -> Bool
    func playQueueIndex(_ index: Int) async
    func pause()
    func resume()
    func retryCurrentTrack() async
    @MainActor func next()
    @MainActor func previous()
    @MainActor @discardableResult func beginScanning(_ direction: PlaybackScanDirection) -> Bool
    @MainActor func endScanning()
    @MainActor func seek(to time: TimeInterval)
    func playNext(_ track: Track)
    func playNext(_ tracks: [Track])
    func playNext(_ tracks: [Track], playlistOrigins: PlaylistQueueOrigins)
    func playLast(_ track: Track)
    func playLast(_ tracks: [Track])
    func playLast(_ tracks: [Track], playlistOrigins: PlaylistQueueOrigins)
    @MainActor func removeFromQueue(at index: Int)
    /// Forgets that `track` came from `origin`'s playlist, on every queue and history item holding that pair.
    @MainActor func clearPlaylistOrigin(_ origin: PlaylistQueueOrigin, for track: Track)
    @MainActor func clearQueue()
    func moveQueueItem(byId itemId: String, from sourceIndex: Int, to destinationIndex: Int, destinationSource: QueueItemSource?)
    func toggleShuffle()
    func cycleRepeatMode()
    func setRepeatMode(_ mode: RepeatMode)
    func toggleAutoplay()
    func toggleSmartMix()
    func enableRadio(tracks: [Track]) async
    func enableRadio(tracks: [Track], context: PlaybackStartContext) async
    func isTrackAutoGenerated(trackId: String) -> Bool
    func playFromHistory(at historyIndex: Int) async
    /// Apply a rating to a track locally (in-memory model, CoreData, Now Playing).
    /// Used by SiriAffinityCoordinator after the server-side rating succeeds.
    func applyRatingLocally(track: Track, rating: Int) async

    /// Register whether the aurora surface `id` is currently onscreen.
    @MainActor func setVisualizationConsumer(_ consumer: VisualizationConsumer, id: UUID, isVisible: Bool)

    /// Returns facts about the payload currently loaded by the audio engine.
    func currentPlaybackFileInfo() -> PlaybackFileInfo?

    // MARK: - Instrumental Mode

    /// Toggle instrumental mode on or off. Requires iOS 16+ / A13+ device.
    func setInstrumentalMode(_ enabled: Bool)

}

public extension PlaybackServiceProtocol {
    @MainActor @discardableResult func beginScanning(_ direction: PlaybackScanDirection) -> Bool { false }
    @MainActor func endScanning() {}

    @MainActor var playbackRequestRevision: UInt64 { 0 }
    @MainActor var queueStateRevision: Int { 0 }
    @MainActor @discardableResult func beginPlaybackRequest() -> UInt64 { playbackRequestRevision }

    func enableRadio(tracks: [Track], context: PlaybackStartContext) async {
        await enableRadio(tracks: tracks)
    }

    /// Test doubles and non-queue-backed playback owners do not need replacement protection.
    func shouldConfirmQueueReplacement() -> Bool {
        false
    }

    func playNext(_ tracks: [Track], playlistOrigins _: PlaylistQueueOrigins) {
        playNext(tracks)
    }

    func playLast(_ tracks: [Track], playlistOrigins _: PlaylistQueueOrigins) {
        playLast(tracks)
    }

    @MainActor func clearPlaylistOrigin(_: PlaylistQueueOrigin, for _: Track) {}

}

struct PlaybackBackgroundTaskOwnership {
    private(set) var generation: UInt64?

    mutating func begin(for generation: UInt64) -> Bool {
        let shouldStartTask = self.generation == nil
        self.generation = generation
        return shouldStartTask
    }

    mutating func end(for generation: UInt64) -> Bool {
        guard self.generation == generation else { return false }
        self.generation = nil
        return true
    }

    mutating func forceEnd() -> Bool {
        guard generation != nil else { return false }
        generation = nil
        return true
    }
}

// MARK: - Playback Service Implementation

@MainActor
public final class PlaybackService: NSObject, PlaybackServiceProtocol {

    static let previousRestartThreshold: TimeInterval = 3
    static let audioCriticalInteractionHoldNs: UInt64 = 3_000_000_000

    /// The one playability answer. The container sets it to the same resolver
    /// the UI uses to grey tracks out, so the two cannot disagree (G17).
    var trackPlayability: ((Track) -> Bool)?

    /// For Smart Shuffle: each of these tracks' copies on other sources, preferred source first, by the track's
    /// `playbackIdentity`, so a song can borrow what a copy knows. The container sets it.
    var smartShuffleTwins: (@Sendable ([Track]) async -> [String: [MergingProjection.TrackCopy]])?

    enum PlaybackPreferenceKey {
        static let shuffleEnabled = "isShuffleEnabled"
        static let repeatMode = "repeatMode"
        static let autoplayEnabled = "isAutoplayEnabled"
        static let smartMixEnabled = "isSmartMixEnabled"
        static let smartMixDisabledForAlbums = "isSmartMixDisabledForAlbums"
        static let smartShuffleEnabled = "isSmartShuffleEnabled"
    }

    // MARK: - Publishers

    /// The one playback value. The properties below read and write it.
    public internal(set) var snapshot = PlaybackSnapshot(
        isShuffleEnabled: UserDefaults.standard.bool(forKey: PlaybackPreferenceKey.shuffleEnabled),
        repeatMode: RepeatMode(rawValue: UserDefaults.standard.integer(forKey: PlaybackPreferenceKey.repeatMode)) ?? .off,
        isAutoplayEnabled: UserDefaults.standard.bool(forKey: PlaybackPreferenceKey.autoplayEnabled),
        isSmartMixEnabled: UserDefaults.standard.bool(forKey: PlaybackPreferenceKey.smartMixEnabled),
        isSmartMixDisabledForAlbums: UserDefaults.standard.object(
            forKey: PlaybackPreferenceKey.smartMixDisabledForAlbums
        ) as? Bool ?? true,
        isSmartShuffleEnabled: UserDefaults.standard.bool(forKey: PlaybackPreferenceKey.smartShuffleEnabled)
    ) {
        didSet {
            if snapshot != oldValue { snapshotBroadcast.send(snapshot) }
        }
    }
    private let snapshotBroadcast = Broadcast<PlaybackSnapshot>()

    public func snapshots() -> AsyncStream<PlaybackSnapshot> {
        snapshotBroadcast.stream(startingWith: snapshot)
    }

    // The sample feeds below (time, buffering, waveform, frequency bands) stay
    // on Combine: they run at 30-60 Hz and views read them with onReceive.

    public internal(set) var currentTrack: Track? {
        get { snapshot.currentTrack }
        set {
            if snapshot.currentTrack?.playbackIdentity != newValue?.playbackIdentity {
                endScanning()
            }
            snapshot.currentTrack = newValue
            // Every path that makes another item current sets its track after its index.
            reconcileItemFailureMarkers()
        }
    }
    public internal(set) var playbackState: PlaybackState {
        get { snapshot.playbackState }
        set {
            let oldValue = snapshot.playbackState
            snapshot.playbackState = newValue
            guard playbackState != oldValue else { return }
            if playbackState != .playing { endScanning() }
            haltWaitsForServer = false
            let trackTitle = currentTrack?.title ?? "nil"
            EnsembleLogger.playback("STATE: \(oldValue) → \(playbackState), track='\(trackTitle)'")
            if case let .failed(message) = playbackState {
                showHaltToast(message)
            } else if case .failed = oldValue {
                dismissFailureToast()
            }
            updateNetworkWorkPressure()
            syncHandoffStateWithPlaybackState()
            refreshPresentationTime()
            // Publish after the caller finishes changing track, position, and command flags.
            DispatchQueue.main.async { [weak self] in self?.updateNowPlayingInfo() }
        }
    }

    var playbackTimelineRevision: UInt64 = 0
    @Published public internal(set) var currentTime: TimeInterval = 0
    @Published public internal(set) var presentationTime: TimeInterval = 0
    @Published public internal(set) var bufferedProgress: Double = 0
    public internal(set) var queue: [QueueItem] {
        get { snapshot.queue }
        set {
            snapshot.queue = newValue
            queueStateRevision &+= 1
        }
    }
    public internal(set) var currentQueueIndex: Int {
        get { snapshot.currentQueueIndex }
        set {
            snapshot.currentQueueIndex = newValue
            queueStateRevision &+= 1
        }
    }
    public internal(set) var queueStateRevision = 0
    public private(set) var playbackRequestRevision: UInt64 = 0

    /// Records start intent before queue preparation can suspend.
    @discardableResult
    public func beginPlaybackRequest() -> UInt64 {
        playbackRequestRevision &+= 1
        return playbackRequestRevision
    }

    func isCurrentPlaybackRequest(_ context: PlaybackStartContext) -> Bool {
        context.request?.isCurrent(playbackRevision: playbackRequestRevision) ?? true
    }
    var hasUserQueueEdits = false
    public internal(set) var isShuffleEnabled: Bool {
        get { snapshot.isShuffleEnabled }
        set { snapshot.isShuffleEnabled = newValue }
    }
    public internal(set) var repeatMode: RepeatMode {
        get { snapshot.repeatMode }
        set { snapshot.repeatMode = newValue }
    }
    @Published public internal(set) var waveformHeights: [Double] = []
    lazy var liveBands = LiveFrequencyBands(feed: liveAudioFeed)

    public internal(set) var isExternalPlaybackActive: Bool {
        get { snapshot.isExternalPlaybackActive }
        set { snapshot.isExternalPlaybackActive = newValue }
    }
    public internal(set) var isAutoplayEnabled: Bool {
        get { snapshot.isAutoplayEnabled }
        set { snapshot.isAutoplayEnabled = newValue }
    }
    public internal(set) var isSmartMixEnabled: Bool {
        get { snapshot.isSmartMixEnabled }
        set { snapshot.isSmartMixEnabled = newValue }
    }
    public internal(set) var isSmartMixDisabledForAlbums: Bool {
        get { snapshot.isSmartMixDisabledForAlbums }
        set { snapshot.isSmartMixDisabledForAlbums = newValue }
    }
    public internal(set) var isSmartShuffleEnabled: Bool {
        get { snapshot.isSmartShuffleEnabled }
        set { snapshot.isSmartShuffleEnabled = newValue }
    }
    /// A Smart Shuffle is still fetching similar songs and may reorder the unplayed queue again.
    public internal(set) var isSmartShuffleRefining: Bool {
        get { snapshot.isSmartShuffleRefining }
        set { snapshot.isSmartShuffleRefining = newValue }
    }
    public internal(set) var isSmartMixTransitionActive: Bool {
        get { snapshot.isSmartMixTransitionActive }
        set { snapshot.isSmartMixTransitionActive = newValue }
    }
    public internal(set) var autoplayTracks: [Track] {
        get { snapshot.autoplayTracks }
        set { snapshot.autoplayTracks = newValue }
    }
    public internal(set) var radioMode: RadioMode {
        get { snapshot.radioMode }
        set { snapshot.radioMode = newValue }
    }
    public internal(set) var recommendationsExhausted: Bool {
        get { snapshot.recommendationsExhausted }
        set { snapshot.recommendationsExhausted = newValue }
    }
    public internal(set) var isInstrumentalModeActive: Bool {
        get { snapshot.isInstrumentalModeActive }
        set { snapshot.isInstrumentalModeActive = newValue }
    }

    public var currentTimePublisher: AnyPublisher<TimeInterval, Never> {
        $currentTime.eraseToAnyPublisher()
    }

    public var currentTimeValue: TimeInterval {
        currentTime
    }

    @MainActor
    public var presentationTimePublisher: AnyPublisher<TimeInterval, Never> {
        $presentationTime.eraseToAnyPublisher()
    }

    public var presentationTimeValue: TimeInterval {
        presentationTime
    }

    public var bufferedProgressValue: Double {
        bufferedProgress
    }

    public var bufferedProgressPublisher: AnyPublisher<Double, Never> {
        $bufferedProgress.eraseToAnyPublisher()
    }

    public var waveformPublisher: AnyPublisher<[Double], Never> {
        $waveformHeights.eraseToAnyPublisher()
    }

    @MainActor
    public func currentStereoSpectrumBands() -> StereoSpectrumBands {
        liveBands.stereoBands()
    }

    /// Returns the duration for the current track.
    /// Prefers the engine's file-level duration (exact PCM frame count) when available,
    /// falling back to Plex catalog metadata.
    public var duration: TimeInterval {
        Self.effectiveDuration(
            metadataDuration: currentTrack?.duration ?? 0,
            itemDuration: audioEngine?.fileDuration
        )
    }

    // MARK: - Private Properties

    /// The unified audio engine for all playback (replaces AVQueuePlayer)
    var audioEngine: AudioPlaybackEngine?
    /// Live output for visualizers. The engine captures into it only while it has readers.
    public let liveAudioFeed = LiveAudioFeed()
    let maxCachedFileURLs = 10
    /// Combine subscription for engine time updates
    var isHandlingQueueExhaustion = false
    /// Set while handleTLSPlaybackFailure is refreshing connection and retrying.
    /// Prevents handleQueueExhausted from racing with the TLS retry path.
    /// Tracks consecutive playback failures to stop rapid retry loops when server is unreachable
    /// The item reached by skipping a failed one; if it fails too, playback halts (G11).
    var failureSkipItemID: String?
    /// The current halt was caused by an unreachable server or network, so a passing health
    /// check may retry it. Any other halt waits for the user. Cleared by any state change.
    var haltWaitsForServer = false
    /// The item a health check already retried; one automatic retry per recovery, until the
    /// retry makes sustained progress or another item becomes current.
    var healthRetriedItemID: String?
    /// Where playback failures are shown; nil in headless contexts.
    let toastCenter: ToastCenter?
    /// The one failure toast on screen; a newer failure replaces it in place.
    var failureToastID: UUID?
    /// The item whose TLS failure already had its one connection refresh.
    var tlsRefreshedItemID: String?
    var networkStateObservation: StreamSubscription?
    var networkPathObservation: StreamSubscription?
    var accountSourcesObservation: StreamSubscription?
    var healthCheckCompletionObservation: StreamSubscription?
    /// Set during queue restoration; cleared after pre-buffer completes or user taps play.
    /// The pre-buffer loads the current track at the current paused playhead.
    var isPreBufferPending = false
    /// Tracks the in-progress pre-buffer task so resume() can await it instead of
    /// starting a redundant transcode download.
    var preBufferTask: Task<Void, Never>?
    var qualityDebounceTask: Task<Void, Never>?
    var gaplessScheduleRequestTask: Task<Void, Never>?
    public var onNetworkWorkPressureChanged: ((Bool) -> Void)?
    var streamingBufferLow = false
    var networkWorkDeferred = false
    var playbackPreparationCount = 0

    func updateNetworkWorkPressure() {
        let deferred = playbackPreparationCount > 0 || playbackState == .loading ||
            ((playbackState == .playing || playbackState == .buffering) && streamingBufferLow)
        guard deferred != networkWorkDeferred else { return }
        networkWorkDeferred = deferred
        Task { @MainActor [weak self] in
            guard let self else { return }
            if self.networkWorkDeferred {
                self.foregroundWorkScheduler?.beginInteraction(.streamingStarved)
            } else {
                self.foregroundWorkScheduler?.endInteraction(.streamingStarved)
            }
        }
        onNetworkWorkPressureChanged?(deferred)
    }

    var audioCriticalInteractionEndTask: Task<Void, Never>?
    var postPlaybackAutoplayRefreshTask: Task<Void, Never>?
    let libraryChanges: LibraryChanges?
    var downloadChangeObserver: StreamSubscription?
    var artworkCacheResetObserver: StreamSubscription?
    var artworkPrefetchTask: Task<Void, Never>?
    var lastObservedNetworkState: NetworkState?
    var stallRecoveryTask: Task<Void, Never>?
    /// The session and item the pending `stallRecoveryTask` was made for.
    var stallRecoveryBinding: RetryBinding?
    /// The recovery window of the current item's stream, which failed once it loaded. It starts at
    /// the first failure and ends once playback advances `streamRecoveryProgressSeconds` past
    /// `fromTime`; reloads inside it are paced from `lastReloadAt`.
    struct StreamRecovery {
        let itemID: String
        var startedAt: TimeInterval
        var fromTime: TimeInterval
        var lastReloadAt: TimeInterval?
    }
    var streamRecovery: StreamRecovery?
    nonisolated static let streamRecoveryProgressSeconds: TimeInterval = 5
    /// The least time between two reload starts, and the least window left for one to start.
    nonisolated static let streamRecoveryMinInterval: TimeInterval = 1
    nonisolated static let streamRecoveryMinRemaining: TimeInterval = 3
    /// The clock and pause the recovery pacing uses; tests replace them.
    var streamRecoveryClock: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    var streamRecoverySleep: (TimeInterval) async throws -> Void = { try await Task.sleep(nanoseconds: UInt64($0 * 1_000_000_000)) }
    /// Tracks the in-progress next()/previous() transition task so it can be
    /// cancelled if the user presses next/previous again before it completes.
    var skipTransitionTask: Task<Void, Never>?
    var handoffCoordinator = PlaybackHandoffCoordinator()
    var handoffSettleTask: Task<Void, Never>?
    // Background task identifier used to keep the app alive during track transitions.
    // Without this, iOS may suspend the app between tracks when no audio is playing.
    #if os(iOS)
        var trackTransitionBackgroundTask: UIBackgroundTaskIdentifier = .invalid
        var trackTransitionBackgroundTaskOwnership = PlaybackBackgroundTaskOwnership()
        var endTransitionLeaseGeneration: UInt64?
    #endif

    /// True while rate-based fast-seeking (long-press skip) is active.
    var presentationRouteKind: PresentationRouteKind = .builtInOrWired
    var effectivePresentationLatency: TimeInterval = 0

    /// Whether AirPlay screen mirroring is active. Set by ExternalDisplaySceneDelegate.
    /// Suppresses AirPlay latency compensation because the mirroring protocol
    /// syncs audio and video together (no separate audio pipeline delay).
    public var isScreenMirroringActive: Bool = false {
        didSet {
            guard oldValue != isScreenMirroringActive else { return }
            EnsembleLogger.debug("[Playback] isScreenMirroringActive=\(isScreenMirroringActive)")
            refreshPresentationLatencyEstimate()
        }
    }

    let syncCoordinator: SyncCoordinator
    let networkMonitor: NetworkMonitor
    let artworkLoader: ArtworkLoaderProtocol
    let downloadManager: DownloadManagerProtocol
    let trackRatingLocalStore: TrackRatingLocalStoring
    let queueStore: PlaybackQueueStore
    let queueController: PlaybackQueueController
    let artifactCache: PlaybackArtifactCache
    let prefetchController: PlaybackPrefetchController
    let smartMixAnalysisService: SmartMixAnalysisService
    let nowPlayingBridge: PlaybackNowPlayingBridge
    let audioSessionCoordinator: PlaybackAudioSessionCoordinator
    let startupCoordinator: PlaybackStartupCoordinator
    let resolvedFileCache: PlaybackResolvedFileCache
    let settingsObserver: PlaybackSettingsObserver
    let reportingController: PlaybackReportingController
    let listeningRecorder: ListeningRecorder?

    /// Clears the listening log and starts it over from now; see `ListeningRecorder.clearHistory()`.
    public func clearListeningHistory() async throws {
        try await listeningRecorder?.clearHistory()
    }
    var systemMediaIntegrationService: SystemMediaIntegrationService?
    weak var foregroundWorkScheduler: ForegroundWorkScheduling?
    var startupRestoreStatus: PlaybackStartupRestoreStatus = .notAttempted

    var mutationCoordinator: MutationCoordinator?
    var originalQueue: [QueueItem] = [] // For shuffle restore
    var lastPlaybackSnapshotTime: TimeInterval = 0

    /// Queue limiting: keep small lookahead of auto-generated next suggestions (5 tracks)
    let maxQueueLookahead = 5 // Max number of future tracks to keep queued
    #if os(iOS) || os(tvOS)
        var appleMusicPlaybackController: AppleMusicPlaybackControlling?
        var appleMusicEngineAdapter: AppleMusicEngineEventAdapter?
    #endif
    #if os(macOS)
        var systemSleepObservers: [NSObjectProtocol] = []
    #endif
    var nativeEngineAdapter: NativePlaybackEngineAdapter?
    // Playback history for "previous" navigation and Save Queue as Playlist
    public internal(set) var playbackHistory: [QueueItem] {
        get { snapshot.history }
        set { snapshot.history = newValue }
    }
    static let maxHistorySize = 1000 // Bounds history when autoplay or a radio runs without end

    var lastRemoteSkipTime: CFTimeInterval = 0 // Debounce for remote command center skip events
    var trackStartWallTime: CFTimeInterval = 0 // Wall-clock time when the current track started playing (for stale seek rejection)
    /// The paused stream cannot continue: its download failed, or the network
    /// changed, while paused. Play restarts it at the same position (G18).
    var pausedStreamNeedsRefresh = false
    /// A shuffle toggle waiting for the current Apple Music item or SmartMix overlap to finish.
    var hasPendingShuffleReorder = false
    /// Fetches the sources' similar songs for a Smart Shuffle and re-chains the unplayed queue with them.
    var smartShuffleRefinement: Task<Void, Never>?
    var isApplyingSmartShuffleRefinement = false
    let smartShuffleNeighbourStore = SmartShuffleNeighbourStore()
    /// A seek made while an item was loading, applied when that item starts.
    var pendingSeek: (itemID: String, time: TimeInterval)?
    /// The current session. See `beginSession()`.
    var sessionGeneration: UInt64 = 0
    /// The one outstanding claim on the queue's pause made by `beginExternalPreview`: who holds it, exactly what
    /// was paused, so `endExternalPreview` resumes only that and nothing newer, and whom to tell when it goes.
    /// Every transport intent (see `releaseExternalPreview`) drops it.
    var externalPreviewPause: (token: UUID, generation: UInt64, trackIdentity: String, onReleased: @MainActor () -> Void)?
    /// True only while `beginExternalPreview` is pausing, so that pause skips the autoplay top-up.
    var isPausingForExternalPreview = false
    var playbackPreparationShouldStart = true
    /// Tracks the reduced-quality notice was shown for this session.
    var reducedQualityNotifiedTrackIDs: Set<String> = []
    var appleMusicQueueMutationGeneration: UInt64 = 0
    /// Timestamps of recent handleQueueExhausted calls for rapid-advance rate limiting
    var queueExhaustedTimestamps: [Date] = []
    lazy var transportCoordinator = PlaybackTransportCoordinator(
        dependencies: .init(
            networkState: { [weak self] in
                await self?.currentTransportNetworkState() ?? .unknown
            },
            preparedLocalPlaybackURL: { path in
                PlaybackLocalFilePolicy.preparedPlaybackURL(forPath: path)
            },
            isClearlyInvalidLocalPayload: { fileURL in
                PlaybackLocalFilePolicy.isClearlyInvalidPayload(fileURL)
            },
            ensureServerConnection: { [weak self] track in
                guard let self else {
                    throw PlaybackError.unknown(NSError(domain: "PlaybackService", code: -1))
                }
                try await self.syncCoordinator.ensureServerConnection(for: track)
            },
            serverFailureMessage: { [weak self] track in
                guard let self else { return nil }
                return await self.syncCoordinator.serverFailureMessage(for: track)
            },
            makeStreamDecision: { [weak self] track, quality, startTime, forceTranscode in
                guard let self else {
                    throw PlaybackError.unknown(NSError(domain: "PlaybackService", code: -1))
                }
                return try await self.syncCoordinator.makeStreamDecision(
                    for: track, quality: quality, startTime: startTime, forceTranscode: forceTranscode
                )
            },
            assembleStreamResolution: { [weak self] track, decision in
                guard let self else {
                    throw PlaybackError.unknown(NSError(domain: "PlaybackService", code: -1))
                }
                return try await self.syncCoordinator.assembleStreamResolution(for: track, from: decision)
            },
            refreshConnection: { [weak self] serverKey in
                guard let self else {
                    throw PlaybackError.unknown(NSError(domain: "PlaybackService", code: -1))
                }
                try await self.syncCoordinator.refreshConnection(forServerKey: serverKey)
            },
            shouldRetryStreamURLRequest: { [weak self] error in
                self?.shouldRetryStreamURLRequest(after: error) ?? false
            },
            mapToPlaybackError: { [weak self] error in
                self?.mapToPlaybackError(error) ?? .unknown(error)
            }
        ),
        isNetworkConstrained: { [weak self] in
            await self?.isTransportNetworkConstrained() ?? false
        },
        artifactCache: artifactCache
    )
    lazy var launchCoordinator = PlaybackLaunchCoordinator(
        dependencies: .init(
            loadAndPlay: { [weak self] source, track, generation, shouldStartPlayback in
                try await self?.loadAndPlaySource(
                    source,
                    track: track,
                    generation: generation,
                    shouldStartPlayback: shouldStartPlayback
                ) ?? false
            },
            seek: { [weak self] time, generation in
                guard let self, generation == self.sessionGeneration else { return false }
                self.seek(to: time)
                return true
            },
            prefetchNext: { [weak self] in
                await self?.prefetchNextItem()
            }
        )
    )

    // MARK: - Initialization

    public convenience init(
        syncCoordinator: SyncCoordinator,
        networkMonitor: NetworkMonitor,
        artworkLoader: ArtworkLoaderProtocol,
        downloadManager: DownloadManagerProtocol,
        trackRatingLocalStore: TrackRatingLocalStoring = TrackRatingLocalStore(coreDataStack: .shared),
        foregroundWorkScheduler: ForegroundWorkScheduling? = nil,
        libraryChanges: LibraryChanges? = nil,
        toastCenter: ToastCenter? = nil,
        listeningHistoryRepository: ListeningHistoryRepositoryProtocol? = nil,
        listeningSync: ListeningSyncService? = nil,
        settingsManager: SettingsManager? = nil
    ) {
        self.init(
            syncCoordinator: syncCoordinator,
            networkMonitor: networkMonitor,
            artworkLoader: artworkLoader,
            downloadManager: downloadManager,
            queueStore: PlaybackQueueStore(),
            trackRatingLocalStore: trackRatingLocalStore,
            foregroundWorkScheduler: foregroundWorkScheduler,
            libraryChanges: libraryChanges,
            toastCenter: toastCenter,
            listeningHistoryRepository: listeningHistoryRepository,
            listeningSync: listeningSync,
            settingsManager: settingsManager
        )
    }

    init(
        syncCoordinator: SyncCoordinator,
        networkMonitor: NetworkMonitor,
        artworkLoader: ArtworkLoaderProtocol,
        downloadManager: DownloadManagerProtocol,
        queueStore: PlaybackQueueStore,
        trackRatingLocalStore: TrackRatingLocalStoring = TrackRatingLocalStore(coreDataStack: .shared),
        foregroundWorkScheduler: ForegroundWorkScheduling? = nil,
        libraryChanges: LibraryChanges? = nil,
        toastCenter: ToastCenter? = nil,
        listeningHistoryRepository: ListeningHistoryRepositoryProtocol? = nil,
        listeningSync: ListeningSyncService? = nil,
        settingsManager: SettingsManager? = nil
    ) {
        self.libraryChanges = libraryChanges
        self.toastCenter = toastCenter
        self.syncCoordinator = syncCoordinator
        self.networkMonitor = networkMonitor
        self.artworkLoader = artworkLoader
        self.downloadManager = downloadManager
        self.trackRatingLocalStore = trackRatingLocalStore
        self.queueStore = queueStore
        self.foregroundWorkScheduler = foregroundWorkScheduler
        queueController = PlaybackQueueController(queueStore: queueStore, maxHistorySize: Self.maxHistorySize)
        artifactCache = .shared
        prefetchController = PlaybackPrefetchController(artifactCache: artifactCache)
        smartMixAnalysisService = SmartMixAnalysisService()
        nowPlayingBridge = PlaybackNowPlayingBridge(artworkLoader: artworkLoader, libraryChanges: libraryChanges)
        #if os(iOS)
        if #available(iOS 26.0, *), let settingsManager {
            nowPlayingBridge.animatedArtworkController = LockScreenAnimatedArtworkController(
                artworkLoader: artworkLoader,
                syncCoordinator: syncCoordinator,
                settingsManager: settingsManager,
                libraryChanges: libraryChanges
            )
        }
        #endif
        audioSessionCoordinator = PlaybackAudioSessionCoordinator()
        startupCoordinator = PlaybackStartupCoordinator()
        resolvedFileCache = PlaybackResolvedFileCache(maxCachedFileURLs: maxCachedFileURLs)
        settingsObserver = PlaybackSettingsObserver()
        reportingController = PlaybackReportingController(syncCoordinator: syncCoordinator)
        listeningRecorder = listeningHistoryRepository.map {
            ListeningRecorder(repository: $0, device: .current(), sync: listeningSync)
        }
        if let listeningRecorder { reportingController.setListeningRecorder(listeningRecorder) }
        super.init()
        setupAudioSession()
        setupRemoteCommands()
        refreshPresentationLatencyEstimate()
        setupNetworkObservation()
        setupSystemSleepObservation()
        setupHealthCheckObservation()
        setupAccountSourcesObservation()
        setupPlaybackSettingsObservation()
        setupDownloadChangeObservation()
        setupArtworkCacheResetObservation()
    }

    deinit {
        // deinit is not main-actor isolated, so it releases the engine and tasks
        // directly instead of running cleanup().
        audioEngine?.stop()
        stallRecoveryTask?.cancel()
        handoffSettleTask?.cancel()
        audioSessionCoordinator.stopObserving()
        accountSourcesObservation?.cancel()
        accountSourcesObservation = nil
        qualityDebounceTask?.cancel()
        qualityDebounceTask = nil
        gaplessScheduleRequestTask?.cancel()
        gaplessScheduleRequestTask = nil
        downloadChangeObserver?.cancel()
        downloadChangeObserver = nil
        artworkCacheResetObserver?.cancel()
        artworkCacheResetObserver = nil
        artworkPrefetchTask?.cancel()
        artworkPrefetchTask = nil
        settingsObserver.stop()
    }

    /// Wire the mutation coordinator after init to avoid circular DI dependencies
    public func setMutationCoordinator(_ coordinator: MutationCoordinator) {
        mutationCoordinator = coordinator
        reportingController.setMutationCoordinator(coordinator)
    }

    public func setSystemMediaIntegrationService(_ service: SystemMediaIntegrationService) {
        systemMediaIntegrationService = service
    }

    func setupPlayer() {
        let engine = AudioPlaybackEngine()
        do {
            try engine.setup()
        } catch {
            EnsembleLogger.playback("ENGINE: setup failed -- \(error.localizedDescription)")
            return
        }

        let adapter = NativePlaybackEngineAdapter(engine: engine)
        adapter.onEvent = { [weak self] envelope in
            MainActor.assumeIsolated { self?.handleEngineEvent(envelope) }
        }
        nativeEngineAdapter = adapter

        // Native-only side channels: network pressure and completed stream files.
        engine.onStreamingBufferPressureChanged = { [weak self] low in
            guard let self else { return }
            self.streamingBufferLow = low
            self.updateNetworkWorkPressure()
        }
        engine.onStreamingFileComplete = { [weak self] fileURL, key, _, _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.cacheFileURL(fileURL, for: key.trackIdentity)
                self.cleanupStreamCacheFiles()
            }
        }

        engine.onStreamingPipelineCreated = { [weak self] pipeline, metadata in
            self?.transportCoordinator.registerDirectDownload(pipeline, metadata: metadata)
            pipeline.onDamageFound = { [weak self] error in
                PlaybackJourneyLogger.mark("originalFlagged", trackId: metadata.trackId, detail: error.localizedDescription)
                self?.transportCoordinator.markOriginalDamaged(trackId: metadata.trackId)
            }
        }
        // A prefetch deferred behind a direct download is re-evaluated from the queue as it ends.
        transportCoordinator.onDirectDownloadEnded = { [weak self] in
            Task { await self?.prefetchNextItem() }
        }

        liveAudioFeed.onCaptureChanged = { [weak self] isCapturing in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.audioEngine?.setLiveAudioFeed(isCapturing ? self.liveAudioFeed : nil)
            }
        }
        if liveAudioFeed.isCapturing {
            engine.setLiveAudioFeed(liveAudioFeed)
        }

        audioEngine = engine
    }

    // MARK: - Network and Source Observation

    /// Set up network state observation to handle network transitions during playback
    func setupNetworkObservation() {
        // Access the publisher on MainActor since NetworkMonitor is @MainActor isolated
        Task { @MainActor [weak self] in
            guard let self = self else { return }
            self.lastObservedNetworkState = self.networkMonitor.networkState
            // Adaptive buffering removed — engine plays from local files
            self.networkStateObservation = self.networkMonitor.snapshots().dropFirst().observe(self) { service, snapshot in
                let previousState = service.lastObservedNetworkState
                service.lastObservedNetworkState = snapshot.state
                Task { await service.handleNetworkStateTransition(from: previousState, to: snapshot.state) }
            }
            self.networkPathObservation = self.networkMonitor.pathChanges().observe(self) { service, _ in
                service.audioEngine?.networkPathChanged()
            }
        }
    }

    /// Subscribe to health check completions from SyncCoordinator.
    /// When health checks complete, connection URLs may have changed - rebuild queue with fresh URLs.
    func setupHealthCheckObservation() {
        Task { @MainActor [weak self] in
            guard let self = self else { return }
            // The first completion seen is the one in place (or the launch check); skip it.
            self.healthCheckCompletionObservation = self.syncCoordinator.snapshots()
                .map(\.lastHealthCheckCompletion)
                .removeDuplicates()
                .compactMap { $0 }
                .dropFirst()
                .observe(self) { service, _ in
                    Task { await service.handleHealthCheckCompletion() }
                }
        }
    }

    /// Called when SyncCoordinator completes health checks.
    /// Auto-resumes playback if it was previously failed due to server unavailability.
    /// Also triggers pre-buffering of restored tracks once a server is confirmed reachable.
    /// Does NOT rebuild the prefetch queue — proactively destroying prefetched items
    /// on every health check breaks gapless playback. Stale URLs (rare) are handled
    /// reactively by the network transition handler and error recovery paths.
    @MainActor
    func handleHealthCheckCompletion() async {
        guard !queue.isEmpty else { return }

        // Defer pre-buffer for restored streaming tracks by 3s so the critical
        // launch path (health checks, UI rendering, sync) has time to complete.
        // If the user taps play before the timer fires, resume() handles it
        // directly and clears isPreBufferPending, so the deferred task no-ops.
        if isPreBufferPending, currentTrack?.isAppleMusic != true {
            EnsembleLogger.debug("🏥 Health check complete — deferring pre-buffer by 3s")
            preBufferTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                // preBufferRestoredTrack guards on isPreBufferPending,
                // playbackState == .paused, and player?.currentItem == nil —
                // so it safely no-ops if the user already started playing.
                await self?.preBufferRestoredTrack()
                self?.preBufferTask = nil
            }
            return
        }

        // Auto-resume: if playback halted because a server was unreachable, retry once
        // the check has found the current track's server available again.
        if case .failed = playbackState, haltWaitsForServer,
           currentTrack?.localFilePath == nil,
           let source = MediaSourceIdentity.parse(currentTrack?.sourceCompositeKey),
           syncCoordinator.serverHealthChecker
               .getServerState(accountId: source.accountId, serverId: source.serverId).isAvailable
        {
            EnsembleLogger.debug("🏥 Health check complete while in failed state — attempting auto-resume")
            // An automatic retry is not a new listen: if it fails, the item halts again (G11).
            failureSkipItemID = currentQueueItemID
            healthRetriedItemID = currentQueueItemID
            await retryCurrentTrack(
                forceConnectionRefresh: false,
                reason: "health-check-recovery",
                shouldStartPlayback: playbackPreparationShouldStart
            )
            return
        }
    }

    /// Keep queue/current playback aligned with currently enabled sources.
    func setupAccountSourcesObservation() {
        Task { @MainActor [weak self] in
            guard let self = self else { return }
            self.accountSourcesObservation = self.syncCoordinator.accountManager.sourceConfigurations().observe(self) { service, configuration in
                Task { await service.handleAccountSourcesChanged(configuration: configuration) }
            }
        }
    }

    // MARK: - Settings, Download, and Artwork Observation

    /// Observe playback settings through a key-filtering helper so unrelated
    /// UserDefaults writes do not schedule unnecessary playback work.
    func setupPlaybackSettingsObservation() {
        settingsObserver.start(
            streamingQualityChanged: { [weak self] newQuality in
                self?.handleStreamingQualityChanged(newQuality)
            }
        )
    }

    /// When a download completes (or is removed), update matching queue items
    /// so they reflect the current localFilePath (downloaded vs streaming).
    func setupDownloadChangeObservation() {
        downloadChangeObserver = libraryChanges?.events([.downloadsChanged])
            .debounce(for: .milliseconds(500))
            .observe(self) { service, _ in
                Task { await service.refreshQueueDownloadState() }
            }
    }

    func setupArtworkCacheResetObservation() {
        artworkCacheResetObserver = libraryChanges?.events([.artworkCachesCleared]).observe(self) { service, _ in
            service.artworkPrefetchTask?.cancel()
            service.artworkPrefetchTask = nil
        }
    }

    // MARK: - Teardown

    func cleanup() {
        handoffSettleTask?.cancel()
        handoffSettleTask = nil

        // Stop and release engine
        audioEngine?.stop()
        audioEngine = nil
        nativeEngineAdapter = nil
        isSmartMixTransitionActive = false

        // Clear caches
        _ = resolvedFileCache.clear()
        transportCoordinator.clear(removeDecisions: true)

        // Cancel stall recovery
        stallRecoveryTask?.cancel()
        stallRecoveryTask = nil

        gaplessScheduleRequestTask?.cancel()
        gaplessScheduleRequestTask = nil
        audioCriticalInteractionEndTask?.cancel()
        audioCriticalInteractionEndTask = nil
        postPlaybackAutoplayRefreshTask?.cancel()
        postPlaybackAutoplayRefreshTask = nil
        cancelNowPlayingArtworkLoad(clearArtwork: true)

        bufferedProgress = 0
    }

}
