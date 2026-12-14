import AsyncAlgorithms
import Combine
import EnsembleCloud
import EnsembleSupport
import Foundation
import SwiftUI

public enum NowPlayingDrawer: String, CaseIterable, Sendable {
    case queue, lyrics, info

    public var title: String {
        switch self {
        case .queue: return "Queue"
        case .lyrics: return "Lyrics"
        case .info: return "Info"
        }
    }

    public init?(_ page: NowPlayingAutomationRequest.Page) {
        switch page {
        case .queue: self = .queue
        case .lyrics: self = .lyrics
        case .info: self = .info
        case .controls: return nil
        }
    }
}

public struct NowPlayingDrawerPull: Equatable, Sendable {
    public let drawer: NowPlayingDrawer
    public let progress: Double
}

public struct PlaylistServerOption: Identifiable, Equatable {
    public let id: String // playlist-scope source key, such as plex:account:server or appleMusic:device
    public let name: String

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }
}

public struct LastPlaylistTarget: Equatable, Sendable, Codable {
    public let id: String
    public let title: String
    public let sourceCompositeKey: String?

    /// A Shared Playlist target is kept as pins keep one: its row ID and no source key.
    public var cloudPlaylistID: CloudPlaylistID? {
        sourceCompositeKey == nil ? Playlist(id: id, key: Playlist.cloudPlaylistKey, title: title).cloudPlaylistID : nil
    }
}

public enum PlaylistActionError: LocalizedError {
    case operationInProgress

    public var errorDescription: String? {
        switch self {
        case .operationInProgress:
            return "A playlist update is already in progress. Please wait."
        }
    }
}

@MainActor
@Observable
public final class NowPlayingViewModel {
    public private(set) var currentTrack: Track? {
        didSet { handleCurrentTrackSet() }
    }
    public private(set) var playbackState: PlaybackState = .stopped {
        didSet { playbackProjection.updatePlaybackState(playbackState) }
    }
    public private(set) var duration: TimeInterval = 0
    public private(set) var isShuffleEnabled = false {
        didSet { playbackProjection.updateShuffle(isShuffleEnabled) }
    }
    public private(set) var repeatMode: RepeatMode = .off {
        didSet { playbackProjection.updateRepeatMode(repeatMode) }
    }
    // waveformHeights uses CurrentValueSubject to avoid firing objectWillChange
    // at ~10Hz — only ControlsCard needs this, not all 4 NP cards.
    private let _waveformHeights = CurrentValueSubject<[Double], Never>([])
    public var waveformHeights: [Double] {
        get { _waveformHeights.value }
        set { _waveformHeights.send(newValue) }
    }

    /// Playback progress is high-frequency like waveform heights. The published
    /// stream is forwarded through playbackProjection so Now Playing surfaces share
    /// one progress subject instead of duplicating every display tick.
    public var progressPublisher: AnyPublisher<Double, Never> {
        playbackProjection.progressPublisher
    }

    public var currentRating: MediaRating = .unrated {
        didSet { ratingProjection.updateCurrentRating(currentRating) }
    }
    public private(set) var isAutoplayEnabled = false {
        didSet { queueProjection.updateAutoplayEnabled(isAutoplayEnabled) }
    }
    public private(set) var isSmartMixEnabled = false {
        didSet { queueProjection.updateSmartMixEnabled(isSmartMixEnabled) }
    }
    public private(set) var autoplayTracks: [Track] = []
    public private(set) var radioMode: RadioMode = .off
    public private(set) var recommendationsExhausted = false {
        didSet { queueProjection.updateRecommendationsExhausted(recommendationsExhausted) }
    }
    public var showHistory: Bool = false {
        didSet { queueProjection.updateShowHistory(showHistory) }
    }
    public private(set) var drawer: NowPlayingDrawer?
    public private(set) var drawerPull: NowPlayingDrawerPull?

    public func setDrawer(_ drawer: NowPlayingDrawer?) {
        drawerPull = nil
        self.drawer = drawer
    }

    public func updateDrawerPull(for drawer: NowPlayingDrawer, progress: Double) {
        guard drawer != self.drawer, progress.isFinite else { return }
        drawerPull = NowPlayingDrawerPull(drawer: drawer, progress: min(max(progress, 0), 1))
    }

    public func finishDrawerPull(open: Bool) {
        if open, let drawerPull { drawer = drawerPull.drawer }
        drawerPull = nil
    }

    public private(set) var isPlaylistMutationInProgress = false
    public private(set) var isQueueReplacementConfirmationPresented = false
    public var lastPlaylistTarget: LastPlaylistTarget?

    private var optimisticTrackRatingsByIdentity: [String: Int] = [:] {
        didSet { ratingProjection.updateDisplayRatings(optimisticTrackRatingsByIdentity) }
    }
    private var optimisticTrackFavoritesByIdentity: [String: Bool] = [:]
    private var acceptedSourceLibraryCatalogIDs = Set<String>()
    private var sourceLibraryCatalogIDsInFlight = Set<String>()
    private var playlistRemovalsInFlight = Set<String>()
    /// Mirrors TrackAvailabilityResolver generation to drive isCurrentTrackPlayable re-evaluation
    private var availabilityGeneration: UInt64 = 0 {
        didSet { publishCurrentTrackAvailability() }
    }

    // Lyrics state driven by LyricsService
    public private(set) var lyricsState: LyricsState = .notAvailable {
        didSet { lyricsProjection.updateLyricsState(lyricsState) }
    }
    public private(set) var lyricsSource: LyricsSource = .none {
        didSet { lyricsProjection.updateLyricsSource(lyricsSource) }
    }
    // High-frequency lyrics properties use CurrentValueSubject to avoid firing
    // objectWillChange every ~0.5s — only LyricsCard needs these, not all 4 NP cards.
    private let _currentLyricsLineIndex = CurrentValueSubject<Int?, Never>(nil)
    public var currentLyricsLineIndex: Int? {
        get { _currentLyricsLineIndex.value }
        set {
            _currentLyricsLineIndex.send(newValue)
            lyricsProjection.updateCurrentLyricsLineIndex(newValue)
        }
    }

    public var currentLyricsLineIndexPublisher: AnyPublisher<Int?, Never> {
        _currentLyricsLineIndex.eraseToAnyPublisher()
    }

    // Scroll target looks ahead so lyrics anticipate the vocals
    private let _lyricsScrollTargetIndex = CurrentValueSubject<Int?, Never>(nil)
    public var lyricsScrollTargetIndex: Int? {
        get { _lyricsScrollTargetIndex.value }
        set {
            _lyricsScrollTargetIndex.send(newValue)
            lyricsProjection.updateLyricsScrollTargetIndex(newValue)
        }
    }

    public var lyricsScrollTargetIndexPublisher: AnyPublisher<Int?, Never> {
        _lyricsScrollTargetIndex.eraseToAnyPublisher()
    }

    // Progress through an instrumental gap (0.0 to 1.0), nil when not in a gap
    private let _instrumentalProgress = CurrentValueSubject<Double?, Never>(nil)
    public var instrumentalProgress: Double? {
        get { _instrumentalProgress.value }
        set {
            _instrumentalProgress.send(newValue)
            lyricsProjection.updateInstrumentalProgress(newValue)
        }
    }

    public var instrumentalProgressPublisher: AnyPublisher<Double?, Never> {
        _instrumentalProgress.eraseToAnyPublisher()
    }

    /// Pre-computed set of line indices that have an instrumental gap AFTER them
    public private(set) var instrumentalGapAfterIndices: Set<Int> = [] {
        didSet { lyricsProjection.updateInstrumentalGapAfterIndices(instrumentalGapAfterIndices) }
    }
    /// Whether there's an instrumental gap before the first lyric
    public private(set) var hasIntroInstrumentalGap: Bool = false {
        didSet { lyricsProjection.updateHasIntroInstrumentalGap(hasIntroInstrumentalGap) }
    }
    /// Whether there's an instrumental gap after the last lyric (outro)
    public private(set) var hasOutroInstrumentalGap: Bool = false {
        didSet { lyricsProjection.updateHasOutroInstrumentalGap(hasOutroInstrumentalGap) }
    }

    // Instrumental mode (vocal attenuation)
    public private(set) var isInstrumentalModeActive: Bool = false {
        didSet { lyricsProjection.updateInstrumentalModeActive(isInstrumentalModeActive) }
    }
    public let isInstrumentalModeSupported: Bool = InstrumentalModeCapability.isSupported
    public private(set) var hasChordLyrics: Bool = false {
        didSet { lyricsProjection.updateHasChordLyrics(hasChordLyrics) }
    }
    public private(set) var isChordModeEnabled: Bool = false {
        didSet { lyricsProjection.updateChordModeEnabled(isChordModeEnabled) }
    }
    public private(set) var isDisplayingChordLyrics: Bool = false {
        didSet { lyricsProjection.updateDisplayingChordLyrics(isDisplayingChordLyrics) }
    }

    private let playbackService: PlaybackServiceProtocol
    private let syncCoordinator: SyncCoordinator
    private let libraryRepository: LibraryRepositoryProtocol
    private let navigationCoordinator: NavigationCoordinator
    private let toastCenter: ToastCenter
    private let mutationCoordinator: MutationCoordinator
    private let trackRatingLocalStore: TrackRatingLocalStoring
    private let playlistActionService = PlaylistActionService()
    private let trackAvailabilityResolver: TrackAvailabilityResolver
    private let lyricsService: LyricsService
    private let artworkLoader: ArtworkLoaderProtocol
    private let foregroundWorkScheduler: ForegroundWorkScheduling
    private let hiddenMediaStore: HiddenMediaStore
    private var cancellables = Set<AnyCancellable>()
    @ObservationIgnored private var subscriptions: [StreamSubscription] = []
    private var isStarted = false
    private var currentQueueIdentity: [String]?
    private var hiddenPlaybackScopeDepth = 0

    public let playbackProjection = NowPlayingPlaybackProjection()
    public let queueProjection = NowPlayingQueueProjection()
    public let artworkProjection = NowPlayingArtworkProjection()
    public let lyricsProjection: NowPlayingLyricsProjection
    public let ratingProjection = NowPlayingRatingProjection()

    // Artwork loading state
    private var artworkLoadTask: Task<Void, Never>?
    private var backdropPreparationTask: Task<Void, Never>?
    @ObservationIgnored private let artistBackdrops: NSCache<NSArray, ArtistBackdrop> = {
        let cache = NSCache<NSArray, ArtistBackdrop>()
        cache.countLimit = 128
        return cache
    }()
    private var currentTrackMetadataRefreshTask: Task<Void, Never>?
    private var currentLoadTrackIdentity: String?

