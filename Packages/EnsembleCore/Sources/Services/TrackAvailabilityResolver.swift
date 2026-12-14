import AsyncAlgorithms
import Combine
import EnsembleAPI
import EnsembleSupport
import Foundation

/// Availability state for a single track.
public enum TrackAvailability: Sendable, Equatable {
    /// Can play — either downloaded or server reachable.
    case available
    /// Local media copy available, but server is unreachable.
    case availableDownloadedOnly
    /// Not downloaded and the track's server is offline (with classified reason).
    case unavailableServerOffline(reason: ServerConnectionFailureReason)
    /// Not downloaded and the device has no network connectivity.
    case unavailableNetworkOffline
    /// Not downloaded and the user has disabled Plex streaming over cellular.
    case unavailableCellularStreamingDisabled
    /// Playlist membership exists, but its source library is not synced locally.
    case unavailableLibraryNotSynced

    /// Whether the track can be played right now.
    public var canPlay: Bool {
        switch self {
        case .available, .availableDownloadedOnly:
            return true
        case .unavailableServerOffline, .unavailableNetworkOffline,
             .unavailableCellularStreamingDisabled, .unavailableLibraryNotSynced:
            return false
        }
    }

    /// Whether the UI should dim the track row.
    public var shouldDim: Bool { !canPlay }

    /// User-facing message shown when tapping an unavailable track.
    public var userMessage: String? {
        switch self {
        case .available, .availableDownloadedOnly:
            return nil
        case .unavailableNetworkOffline:
            return "Not available offline"
        case .unavailableCellularStreamingDisabled:
            return "Streaming on cellular is disabled"
        case .unavailableLibraryNotSynced:
            return "Library not synced"
        case .unavailableServerOffline(let reason):
            return reason.userMessage
        }
    }
}

/// Reactive track availability resolver that combines device connectivity,
/// per-server health state, and local download status.
///
/// Instead of maintaining per-track dictionaries, it publishes a `generation`
/// counter that increments on any state change. Views observe this counter
/// via `.onChange` and re-evaluate visibility for on-screen tracks.
@MainActor
@Observable
public final class TrackAvailabilityResolver {
    /// Incremented whenever connectivity, server state, or download state changes.
    /// Views should observe this and re-evaluate track availability for visible rows.
    public private(set) var availabilityGeneration: UInt64 = 0 {
        didSet { generationBroadcast.send(availabilityGeneration) }
    }
    @ObservationIgnored private let generationBroadcast = Broadcast<UInt64>()

    /// The current generation, then each increment.
    public func availabilityGenerations() -> AsyncStream<UInt64> {
        generationBroadcast.stream(startingWith: availabilityGeneration)
    }

    private let networkMonitor: NetworkMonitor
    @ObservationIgnored private let libraryChanges: LibraryChanges?
    private let serverHealthChecker: ServerHealthChecker
    private let artifactCache: PlaybackArtifactCache
    private var cancellables = Set<AnyCancellable>()
    private var subscriptions: [StreamSubscription] = []
    private var lastStreamingQuality = AudioQualityPreference.storedStreamingQuality()

    public init(
        networkMonitor: NetworkMonitor,
        serverHealthChecker: ServerHealthChecker,
        libraryChanges: LibraryChanges? = nil
    ) {
        self.libraryChanges = libraryChanges
        self.networkMonitor = networkMonitor
        self.serverHealthChecker = serverHealthChecker
        artifactCache = .shared

        setupObservers()
    }

    // MARK: - Resolve

    @MainActor
    final class QueueSnapshot {
        private var streamingBySource: [String?: TrackAvailability] = [:]
        lazy var quality = StreamingQuality(rawValue: AudioQualityPreference.storedStreamingQuality()) ?? .high
        lazy var artifacts = PlaybackArtifactCache.shared.snapshot()

        func streaming(for track: Track, resolver: TrackAvailabilityResolver) -> TrackAvailability {
            let source = track.sourceCompositeKey
            if let value = streamingBySource[source] { return value }
            let value = resolver.streamingAvailability(for: track)
            streamingBySource[source] = value
            return value
        }
    }

    @TaskLocal static var queueSnapshot: QueueSnapshot?

    public struct PlayabilitySnapshot: Sendable {
        let isConnected: Bool
        let isOnCellular: Bool
        let allowStreamingOnCellular: Bool
        let offlineServerKeys: Set<String>
        let quality: StreamingQuality
        let artifacts: PlaybackArtifactCache.Index?
        let artifactCache: PlaybackArtifactCache

        public func canPlay(_ track: Track) -> Bool {
            guard track.isPlayable else { return false }
            let streamingAvailable: Bool
            if !isConnected {
                streamingAvailable = false
            } else if isOnCellular, !track.isAppleMusic, !allowStreamingOnCellular {
                streamingAvailable = false
            } else if let serverKey = MediaSourceIdentity.parse(track.sourceCompositeKey)?.accountServerKey,
                offlineServerKeys.contains(serverKey)
            {
                streamingAvailable = false
            } else {
                streamingAvailable = true
            }
            if streamingAvailable { return true }
            if track.isDownloaded { return true }
            guard let artifacts else { return false }
            return artifacts.validatedURL(for: track, quality: quality, in: artifactCache) != nil
        }
    }

    public func makePlayabilitySnapshot() -> PlayabilitySnapshot {
        let isConnected = networkMonitor.isConnected
        let isOnCellular: Bool
        if case .online(.cellular) = networkMonitor.networkState {
            isOnCellular = true
        } else {
            isOnCellular = false
        }
        let allowStreamingOnCellular = AudioQualityPreference.storedAllowStreamingOnCellular()
        let offlineServerKeys = Set(
            serverHealthChecker.serverStates.compactMap { key, state in
                state == .offline ? key : nil
            }
        )
        let quality = StreamingQuality(rawValue: AudioQualityPreference.storedStreamingQuality()) ?? .high
        let needsArtifactIndex =
            !isConnected || (isOnCellular && !allowStreamingOnCellular) || !offlineServerKeys.isEmpty
        return PlayabilitySnapshot(
            isConnected: isConnected,
            isOnCellular: isOnCellular,
            allowStreamingOnCellular: allowStreamingOnCellular,
            offlineServerKeys: offlineServerKeys,
            quality: quality,
            artifacts: needsArtifactIndex ? artifactCache.snapshot() : nil,
            artifactCache: artifactCache
        )
    }

    public func canPlay(_ track: Track) -> Bool {
        track.isPlayable && availability(for: track).canPlay
    }

    public func availability(for track: Track) -> TrackAvailability {
        guard track.isLibraryAvailable else { return .unavailableLibraryNotSynced }
        let snapshot = Self.queueSnapshot
        let streaming = snapshot?.streaming(for: track, resolver: self) ?? streamingAvailability(for: track)
        guard streaming != .available else { return .available }
        let local: TrackAvailability = streaming == .unavailableNetworkOffline ? .availableDownloadedOnly : .available
        if track.isDownloaded { return local }
        if let snapshot {
            let url = snapshot.artifacts.validatedURL(for: track, quality: snapshot.quality, in: artifactCache)
            return url != nil ? local : streaming
        }
        let quality = StreamingQuality(rawValue: AudioQualityPreference.storedStreamingQuality()) ?? .high
        return artifactCache.hasCompletedArtifact(
            trackIdentity: track.playbackIdentity,
            sourceFingerprint: PlaybackArtifactKey.sourceFingerprint(for: track),
            requestedQuality: quality.rawValue,
            requireDirect: quality == .original
        ) ? local : streaming
    }

    private func streamingAvailability(for track: Track) -> TrackAvailability {
        guard networkMonitor.isConnected else { return .unavailableNetworkOffline }
        if case .online(.cellular) = networkMonitor.networkState, !track.isAppleMusic,
            !AudioQualityPreference.storedAllowStreamingOnCellular()
        {
            return .unavailableCellularStreamingDisabled
        }
        if let serverKey = extractServerKey(from: track.sourceCompositeKey),
            serverHealthChecker.serverStates[serverKey] == .offline
        {
            return .unavailableServerOffline(reason: serverHealthChecker.serverFailureReasons[serverKey] ?? .offline)
        }
        return .available
    }

    /// The "stream on cellular" setting changed; playability on cellular follows it.
    public func cellularStreamingPolicyDidChange() {
        bumpGeneration()
    }

    // MARK: - Private

    /// Observe network state, server health, and download changes to bump the generation counter.
    private func setupObservers() {
        // Network state changes
        subscriptions.append(networkMonitor.snapshots().map(\.state).removeDuplicates().observe(self) { resolver, _ in
            resolver.bumpGeneration()
        })

        subscriptions.append(PlaybackArtifactCache.changes.stream().observe(self) { resolver, _ in
            resolver.bumpGeneration()
        })

        // Server health state changes
        subscriptions.append(serverHealthChecker.snapshots().map(\.serverStates).removeDuplicates().observe(self) { resolver, _ in
            resolver.bumpGeneration()
        })

        // Download state changes — use deferred bump (5s) since download completions
        // don't affect playability of other tracks, only download icons/offline availability.
        // This prevents 8+ separate re-render cascades during bulk download sessions.
        if let libraryChanges {
            subscriptions.append(libraryChanges.events([.downloadsChanged]).observe(self) { resolver, _ in
                resolver.bumpGenerationDeferred()
            })
        }

        NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self else { return }
                let current = AudioQualityPreference.storedStreamingQuality()
                guard current != self.lastStreamingQuality else { return }
                self.lastStreamingQuality = current
                self.bumpGeneration()
            }
            .store(in: &cancellables)
    }

    private var generationBumpTask: Task<Void, Never>?
    private var generationDeferredBumpTask: Task<Void, Never>?

    /// Fast bump (100ms debounce) for network/server state changes.
    /// These affect playability immediately and need fast UI feedback.
    private func bumpGeneration() {
        generationBumpTask?.cancel()
        generationDeferredBumpTask?.cancel() // A fast bump supersedes any pending deferred bump
        generationDeferredBumpTask = nil
        generationBumpTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 100_000_000) // 100ms
            guard !Task.isCancelled else { return }
            self?.generationBumpTask = nil
            self?.applyGenerationBump()
        }
    }

    /// Deferred bump (5s debounce) for download state changes.
    /// Downloads completing don't affect playability of other tracks —
    /// only the download icon and offline availability. Coalesces
    /// multiple download completions into a single re-render cascade.
    private func bumpGenerationDeferred() {
        // Don't override a pending fast bump (network/server changes take priority)
        if let task = generationBumpTask, !task.isCancelled { return }
        generationDeferredBumpTask?.cancel()
        generationDeferredBumpTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 5_000_000_000) // 5s
            guard !Task.isCancelled else { return }
            self?.generationDeferredBumpTask = nil
            self?.applyGenerationBump()
        }
    }

    private func applyGenerationBump() {
        availabilityGeneration &+= 1
        EnsembleLogger.debug("🔄 TrackAvailabilityResolver: generation bumped to \(availabilityGeneration), serverStates=\(serverHealthChecker.serverStates.mapValues { $0.description })")
    }

    private func extractServerKey(from sourceCompositeKey: String?) -> String? {
        MediaSourceIdentity.parse(sourceCompositeKey)?.accountServerKey
    }
}