    // Track if we're currently updating the rating to prevent overwriting
    @ObservationIgnored private let trackRatingChanges = LatestChangeQueue<Int>()
    @ObservationIgnored private var lastPlaybackTrack: Track?
    private var pendingQueueReplacement: (action: QueueReplacementAction, onConfirmed: (() -> Task<Void, Never>?)?)?
    var isArtworkLoadingEnabledForTesting = true
    var trackRatingMutationHandlerForTesting: ((Track, Int?) async throws -> Void)?
    var trackRatingStoreHandlerForTesting: ((Track, Int) async throws -> Void)?

    @ObservationIgnored private let libraryChanges: LibraryChanges?
    @ObservationIgnored private let cloudPlaylistService: CloudPlaylistService?
    @ObservationIgnored private var startedSharedPlaylist:
        (target: CloudPlaylistService.PersonalTarget, request: PlaybackStartContext.Request)?

    public init(
        playbackService: PlaybackServiceProtocol,
        syncCoordinator: SyncCoordinator,
        libraryRepository: LibraryRepositoryProtocol,
        navigationCoordinator: NavigationCoordinator,
        toastCenter: ToastCenter,
        mutationCoordinator: MutationCoordinator,
        trackRatingLocalStore: TrackRatingLocalStoring = TrackRatingLocalStore(coreDataStack: .shared),
        trackAvailabilityResolver: TrackAvailabilityResolver,
        lyricsService: LyricsService,
        artworkLoader: ArtworkLoaderProtocol,
        foregroundWorkScheduler: ForegroundWorkScheduling,
        hiddenMediaStore: HiddenMediaStore? = nil,
        libraryChanges: LibraryChanges? = nil,
        cloudPlaylistService: CloudPlaylistService? = nil
    ) {
        self.libraryChanges = libraryChanges
        self.cloudPlaylistService = cloudPlaylistService
        self.playbackService = playbackService
        self.syncCoordinator = syncCoordinator
        self.libraryRepository = libraryRepository
        self.navigationCoordinator = navigationCoordinator
        self.toastCenter = toastCenter
        self.mutationCoordinator = mutationCoordinator
        self.trackRatingLocalStore = trackRatingLocalStore
        self.trackAvailabilityResolver = trackAvailabilityResolver
        self.lyricsService = lyricsService
        self.artworkLoader = artworkLoader
        self.foregroundWorkScheduler = foregroundWorkScheduler
        self.hiddenMediaStore = hiddenMediaStore ?? .shared
        lyricsProjection = NowPlayingLyricsProjection(isInstrumentalModeSupported: InstrumentalModeCapability.isSupported)
        lastPlaylistTarget = syncCoordinator.lastPlaylistTarget
    }

    /// Starts playback, lyrics, availability, and artwork observation and
    /// projects the current values. Scene owners call it right after building
    /// the model so the first frame is complete. Safe to call again.
    public func start() {
        guard !isStarted else { return }
        isStarted = true
        queueProjection.bind(to: playbackService)
        syncProjections()
        handleCurrentTrackSet()

        // One subscription to the playback snapshot; each field updates only when it changes.
        subscriptions.append(playbackService.snapshots().observe(self) { model, snapshot in
                model.setIfChanged(\.currentTrack, snapshot.currentTrack)
                model.showPlaybackRatingIfChanged(snapshot.currentTrack)
                model.setIfChanged(\.playbackState, snapshot.playbackState)
                model.recordSharedPlaylistPlayIfStarted(snapshot.playbackState)
                // Queue changes also reset chord presentation after the active queue is replaced.
                // The queue projection independently owns the UI-facing values.
                model.resetChordModeIfQueueRebuilt(snapshot.queue)
                model.setIfChanged(\.isShuffleEnabled, snapshot.isShuffleEnabled)
                model.setIfChanged(\.repeatMode, snapshot.repeatMode)
                model.setIfChanged(\.isAutoplayEnabled, snapshot.isAutoplayEnabled)
                model.setIfChanged(\.isSmartMixEnabled, snapshot.isSmartMixEnabled)
                model.playbackProjection.updateSmartMixTransitionActive(snapshot.isSmartMixTransitionActive)
                model.playbackProjection.updateScanStatus(snapshot.scanStatus)
                model.setIfChanged(\.autoplayTracks, snapshot.autoplayTracks)
                model.setIfChanged(\.radioMode, snapshot.radioMode)
                model.setIfChanged(\.recommendationsExhausted, snapshot.recommendationsExhausted)
                model.setIfChanged(\.isInstrumentalModeActive, snapshot.isInstrumentalModeActive)
        })

        playbackService.waveformPublisher
            .receive(on: DispatchQueue.main)
            .sink { [weak self] heights in
                guard let self else { return }
                if self.waveformHeights != heights {
                    self.waveformHeights = heights
                }
                self.playbackProjection.updateWaveformHeights(heights)
            }
            .store(in: &cancellables)

        subscriptions.append(syncCoordinator.snapshots().map(\.lastPlaylistTarget).removeDuplicates().observe(self) { model, target in
            model.setIfChanged(\.lastPlaylistTarget, target)
        })

        if let libraryChanges {
            subscriptions.append(libraryChanges.events([.artworkCachesCleared]).observe(self) { model, _ in
                model.artworkLoadTask?.cancel()
                    model.backdropPreparationTask?.cancel()
                model.artworkProjection.clear(track: model.currentTrack)
                if let currentTrack = model.currentTrack, model.isArtworkLoadingEnabledForTesting {
                    model.loadArtworkImage(for: currentTrack)
                }
            })
        }

        // Keep duration synchronized with AVPlayer's effective item duration as playback advances.
        playbackService.currentTimePublisher
            .receive(on: DispatchQueue.main)
            .sink { [weak self] currentTime in
                guard let self else { return }
                let latestDuration = self.playbackService.duration
                guard latestDuration.isFinite else { return }
                let currentDuration = self.duration
                let displayDuration: TimeInterval
                if abs(currentDuration - latestDuration) > 0.05 {
                    self.duration = latestDuration
                    displayDuration = max(0, latestDuration)
                } else {
                    displayDuration = max(0, max(currentDuration, latestDuration))
                }
                self.publishPlaybackProjectionSnapshot(
                    currentTime: currentTime,
                    displayDuration: displayDuration,
                    bufferedProgress: self.playbackService.bufferedProgressValue
                )
            }
            .store(in: &cancellables)

        playbackService.bufferedProgressPublisher
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.publishPlaybackProjectionSnapshot()
            }
            .store(in: &cancellables)

        // Forward availability generation so isCurrentTrackPlayable re-evaluates
        // when server connectivity changes (e.g. health check completes after restore)
        subscriptions.append(trackAvailabilityResolver.availabilityGenerations().observe(self) { model, value in
            model.availabilityGeneration = value
        })

        // Pipe lyrics state from service to view model
        subscriptions.append(lyricsService.snapshots().map(\.currentLyrics).removeDuplicates().observe(self) { model, state in
                model.lyricsState = state
                // Reset line index when lyrics change
                model.currentLyricsLineIndex = nil
                model.lyricsScrollTargetIndex = nil
                model.instrumentalProgress = nil
                // Pre-compute gap positions for persistent instrumental indicators
                if case let .available(lyrics) = state {
                    EnsembleLogger.debug("Lyrics: typicalVocalDuration=\(String(format: "%.2f", lyrics.typicalVocalDuration))s, instrumentalGapThreshold=\(String(format: "%.1f", lyrics.instrumentalGapThreshold))s")
                    model.computeInstrumentalGapPositions(lyrics: lyrics)

                    // If we're already mid-track (e.g. app restored from background),
                    // immediately compute the active line so lyrics start at the right position.
                    // Uses a short delay to let the player report real time after startup.
                    if lyrics.isTimed {
                        model.applyLyricsPosition(lyrics: lyrics, time: model.playbackService.presentationTimeValue)
                        // Retry shortly after in case the player hasn't reported real time yet
                        Task { [weak model] in
                            try? await Task.sleep(nanoseconds: 500_000_000)
                            guard let model, case let .available(lyrics) = model.lyricsState else { return }
                            model.applyLyricsPosition(lyrics: lyrics, time: model.playbackService.presentationTimeValue)
                        }
                    }
                } else {
                    model.instrumentalGapAfterIndices = []
                    model.hasIntroInstrumentalGap = false
                    model.hasOutroInstrumentalGap = false
                }
        })

        // Pipe lyrics source and chord state from service to view model
        subscriptions.append(lyricsService.snapshots().observe(self) { model, lyrics in
            model.setIfChanged(\.lyricsSource, lyrics.currentLyricsSource)
            model.setIfChanged(\.hasChordLyrics, lyrics.hasChordLyricsForCurrentTrack)
            model.setIfChanged(\.isDisplayingChordLyrics, lyrics.isDisplayingChordLyrics)
        })

        // Track active lyrics line based on playback time.
        // Uses slight anticipation so lyrics appear just before the vocal.
        playbackService.presentationTimePublisher
            .receive(on: DispatchQueue.main)
            .sink { [weak self] time in
                guard let self else { return }
                guard case let .available(lyrics) = self.lyricsState, lyrics.isTimed else { return }
                self.applyLyricsPosition(lyrics: lyrics, time: time)
            }
            .store(in: &cancellables)
    }

    /// The rating follows the track at once; projection, artwork, and lyrics
    /// updates run on the next main-queue turn, after the whole playback
    /// snapshot has been applied.
    private func handleCurrentTrackSet() {
        guard isStarted else { return }
        let track = currentTrack
        currentRating = track.map(trackRating) ?? .unrated
        DispatchQueue.main.async { [weak self] in
            self?.applyCurrentTrack(track)
        }
    }

    private func applyCurrentTrack(_ track: Track?) {
        refreshCurrentTrackMetadataIfNeeded(track)
        playbackProjection.updateCurrentTrack(track)
        ratingProjection.updateCurrentTrack(
            track,
            displayRating: track.map { trackDisplayRating(for: $0) }
        )
        duration = track == nil ? 0 : playbackService.duration
        publishPlaybackProjectionSnapshot()
        publishCurrentTrackAvailability()

        // Load artwork for the new track.
        if !isArtworkLoadingEnabledForTesting {
            artworkLoadTask?.cancel()
            artworkProjection.clear(track: track)
        } else if let track {
            loadArtworkImage(for: track)
        } else {
            artworkLoadTask?.cancel()
            backdropPreparationTask?.cancel()
            currentLoadTrackIdentity = nil
            artworkProjection.clear()
        }

        // Load lyrics for the new track.
        if let track {
            lyricsService.loadLyrics(for: track)
        } else {
            lyricsService.clearLyrics()
            currentLyricsLineIndex = nil
            lyricsScrollTargetIndex = nil
            instrumentalProgress = nil
        }
    }

    /// Projects the current values, as the old subscriptions did on attach.
    private func syncProjections() {
        playbackProjection.updatePlaybackState(playbackState)
        playbackProjection.updateShuffle(isShuffleEnabled)
        playbackProjection.updateRepeatMode(repeatMode)
        queueProjection.updateShowHistory(showHistory)
        queueProjection.updateAutoplayEnabled(isAutoplayEnabled)
        queueProjection.updateSmartMixEnabled(isSmartMixEnabled)
        queueProjection.updateRecommendationsExhausted(recommendationsExhausted)
        ratingProjection.updateCurrentRating(currentRating)
        ratingProjection.updateDisplayRatings(optimisticTrackRatingsByIdentity)
        lyricsProjection.updateLyricsState(lyricsState)
        lyricsProjection.updateLyricsSource(lyricsSource)
        lyricsProjection.updateInstrumentalGapAfterIndices(instrumentalGapAfterIndices)
        lyricsProjection.updateHasIntroInstrumentalGap(hasIntroInstrumentalGap)
        lyricsProjection.updateHasOutroInstrumentalGap(hasOutroInstrumentalGap)
        lyricsProjection.updateInstrumentalModeActive(isInstrumentalModeActive)
        lyricsProjection.updateHasChordLyrics(hasChordLyrics)
        lyricsProjection.updateChordModeEnabled(isChordModeEnabled)
        lyricsProjection.updateDisplayingChordLyrics(isDisplayingChordLyrics)
    }

    private func setIfChanged<Value: Equatable>(
        _ keyPath: ReferenceWritableKeyPath<NowPlayingViewModel, Value>,
        _ newValue: Value
    ) {
        guard self[keyPath: keyPath] != newValue else { return }
        self[keyPath: keyPath] = newValue
    }

    private func publishPlaybackProjectionSnapshot() {
        let liveDuration = playbackService.duration
        guard liveDuration.isFinite else { return }
        publishPlaybackProjectionSnapshot(
            currentTime: playbackService.currentTimeValue,
            displayDuration: max(0, max(duration, liveDuration)),
            bufferedProgress: playbackService.bufferedProgressValue
        )
    }

    private func publishPlaybackProjectionSnapshot(
        currentTime latestCurrentTime: TimeInterval,
        displayDuration: TimeInterval,
        bufferedProgress latestBufferedProgress: Double
    ) {
        guard latestCurrentTime.isFinite, displayDuration.isFinite, latestBufferedProgress.isFinite else { return }
        let boundedDuration = max(0, displayDuration)
        let latestProgress = boundedDuration > 0
            ? max(0, min(1, latestCurrentTime / boundedDuration))
            : 0

        playbackProjection.updateDuration(boundedDuration)
        playbackProjection.updateProgress(
            latestProgress,
            bufferedProgress: max(0, min(1, latestBufferedProgress)),
            currentTime: latestCurrentTime
        )
    }

    private func publishCurrentTrackAvailability() {
        playbackProjection.updatePlaybackAvailability(currentTrackAvailability)
    }

    // MARK: - Lyrics Helpers

    /// Anticipation offset (seconds) — lyrics scroll/highlight slightly before the vocal.
    /// Kept small (0.15s) so it feels natural without being noticeably ahead during seeks.
    private static let lyricsAnticipation: TimeInterval = 0.15

    /// Core lyrics position computation. Shared between the periodic time subscriber
    /// and mid-track restore. Determines highlight, scroll target, and instrumental progress.
    private func applyLyricsPosition(lyrics: ParsedLyrics, time: TimeInterval) {
        let anticipatedTime = time + Self.lyricsAnticipation
        let activeIndex = lyrics.activeLineIndex(at: anticipatedTime)

        // Compute instrumental progress — determines whether a gap is active
        let progress = Self.computeInstrumentalProgress(
            lyrics: lyrics, activeIndex: activeIndex,
            currentTime: anticipatedTime, trackDuration: duration
        )

        // Keep the lyric line highlighted for its typical vocal duration,
        // then de-highlight and let the dots take over as the "active" element
        let elapsedSinceLine: TimeInterval
        if let activeIndex, let ts = lyrics.lines[activeIndex].timestamp {
            elapsedSinceLine = anticipatedTime - ts
        } else {
            elapsedSinceLine = 0
        }
        let newLineIndex: Int?
        if progress != nil, elapsedSinceLine > lyrics.typicalVocalDuration {
            newLineIndex = nil
        } else {
            newLineIndex = activeIndex
        }

        // Skip assignment if nothing changed — avoids firing for 3 properties
        // every 0.5s when the active line hasn't changed
        if newLineIndex == currentLyricsLineIndex,
           progress == instrumentalProgress,
           activeIndex == lyricsScrollTargetIndex
        {
            return
        }

        instrumentalProgress = progress
        currentLyricsLineIndex = newLineIndex
        lyricsScrollTargetIndex = activeIndex
    }

    public func retryLyrics() {
        guard let currentTrack else { return }
        lyricsService.retryLyrics(for: currentTrack)
    }

    public func toggleChordMode() {
        isChordModeEnabled.toggle()
        currentQueueIdentity = isChordModeEnabled ? playbackService.queue.map(\.id) : nil
        lyricsService.setChordModeEnabled(isChordModeEnabled)
    }

    private func resetChordModeIfQueueRebuilt(_ queue: [QueueItem]) {
        guard isChordModeEnabled, let currentQueueIdentity,
            !currentQueueIdentity.elementsEqual(queue.lazy.map(\.id))
        else { return }
        self.currentQueueIdentity = nil
        isChordModeEnabled = false
        lyricsService.setChordModeEnabled(false)
    }

    /// Pre-compute which line indices have instrumental gaps after them.
    /// Also determines intro/outro gap presence. Called when lyrics change.
    /// Uses the lyrics' adaptive threshold so songs with naturally long phrase
    /// spacing don't get false instrumental dots.
    private func computeInstrumentalGapPositions(lyrics: ParsedLyrics) {
        guard lyrics.isTimed, !lyrics.containsChords else {
            instrumentalGapAfterIndices = []
            hasIntroInstrumentalGap = false
            hasOutroInstrumentalGap = false
            return
        }

        let threshold = lyrics.instrumentalGapThreshold
        var gapIndices = Set<Int>()

        // Check intro gap (before first lyric)
        if let firstTimestamp = lyrics.lines.first?.timestamp,
           firstTimestamp >= threshold
        {
            hasIntroInstrumentalGap = true
        } else {
            hasIntroInstrumentalGap = false
        }

        // Check gaps between consecutive lines
        for i in 0 ..< lyrics.lines.count - 1 {
            guard let current = lyrics.lines[i].timestamp,
                  let next = lyrics.lines[i + 1].timestamp else { continue }
            if next - current >= threshold {
                gapIndices.insert(i)
            }
        }

        // Check outro gap (last lyric to track end)
        if let lastTimestamp = lyrics.lines.last?.timestamp,
           duration > 0,
           duration - lastTimestamp >= threshold
        {
            hasOutroInstrumentalGap = true
        } else {
            hasOutroInstrumentalGap = false
        }

        instrumentalGapAfterIndices = gapIndices

        EnsembleLogger.debug("Lyrics: gaps after indices=\(gapIndices.sorted()), intro=\(hasIntroInstrumentalGap), outro=\(hasOutroInstrumentalGap)")
    }

    /// Compute progress through an instrumental gap (0.0–1.0).
    /// Returns nil if the current position is not within a gap.
    /// Handles intro gaps, mid-song breaks, and outro gaps.
    private static func computeInstrumentalProgress(
        lyrics: ParsedLyrics,
        activeIndex: Int?,
        currentTime: TimeInterval,
        trackDuration: TimeInterval
    ) -> Double? {
        let threshold = lyrics.instrumentalGapThreshold

        // Intro gap: before the first lyric line starts
        if activeIndex == nil, let firstTimestamp = lyrics.lines.first?.timestamp {
            guard firstTimestamp >= threshold else { return nil }
            let progress = currentTime / firstTimestamp
            return min(max(progress, 0), 1)
        }

        guard let activeIndex else { return nil }

        let currentTimestamp = lyrics.lines[activeIndex].timestamp ?? 0

        // Mid-song gap: between current line and next line
        let nextIndex = activeIndex + 1
        if nextIndex < lyrics.lines.count,
           let nextTimestamp = lyrics.lines[nextIndex].timestamp
        {
            let gapDuration = nextTimestamp - currentTimestamp
            guard gapDuration >= threshold else { return nil }
            let elapsed = currentTime - currentTimestamp
            return min(max(elapsed / gapDuration, 0), 1)
        }

        // Outro gap: last line to end of track
        if nextIndex >= lyrics.lines.count, trackDuration > 0 {
            let gapDuration = trackDuration - currentTimestamp
            guard gapDuration >= threshold else { return nil }
            let elapsed = currentTime - currentTimestamp
            return min(max(elapsed / gapDuration, 0), 1)
        }

        return nil
    }

    // MARK: - Artwork Management

    private func refreshCurrentTrackMetadataIfNeeded(_ track: Track?) {
        currentTrackMetadataRefreshTask?.cancel()
        guard let track else { return }
        let isMissingArtworkMetadata = track.thumbPath?.isEmpty != false && track.fallbackThumbPath?.isEmpty != false
        guard isMissingArtworkMetadata else { return }

        let trackIdentity = track.sourceScopedID
        let libraryRepository = libraryRepository
        currentTrackMetadataRefreshTask = Task { @MainActor [weak self, libraryRepository] in
            var refreshedTrack: Track?

            if isMissingArtworkMetadata,
               let cachedTrack = try? await libraryRepository.fetchTrack(
                   ratingKey: track.id,
                   sourceCompositeKey: track.sourceCompositeKey
               )
            {
                let cachedDomainTrack = Track(from: cachedTrack)
                if cachedDomainTrack.thumbPath?.isEmpty == false || cachedDomainTrack.fallbackThumbPath?.isEmpty == false {
                    refreshedTrack = cachedDomainTrack
                }
            }

            guard let refreshedTrack else { return }
            guard let self, self.currentTrack?.sourceScopedID == trackIdentity else {
                return
            }
            self.currentTrack = self.trackWithDisplayRating(refreshedTrack)
        }
    }

    private func loadArtworkImage(for track: Track) {
        let trackIdentity = track.sourceScopedID
        let request = ArtworkRequest(
            track: track,
            tier: .hero,
            priority: .high
        )
        let candidateIdentities = request.candidateIdentityKeys
        let hasResolvedArtwork = artworkProjection.state.artworkIdentityKey.map(candidateIdentities.contains) == true
            && artworkProjection.artworkImage != nil
        let cachedArtwork = hasResolvedArtwork
            ? nil
            : artworkLoader.synchronouslyCachedImage(for: request)

        guard artworkProjection.beginLoading(
            track,
            retaining: candidateIdentities,
            cached: cachedArtwork
        ) else {
            if let cachedArtwork {
                artworkLoadTask?.cancel()
                currentLoadTrackIdentity = trackIdentity
                prepareBackdrop(for: cachedArtwork)
            }
            return
        }

        artworkLoadTask?.cancel()
        backdropPreparationTask?.cancel()
        currentLoadTrackIdentity = trackIdentity

        artworkLoadTask = Task { @MainActor in
            guard !Task.isCancelled else { return }

            switch await artworkLoader.resolve(request) {
            case .resolved(let resolved):
                guard !Task.isCancelled else { return }

                if self.currentLoadTrackIdentity == trackIdentity {
                    self.artworkProjection.resolveArtwork(resolved, for: track)
                    self.prepareBackdrop(for: resolved)
                }
            case .unavailable:
                guard !Task.isCancelled else { return }

                if self.currentLoadTrackIdentity == trackIdentity {
                    self.artworkProjection.clear(track: track)
                }
            }
        }
    }

    private func prepareBackdrop(for resolved: ArtworkResolvedImage) {
        backdropPreparationTask?.cancel()

        backdropPreparationTask = Task { [weak self, foregroundWorkScheduler] in
            guard !Task.isCancelled else { return }
            let palette = await Task.detached(priority: .utility) {
                ArtworkPalette.resolve(from: resolved.image, key: resolved.blurCacheKey)
            }.value
            guard !Task.isCancelled else { return }
            self?.artworkProjection.resolveBackdrop(nil, palette: palette, artwork: resolved)

            guard await foregroundWorkScheduler.waitUntilAllowed(.visibleArtworkRetry, policy: .immediate),
                !Task.isCancelled
            else { return }
            let blurred = await Task.detached(priority: .utility) {
                let image =
                    ArtworkBlurRenderer.cachedBlurredImage(for: resolved.image)
                    ?? ArtworkBlurRenderer.blurredImage(from: resolved.image, stableKey: resolved.blurCacheKey)
                return image.map(SendableArtworkPlatformImage.init)
            }.value
            guard !Task.isCancelled else { return }
            self?.artworkProjection.resolveBackdrop(
                blurred?.value,
                palette: palette,
                artwork: resolved,
                didFinishBlur: true
            )
        }
    }

    public struct ArtistBackdropReference: Hashable, Sendable {
        let artistID: String
        let artistName: String?
        let sourceKey: String
    }

    public struct ArtistBackdropItem: Hashable, Sendable {
        public let cacheKey: String
        let request: ArtworkRequest

        public static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.cacheKey == rhs.cacheKey
        }

        public func hash(into hasher: inout Hasher) {
            hasher.combine(cacheKey)
        }
    }

    public final class ArtistBackdrop: Sendable {
        public let name: String
        public let cacheKey: String
        public let items: [ArtistBackdropItem]
        let request: ArtworkRequest

        fileprivate init?(name: String, requests: [ArtworkRequest], sourceKey: String) {
            var seen = Set<String>()
            var resolvedItems: [ArtistBackdropItem] = []
            for req in requests {
                guard let path = req.path, !path.isEmpty else { continue }
                let key = "\(sourceKey)|\(path)"
                if seen.insert(key).inserted {
                    resolvedItems.append(ArtistBackdropItem(cacheKey: key, request: req))
                }
            }
            guard let first = resolvedItems.first else { return nil }
            self.name = name
            self.cacheKey = first.cacheKey
            self.items = resolvedItems
            self.request = first.request
        }

        fileprivate convenience init?(
            name: String, path: String?, thumb: String? = nil, reference: ArtistBackdropReference
        ) {
            let paths = [path, thumb].compactMap { $0 }.filter { !$0.isEmpty }
            guard let first = paths.first else { return nil }
            let primary = ArtworkRequest(
                path: first,
                sourceKey: reference.sourceKey,
                ratingKey: reference.artistID,
                fallbackPath: paths.dropFirst().first(where: { $0 != first }),
                fallbackRatingKey: nil,
                identity: nil,
                fallbackIdentity: nil,
                tier: .hero,
                priority: .normal
            )
            var requests = [primary]
            if let second = paths.dropFirst().first(where: { $0 != first }) {
                requests.append(
                    ArtworkRequest(
                        path: second,
                        sourceKey: reference.sourceKey,
                        ratingKey: reference.artistID,
                        fallbackPath: nil,
                        fallbackRatingKey: nil,
                        identity: nil,
                        fallbackIdentity: nil,
                        tier: .hero,
                        priority: .normal
                    )
                )
            }
            self.init(name: name, requests: requests, sourceKey: reference.sourceKey)
        }
    }

    public var artistBackdropReference: ArtistBackdropReference? {
        guard let track = playbackProjection.currentTrack,
            let sourceKey = track.sourceCompositeKey,
            let sourceType = MediaSourceIdentity.parse(sourceKey)?.sourceType
        else { return nil }
        switch sourceType {
        case .plex:
            guard let artistID = track.artistRatingKey, !artistID.isEmpty else { return nil }
            return ArtistBackdropReference(artistID: artistID, artistName: track.artistName, sourceKey: sourceKey)
        case .appleMusic:
            let artistID = track.artistRatingKey ?? ""
            let artistName = track.artistName?.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !artistID.isEmpty || (artistName?.isEmpty == false) else { return nil }
            return ArtistBackdropReference(artistID: artistID, artistName: artistName, sourceKey: sourceKey)
        }
    }

    public func artistBackdrop(for reference: ArtistBackdropReference) async -> ArtistBackdrop? {
        let cacheKey: NSArray = [
            reference.sourceKey,
            reference.artistID,
            reference.artistName ?? "",
            libraryChanges?.artworkCacheRevision ?? 0,
        ]
        if let cached = artistBackdrops.object(forKey: cacheKey) { return cached }

        let backdrop: ArtistBackdrop?
        if !reference.artistID.isEmpty,
            let stored = try? await libraryRepository.fetchArtist(
                ratingKey: reference.artistID, sourceCompositeKey: reference.sourceKey
            ),
            let local = ArtistBackdrop(
                name: stored.name, path: stored.artPath, thumb: stored.thumbPath, reference: reference)
        {
            backdrop = local
        } else if !Task.isCancelled,
            MediaSourceIdentity.parse(reference.sourceKey)?.sourceType == .plex,
            let remote = try? await syncCoordinator.getArtistBackdrop(
                artistId: reference.artistID, sourceKey: reference.sourceKey
            )
        {
            backdrop = ArtistBackdrop(name: remote.name, path: remote.path, reference: reference)
        } else if !Task.isCancelled,
            MediaSourceIdentity.parse(reference.sourceKey)?.sourceType == .appleMusic,
            let remote = try? await syncCoordinator.getArtist(
                artistId: reference.artistID.isEmpty ? nil : reference.artistID,
                name: reference.artistName,
                sourceKey: reference.sourceKey
            )
        {
            backdrop = ArtistBackdrop(name: remote.name, path: remote.thumbPath, reference: reference)
        } else {
            backdrop = nil
        }
        guard !Task.isCancelled, let backdrop else { return nil }
        artistBackdrops.setObject(backdrop, forKey: cacheKey)
        return backdrop
    }

    public func artistBackdropSlideshowItems(
        for reference: ArtistBackdropReference,
        existing: ArtistBackdrop,
        limit: Int = 6
    ) async -> [ArtistBackdropItem] {
        guard MediaSourceIdentity.parse(reference.sourceKey)?.sourceType == .plex,
            !reference.artistID.isEmpty
        else { return existing.items }
        let candidates = await syncCoordinator.artistArtworkCandidates(
            artistId: reference.artistID,
            sourceKey: reference.sourceKey,
            tier: .hero,
            limit: limit
        )
        guard !Task.isCancelled else { return existing.items }
        var combined = existing.items
        var seen = Set(combined.map(\.cacheKey))
        for request in candidates.requests where combined.count < limit {
            guard let path = request.path, !path.isEmpty else { continue }
            let key = "\(reference.sourceKey)|\(path)"
            if seen.insert(key).inserted {
                combined.append(ArtistBackdropItem(cacheKey: key, request: request))
            }
        }
        return combined
    }

    public func image(for backdrop: ArtistBackdrop) async -> PlatformImage? {
        await image(for: backdrop.items[0])
    }

    public func image(for item: ArtistBackdropItem) async -> PlatformImage? {
        guard case let .resolved(result) = await artworkLoader.resolve(item.request, policy: .transient) else {
            return nil
        }
        return result.image
    }

    // MARK: - Computed Properties

    public var currentTime: TimeInterval {
        playbackService.currentTimeValue
    }

    /// The duration used for scrubber position and remaining-time display.
    /// Uses metadata duration as the source of truth. When the stream delivers
    /// audio past the metadata duration (common with transcoded streams), the
    /// scrubber pins at 100% and remaining time shows -0:00 until the track
    /// actually ends and advances.
    public var scrubberDuration: TimeInterval {
        // Read the live playback duration as a backstop for publisher ordering.
        // Tests and some startup transitions can observe the view model before the
        // async duration synchronization has caught up, even though the playback
        // service already knows the effective item duration.
        max(0, max(duration, playbackService.duration))
    }

    public var progress: Double {
        let displayDuration = scrubberDuration
        guard displayDuration > 0 else { return 0 }
        return max(0, min(1, currentTime / displayDuration))
    }

    public var isPlaying: Bool {
        playbackState == .playing
    }

    /// Whether the current track can be played right now.
    /// Downloaded tracks are always playable; server tracks require the server to be reachable.
    /// Used to gate the play button after queue restoration before health checks complete.
    public var isCurrentTrackPlayable: Bool {
        currentTrackAvailability?.canPlay ?? false
    }

    private var currentTrackAvailability: TrackAvailability? {
        currentTrack.map { trackAvailabilityResolver.availability(for: $0) }
    }

    // MARK: - Album Metadata

    /// Fetch album metadata for the current track (for Info card display)
    public func fetchAlbumForCurrentTrack() async -> Album? {
        guard let track = currentTrack,
              let albumRatingKey = track.albumRatingKey else { return nil }
        do {
            if let cdAlbum = try await libraryRepository.fetchAlbum(
                ratingKey: albumRatingKey,
                sourceCompositeKey: track.sourceCompositeKey
            ) {
                return Album(from: cdAlbum)
            }
        } catch {
            EnsembleLogger.debug("Failed to fetch album for current track: \(error)")
        }
        return nil
    }

    /// Returns facts about the payload currently loaded by the audio engine.
    public func currentPlaybackFileInfo() -> PlaybackFileInfo? {
        playbackService.currentPlaybackFileInfo()
    }

    /// Fetch audio format metadata (codec, bitrate, sample rate, etc.) for the current track
    public func fetchAudioFileInfoForCurrentTrack() async -> AudioFileInfo? {
        guard let track = currentTrack else { return nil }
        do {
            return try await syncCoordinator.getAudioFileInfo(
                trackId: track.id,
                sourceKey: track.sourceCompositeKey
            )
        } catch {
            EnsembleLogger.debug("Failed to fetch audio file info: \(error)")
            return nil
        }
    }

    // MARK: - Playback Controls

    public func play(track: Track) {
        play(track: track, context: .userInitiated)
    }

    public func play(track: Track, context: PlaybackStartContext) {
        guard hiddenPlaybackScopeDepth > 0 || !hiddenMediaStore.snapshot.isHidden(track) else { return }
        let playableTrack = trackWithDisplayRating(track)
        requestPlayback(.track(track: playableTrack, context: context))
    }

    public func play(tracks: [Track], startingAt index: Int = 0) {
        play(tracks: tracks, startingAt: index, context: .userInitiated)
    }

    public func play(tracks: [Track], startingAt index: Int = 0, context: PlaybackStartContext) {
        let visibleTracks = tracksForNewQueue(tracks)
        guard !visibleTracks.isEmpty else { return }
        let visibleIndex = Self.visibleIndex(of: index, in: tracks, visible: visibleTracks) ?? 0
        requestPlayback(.play(
            tracks: tracksWithDisplayRatings(visibleTracks),
            startingAt: visibleIndex,
            context: context
        ))
    }

    /// Where `tracks[index]` sits among `visible` (`tracks` less the hidden songs). A song the list holds twice starts
    /// at the tapped copy: hiding drops every copy or none, so it is the same-numbered copy among those that remain.
    static func visibleIndex(of index: Int, in tracks: [Track], visible: [Track]) -> Int? {
        guard tracks.indices.contains(index) else { return nil }
        if visible.count == tracks.count { return index }
        let selected = tracks[index].sourceScopedID
        var remainingMatches = tracks[..<index].lazy.filter { $0.sourceScopedID == selected }.count
        return visible.firstIndex { track in
            guard track.sourceScopedID == selected else { return false }
            if remainingMatches == 0 { return true }
            remainingMatches -= 1
            return false
        }
    }

    public func shufflePlay(tracks: [Track]) {
        shufflePlay(tracks: tracks, context: .userInitiated)
    }

    public func shufflePlay(tracks: [Track], context: PlaybackStartContext) {
        let playableTracks = tracksWithDisplayRatings(tracksForNewQueue(tracks))
        guard !playableTracks.isEmpty else { return }
        requestPlayback(.shuffle(tracks: playableTracks, context: context))
    }

    public enum SharedPlaylistPlaybackAction {
        case play, shuffle, shuffleFromTrack, trackRadio, playNext, playLast
    }

    /// `rowID` is the tapped row of a list that can hold a song twice.
    @discardableResult
    public func playSharedPlaylist(
        _ model: CloudPlaylistDetailViewModel, action: SharedPlaylistPlaybackAction, track: Track? = nil, rowID: String? = nil,
        onUnavailable: (@MainActor (Track, TrackAvailability) -> Void)? = nil
    ) -> Task<Void, Never>? {
        guard let request = model.playbackRequest(for: track, rowID: rowID) else { return nil }
        let revision = switch action {
        case .playNext, .playLast: playbackService.playbackRequestRevision
        default: playbackService.beginPlaybackRequest()
        }
        return performSharedPlaylistAction(
            model, request: request, action: action, revision: revision, onUnavailable: onUnavailable
        )
    }

    private func performSharedPlaylistAction(
        _ model: CloudPlaylistDetailViewModel?,
        request: CloudPlaylistDetailViewModel.PlaybackRequest,
        action: SharedPlaylistPlaybackAction,
        revision: UInt64,
        approvedQueue: [String]? = nil,
        onUnavailable: (@MainActor (Track, TrackAvailability) -> Void)? = nil
    ) -> Task<Void, Never>? {
        guard revision == playbackService.playbackRequestRevision else { return nil }
        let onMissing: @MainActor () -> Void = { [weak self] in
            guard let self, approvedQueue != nil, revision == playbackService.playbackRequestRevision else { return }
            toastCenter.show(.unavailableSharedPlaylistPlayback)
        }
        guard let model else {
            onMissing()
            return nil
        }
        return model.withFreshPlayback(request, onMissing: onMissing, onUnavailable: { [weak self] track, availability in
            guard let self, revision == playbackService.playbackRequestRevision else { return }
            if approvedQueue != nil {
                onMissing()
            } else if let onUnavailable {
                onUnavailable(track, availability)
            } else {
                toastCenter.show(.unavailablePlayback(for: track, availability: availability))
            }
        }) { [weak self, weak model] tracks, rowIDs, index in
            guard let self, let model, revision == playbackService.playbackRequestRevision else { return }
            let selected = tracks[index]
            let origins = sharedPlaylistOrigins(model.playlistID, rows: zip(tracks, rowIDs).map { ($0, $1) })
            let context = PlaybackStartContext(
                playlistOrigins: origins,
                sharedPlaylist: model.service.personalTarget(model.playlistID, generation: request.generation))
            switch action {
            case .playNext, .playLast:
                let additions = request.recordName == nil ? tracks : [selected]
                if action == .playNext {
                    playNext(additions, playlistOrigins: origins)
                } else {
                    playLast(additions, playlistOrigins: origins)
                }
            case .play, .shuffle, .shuffleFromTrack, .trackRadio:
                let hidden = hiddenMediaStore.snapshot
                let includesHidden = hiddenPlaybackScopeDepth > 0
                let entries = zip(tracks, rowIDs).filter { includesHidden || !hidden.isHidden($0.0) }
                let visible = tracksWithDisplayRatings(entries.map(\.0))
                let visibleRowIDs = entries.map(\.1)
                let startIndex = visibleRowIDs.firstIndex(of: rowIDs[index])
                guard !visible.isEmpty, request.recordName == nil || startIndex != nil else {
                    onMissing()
                    return
                }
                let replacement: QueueReplacementAction
                switch action {
                case .shuffle:
                    replacement = .shuffle(tracks: visible, context: context)
                case .shuffleFromTrack:
                    replacement = .shuffleFrom(tracks: visible, startingAt: startIndex ?? 0, context: context)
                case .trackRadio:
                    replacement = .trackRadio(track: visible[startIndex ?? 0])
                default:
                    replacement = .play(tracks: visible, startingAt: startIndex ?? 0, context: context)
                }
                // The approval covers the queue's songs, wherever the playhead is by now.
                let queueIDs = playbackService.queue.map(\.id)
                if approvedQueue != queueIDs, offerQueueReplacement(replacement, onConfirmed: { [weak self, weak model] in
                    guard let self else { return nil }
                    // Confirming is a new request: playback may have moved on while the question was up.
                    return performSharedPlaylistAction(
                        model, request: request, action: action,
                        revision: playbackService.beginPlaybackRequest(), approvedQueue: queueIDs
                    )
                }) { return }
                let queuedRowIDs = action == .trackRadio ? [visibleRowIDs[startIndex ?? 0]] : visibleRowIDs
                let itemIDs = model.playingRow.willStart(rowIDs: queuedRowIDs)
                await performPlayback(
                    replacement, request: .sharedPlaylist(revision: revision, generation: request.generation, service: model.service),
                    queueItemIDs: itemIDs
                )
            }
        }
    }

    public func startTrackRadio(_ track: Track) {
        guard hiddenPlaybackScopeDepth > 0 || !hiddenMediaStore.snapshot.isHidden(track) else { return }
        requestPlayback(.trackRadio(track: trackWithDisplayRating(track)))
    }

    public func shuffleFromTrack(
        _ track: Track,
        in tracks: [Track],
        playlistOrigins: PlaylistQueueOrigins = PlaylistQueueOrigins()
    ) {
        let playableTracks = tracksWithDisplayRatings(tracksForNewQueue(tracks))
        guard let index = playableTracks.firstIndex(where: { $0.sourceScopedID == track.sourceScopedID }) else { return }
        requestPlayback(
            .shuffleFrom(
                tracks: playableTracks, startingAt: index,
                context: PlaybackStartContext(playlistOrigins: playlistOrigins)))
    }

    /// Starts the queued action after the user accepts replacing manual queue edits.
    @discardableResult
    public func confirmQueueReplacement() -> Task<Void, Never>? {
        guard let pendingQueueReplacement else {
            isQueueReplacementConfirmationPresented = false
            return nil
        }

        logQueueReplacement("queueReplacementConfirmed", action: pendingQueueReplacement.action)
        self.pendingQueueReplacement = nil
        isQueueReplacementConfirmationPresented = false
        if let onConfirmed = pendingQueueReplacement.onConfirmed {
            return onConfirmed()
        }
        let request = PlaybackStartContext.Request.recorded(revision: playbackService.beginPlaybackRequest())
        return Task { await performPlayback(pendingQueueReplacement.action, request: request) }
    }

    /// Discards the replacement request and leaves the current queue intact.
    public func cancelQueueReplacement() {
        if let pendingQueueReplacement {
            logQueueReplacement("queueReplacementCancelled", action: pendingQueueReplacement.action)
        }
        pendingQueueReplacement = nil
        isQueueReplacementConfirmationPresented = false
    }

    private enum QueueReplacementAction {
        case track(track: Track, context: PlaybackStartContext)
        case play(tracks: [Track], startingAt: Int, context: PlaybackStartContext)
        case shuffle(tracks: [Track], context: PlaybackStartContext)
        case radio(tracks: [Track])
        case trackRadio(track: Track)
        case shuffleFrom(tracks: [Track], startingAt: Int, context: PlaybackStartContext)

        var journeyName: String {
            switch self {
            case .track: "track"
            case .play: "play"
            case .shuffle: "shuffle"
            case .radio: "radio"
            case .trackRadio: "trackRadio"
            case .shuffleFrom: "shuffleFrom"
            }
        }

        var sharedPlaylist: CloudPlaylistService.PersonalTarget? {
            switch self {
            case let .play(_, _, context), let .shuffle(_, context), let .shuffleFrom(_, _, context):
                context.sharedPlaylist
            case .track, .radio, .trackRadio:
                nil
            }
        }

        var origin: PlaybackStartOrigin {
            switch self {
            case let .track(_, context), let .play(_, _, context), let .shuffle(_, context):
                context.origin
            case .radio, .trackRadio, .shuffleFrom:
                .appUI
            }
        }
    }

    private func requestPlayback(_ action: QueueReplacementAction) {
        let request = PlaybackStartContext.Request.recorded(revision: playbackService.beginPlaybackRequest())
        guard !offerQueueReplacement(action) else { return }
        Task { await performPlayback(action, request: request) }
    }

    private func offerQueueReplacement(_ action: QueueReplacementAction, onConfirmed: (() -> Task<Void, Never>?)? = nil) -> Bool {
        let queueProtected = playbackService.shouldConfirmQueueReplacement()
        let requiresConfirmation = shouldConfirmQueueReplacement(
            for: action,
            queueProtected: queueProtected
        )
        logQueueReplacement(
            "queueReplacementDecision",
            action: action,
            details: [
                "queueProtected": "\(queueProtected)",
                "requiresConfirmation": "\(requiresConfirmation)"
            ]
        )

        guard requiresConfirmation else { return false }

        pendingQueueReplacement = (action, onConfirmed)
        isQueueReplacementConfirmationPresented = true
        logQueueReplacement("queueReplacementConfirmationRequested", action: action)
        return true
    }

    private func shouldConfirmQueueReplacement(
        for action: QueueReplacementAction,
        queueProtected: Bool
    ) -> Bool {
        switch action {
        case let .track(_, context), let .play(_, _, context), let .shuffle(_, context):
            return context.origin == .appUI && queueProtected
        case .radio, .trackRadio, .shuffleFrom:
            return queueProtected
        }
    }

    private func logQueueReplacement(
        _ event: String,
        action: QueueReplacementAction,
        details: [String: String] = [:]
    ) {
        var journeyDetails = details
        journeyDetails["action"] = action.journeyName
        journeyDetails["origin"] = action.origin.rawValue
        journeyDetails["queueCount"] = "\(playbackService.queue.count)"
        UserJourneyLogger.log(
            context: "playback",
            event: event,
            details: journeyDetails
        )
    }

    private func performPlayback(
        _ action: QueueReplacementAction,
        request: PlaybackStartContext.Request,
        queueItemIDs: [String]? = nil
    ) async {
        func startContext(_ base: PlaybackStartContext) -> PlaybackStartContext {
            var context = base
            context.request = request
            context.queueItemIDs = queueItemIDs
            return context
        }

        func isCurrentRequest() -> Bool {
            request.isCurrent(playbackRevision: playbackService.playbackRequestRevision)
        }

        switch action {
        case let .track(track, context):
            await playbackService.play(track: track, context: startContext(context))
        case let .play(tracks, startingAt, context):
            await playbackService.play(tracks: tracks, startingAt: startingAt, context: startContext(context))
        case let .shuffle(tracks, context):
            await playbackService.shufflePlay(tracks: tracks, context: startContext(context))
        case let .radio(tracks):
            await playbackService.enableRadio(tracks: tracks, context: startContext(.userInitiated))
        case let .trackRadio(track):
            await playbackService.play(track: track, context: startContext(.userInitiated))
            guard isCurrentRequest(), playbackService.currentTrack?.sourceScopedID == track.sourceScopedID else { return }
            if !playbackService.isAutoplayEnabled {
                playbackService.toggleAutoplay()
            }
        case let .shuffleFrom(tracks, startingAt, context):
            await playbackService.play(tracks: tracks, startingAt: startingAt, context: startContext(context))
            guard isCurrentRequest(), playbackService.currentTrack?.sourceScopedID == tracks[startingAt].sourceScopedID else { return }
            if !playbackService.isShuffleEnabled {
                playbackService.toggleShuffle()
            }
        }
        if let target = action.sharedPlaylist, isCurrentRequest() {
            startedSharedPlaylist = (target, request)
            recordSharedPlaylistPlayIfStarted(playbackService.playbackState)
        }
    }

    private func recordSharedPlaylistPlayIfStarted(_ state: PlaybackState) {
        guard let started = startedSharedPlaylist else { return }
        guard started.request.isCurrent(playbackRevision: playbackService.playbackRequestRevision) else {
            startedSharedPlaylist = nil
            return
        }
        switch state {
        case .playing:
            startedSharedPlaylist = nil
            cloudPlaylistService?.recordPlayed(started.target)
        case .failed, .stopped:
            startedSharedPlaylist = nil
        case .loading, .buffering, .paused:
            break
        }
    }

    public func togglePlayPause() {
        if isPlaying {
            playbackService.pause()
        } else if case .failed = playbackState {
            // When in failed state, tapping play retries the current track
            Task {
                await playbackService.retryCurrentTrack()
            }
        } else {
            playbackService.resume()
        }
    }

    public func pause() {
        playbackService.pause()
    }

    public func resume() {
        playbackService.resume()
    }

    public func retryCurrentTrack() async {
        await playbackService.retryCurrentTrack()
    }

    public func next() {
        playbackService.next()
    }

    public func previous() {
        playbackService.previous()
    }

    @discardableResult
    public func beginScanning(_ direction: PlaybackScanDirection) -> Bool {
        playbackService.beginScanning(direction)
    }

    public func endScanning() {
        playbackService.endScanning()
    }

    public func seek(to time: TimeInterval) {
        playbackService.seek(to: time)
    }

    public func seekToProgress(_ progress: Double) {
        let time = progress * scrubberDuration
        seek(to: time)
    }

    // MARK: - Queue Management

    public func playNext(_ track: Track) {
        guard hiddenPlaybackScopeDepth > 0 || !hiddenMediaStore.snapshot.isHidden(track) else { return }
        playbackService.playNext(track)
        showQueueConfirmation([track], playNext: true)
    }

    public func playNext(_ tracks: [Track], playlistOrigins: PlaylistQueueOrigins = PlaylistQueueOrigins()) {
        let tracks = tracksForNewQueue(tracks)
        playbackService.playNext(tracks, playlistOrigins: playlistOrigins)
        showQueueConfirmation(tracks, playNext: true)
    }

    public func playLast(_ track: Track) {
        guard hiddenPlaybackScopeDepth > 0 || !hiddenMediaStore.snapshot.isHidden(track) else { return }
        playbackService.playLast(track)
        showQueueConfirmation([track], playNext: false)
    }

    public func playLast(_ tracks: [Track], playlistOrigins: PlaylistQueueOrigins = PlaylistQueueOrigins()) {
        let tracks = tracksForNewQueue(tracks)
        playbackService.playLast(tracks, playlistOrigins: playlistOrigins)
        showQueueConfirmation(tracks, playNext: false)
    }

    private func showQueueConfirmation(_ tracks: [Track], playNext: Bool) {
        guard let firstTrack = tracks.first else { return }
        let item = tracks.count == 1 ? firstTrack.title : "\(tracks.count) tracks"
        toastCenter.show(ToastPayload(
            style: .success,
            iconSystemName: playNext ? "text.insert" : "text.append",
            title: playNext ? "Play Next" : "Play Last",
            message: playNext ? "Added \(item)." : "Queued \(item) for later."
        ))
    }

    public func moveQueueItem(byId itemId: String, from sourceIndex: Int, to destinationIndex: Int, destinationSource: QueueItemSource? = nil) {
        playbackService.moveQueueItem(
            byId: itemId,
            from: sourceIndex,
            to: destinationIndex,
            destinationSource: destinationSource
        )
    }

    public func removeFromQueue(at index: Int) {
        playbackService.removeFromQueue(at: index)
    }

    @discardableResult
    public func removeUpcomingQueueItem(id: String) -> Bool {
        guard let index = playbackService.queue.firstIndex(where: { $0.id == id }),
            index > playbackService.currentQueueIndex
        else { return false }
        removeFromQueue(at: index)
        return !playbackService.queue.contains { $0.id == id }
    }

    public func playlistRemoval(for origin: PlaylistQueueOrigin?, track: Track) -> (() -> Void)? {
        guard let origin else { return nil }
        var generation: Int?
        if case let .shared(id, _) = origin.target {
            guard let target = cloudPlaylistService?.editTarget(id: id) else { return nil }
            generation = target.generation
        }
        return { [weak self] in self?.removeFromPlaylist(origin, track: track, generation: generation) }
    }

    /// Removes the song from the playlist it was queued from, leaving the queue, its order, playback and
    /// history alone. A second tap while it is in flight does nothing; success ends the offer for that
    /// playlist and song on every item that held it.
    private func removeFromPlaylist(_ origin: PlaylistQueueOrigin, track: Track, generation: Int?) {
        let removalKey = "\(origin.target)|\(track.sourceScopedID)"
        guard playlistRemovalsInFlight.insert(removalKey).inserted else { return }
        Task { @MainActor in
            defer { playlistRemovalsInFlight.remove(removalKey) }
            let didRemove: Bool
            switch origin.target {
            case .source:
                didRemove = await mutationCoordinator.showingPlaylistRemovalFeedback(
                    trackTitle: track.title,
                    dedupeSuffix: removalKey
                ) {
                    do {
                        try await mutationCoordinator.removePlaylistEntry(from: origin, track: track)
                        return nil
                    } catch {
                        EnsembleLogger.debug("Remove from playlist failed: \(error.localizedDescription)")
                        return error.localizedDescription
                    }
                }
            case let .shared(id, recordName):
                guard let cloudPlaylistService, let generation else { return }
                didRemove = await mutationCoordinator.removeFromCloudPlaylist(
                    recordName: recordName, trackTitle: track.title, id: id, service: cloudPlaylistService,
                    generation: generation
                )
            }
            if didRemove { playbackService.clearPlaylistOrigin(origin, for: track) }
        }
    }

    public func sharedPlaylistOrigins(
        _ id: CloudPlaylistID, rows: [(track: Track, recordName: String)]
    ) -> PlaylistQueueOrigins {
        guard let summary = cloudPlaylistService?.playlists.first(where: { $0.id == id }), summary.access != .view
        else { return PlaylistQueueOrigins() }
        return PlaylistQueueOrigins(shared: id, title: summary.title ?? "Shared Playlist", rows: rows)
    }

    /// The playlist the displayed song was queued from, and that queue item's track, read together. Taken from
    /// the item at the current index and only while it is the displayed song; mid-transition it is nil.
    public var currentPlaylistRemoval: (origin: PlaylistQueueOrigin, remove: () -> Void)? {
        guard let item = queueProjection.currentQueueItem,
              let origin = item.playlistOrigin,
            item.track.playbackIdentity == playbackProjection.currentTrack?.playbackIdentity,
            let remove = playlistRemoval(for: origin, track: item.track)
        else { return nil }
        return (origin, remove)
    }

    /// Clears the upcoming items; the current track keeps playing (G20).
    public func clearQueue() {
        playbackService.clearQueue()
    }

    // MARK: - Playlist Management

    /// Candidate source options for playlist creation. Plex is deduplicated at server level.
    public func playlistServerOptions() -> [PlaylistServerOption] {
        var plexOptions: [PlaylistServerOption] = []
        for account in syncCoordinator.accountManager.plexAccounts {
            for server in account.servers {
                let sourceKey = "plex:\(account.id):\(server.id)"
                plexOptions.append(PlaylistServerOption(id: sourceKey, name: server.name))
            }
        }

        let includesAppleMusic: Bool
        #if os(iOS) || os(tvOS)
        if #available(iOS 18, *) {
            includesAppleMusic = syncCoordinator.accountManager.isAppleMusicEnabled
        } else {
            includesAppleMusic = false
        }
        #else
        includesAppleMusic = false
        #endif

        return Self.playlistCreationOptions(
            plexOptions: plexOptions,
            includesAppleMusic: includesAppleMusic
        )
    }

    nonisolated static func playlistCreationOptions(
        plexOptions: [PlaylistServerOption],
        includesAppleMusic: Bool
    ) -> [PlaylistServerOption] {
        var options = plexOptions
        if includesAppleMusic {
            options.append(
                PlaylistServerOption(
                    id: MusicSourceIdentifier.appleMusic.compositeKey,
                    name: MusicSourceType.appleMusic.capabilities.displayName
                )
            )
        }
        return options.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    public func defaultPlaylistServerSourceKey(for tracks: [Track]) -> String? {
        playlistActionService.defaultServerSourceKey(for: tracks, currentTrack: currentTrack)
    }

    public func resolveDefaultPlaylistServerSourceKey(for tracks: [Track]) async -> String? {
        defaultPlaylistServerSourceKey(for: tracks)
    }

    public func loadPlaylists(forServerSourceKey sourceKey: String? = nil) async throws -> [Playlist] {
        try await syncCoordinator.fetchPlaylists(forServerSourceKey: sourceKey)
    }

    public func addTracks(_ tracks: [Track], to playlist: Playlist) async throws -> PlaylistMutationResult {
        guard !isPlaylistMutationInProgress else {
            throw PlaylistActionError.operationInProgress
        }
        isPlaylistMutationInProgress = true
        defer { isPlaylistMutationInProgress = false }

        let commandResult = try await mutationCoordinator.addTracks(
            tracks,
            to: playlist,
            openPlaylist: playlistToastOpenHandler(for: playlist)
        )
        toastCenter.show(commandResult.toast)
        return commandResult.mutationResult
    }

    /// Optimistic playlist-add path for interactive add-to-playlist UI surfaces.
    /// Persists a queued mutation immediately, then drains in the background if online.
    @discardableResult
    public func addTracksOptimistically(_ tracks: [Track], to playlist: Playlist) async throws -> MutationOutcome {
        guard !tracks.isEmpty else {
            throw PlaylistMutationError.emptySelection
        }

        let commandResult = try await mutationCoordinator.addTracksOptimistically(
            tracks,
            to: playlist,
            openPlaylist: playlistToastOpenHandler(for: playlist)
        )
        toastCenter.show(commandResult.toast)
        return commandResult.outcome
    }

    public func createPlaylist(
        title: String,
        tracks: [Track],
        serverSourceKey: String
    ) async throws -> PlaylistMutationResult {
        guard !isPlaylistMutationInProgress else {
            throw PlaylistActionError.operationInProgress
        }
        isPlaylistMutationInProgress = true
        defer { isPlaylistMutationInProgress = false }

        let commandResult = try await mutationCoordinator.createPlaylistWithFeedback(
            title: title,
            tracks: tracks,
            serverSourceKey: serverSourceKey
        )
        toastCenter.show(commandResult.toast)
        return commandResult.mutationResult
    }

    public func createPlaylists(
        title: String,
        tracks: [Track],
        serverSourceKeys: [String]
    ) async throws -> PlaylistBatchMutationResult {
        guard !isPlaylistMutationInProgress else {
            throw PlaylistActionError.operationInProgress
        }
        isPlaylistMutationInProgress = true
        defer { isPlaylistMutationInProgress = false }

        let result = await mutationCoordinator.createPlaylists(
            title: title,
            tracks: tracks,
            serverSourceKeys: serverSourceKeys,
            retryHandler: { [weak self] failedSourceKeys in
                Task { @MainActor [weak self] in
                    _ = try? await self?.createPlaylists(
                        title: title,
                        tracks: tracks,
                        serverSourceKeys: failedSourceKeys
                    )
                }
            }
        )
        toastCenter.show(result.resultToast)
        return result
    }

    public func resolveLastPlaylistTarget(for tracks: [Track]) async -> Playlist? {
        if let shared = currentSharedTarget() { return shared }
        let serverSourceKey = defaultPlaylistServerSourceKey(for: tracks)
        guard let target = syncCoordinator.lastServerPlaylistTarget(forServerSourceKey: serverSourceKey) else {
            return nil
        }
        do {
            let playlists = try await loadPlaylists(forServerSourceKey: serverSourceKey)
            return playlists.first { $0.id == target.id }
        } catch {
            return nil
        }
    }

    public func lastPlaylistTarget(for tracks: [Track]) -> LastPlaylistTarget? {
        if let shared = currentSharedTarget() {
            return LastPlaylistTarget(id: shared.id, title: shared.title, sourceCompositeKey: nil)
        }
        return syncCoordinator.lastServerPlaylistTarget(forServerSourceKey: defaultPlaylistServerSourceKey(for: tracks))
    }

    /// The Shared Playlist the shortcut names, when it was the most recent target and can take songs now.
    /// Otherwise the shortcut falls back to the server's own last playlist.
    private func currentSharedTarget() -> Playlist? {
        guard let target = syncCoordinator.lastPlaylistTarget, target.cloudPlaylistID != nil, let cloudPlaylistService else {
            return nil
        }
        return Self.currentSharedTarget(target, service: cloudPlaylistService, isOffline: syncCoordinator.isOffline)
    }

    /// A Shared Playlist target as the list has it now, with its current title. Nil when it is gone, can't be
    /// edited, or there is no connection: the shortcut is then not offered.
    static func currentSharedTarget(_ target: LastPlaylistTarget, service: CloudPlaylistService, isOffline: Bool) -> Playlist? {
        guard !isOffline, let id = target.cloudPlaylistID, service.editBlockedReason(forPlaylist: id) == nil,
              let summary = service.playlists.first(where: { $0.id == id }) else { return nil }
        return Playlist(cloudPlaylist: summary)
    }

    /// The recent-playlist shortcut for a Shared Playlist: the picker's add, under the current account.
    public func addToSharedPlaylist(_ tracks: [Track], _ playlist: Playlist) async {
        guard let id = playlist.cloudPlaylistID, let service = cloudPlaylistService, let generation = service.generation else {
            return
        }
        await mutationCoordinator.addToCloudPlaylist(tracks, id: id, title: playlist.title, service: service, generation: generation)
    }

    public func compatibleTrackCount(_ tracks: [Track], for playlist: Playlist) -> Int {
        playlistActionService.compatibleTrackCount(tracks, for: playlist)
    }

    public func compatibleTrackCount(_ tracks: [Track], forServerSourceKey serverSourceKey: String?) -> Int {
        playlistActionService.compatibleTrackCount(tracks, forServerSourceKey: serverSourceKey)
    }

    public func tracks(_ tracks: [Track], compatibleWithServerSourceKey serverSourceKey: String?) -> [Track] {
        playlistActionService.tracks(tracks, compatibleWithServerSourceKey: serverSourceKey)
    }

    /// Queue snapshot used by "Save current queue":
    /// history + current + upcoming, each track once. Autoplay tracks are saved too: the queue holds only a short
    /// lookahead of them, and a Track Radio's station songs are autoplay rows.
    public func queueSnapshotForPlaylistSave() -> [Track] {
        var combined: [Track] = queueProjection.playbackHistory.map(\.track)
        if let currentTrack {
            combined.append(currentTrack)
        }

        let upcomingStart = max(0, queueProjection.currentQueueIndex + 1)
        if upcomingStart < queueProjection.queue.count {
            combined.append(contentsOf: queueProjection.queue[upcomingStart...].map(\.track))
        }

        var seen = Set<String>()
        return combined.filter { seen.insert($0.sourceScopedID).inserted }
    }

    public func playFromQueue(at index: Int) {
        guard index >= 0, index < queueProjection.queue.count else { return }
        Task {
            await playbackService.playQueueIndex(index)
        }
    }

    public func playFromHistory(at historyIndex: Int) {
        Task {
            await playbackService.playFromHistory(at: historyIndex)
        }
    }

    // MARK: - Shuffle & Repeat

    public func toggleShuffle() {
        playbackService.toggleShuffle()
    }

    public func cycleRepeatMode() {
        playbackService.cycleRepeatMode()
    }

    public func setRepeatMode(_ targetMode: RepeatMode) {
        playbackService.setRepeatMode(targetMode)
    }

    // MARK: - Autoplay & Radio

    public func toggleAutoplay() {
        playbackService.toggleAutoplay()
    }

    public func toggleSmartMix() {
        playbackService.toggleSmartMix()
    }

    /// Toggle instrumental mode (vocal attenuation via AUSoundIsolation)
    public func toggleInstrumentalMode() {
        playbackService.setInstrumentalMode(!isInstrumentalModeActive)
    }

    public func toggleHistory() {
        showHistory.toggle()
    }

    public func isTrackAutoGenerated(_ trackId: String) -> Bool {
        playbackService.isTrackAutoGenerated(trackId: trackId)
    }

    public func enableRadio(tracks: [Track]) {
        let tracks = tracksForNewQueue(tracks)
        EnsembleLogger.debug("🎙️ NowPlayingViewModel.enableRadio() called with \(tracks.count) tracks")
        guard !tracks.isEmpty else { return }
        requestPlayback(.radio(tracks: tracks))
    }

    public func beginHiddenPlaybackScope() {
        hiddenPlaybackScopeDepth += 1
    }

    public func endHiddenPlaybackScope() {
        hiddenPlaybackScopeDepth = max(0, hiddenPlaybackScopeDepth - 1)
    }

    private func tracksForNewQueue(_ tracks: [Track]) -> [Track] {
        hiddenPlaybackScopeDepth > 0 ? tracks : hiddenMediaStore.snapshot.visibleTracks(tracks)
    }

    // MARK: - Rating Management

    /// The rating to show, including a change that is still saving.
    public func trackRating(_ track: Track) -> MediaRating {
        let trackIdentity = track.playbackIdentity
        let rating = optimisticTrackRatingsByIdentity[trackIdentity] ?? track.rating
        guard track.isAppleMusic || track.favoriteState != nil else { return MediaRating(rating: rating) }
        return MediaRating(
            rating: rating,
            isFavorite: optimisticTrackFavoritesByIdentity[trackIdentity] ?? track.isFavorite
        )
    }

    public func isTrackFavorited(_ track: Track) -> Bool {
        trackRating(track) == .favorite
    }

    /// Returns whether the change was accepted: completed, or queued to sync later.
    @discardableResult
    public func setTrackFavorite(_ isFavorite: Bool, for track: Track) async -> Bool {
        await setTrackRating(isFavorite ? .favorite : .unrated, for: track)
    }

    /// Shows the new rating right away, then saves it. If the rating changes
    /// again before this one starts saving, only the newer choice is saved.
    /// - Parameter showsConfirmation: Whether to show progress and success messages.
    ///   Messages about syncing later or a failure always appear.
    /// - Returns: Whether the change was accepted: completed, or queued to sync later.
    @discardableResult
    public func setTrackRating(
        _ rating: MediaRating,
        for track: Track,
        showsConfirmation: Bool = true
    ) async -> Bool {
        if track.isAppleMusic, rating != .favorite {
            toastCenter.show(ToastPayload(
                style: .info,
                iconSystemName: "heart.fill",
                title: "Managed by Apple Music",
                message: rating == .disliked
                    ? "Apple Music songs cannot be disliked in Ensemble."
                    : "Removing Apple Music favorites is unavailable until Apple provides a supported action."
            ))
            return false
        }
        let trackIdentity = track.playbackIdentity
        let itemID = track.sourceScopedID
        let current = trackRating(track)
        let currentValue = trackDisplayRating(for: track)
        let newValue = rating.storedRating
        let progressToast = showsConfirmation
            ? mutationCoordinator.ratingProgressToast(itemID: itemID, from: current, to: rating)
            : nil
        if let progressToast { toastCenter.show(progressToast) }
        defer { if let progressToast { toastCenter.dismiss(id: progressToast.id) } }

        showTrackRating(newValue, for: track)
        do {
            let outcome = try await trackRatingChanges.run(trackIdentity, from: currentValue, to: newValue) {
                await self.playbackService.applyRatingLocally(track: track, rating: newValue)
                try await self.storeTrackRating(track: track, rating: newValue)
                let outcome = try await self.performTrackRatingMutation(track, rating: rating.sourceRating)
                if track.isAppleMusic, outcome == .completed {
                    try await self.storeTrackRating(track: track, rating: newValue)
                }
                return outcome
            } restore: { savedValue in
                self.showTrackRating(savedValue, for: track)
                await self.playbackService.applyRatingLocally(track: track, rating: savedValue)
                try? await self.storeTrackRating(track: track, rating: savedValue)
            }
            if outcome == .completed, !track.isAppleMusic {
                await refreshTrackAfterRatingChange(track)
            }
            if showsConfirmation || outcome == .queued, !trackRatingChanges.hasChanges(for: trackIdentity) {
                toastCenter.show(mutationCoordinator.ratingResultToast(
                    itemTitle: track.title,
                    itemID: itemID,
                    from: current,
                    to: rating,
                    outcome: outcome
                ))
            }
            return true
        } catch is LatestChangeQueue<Int>.Superseded {
            return false
        } catch {
            if !trackRatingChanges.hasChanges(for: trackIdentity) {
                toastCenter.show(mutationCoordinator.ratingFailureToast(itemID: itemID, error: error))
            }
            EnsembleLogger.debug("Failed to update rating: \(error)")
            return false
        }
    }

    private func refreshTrackAfterRatingChange(_ track: Track) async {
        let trackIdentity = track.playbackIdentity
        guard let stored = try? await libraryRepository.fetchTrack(
            ratingKey: track.id,
            sourceCompositeKey: track.sourceCompositeKey
        ), !trackRatingChanges.hasChanges(for: trackIdentity) else { return }
        let refreshedTrack = Track(from: stored)
        optimisticTrackRatingsByIdentity[trackIdentity] = refreshedTrack.rating
        optimisticTrackFavoritesByIdentity[trackIdentity] = refreshedTrack.isFavorite
        updateCurrentTrackIfNeeded(refreshedTrack)
    }

    /// Lock-screen and Siri ratings arrive through playback, so show them over an earlier choice made here.
    private func showPlaybackRatingIfChanged(_ track: Track?) {
        defer { lastPlaybackTrack = track }
        guard let track, let lastPlaybackTrack,
              lastPlaybackTrack.playbackIdentity == track.playbackIdentity,
              lastPlaybackTrack.rating != track.rating,
              !trackRatingChanges.hasChanges(for: track.playbackIdentity) else { return }
        showTrackRating(track.rating, for: track)
    }

    private func showTrackRating(_ rating: Int, for track: Track) {
        let trackIdentity = track.playbackIdentity
        optimisticTrackRatingsByIdentity[trackIdentity] = rating
        optimisticTrackFavoritesByIdentity[trackIdentity] = MediaRating(rating: rating) == .favorite
        applyCurrentTrackRatingIfNeeded(track: track, rating: rating)
    }

    public func toggleTrackFavorite(_ track: Track) async {
        await setTrackFavorite(!isTrackFavorited(track), for: track)
    }

    public func canAddTrackToLibrary(_ track: Track) -> Bool {
        guard track.canAddToSourceLibrary, let catalogID = track.appleMusicCatalogID else { return false }
        return !acceptedSourceLibraryCatalogIDs.contains(catalogID)
            && !sourceLibraryCatalogIDsInFlight.contains(catalogID)
    }

    public func addTrackToLibrary(_ track: Track) async {
        guard canAddTrackToLibrary(track), let catalogID = track.appleMusicCatalogID else { return }
        sourceLibraryCatalogIDsInFlight.insert(catalogID)
        defer { sourceLibraryCatalogIDsInFlight.remove(catalogID) }
        let pending = ToastPayload(
            style: .info,
            iconSystemName: "text.badge.plus",
            title: "Adding to Library...",
            message: track.title,
            duration: 1,
            dedupeKey: "add-to-library-\(track.sourceScopedID)",
            showsActivityIndicator: true
        )
        toastCenter.show(pending)
        defer { toastCenter.dismiss(id: pending.id) }

        do {
            let outcome = try await syncCoordinator.addTrackToLibrary(track)
            acceptedSourceLibraryCatalogIDs.insert(catalogID)
            toastCenter.show(ToastPayload(
                style: .success,
                iconSystemName: "checkmark.circle.fill",
                title: outcome == .alreadyPresent ? "Already in Library" : "Added to Library",
                message: track.title,
                dedupeKey: "added-to-library-\(track.sourceScopedID)"
            ))
        } catch {
            toastCenter.show(ToastPayload(
                style: .error,
                iconSystemName: "exclamationmark.triangle.fill",
                title: "Couldn’t Add to Library",
                message: error.localizedDescription,
                dedupeKey: "add-to-library-failed-\(track.sourceScopedID)"
            ))
        }
    }

    /// Cycles through the ratings: none → favorite → disliked → none
    public func toggleRating() {
        Task { @MainActor [weak self] in
            await self?.toggleRatingOnMainActor()
        }
    }

    @MainActor
    func toggleRatingForTesting() async {
        await toggleRatingOnMainActor()
    }

    @MainActor
    private func toggleRatingOnMainActor() async {
        guard let track = currentTrack else { return }

        if track.isAppleMusic {
            if !isTrackFavorited(track) { await setTrackFavorite(true, for: track) }
            return
        }

        let newRating: MediaRating = switch currentRating {
        case .unrated: .favorite
        case .favorite: .disliked
        case .disliked: .unrated
        }
        await setTrackRating(newRating, for: track, showsConfirmation: false)
    }

    private func storeTrackRating(track: Track, rating: Int) async throws {
        if let trackRatingStoreHandlerForTesting {
            try await trackRatingStoreHandlerForTesting(track, rating)
            return
        }
        try await trackRatingLocalStore.storeTrackRating(track: track, rating: rating)
    }

    private func applyCurrentTrackRatingIfNeeded(track: Track, rating: Int) {
        guard let currentTrack, currentTrack.playbackIdentity == track.playbackIdentity else { return }
        self.currentTrack = currentTrack.withRating(rating)
        currentRating = MediaRating(rating: rating)
    }

    private func updateCurrentTrackIfNeeded(_ track: Track) {
        guard currentTrack?.playbackIdentity == track.playbackIdentity else { return }
        currentTrack = track
        currentRating = trackRating(track)
    }

    private func trackDisplayRating(for track: Track) -> Int {
        let trackIdentity = track.playbackIdentity
        if let optimisticRating = optimisticTrackRatingsByIdentity[trackIdentity] {
            return optimisticRating
        }
        if (track.isAppleMusic || track.favoriteState != nil),
           let optimisticFavorite = optimisticTrackFavoritesByIdentity[trackIdentity] {
            return optimisticFavorite ? 10 : 0
        }
        if track.favoriteState != nil {
            return track.isFavorite ? 10 : 0
        }
        return track.rating
    }

    private func trackWithDisplayRating(_ track: Track) -> Track {
        let displayRating = trackDisplayRating(for: track)
        guard displayRating != track.rating else { return track }
        return track.withRating(displayRating)
    }

    private func tracksWithDisplayRatings(_ tracks: [Track]) -> [Track] {
        let hasOverrides = !optimisticTrackRatingsByIdentity.isEmpty || !optimisticTrackFavoritesByIdentity.isEmpty
        var result = tracks
        for index in tracks.indices where hasOverrides || tracks[index].favoriteState != nil {
            let track = tracks[index]
            let rating = trackDisplayRating(for: track)
            if rating != track.rating { result[index] = track.withRating(rating) }
        }
        return result
    }

    // MARK: - Helpers

    private func playlistToastOpenHandler(for playlist: Playlist) -> (() -> Void) {
        { [weak self] in
            self?.navigationCoordinator.navigateFromNowPlaying(
                to: .playlist(id: playlist.id, sourceKey: playlist.sourceCompositeKey)
            )
        }
    }

    private func performTrackRatingMutation(_ track: Track, rating: Int?) async throws -> MutationOutcome {
        if let trackRatingMutationHandlerForTesting {
            try await trackRatingMutationHandlerForTesting(track, rating)
            return .completed
        }

        return try await mutationCoordinator.rateTrack(track, rating: rating)
    }

}
