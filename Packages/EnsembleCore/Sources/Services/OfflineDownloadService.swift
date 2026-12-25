import AVFoundation
import AsyncAlgorithms
import Combine
import CoreData
import EnsembleAPI
import EnsemblePersistence
import EnsembleSupport
import Foundation

public struct OfflineDownloadTargetSnapshot: Identifiable, Equatable, Sendable {
    public let id: String
    public let key: String
    public let kind: CDOfflineDownloadTarget.Kind
    public let ratingKey: String?
    public let sourceCompositeKey: String?
    public let displayName: String
    public let status: CDOfflineDownloadTarget.Status
    public let totalTrackCount: Int
    public let completedTrackCount: Int
    public let downloadedBytes: Int64
    public let progress: Float
    /// Number of tracks in a failed state
    public let failedTrackCount: Int

    public var isComplete: Bool {
        totalTrackCount > 0 && completedTrackCount >= totalTrackCount
    }
}

public struct OfflineDownloadQualityRefreshResult: Sendable {
    public let requeuedCount: Int
    public let skippedUnsupportedCount: Int

    public init(requeuedCount: Int, skippedUnsupportedCount: Int) {
        self.requeuedCount = requeuedCount
        self.skippedUnsupportedCount = skippedUnsupportedCount
    }
}

struct OfflineDownloadHealingSummary: Equatable, Sendable {
    let ranAt: Date?
    let orphanedCompletedDownloadsRemoved: Int
    let errorDescription: String?

    static let notRun = OfflineDownloadHealingSummary(
        ranAt: nil,
        orphanedCompletedDownloadsRemoved: 0,
        errorDescription: nil
    )

    var diagnosticsDescription: String {
        guard let ranAt else { return "not-run" }
        let timestamp = Self.diagnosticsDateFormatter.string(from: ranAt)
        let errorText = errorDescription ?? "none"
        return "removed=\(orphanedCompletedDownloadsRemoved),error=\(errorText),at=\(timestamp)"
    }

    private static let diagnosticsDateFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
}

actor DownloadVerificationCache {
    struct Artifacts: Codable, Equatable, Sendable {
        let source: String
        let track: String
        let modified: Date?
        let trackThumb: String?
        let album: String?
        let albumThumb: String?

        var artwork: [ArtworkIdentity] {
            var candidates: [ArtworkIdentity] = []
            if let trackThumb, !trackThumb.isEmpty, trackThumb != albumThumb || album?.isEmpty != false {
                candidates.append(
                    ArtworkIdentity(
                        ratingKey: track, type: .track, sourcePath: trackThumb, dateModified: modified,
                        requestedPixelDimension: ArtworkSize.detail.rawValue, sourceCompositeKey: source
                    ))
            }
            if let album, !album.isEmpty, let albumThumb, !albumThumb.isEmpty {
                candidates.append(
                    ArtworkIdentity(
                        ratingKey: album, type: .album, sourcePath: albumThumb, dateModified: nil,
                        requestedPixelDimension: ArtworkSize.detail.rawValue, sourceCompositeKey: source
                    ))
            }
            return candidates
        }
    }

    struct Snapshot: Sendable {
        let files: [String: DownloadFileStamp]
        let verified: [String: Entry]
        let recentlyHealed: Bool
    }

    struct Entry: Codable, Sendable {
        let stamp: DownloadFileStamp
        let duration: Int64
        var artifacts: Artifacts?
        var verifiedArtworkFiles: [String]?
        var lyrics: String?
    }

    private struct Store: Codable {
        let build: String
        var entries: [String: Entry] = [:]
    }

    private let url: URL
    private let build: String
    private lazy var store: Store = {
        if let data = try? Data(contentsOf: url),
            let saved = try? PropertyListDecoder().decode(Store.self, from: data),
            saved.build == build
        {
            return saved
        }
        return Store(build: build)
    }()
    private var dirty = false
    private var lastPass: (files: [String: DownloadFileStamp], finished: ContinuousClock.Instant)?

    init(
        url: URL = URL.cachesDirectory.appendingPathComponent("EnsembleDownloadVerification.plist"),
        build: String = ["CFBundleShortVersionString", "CFBundleVersion"]
            .map { Bundle.main.object(forInfoDictionaryKey: $0) as? String ?? "" }.joined(separator: "-")
    ) {
        self.url = url
        self.build = build
    }

    func inspect(in directory: URL = DownloadManager.downloadsDirectory) throws -> Snapshot {
        let files = try DownloadFileStamp.inventory(in: directory)
        let artwork = ArtworkDownloadManager.artworkDirectory
        let lyrics = EnsembleDirectories.applicationSupport.appendingPathComponent("Ensemble/LyricsCache")
        var checked = Set<String>()
        for (name, entry) in store.entries {
            guard files[name] == entry.stamp else {
                store.entries.removeValue(forKey: name)
                dirty = true
                continue
            }
            guard let state = entry.lyrics else { continue }
            if !FileManager.default.fileExists(atPath: lyrics.appendingPathComponent(state).path)
                || entry.verifiedArtworkFiles?.allSatisfy({ key in
                    if checked.contains(key) { return true }
                    guard FileManager.default.fileExists(atPath: artwork.appendingPathComponent(key).path) else {
                        return false
                    }
                    checked.insert(key)
                    return true
                }) != true
            {
                recordAudio(name, stamp: entry.stamp, duration: entry.duration)
                lastPass = nil
            }
        }
        let recent = lastPass.map { $0.finished.duration(to: .now) < .seconds(120) && $0.files == files } ?? false
        return Snapshot(files: files, verified: store.entries, recentlyHealed: recent)
    }

    func finish(_ snapshot: Snapshot) {
        lastPass = (snapshot.files, .now)
        save()
    }

    func recordAudio(_ name: String, stamp: DownloadFileStamp, duration: Int64) {
        store.entries[name] = Entry(stamp: stamp, duration: duration)
        dirty = true
    }

    func recordInstall(_ url: URL, duration: Int64) -> DownloadFileStamp? {
        lastPass = nil
        guard let stamp = try? DownloadFileStamp(at: url) else { return nil }
        recordAudio(url.lastPathComponent, stamp: stamp, duration: duration)
        return stamp
    }

    func recordArtifacts(_ artifacts: Artifacts, for name: String, stamp: DownloadFileStamp) {
        guard store.entries[name]?.stamp == stamp else { return }
        let state = "\(artifacts.track):\(artifacts.source):artifact-state"
            .replacingOccurrences(of: "[^a-zA-Z0-9_-]", with: "_", options: .regularExpression)
        store.entries[name]?.artifacts = artifacts
        store.entries[name]?.lyrics = state + ".json"
        store.entries[name]?.verifiedArtworkFiles = artifacts.artwork.map {
            ArtworkDownloadManager.cacheFilename(
                ratingKey: $0.ratingKey, type: $0.type, sourceCompositeKey: artifacts.source)
        }
        dirty = true
    }

    func save() {
        guard dirty else { return }
        do {
            try PropertyListEncoder().encode(store).write(to: url, options: .atomic)
            dirty = false
        } catch {
            EnsembleLogger.debug("Download verification cache save failed: \(error.localizedDescription)")
        }
    }
}

private struct TruncationScanCandidate: @unchecked Sendable {
    let downloadObjectID: NSManagedObjectID
    let title: String
    let filename: String
    let stamp: DownloadFileStamp
    let duration: Int64
    var expectedSeconds: Double { Double(duration) / 1_000 }
}

private struct TruncatedDownloadResult: @unchecked Sendable {
    let downloadObjectID: NSManagedObjectID
    let title: String
    let fileDuration: Double
    let expectedSeconds: Double
}

/// Describes why the download queue is currently idle or paused
public enum QueueStatusReason: Equatable, Sendable {
    case idle
    case downloading
    case waitingForWiFi
    case lowDataMode
    case offline
    case paused
}

/// Tracks progress of a target removal operation (per-track file deletion)
public struct RemovalProgress: Equatable, Sendable {
    public let targetTitle: String
    public let completed: Int
    public let total: Int
}

enum DownloadWorkMode: Equatable, Sendable {
    case interactivePlayback
    case foregroundIdle
    case background
}

enum OfflineDownloadRecoveryReason: Equatable, Sendable {
    case launch
    case foreground
    case backgroundURLSession(String)
    case systemWillSleep
    case systemDidWake
    case backgroundExpiration

    var logDescription: String {
        switch self {
        case .launch:
            return "launch"
        case .foreground:
            return "foreground"
        case .backgroundURLSession(let identifier):
            return "background-url-session(\(identifier))"
        case .systemWillSleep:
            return "system-will-sleep"
        case .systemDidWake:
            return "system-did-wake"
        case .backgroundExpiration:
            return "background-expiration"
        }
    }
}

@MainActor
@Observable
public final class OfflineDownloadService {
    @ObservationIgnored private let libraryChanges: LibraryChanges?
    public private(set) var targets: [OfflineDownloadTargetSnapshot] = [] {
        didSet {
            let keys = Set(targets.map(\.key))
            if keys != enabledTargetKeys { enabledTargetKeys = keys }
            publishSnapshot()
        }
    }
    private var enabledTargetKeys: Set<String> = []
    public private(set) var isQueueRunning = false {
        didSet {
            guard isQueueRunning != oldValue else { return }
            if isQueueRunning {
                foregroundWorkScheduler?.beginInteraction(.downloadTransfer)
            } else {
                foregroundWorkScheduler?.endInteraction(.downloadTransfer)
                Task { [verificationCache] in await verificationCache.save() }
            }
            publishSnapshot()
        }
    }
    /// Current reason the queue is idle/paused — observed by detail views for status banners
    public private(set) var queueStatusReason: QueueStatusReason = .idle {
        didSet { publishSnapshot() }
    }
    /// Per-target removal progress — keyed by target key, shown in DownloadsView during cleanup
    public private(set) var removalInProgress: [String: RemovalProgress] = [:] {
        didSet { publishSnapshot() }
    }
    /// Track source-scoped identities currently pending or actively downloading, used by track-list rows to show spinners.
    public private(set) var activeDownloadTrackIdentities: Set<String> = [] {
        didSet { publishSnapshot() }
    }

    /// Download state other services and views watch.
    public struct Snapshot: Equatable, Sendable {
        public var targets: [OfflineDownloadTargetSnapshot]
        public var isQueueRunning: Bool
        public var queueStatusReason: QueueStatusReason
        public var removalInProgress: [String: RemovalProgress]
        public var activeDownloadTrackIdentities: Set<String>
    }

    public var snapshot: Snapshot {
        Snapshot(
            targets: targets,
            isQueueRunning: isQueueRunning,
            queueStatusReason: queueStatusReason,
            removalInProgress: removalInProgress,
            activeDownloadTrackIdentities: activeDownloadTrackIdentities
        )
    }
    @ObservationIgnored private let snapshotBroadcast = Broadcast<Snapshot>()
    @ObservationIgnored private var publishedSnapshot: Snapshot?
    @ObservationIgnored private var lastPlaybackSensitivity: Bool?

    /// The current snapshot, then each change.
    public func snapshots() -> AsyncStream<Snapshot> {
        snapshotBroadcast.stream(startingWith: snapshot)
    }

    private func publishSnapshot() {
        let current = snapshot
        guard current != publishedSnapshot else { return }
        publishedSnapshot = current
        snapshotBroadcast.send(current)
    }
    internal private(set) var lastHealingSummary: OfflineDownloadHealingSummary = .notRun

    private let downloadManager: DownloadManagerProtocol
    private let targetRepository: OfflineDownloadTargetRepositoryProtocol
    private let libraryRepository: LibraryRepositoryProtocol
    private let playlistRepository: PlaylistRepositoryProtocol
    private let syncCoordinator: SyncCoordinator
    private let networkMonitor: NetworkMonitor
    private let backgroundExecutionCoordinator: OfflineDownloadBackgroundCoordinating
    private let artworkDownloadManager: ArtworkDownloadManagerProtocol
    private let toastCenter: ToastCenter
    private let lyricsService: LyricsService
    private let foregroundWorkScheduler: ForegroundWorkScheduling?
    private let launchRecoveryStartedAt: Date
    private let playbackArtifactCache = PlaybackArtifactCache.shared

    private var cancellables = Set<AnyCancellable>()
    private var subscriptions: [StreamSubscription] = []
    private var lastObservedSyncBySource: [String: Date] = [:]
    @ObservationIgnored private var syncReconcile: Task<Void, Never>?
    @ObservationIgnored private var pendingLibrarySyncs: [String: Date] = [:]
    @ObservationIgnored private var pendingPlaylistServerSourceKeys: Set<String> = []

    /// Coalesces expensive target progress refreshes so queue/network churn
    /// doesn't rebuild every target on each state transition.
    private var fullProgressRefreshTask: Task<Void, Never>?
    private var hasQueuedFullProgressRefresh = false
    private var deferredLaunchHealingTask: Task<Void, Never>?
    private var isRecoverySweepInFlight = false
    private var queuedRecoveryRequest: (reason: OfflineDownloadRecoveryReason, resumeEligibleWork: Bool)?

    private let verificationCache = DownloadVerificationCache()
    @ObservationIgnored private lazy var artifactQueue = DownloadArtifactQueue { @MainActor [weak self] in
        guard let self, !self.isQueueRunning else { return }
        await self.verificationCache.save()
    }
    @ObservationIgnored private var isHealing = false
    private var isUserPaused = false
    private var isLowPowerSuspended = false
    private var isPlaybackBufferLow = false
    private var retryDeadlines: [NSManagedObjectID: Date] = [:]
    private var retryWakeTask: Task<Void, Never>?
    private var retryDelays: [NSManagedObjectID: TimeInterval] = [:]
    private var isAppInBackground = false
    private var allowsBackgroundContinuation = false
    private var isPlaybackSensitive = false
    private var isNetworkPolicyOverridden = false
    private var networkPolicyOverrideTask: Task<Void, Never>?
    internal var networkPolicyOverrideDuration: TimeInterval = 60 * 60
    private let retryPolicy = DownloadRetryPolicy()
    @ObservationIgnored private lazy var targetReconciler = DownloadTargetReconciler(
        dependencies: .init(
            targetRepository: targetRepository,
            libraryRepository: libraryRepository,
            playlistRepository: playlistRepository,
            downloadManager: downloadManager,
            currentDownloadQuality: { [weak self] in self?.currentDownloadQuality() ?? "original" },
            didRemoveDownloads: { [weak self] references in
                await self?.didRemoveDownloads(references)
            },
            sharedPlaylistContents: { [weak self] rowID in await self?.sharedPlaylistContents?(rowID) ?? .unavailable },
            committedSharedPlaylist: { [weak self] rowID in await self?.committedSharedPlaylist?(rowID) ?? .unavailable
            },
            filterVisibleFavoriteTracks: { [weak self] tracks in self?.filterVisibleFavoriteTracks?(tracks) ?? tracks }
        )
    )
    var sharedPlaylistContents: (@MainActor (String) async -> DownloadTargetReconciler.SharedPlaylistContents)?
    var committedSharedPlaylist: (@MainActor (String) async -> DownloadTargetReconciler.SharedPlaylistContents)?
    var sharedPlaylistAccount: (@MainActor () -> String?)?
    var filterVisibleFavoriteTracks: (@MainActor ([Track]) -> [Track])?
    @ObservationIgnored private var sharedPlaylistReconcile: Task<Void, Never>?
    @ObservationIgnored private var isSharedPlaylistReconcileDue = false
    @ObservationIgnored private var favoritesReconcile: Task<Void, Never>?
    @ObservationIgnored private var isFavoritesReconcileDue = false
    @ObservationIgnored private lazy var cleanupCoordinator = OfflineDownloadCleanupCoordinator(
        dependencies: .init(
            downloadManager: downloadManager,
            targetRepository: targetRepository,
            didRemoveDownloads: { [weak self] references in
                await self?.didRemoveDownloads(references)
            }
        )
    )
    @ObservationIgnored private lazy var notificationBridge = OfflineDownloadNotificationBridge(
        dependencies: .init(
            fetchPendingDownloadCount: { [weak self] in
                guard let self else { return 0 }
                return (try? await self.downloadManager.countPendingDownloads()) ?? 0
            },
            refreshActiveDownloadTrackIdentities: { [weak self] in
                await self?.refreshActiveDownloadTrackIdentities()
            },
            refreshViewContext: {
                CoreDataStack.shared.refreshViewContext()
            },
            postDownloadsDidChange: { [weak self] in
                self?.libraryChanges?.send(.downloadsChanged)
            },
            showCompletionToast: { [weak self] in
                self?.toastCenter.show(
                    ToastPayload(
                        style: .success,
                        iconSystemName: "arrow.down.circle.fill",
                        title: "Downloads Complete"
                    )
                )
            }
        )
    )
    @ObservationIgnored private lazy var targetProgressController = OfflineDownloadTargetProgressController(
        dependencies: .init(
            downloadManager: downloadManager,
            targetRepository: targetRepository,
            canExecuteDownloads: { [weak self] in self?.canExecuteDownloads ?? false },
            isQueueRunning: { [weak self] in self?.isQueueRunning ?? false },
            reconcileTarget: { [weak self] key in
                guard let self else { return }
                try await self.reconcileTarget(key: key)
            }
        )
    )
    private var backgroundProgress = OfflineDownloadBatchProgress()
    private var isInstallingNativeReceipts = false
    private var backgroundHandoff: Task<Void, Never>?
    private let backgroundDownloads: BackgroundDownload
    @ObservationIgnored private lazy var transferExecutor = DownloadTransferExecutor(
        dependencies: .init(
            downloadManager: downloadManager,
            fetchDirectDownloadURL: { [weak self] track, quality in
                guard let self, self.canRunQueueAutomatically else { throw URLError(.dataNotAllowed) }
                return try await self.syncCoordinator.getDownloadURL(for: track, quality: quality)
            },
            fetchOfflineDownloadQueueMedia: { [weak self] ctx, quality in
                guard let self, self.canRunQueueAutomatically, let policy = self.effectiveDownloadNetworkPolicy else { throw URLError(.dataNotAllowed) }
                return try await self.syncCoordinator.getOfflineDownloadQueueMedia(for: ctx.domainTrack, quality: quality, networkPolicy: policy,
                    transferIdentity: DownloadTransferExecutor.transferIdentity(ctx.downloadObjectID, quality: quality),
                    backgroundDownloads: self.backgroundDownloads,
                    progress: { [weak self] received, expected in
                        await self?.reportTransferProgress(ctx.downloadObjectID, received: received, expected: expected)
                    })
            },
            shouldAttemptDirectFallback: { [weak self] error, ctx in
                guard let self else { return false }
                return self.shouldAttemptDirectFallback(after: error, for: ctx)
            },
            performDirectDownload: { [weak self] url, downloadID, estimatedSize in
                guard let self, self.canRunQueueAutomatically, let policy = self.effectiveDownloadNetworkPolicy else { throw URLError(.dataNotAllowed) }
                return try await DownloadTransferExecutor.downloadWithProgress(
                    from: url,
                    downloadID: downloadID,
                    estimatedSize: estimatedSize,
                    downloadManager: self.downloadManager,
                    networkPolicy: policy, backgroundDownloads: self.backgroundDownloads,
                    progress: { [weak self] received, expected in
                        await self?.reportTransferProgress(downloadID, received: received, expected: expected)
                    }
                )
            },
            didComplete: { [weak self] ctx, fileURL in
                guard let self else { return }
                let stamp = await self.verificationCache.recordInstall(fileURL, duration: ctx.trackDuration)
                await self.enqueueArtifactReconciliation(ctx: ctx, filename: fileURL.lastPathComponent, stamp: stamp)
            },
            scheduleDownloadsChanged: { [weak self] in
                self?.notificationBridge.scheduleDownloadsChanged()
            },
            isStillReferenced: { [weak self] ctx in
                guard let self else { throw CancellationError() }
                let reference = OfflineTrackReference(
                    trackRatingKey: ctx.trackRatingKey,
                    trackSourceCompositeKey: ctx.sourceCompositeKey
                )
                return try await self.targetRepository.hasAnyMembership(for: reference)
            },
            restoredTransfer: { [weak self] ctx, quality in
                guard let self else { return nil }
                let identity = DownloadTransferExecutor.transferIdentity(ctx.downloadObjectID, quality: quality)
                let completed = await self.backgroundDownloads.completedIdentities().contains(identity)
                guard completed || self.canRunQueueAutomatically else { return nil }
                return try await self.backgroundDownloads.existingFile(
                    identity: identity, policy: self.effectiveDownloadNetworkPolicy ?? DownloadNetworkPolicy(),
                    progress: { [weak self] received, expected in
                        await self?.reportTransferProgress(ctx.downloadObjectID, received: received, expected: expected)
                    }
                )
            },
            discardTransfer: { [backgroundDownloads] ctx, quality in
                await backgroundDownloads.discard(identity: DownloadTransferExecutor.transferIdentity(ctx.downloadObjectID, quality: quality))
            },
            matchingPlaybackArtifact: { [playbackArtifactCache] ctx, quality in
                playbackArtifactCache.completedArtifact(
                    trackIdentity: ctx.domainTrack.playbackIdentity,
                    sourceFingerprint: PlaybackArtifactKey.sourceFingerprint(for: ctx.domainTrack),
                    requestedQuality: quality.rawValue,
                    requireDirect: quality == .original
                )
            },
            validationProgress: { [weak self] ctx, fraction in
                await self?.reportBackgroundProgress(ctx.downloadObjectID, fraction: 0.9 + 0.09 * fraction)
            },
            rejectPlaybackArtifact: { [playbackArtifactCache] url in
                playbackArtifactCache.removeArtifact(at: url)
            }
        )
    )
    @ObservationIgnored private lazy var queueCoordinator = DownloadQueueCoordinator(
        dependencies: .init(
            canRunAutomatically: { [weak self] in self?.canRunQueueAutomatically ?? false },
            setQueueRunning: { [weak self] value in self?.isQueueRunning = value },
            refreshQueueStatus: { [weak self] in self?.refreshQueueStatusReason() },
            fetchPendingCount: { [weak self] in
                guard let self else { return 0 }
                return (try? await self.downloadManager.countPendingDownloads()) ?? 0
            },
            currentWorkMode: { [weak self] in self?.currentDownloadWorkMode ?? .foregroundIdle },
            queueWorkerCount: { [weak self] pendingCount, workMode in
                self?.queueWorkerCount(forPendingCount: pendingCount, workMode: workMode) ?? 1
            },
            runWorker: { [weak self] applyInteractiveCooldown in
                guard let self else { return false }
                return await self.workerLoop(applyInteractiveCooldown: applyInteractiveCooldown)
            },
            applyNetworkPolicy: { [weak self] in
                try? await self?.applyNetworkPolicy()
            },
            finishBackgroundTask: { [weak self] success in
                guard let self else { return }
                self.backgroundExecutionCoordinator.finishCurrentTask(success: success)
                self.allowsBackgroundContinuation = false
                self.backgroundProgress = OfflineDownloadBatchProgress()
            },
            showCompletionToast: { [weak self] in
                guard let self, self.retryDeadlines.isEmpty else { return }
                self.notificationBridge.showQueueCompletionToast()
            }
        )
    )

    private static let maxConcurrentDownloads = 2
    private static let interactivePlaybackConcurrentDownloads = 1
    private static let interactivePlaybackRefreshDelayNs: UInt64 = 1_500_000_000
    private static let foregroundIdleRefreshDelayNs: UInt64 = 250_000_000
    private static let backgroundRefreshDelayNs: UInt64 = 2_500_000_000
    private static let interactivePlaybackWorkerCooldownNs: UInt64 = 750_000_000
    private static let deferredLaunchHealingDelayNs: UInt64 = 8_000_000_000
    private static let launchForegroundRecoveryGrace: TimeInterval = 8

    public init(
        downloadManager: DownloadManagerProtocol,
        targetRepository: OfflineDownloadTargetRepositoryProtocol,
        libraryRepository: LibraryRepositoryProtocol,
        playlistRepository: PlaylistRepositoryProtocol,
        syncCoordinator: SyncCoordinator,
        networkMonitor: NetworkMonitor,
        backgroundExecutionCoordinator: OfflineDownloadBackgroundCoordinating,
        artworkDownloadManager: ArtworkDownloadManagerProtocol,
        toastCenter: ToastCenter,
        lyricsService: LyricsService,
        foregroundWorkScheduler: ForegroundWorkScheduling? = nil,
        powerStateMonitor: PowerStateMonitor? = nil,
        launchRecoveryStartedAt: Date = Date(),
        backgroundDownloads: BackgroundDownload = .shared,
        libraryChanges: LibraryChanges? = nil
    ) {
        self.libraryChanges = libraryChanges
        self.backgroundDownloads = backgroundDownloads
        self.downloadManager = downloadManager
        self.targetRepository = targetRepository
        self.libraryRepository = libraryRepository
        self.playlistRepository = playlistRepository
        self.syncCoordinator = syncCoordinator
        self.networkMonitor = networkMonitor
        self.backgroundExecutionCoordinator = backgroundExecutionCoordinator
        self.artworkDownloadManager = artworkDownloadManager
        self.toastCenter = toastCenter
        self.lyricsService = lyricsService
        self.foregroundWorkScheduler = foregroundWorkScheduler
        self.launchRecoveryStartedAt = launchRecoveryStartedAt

        // Clean up legacy keys from the old transcode blacklist approach.
        UserDefaults.standard.removeObject(forKey: "offlineTranscodeUnsupportedServerKeys")
        UserDefaults.standard.removeObject(forKey: "offlineTranscodeProfileV2Migrated")

        backgroundExecutionCoordinator.onExecutionRequested = { [weak self] in
            Task { @MainActor in
                await self?.handleBackgroundExecutionRequest()
            }
        }
        backgroundExecutionCoordinator.onExpiration = { [weak self] in
            self?.handleBackgroundTaskExpiration()
        }
        backgroundExecutionCoordinator.onBackgroundURLSessionEvents = { [weak self] identifier, completion in
            Task { @MainActor in
                guard let self else {
                    completion()
                    return
                }
                await self.handleBackgroundURLSessionEvents(identifier: identifier, completion: completion)
            }
        }
        backgroundExecutionCoordinator.onSystemWillSleep = { [weak self] in
            Task { @MainActor in
                await self?.handleSystemWillSleep()
            }
        }
        backgroundExecutionCoordinator.onSystemDidWake = { [weak self] in
            Task { @MainActor in
                await self?.handleSystemDidWake()
            }
        }

        guard PlatformCapabilities.supportsOfflineDownloads else { return }

        observeNetworkState()
        if let powerStateMonitor {
            subscriptions.append(powerStateMonitor.snapshots().map(\.isLowPowerMode).removeDuplicates().dropFirst().observe(self) { service, isLowPower in
                Task { await service.setLowPowerModePaused(isLowPower) }
            })
        }
        observeSyncCompletions()

        Task {
            await recoverInterruptedDownloads(reason: .launch, resumeEligibleWork: true)
        }
    }

    // MARK: - Public API

    /// Called when PMS download queue completes an item (via WebSocket activity event).
    /// Restarts the download queue if it's idle, ensuring prepared downloads are picked up.
    public func handleDownloadQueueCompleted() async {
        guard PlatformCapabilities.supportsOfflineDownloads else { return }
        guard !queueCoordinator.hasActiveTask else { return }
        EnsembleLogger.debug("⬇️ WebSocket: download queue completed — restarting idle queue")
        startQueueIfNeeded()
    }

    public func refreshState() async {
        await refreshTargetSnapshots()
        await refreshAllTargetProgresses()
    }

    /// Extended refresh that also runs download file self-healing.
    /// Use for pull-to-refresh to detect missing files and orphaned targets.
    public func refreshStateWithHealing() async {
        await runDownloadHealing(force: true)
        await refreshState()
    }

    public func isLibraryDownloadEnabled(sourceCompositeKey: String) -> Bool {
        enabledTargetKeys.contains(
            Self.targetKey(kind: .library, ratingKey: nil, sourceCompositeKey: sourceCompositeKey))
    }

    public func isAlbumDownloadEnabled(_ album: Album) -> Bool {
        guard let sourceCompositeKey = album.sourceCompositeKey else { return false }
        return enabledTargetKeys.contains(
            Self.targetKey(
                kind: .album,
                ratingKey: album.id,
                sourceCompositeKey: sourceCompositeKey
            )
        )
    }

    public func isArtistDownloadEnabled(_ artist: Artist) -> Bool {
        guard let sourceCompositeKey = artist.sourceCompositeKey else { return false }
        return enabledTargetKeys.contains(
            Self.targetKey(
                kind: .artist,
                ratingKey: artist.id,
                sourceCompositeKey: sourceCompositeKey
            )
        )
    }

    public func isPlaylistDownloadEnabled(_ playlist: Playlist) -> Bool {
        guard let sourceCompositeKey = playlist.itemSourceKey else { return false }
        return enabledTargetKeys.contains(
            Self.targetKey(
                kind: .playlist,
                ratingKey: playlist.id,
                sourceCompositeKey: sourceCompositeKey
            )
        )
    }

    var downloadedPlexPlaylistServerSourceKeys: Set<String> {
        Self.downloadedPlexPlaylistServerSourceKeys(in: targets)
    }

    static func downloadedPlexPlaylistServerSourceKeys(
        in targets: [OfflineDownloadTargetSnapshot]
    ) -> Set<String> {
        Set(targets.compactMap { target in
            guard target.kind == .playlist,
                  let sourceKey = target.sourceCompositeKey,
                  MediaSourceIdentity.sourceType(from: sourceKey) == .plex else {
                return nil
            }
            return MediaSourceIdentity.serverSourceKey(from: sourceKey)
        })
    }

    // MARK: - Favorites Download Target

    /// Target key for the cross-library favorites download target
    public static let favoritesTargetKey = "offline:favorites:*:*"

    public func isFavoritesDownloadEnabled() -> Bool {
        enabledTargetKeys.contains(Self.favoritesTargetKey)
    }

    public func setFavoritesDownloadEnabled(isEnabled: Bool) async {
        guard PlatformCapabilities.supportsOfflineDownloads else { return }
        let key = Self.favoritesTargetKey
        if isEnabled {
            await enableTarget(
                key: key,
                kind: .favorites,
                ratingKey: nil,
                sourceCompositeKey: nil,
                displayName: "Favorites"
            )
        } else {
            await disableTarget(key: key)
        }
    }

    /// Reconciles the favorites download target if it exists.
    /// Called after rating changes and source syncs to keep downloaded favorites in sync.
    public func reconcileFavoritesTargetIfEnabled() async {
        guard PlatformCapabilities.supportsOfflineDownloads else { return }
        guard isFavoritesDownloadEnabled() else { return }
        do {
            try await reconcileTarget(key: Self.favoritesTargetKey)
            await refreshTargetSnapshots()
            startQueueIfNeeded()
        } catch {
            EnsembleLogger.debug("❌ Failed reconciling favorites target: \(error.localizedDescription)")
        }
    }

    public func scheduleFavoritesReconcile() {
        isFavoritesReconcileDue = true
        guard favoritesReconcile == nil else { return }
        favoritesReconcile = Task { [weak self] in
            while let self, self.isFavoritesReconcileDue {
                self.isFavoritesReconcileDue = false
                await self.reconcileFavoritesTargetIfEnabled()
            }
            self?.favoritesReconcile = nil
        }
    }

    func observeFavoritesVisibility(
        hiddenMediaStore: HiddenMediaStore,
        accountManager: AccountManager
    ) {
        subscriptions.append(
            hiddenMediaStore.snapshots().dropFirst().observe(self) { service, _ in
                service.scheduleFavoritesReconcile()
            })
        subscriptions.append(
            accountManager.sourceConfigurations().dropFirst().observe(self) { service, _ in
                service.scheduleFavoritesReconcile()
            })
    }

    // MARK: - Library Download Target

    public func setLibraryDownloadEnabled(
        sourceCompositeKey: String,
        displayName: String,
        isEnabled: Bool
    ) async {
        guard PlatformCapabilities.supportsOfflineDownloads else { return }
        let key = Self.targetKey(kind: .library, ratingKey: nil, sourceCompositeKey: sourceCompositeKey)
        if isEnabled {
            await enableTarget(
                key: key,
                kind: .library,
                ratingKey: nil,
                sourceCompositeKey: sourceCompositeKey,
                displayName: displayName
            )
        } else {
            await disableTarget(key: key)
        }
    }

    public func setAlbumDownloadEnabled(_ album: Album, isEnabled: Bool) async {
        guard PlatformCapabilities.supportsOfflineDownloads else { return }
        guard let sourceCompositeKey = album.sourceCompositeKey else { return }
        let key = Self.targetKey(kind: .album, ratingKey: album.id, sourceCompositeKey: sourceCompositeKey)
        if isEnabled {
            await enableTarget(
                key: key,
                kind: .album,
                ratingKey: album.id,
                sourceCompositeKey: sourceCompositeKey,
                displayName: album.title
            )
            // Cache album artwork for offline use
            await cacheArtworkForTarget(
                ratingKey: album.id,
                thumbPath: album.thumbPath,
                sourceKey: sourceCompositeKey,
                type: .album
            )
        } else {
            await disableTarget(key: key)
        }
    }

    public func setArtistDownloadEnabled(_ artist: Artist, isEnabled: Bool) async {
        guard PlatformCapabilities.supportsOfflineDownloads else { return }
        guard let sourceCompositeKey = artist.sourceCompositeKey else { return }
        let key = Self.targetKey(kind: .artist, ratingKey: artist.id, sourceCompositeKey: sourceCompositeKey)
        if isEnabled {
            await enableTarget(
                key: key,
                kind: .artist,
                ratingKey: artist.id,
                sourceCompositeKey: sourceCompositeKey,
                displayName: artist.name
            )
            // Cache artist artwork for offline use
            await cacheArtworkForTarget(
                ratingKey: artist.id,
                thumbPath: artist.thumbPath,
                sourceKey: sourceCompositeKey,
                type: .artist
            )
        } else {
            await disableTarget(key: key)
        }
    }

    public func setPlaylistDownloadEnabled(_ playlist: Playlist, isEnabled: Bool) async {
        guard PlatformCapabilities.supportsOfflineDownloads else { return }
        guard let sourceCompositeKey = playlist.itemSourceKey else { return }
        let key = Self.targetKey(kind: .playlist, ratingKey: playlist.id, sourceCompositeKey: sourceCompositeKey)
        if isEnabled {
            var cloudAccount: String?
            if sourceCompositeKey == Playlist.cloudPlaylistKey {
                guard let account = sharedPlaylistAccount?() else { return }
                cloudAccount = account
            }
            await enableTarget(
                key: key,
                kind: .playlist,
                ratingKey: playlist.id,
                sourceCompositeKey: sourceCompositeKey,
                displayName: playlist.title,
                cloudAccount: cloudAccount
            )
            // Cache playlist composite artwork for offline use
            await cacheArtworkForTarget(
                ratingKey: playlist.id,
                thumbPath: playlist.compositePath,
                sourceKey: sourceCompositeKey,
                type: .playlist
            )
        } else {
            await disableTarget(key: key)
        }
    }

    public func removeTarget(key: String) async {
        await disableTarget(key: key)
    }

    /// Remove all download targets, memberships, and downloaded files.
    public func removeAllDownloads() async {
        // Explicit removal owns both queue cancellation and ending background execution.
        retryWakeTask?.cancel()
        retryDeadlines.removeAll()
        retryDelays.removeAll()
        await stopQueueForSuspension()
        isQueueRunning = false
        refreshQueueStatusReason()

        do {
            // Delete all targets and memberships from CoreData
            try await targetRepository.deleteAllTargets()

            // Delete all download records and files from disk
            try await downloadManager.deleteAllDownloads()
            await backgroundDownloads.retain(identities: [])

            // Clear local state
            removalInProgress.removeAll()
            targets.removeAll()

            notificationBridge.notifyDownloadsChangedImmediately()

            EnsembleLogger.debug("🗑️ Removed all downloads, targets, and files")
        } catch {
            EnsembleLogger.debug("❌ Failed to remove all downloads: \(error.localizedDescription)")
        }
    }

    /// Re-download completed tracks in a target whose stored quality differs from
    /// the current download quality setting. Failed tracks remain owned by retry.
    public func redownloadTargetAtCurrentQuality(key: String) async -> OfflineDownloadQualityRefreshResult {
        guard PlatformCapabilities.supportsOfflineDownloads else { return OfflineDownloadQualityRefreshResult(requeuedCount: 0, skippedUnsupportedCount: 0) }
        do {
            try await reconcileTarget(key: key)

            let desiredQuality = currentDownloadQuality()
            let references = try await targetRepository.fetchTrackReferences(targetKey: key)
            var downloadsByKey = try await downloadManager.fetchDownloadsBatch(forReferences: references)
            if downloadsByKey.values.contains(where: { $0.downloadStatus == .downloading && $0.quality != desiredQuality }) {
                await stopQueueForSuspension(finishBackgroundTask: false)
                downloadsByKey = try await downloadManager.fetchDownloadsBatch(forReferences: references)
            }
            var requeuedCount = 0

            for ref in references {
                let lookupKey = "\(ref.trackSourceCompositeKey)|\(ref.trackRatingKey)"

                guard let download = downloadsByKey[lookupKey] else {
                    _ = try await downloadManager.createDownload(
                        forTrackRatingKey: ref.trackRatingKey,
                        sourceCompositeKey: ref.trackSourceCompositeKey,
                        quality: desiredQuality
                    )
                    requeuedCount += 1
                    continue
                }

                let currentQuality = (download.downloadStatus == .completed ? download.installedQuality : download.quality) ?? "original"
                guard currentQuality != desiredQuality else { continue }

                switch download.downloadStatus {
                case .completed:
                    try await downloadManager.requeueDownload(download.objectID, quality: desiredQuality)
                    requeuedCount += 1
                case .pending, .downloading, .paused:
                    try await downloadManager.updateDownloadStatus(
                        download.objectID,
                        status: download.downloadStatus,
                        quality: desiredQuality
                    )
                case .failed:
                    continue
                }
            }

            if requeuedCount > 0 {
                await refreshAllTargetProgresses()
                startQueueIfNeeded()

                await requestBackgroundExecutionIfNeeded()
                notificationBridge.notifyDownloadsChangedImmediately()
            } else {
                await refreshTargetProgress(forTargetKey: key)
                await refreshTargetSnapshots()
            }

            await reconcileNativeTransfers()
            startQueueIfNeeded()

            EnsembleLogger.debug(
                "🔄 Redownload target at current quality: key=\(key) quality=\(desiredQuality) requeued=\(requeuedCount)"
            )

            return OfflineDownloadQualityRefreshResult(
                requeuedCount: requeuedCount,
                skippedUnsupportedCount: 0
            )
        } catch {
            EnsembleLogger.debug("❌ OfflineDownloadService: Failed redownloading target \(key): \(error.localizedDescription)")
            return OfflineDownloadQualityRefreshResult(requeuedCount: 0, skippedUnsupportedCount: 0)
        }
    }

    private func scheduleSyncReconcile(librarySyncs: [String: Date], playlistServerSourceKeys: Set<String>) {
        pendingLibrarySyncs.merge(librarySyncs) { max($0, $1) }
        pendingPlaylistServerSourceKeys.formUnion(playlistServerSourceKeys)
        guard syncReconcile == nil else { return }
        syncReconcile = Task { [weak self] in
            while let self, !self.pendingLibrarySyncs.isEmpty || !self.pendingPlaylistServerSourceKeys.isEmpty {
                await self.reconcilePendingSyncs()
            }
            self?.syncReconcile = nil
        }
    }

    private func reconcilePendingSyncs() async {
        let librarySyncs = pendingLibrarySyncs
        let playlistServerSourceKeys = pendingPlaylistServerSourceKeys
        pendingLibrarySyncs = [:]
        pendingPlaylistServerSourceKeys = []

        let librariesSucceeded = await reconcileAfterRefresh(
            librarySourceKeys: Set(librarySyncs.keys), playlistServerSourceKeys: []
        )
        let playlistsSucceeded = await reconcileAfterRefresh(
            librarySourceKeys: [], playlistServerSourceKeys: playlistServerSourceKeys
        )
        guard !librariesSucceeded || !playlistsSucceeded else { return }
        for (key, syncDate) in librarySyncs where lastObservedSyncBySource[key] == syncDate {
            lastObservedSyncBySource.removeValue(forKey: key)
        }
    }

    /// Reconciles persisted offline targets for library and playlist phases that
    /// completed successfully. Queue policy remains owned by the download service.
    public func reconcileAfterRefresh(
        librarySourceKeys: Set<String>,
        playlistServerSourceKeys: Set<String>
    ) async -> Bool {
        guard PlatformCapabilities.supportsOfflineDownloads else { return true }
        guard !Task.isCancelled else { return false }
        guard !librarySourceKeys.isEmpty || !playlistServerSourceKeys.isEmpty else { return true }

        let allTargets: [CDOfflineDownloadTarget]
        do {
            allTargets = try await targetRepository.fetchTargets()
        } catch {
            EnsembleLogger.debug("Failed fetching offline targets after sync: \(error.localizedDescription)")
            return false
        }
        guard !Task.isCancelled else { return false }

        let libraryTargets = allTargets
            .filter {
                guard let sourceKey = $0.sourceCompositeKey,
                      librarySourceKeys.contains(sourceKey) else {
                    return false
                }
                return $0.targetKind == .library || $0.targetKind == .album || $0.targetKind == .artist
            }
            .sorted { $0.key < $1.key }
            .map(targetDescriptor(for:))
        let favoritesTarget = librarySourceKeys.isEmpty
            ? nil
            : allTargets.first { $0.key == Self.favoritesTargetKey }.map(targetDescriptor(for:))
        let playlistTargets = allTargets
            .filter {
                guard $0.targetKind == .playlist, let sourceKey = $0.sourceCompositeKey else { return false }
                if sourceKey == Playlist.cloudPlaylistKey { return !librarySourceKeys.isEmpty }
                return playlistServerSourceKeys.contains(sourceKey)
            }
            .sorted { $0.key < $1.key }
            .map(targetDescriptor(for:))
        let targets = libraryTargets + (favoritesTarget.map { [$0] } ?? []) + playlistTargets
        guard !targets.isEmpty else { return !Task.isCancelled }

        defer { startQueueIfNeeded() }
        var succeeded = true
        for target in targets {
            guard !Task.isCancelled else { return false }
            let refreshProgress = !isAppInBackground
                && (foregroundWorkScheduler?.isIdleForNonessentialWork ?? true)
            do {
                try await reconcileTarget(target, refreshProgress: refreshProgress)
            } catch DownloadTargetReconciler.ReconcileError.sharedPlaylistUnavailable {
                continue
            } catch {
                EnsembleLogger.debug(
                    "Failed reconciling offline target after sync: \(error.localizedDescription)"
                )
                succeeded = false
            }
        }
        guard !Task.isCancelled else { return false }

        if !isAppInBackground {
            if foregroundWorkScheduler?.isIdleForNonessentialWork == false {
                scheduleFullProgressRefresh()
            }
            await refreshTargetSnapshots()
        }
        return succeeded && !Task.isCancelled
    }

    public func scheduleSharedPlaylistReconcile() {
        isSharedPlaylistReconcileDue = true
        guard sharedPlaylistReconcile == nil else { return }
        sharedPlaylistReconcile = Task { [weak self] in
            while let self, self.isSharedPlaylistReconcileDue {
                self.isSharedPlaylistReconcileDue = false
                await self.reconcileSharedPlaylistTargets()
            }
            self?.sharedPlaylistReconcile = nil
        }
    }

    private func reconcileSharedPlaylistTargets() async {
        guard PlatformCapabilities.supportsOfflineDownloads,
            let targets = try? await targetRepository.fetchTargets()
        else { return }
        let shared = targets.filter { $0.targetKind == .playlist && $0.sourceCompositeKey == Playlist.cloudPlaylistKey }
        guard !shared.isEmpty else { return }
        defer { startQueueIfNeeded() }
        for target in shared.map(targetDescriptor(for:)) {
            guard !Task.isCancelled else { return }
            do {
                try await reconcileTarget(target, refreshProgress: !isAppInBackground)
            } catch DownloadTargetReconciler.ReconcileError.sharedPlaylistUnavailable {
                continue
            } catch {
                EnsembleLogger.debug("Failed reconciling a Shared Playlist download: \(error.localizedDescription)")
            }
        }
        if !isAppInBackground { await refreshTargetSnapshots() }
    }

    /// Requeue a failed/offline download for a specific track and wake the queue immediately.
    public func retryDownload(trackRatingKey: String, sourceCompositeKey: String?) async {
        guard PlatformCapabilities.supportsOfflineDownloads else { return }
        guard let sourceCompositeKey,
              MediaSourceIdentity.parse(sourceCompositeKey) != nil else {
            EnsembleLogger.debug("❌ Retry download failed: invalid music source")
            return
        }
        do {
            let existing = try await downloadManager.fetchDownload(
                forTrackRatingKey: trackRatingKey,
                sourceCompositeKey: sourceCompositeKey
            )
            let quality = existing?.quality ?? currentDownloadQuality()

            try await downloadManager.deleteDownload(
                forTrackRatingKey: trackRatingKey,
                sourceCompositeKey: sourceCompositeKey
            )
            _ = try await downloadManager.createDownload(
                forTrackRatingKey: trackRatingKey,
                sourceCompositeKey: sourceCompositeKey,
                quality: quality
            )

            EnsembleLogger.debug(
                "🔁 Retrying download: track=\(trackRatingKey) source=\(sourceCompositeKey) quality=\(quality)"
            )

            await refreshAllTargetProgresses()
            startQueueIfNeeded()

            await requestBackgroundExecutionIfNeeded()
        } catch {
            EnsembleLogger.debug(
                "❌ Retry download failed: track=\(trackRatingKey) source=\(sourceCompositeKey) reason=\(error.localizedDescription)"
            )
        }
    }

    // MARK: - Target Lifecycle

    private func enableTarget(
        key: String,
        kind: CDOfflineDownloadTarget.Kind,
        ratingKey: String?,
        sourceCompositeKey: String?,
        displayName: String,
        cloudAccount: String? = nil
    ) async {
        do {
            _ = try await targetRepository.upsertTarget(
                key: key,
                kind: kind,
                ratingKey: ratingKey,
                sourceCompositeKey: sourceCompositeKey,
                displayName: displayName,
                cloudAccount: cloudAccount
            )
            try await reconcileTarget(key: key)
            await refreshTargetSnapshots()
            startQueueIfNeeded()

            await requestBackgroundExecutionIfNeeded()

            notificationBridge.notifyDownloadsChangedImmediately()
        } catch {
            EnsembleLogger.debug("❌ Failed enabling offline target \(key): \(error.localizedDescription)")
        }
    }

    private func disableTarget(key: String) async {
        let startedAt = ProcessInfo.processInfo.systemUptime
        do {
            let targetTitle = (try? await targetRepository.fetchTarget(key: key))?.displayName ?? key
            let previousReferences = try await targetRepository.fetchTrackReferences(targetKey: key)
            let total = previousReferences.count
            if total > 0 {
                removalInProgress[key] = RemovalProgress(targetTitle: targetTitle, completed: 0, total: total)
            }

            try await targetRepository.deleteTarget(key: key)
            let orphanedReferences = try await targetRepository.unreferencedTrackReferences(
                from: previousReferences
            )
            try await downloadManager.deleteDownloads(forReferences: orphanedReferences)
            await didRemoveDownloads(orphanedReferences)
            if total > 0 {
                removalInProgress[key] = RemovalProgress(
                    targetTitle: targetTitle,
                    completed: total,
                    total: total
                )
            }
            _ = try await downloadManager.removeOrphanedDownloadFiles()

            removalInProgress.removeValue(forKey: key)

            await refreshTargetSnapshots()
            await refreshAllTargetProgresses()

            // Notify track-displaying VMs so they re-fetch and reflect updated offline state
            notificationBridge.notifyDownloadsChangedImmediately()
            let elapsedMs = Int((ProcessInfo.processInfo.systemUptime - startedAt) * 1_000)
            EnsembleLogger.info(
                "Offline target removal finished tracks=\(total) files=\(orphanedReferences.count) elapsedMs=\(elapsedMs)"
            )
        } catch {
            removalInProgress.removeValue(forKey: key)
            EnsembleLogger.debug("❌ Failed disabling offline target \(key): \(error.localizedDescription)")
        }
    }

    private func reconcileTarget(key: String, refreshProgress: Bool = true) async throws {
        guard let target = try await targetRepository.fetchTarget(key: key) else {
            return
        }
        try await reconcileTarget(targetDescriptor(for: target), refreshProgress: refreshProgress)
    }

    private func reconcileTarget(
        _ target: DownloadTargetReconciler.TargetDescriptor,
        refreshProgress: Bool = true
    ) async throws {
        let startedAt = ProcessInfo.processInfo.systemUptime
        let result = try await targetReconciler.reconcileTarget(target)

        if result.targetWasRemoved {
            EnsembleLogger.info("Removed offline playlist target whose authoritative playlist no longer exists")
            return
        }

        let elapsedMs = Int((ProcessInfo.processInfo.systemUptime - startedAt) * 1_000)
        EnsembleLogger.info(
            "Offline target reconciliation finished tracks=\(result.trackReferenceCount) newPending=\(result.newPendingCount) elapsedMs=\(elapsedMs)"
        )

        if refreshProgress {
            await refreshTargetProgress(forTargetKey: target.key)
        }
    }

    private func targetDescriptor(
        for target: CDOfflineDownloadTarget
    ) -> DownloadTargetReconciler.TargetDescriptor {
        DownloadTargetReconciler.TargetDescriptor(
            key: target.key,
            kind: target.targetKind,
            ratingKey: target.ratingKey,
            sourceCompositeKey: target.sourceCompositeKey
        )
    }

    // MARK: - Queue Control

    /// Pauses the download queue — cancels the current download task and marks
    /// any actively downloading tracks as paused so they can be resumed later.
    public func pauseQueue() async {
        isUserPaused = true
        await stopQueueForSuspension()
        refreshQueueStatusReason()
        scheduleFullProgressRefresh()
    }

    /// Resumes the download queue, temporarily overriding connected network restrictions when needed.
    public func resumeQueue() async {
        guard PlatformCapabilities.supportsOfflineDownloads else { return }
        isUserPaused = false
        if temporaryNetworkPolicyReason != nil {
            startNetworkPolicyOverride()
        }
        try? await applyNetworkPolicy()
        refreshQueueStatusReason()
        scheduleFullProgressRefresh()
        startQueueIfNeeded()
        await requestBackgroundExecutionIfNeeded()
    }

    /// The connected network restriction that Play can temporarily override.
    public var temporaryResumeQueueReason: QueueStatusReason? {
        temporaryNetworkPolicyReason
    }

    /// Applies the Low Power Mode policy without overwriting the user's manual pause state.
    public func setLowPowerModePaused(_ isPaused: Bool) async {
        guard isLowPowerSuspended != isPaused else { return }
        isLowPowerSuspended = isPaused
        if isPaused {
            await stopQueueForSuspension()
        } else {
            try? await applyNetworkPolicy()
        }
        refreshQueueStatusReason()
        scheduleFullProgressRefresh()
        if !isPaused {
            startQueueIfNeeded()
        }
    }

    /// Playback starvation pauses work without changing the user's queue preference.
    public func setPlaybackBufferLow(_ low: Bool) async {
        guard isPlaybackBufferLow != low else { return }
        isPlaybackBufferLow = low
        if low {
            await stopQueueForSuspension(finishBackgroundTask: false)
        }
        refreshQueueStatusReason()
        if !isPlaybackBufferLow {
            try? await applyNetworkPolicy()
            startQueueIfNeeded()
        }
    }

    // MARK: - Derived Artifact Lifecycle

    /// Suspend derived-artifact work when the app backgrounds to prevent background CPU abuse.
    public func suspendDerivedArtifacts() async {
        await artifactQueue.suspend()
        await verificationCache.save()
        EnsembleLogger.info("Derived download artifacts suspended — app backgrounded")
    }

    /// Resume derived-artifact work when the app foregrounds.
    public func resumeDerivedArtifacts() async {
        await artifactQueue.resume()
        EnsembleLogger.info("Derived download artifacts resumed — app foregrounded")
    }

    /// Follows playback so download work protects active listening: playback
    /// switches the queue into a lower-impact mode.
    public func observePlayback(_ snapshots: AsyncStream<PlaybackSnapshot>) {
        guard PlatformCapabilities.supportsOfflineDownloads else { return }
        subscriptions.append(snapshots.observe(self) { service, snapshot in
            let isSensitive = Self.isPlaybackSensitiveState(snapshot.playbackState)
            if isSensitive != service.lastPlaybackSensitivity {
                service.lastPlaybackSensitivity = isSensitive
                Task { await service.handlePlaybackSensitivityChange(isSensitive) }
            }
        })
    }

    /// Cancels replacement work without removing the last completed audio file.
    public func cancelDownloadReplacements() async {
        await stopQueueForSuspension()
        do {
            for download in try await downloadManager.fetchDownloads() where download.downloadStatus != .completed {
                guard let storedPath = download.filePath,
                      let quality = AudioQualityPreference.fileQuality(at: URL(fileURLWithPath: storedPath)),
                      let track = download.track,
                      try await downloadManager.getLocalFilePath(
                        forTrackRatingKey: track.ratingKey,
                        sourceCompositeKey: track.sourceCompositeKey ?? ""
                      ) != nil else { continue }
                try await downloadManager.completeDownload(
                    download.objectID, filePath: storedPath, fileSize: download.fileSize, quality: quality
                )
                retryDeadlines.removeValue(forKey: download.objectID)
            }
        } catch {
            EnsembleLogger.error("Failed cancelling download replacements: \(error.localizedDescription)")
        }
        await reconcileNativeTransfers()
        await refreshAllTargetProgresses()
        startQueueIfNeeded()
    }

    /// Seeds the state of a process launched in the background with no scene: the same flags a backgrounded
    /// app has, so launch healing and progress sweeps wait for the first foreground. The recovery sweep that
    /// `init` starts then applies the network policy and queue as it does after `handleAppDidEnterBackground`.
    public func beginInBackground() {
        isAppInBackground = true
        allowsBackgroundContinuation = true
    }

    /// Called when the app backgrounds. Suspends discretionary queue work unless
    /// the OS explicitly grants a continued-processing window later.
    public func handleAppDidEnterBackground() async {
        guard PlatformCapabilities.supportsOfflineDownloads else { return }
        isAppInBackground = true
        allowsBackgroundContinuation = true
        try? await applyNetworkPolicy()
        startQueueIfNeeded()
        refreshQueueStatusReason()
        scheduleFullProgressRefresh()
    }

    private func requestBackgroundExecutionIfNeeded() async {
        guard canRunQueueAutomatically, !isAppInBackground else { return }
        let pending = (try? await downloadManager.fetchPendingDownloads()) ?? []
        guard canRunQueueAutomatically, !isAppInBackground else { return }
        let identities = pending.filter { (retryDeadlines[$0.objectID] ?? .distantPast) <= Date() }
            .map { $0.objectID.uriRepresentation().absoluteString }
        guard !identities.isEmpty else { return }
        backgroundProgress.include(identities)
        backgroundExecutionCoordinator.setProgress(
            completedUnitCount: backgroundProgress.completedUnitCount,
            totalUnitCount: backgroundProgress.totalUnitCount
        )
        backgroundExecutionCoordinator.requestContinuedProcessingIfAvailable(pendingTrackCount: identities.count)
    }

    private func reportTransferProgress(_ id: NSManagedObjectID, received: Int64, expected: Int64) {
        guard expected > 0 else { return }
        reportBackgroundProgress(id, fraction: 0.9 * min(1, max(0, Double(received) / Double(expected))))
    }

    private func reportBackgroundProgress(_ id: NSManagedObjectID, fraction: Double) {
        backgroundProgress.update(id.uriRepresentation().absoluteString, fraction: fraction)
        backgroundExecutionCoordinator.setProgress(
            completedUnitCount: backgroundProgress.completedUnitCount,
            totalUnitCount: backgroundProgress.totalUnitCount
        )
    }

    /// Called when the app foregrounds so the queue can resume under the current policy.
    public func handleAppWillEnterForeground() async {
        guard PlatformCapabilities.supportsOfflineDownloads else { return }
        isAppInBackground = false
        allowsBackgroundContinuation = false
        await recoverInterruptedDownloads(reason: .foreground, resumeEligibleWork: true)
    }

    public func handleSystemWillSleep() async {
        allowsBackgroundContinuation = false
        await stopQueueForSuspension()
        await recoverInterruptedDownloads(reason: .systemWillSleep, resumeEligibleWork: false)
    }

    public func handleSystemDidWake() async {
        await recoverInterruptedDownloads(reason: .systemDidWake, resumeEligibleWork: true)
    }

    private func handleBackgroundURLSessionEvents(identifier: String, completion: @escaping () -> Void) async {
        await backgroundDownloads.finishEvents(identifier: identifier)
        await recoverInterruptedDownloads(reason: .backgroundURLSession(identifier), resumeEligibleWork: true)
        completion()
    }

    // MARK: - Queue Execution

    private func startQueueIfNeeded() {
        queueCoordinator.startIfNeeded()
    }

    private func handleBackgroundExecutionRequest() async {
        allowsBackgroundContinuation = true
        // A playback pause keeps the grant for recovery, even if every row is paused.
        guard !isPlaybackBufferLow else { return }
        await queueCoordinator.handleBackgroundExecutionRequest()
    }

    private func handleBackgroundTaskExpiration() {
        allowsBackgroundContinuation = false
        backgroundProgress = OfflineDownloadBatchProgress()
        guard backgroundHandoff == nil else { return }
        backgroundHandoff = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.backgroundDownloads.handoffToBackground()
            await self.queueCoordinator.cancelCurrentTask()
            self.backgroundHandoff = nil
            await self.recoverInterruptedDownloads(reason: .backgroundExpiration, resumeEligibleWork: !self.isAppInBackground)
        }
    }

    /// Single download worker — loops pulling the next pending download until
    /// the queue is empty or the task is cancelled.
    /// URLSession owns file transfer execution independently of the main actor.
    /// Returns true if at least one download was processed.
    private func workerLoop(applyInteractiveCooldown: Bool) async -> Bool {
        var didProcess = false
        while !Task.isCancelled {
            do {
                // Wait for network availability (lightweight main-actor check)
                try await applyNetworkPolicy()

                guard canRunQueueAutomatically else {
                    // Exit instead of polling every 2s — lets the CPU idle on dual-core devices.
                    // The network state observer calls startQueueIfNeeded() reactively when
                    // conditions change, so we don't need to spin here.
                    isQueueRunning = false
                    refreshQueueStatusReason()
                    EnsembleLogger.debug("📥 Worker exit: queue unavailable (\(queueStatusReason))")
                    return didProcess
                }

                // Claim a single pending download (atomic, sets status to .downloading)
                retryDeadlines = retryDeadlines.filter { $0.value > Date() }
                guard let nextDownload = try await downloadManager.fetchNextPendingDownload(excluding: Set(retryDeadlines.keys)) else {
                    let pendingCount = (try? await downloadManager.countPendingDownloads()) ?? -1
                    EnsembleLogger.debug("📥 Worker exit: no pending download (pendingCount=\(pendingCount), didProcess=\(didProcess))")
                    return didProcess
                }

                didProcess = true
                backgroundExecutionCoordinator.beginExecutionWindow()
                isQueueRunning = true
                refreshQueueStatusReason()

                let downloadID = nextDownload.objectID
                await process(download: nextDownload)
                // This pass has handled the attempt, including a deferred retry or failure.
                // The durable queue still reports the actual download outcome.
                if !Task.isCancelled { reportBackgroundProgress(downloadID, fraction: 1) }

                if applyInteractiveCooldown {
                    try? await Task.sleep(nanoseconds: Self.interactivePlaybackWorkerCooldownNs)
                }
            } catch {
                if Task.isCancelled { return didProcess }
                EnsembleLogger.debug("❌ Offline queue worker failed: \(error.localizedDescription)")
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
        return didProcess
    }

    private func applyNetworkPolicy() async throws {
        if canRunQueueAutomatically {
            try await downloadManager.updateDownloads(withStatuses: [.paused], to: .pending)
        } else {
            try await downloadManager.updateDownloads(withStatuses: [.downloading], to: .paused)
        }
        refreshQueueStatusReason()
    }

    private func process(download: CDDownload) async {
        // ── Capture all managed-object properties into value types BEFORE any async work. ──
        // viewContext.reset() during sync can invalidate CDTrack/CDDownload at any time,
        // and cascade deletes (CDTrack deletion removes CDDownload) can remove the store
        // record entirely. After this block, we never access the managed objects again.
        guard let track = download.track,
              let sourceCompositeKey = track.sourceCompositeKey else {
            try? await downloadManager.failDownload(download.objectID, error: "Missing track context")
            await refreshAllTargetProgresses()
            return
        }

        let ctx = DownloadTransferContext(
            downloadObjectID: download.objectID,
            trackRatingKey: track.ratingKey,
            sourceCompositeKey: sourceCompositeKey,
            trackDuration: track.duration,
            downloadQuality: download.quality,
            domainTrack: Track(from: track),
            safeSourceKey: sourceCompositeKey.replacingOccurrences(of: ":", with: "_"),
            trackThumbPath: track.thumbPath,
            albumRatingKey: track.album?.ratingKey,
            albumThumbPath: track.album?.thumbPath
        )

        let reference = OfflineTrackReference(
            trackRatingKey: ctx.trackRatingKey,
            trackSourceCompositeKey: ctx.sourceCompositeKey
        )
        do {
            // Target could be removed while this transfer is waiting.
            let stillReferenced = try await targetRepository.hasAnyMembership(for: reference)
            if !stillReferenced {
                try await downloadManager.deleteDownload(
                    forTrackRatingKey: reference.trackRatingKey,
                    sourceCompositeKey: reference.trackSourceCompositeKey
                )
                await refreshTargetsForTrack(ratingKey: ctx.trackRatingKey, sourceCompositeKey: ctx.sourceCompositeKey)
                return
            }

            try await downloadManager.updateDownloadStatus(ctx.downloadObjectID, status: .downloading, quality: nil)

            let requestedQuality = streamingQuality(from: ctx.downloadQuality)
            let result = try await transferExecutor.execute(ctx: ctx, requestedQuality: requestedQuality)
            await refreshTargetsForTrack(ratingKey: ctx.trackRatingKey, sourceCompositeKey: ctx.sourceCompositeKey)

            if result.persisted {
                retryDeadlines.removeValue(forKey: ctx.downloadObjectID)
                retryDelays.removeValue(forKey: ctx.downloadObjectID)
                retryPolicy.recordSuccess(
                    trackRatingKey: ctx.trackRatingKey,
                    sourceCompositeKey: ctx.sourceCompositeKey,
                    attemptedDirectFallback: result.attemptedDirectFallback
                )
            }
        } catch {
            if Task.isCancelled {
                EnsembleLogger.debug(
                    "📥 Download transfer cancelled; lifecycle owner will recover track=\(ctx.trackRatingKey) source=\(ctx.sourceCompositeKey)"
                )
                return
            }

            let executionError = error as? DownloadTransferExecutionError
            let underlyingError = executionError?.underlying ?? error
            if PlexErrorClassification.classify(underlyingError) == .cancelled {
                // Expiration can cancel an app waiter before the queue worker,
                // while the handoff owner is starting its native replacement.
                guard backgroundHandoff == nil,
                      (try? await targetRepository.hasAnyMembership(for: reference)) == true,
                      !Task.isCancelled, backgroundHandoff == nil else { return }
                deferDownloadRetry(ctx.downloadObjectID)
                do {
                    try await downloadManager.updateDownloadStatus(ctx.downloadObjectID, status: .pending, quality: nil)
                } catch {
                    EnsembleLogger.error("Could not re-queue cancelled download track=\(ctx.trackRatingKey): \(error.localizedDescription)")
                    return
                }
                let cancellation = underlyingError as NSError
                EnsembleLogger.info(
                    "Offline download request cancelled; re-queued track=\(ctx.trackRatingKey) retrySeconds=\(Int(retryDelays[ctx.downloadObjectID] ?? 0)) domain=\(cancellation.domain) code=\(cancellation.code)"
                )
                await refreshTargetsForTrack(ratingKey: ctx.trackRatingKey, sourceCompositeKey: ctx.sourceCompositeKey)
                return
            }
            let resolution = retryPolicy.resolveFailure(
                .init(
                    trackRatingKey: ctx.trackRatingKey,
                    sourceCompositeKey: ctx.sourceCompositeKey,
                    attemptedDirectFallback: executionError?.attemptedDirectFallback ?? false,
                    isTransientFailure: PlexErrorClassification.classify(underlyingError).isRetryable || isTemporaryDownloadServerError(underlyingError),
                    isRetryableTransfer: underlyingError is DownloadTransferError || isRetryableTruncation(underlyingError),
                    errorDescription: underlyingError.localizedDescription
                )
            )

            switch resolution {
            case .deferTransientFailure:
                // Keep it queued, but let other tracks run before a bounded delayed retry.
                deferDownloadRetry(ctx.downloadObjectID)
                try? await downloadManager.updateDownloadStatus(ctx.downloadObjectID, status: .pending, quality: nil)
                EnsembleLogger.debug(
                    "⏸️ Offline download deferred (transient failure): track=\(ctx.trackRatingKey) source=\(ctx.sourceCompositeKey) retrySeconds=\(Int(retryDelays[ctx.downloadObjectID] ?? 0)) reason=\(underlyingError.localizedDescription)"
                )
            case .retryPending(let attempt, let maxAttempts, _):
                deferDownloadRetry(ctx.downloadObjectID)
                // Incomplete transfer or truncated payload — re-queue as pending so the
                // download worker automatically retries. These are transient failures.
                try? await downloadManager.updateDownloadStatus(ctx.downloadObjectID, status: .pending, quality: nil)
                EnsembleLogger.debug(
                    "🔄 Offline download re-queued (attempt \(attempt)/\(maxAttempts)): track=\(ctx.trackRatingKey) reason=\(underlyingError.localizedDescription)"
                )
            case .fail(let message, _):
                retryDeadlines.removeValue(forKey: ctx.downloadObjectID)
                retryDelays.removeValue(forKey: ctx.downloadObjectID)
                try? await downloadManager.failDownload(ctx.downloadObjectID, error: message)
                EnsembleLogger.debug(
                    "❌ Offline download failed: track=\(ctx.trackRatingKey) source=\(ctx.sourceCompositeKey) reason=\(underlyingError.localizedDescription)"
                )
            }
            // Targeted refresh: only update targets that own this track
            await refreshTargetsForTrack(ratingKey: ctx.trackRatingKey, sourceCompositeKey: ctx.sourceCompositeKey)
        }
    }

    private func enqueueArtifactReconciliation(
        ctx: DownloadTransferContext,
        filename: String,
        stamp: DownloadFileStamp?
    ) async {
        await artifactQueue.enqueueMeasured(
            key:
                "\(ctx.sourceCompositeKey)|\(ctx.trackRatingKey)|\(filename)|\(stamp?.modified.timeIntervalSinceReferenceDate ?? 0)|\(stamp?.size ?? 0)"
        ) { @MainActor [weak self] in
            var metrics = DownloadArtifactWorkMetrics()
            guard let self else { return metrics }

            let schedulerStartedAt = ProcessInfo.processInfo.systemUptime
            let isAllowed = await self.waitUntilArtifactWorkIsAllowed()
            metrics.schedulerWait = ProcessInfo.processInfo.systemUptime - schedulerStartedAt
            guard isAllowed else {
                metrics.schedulerDeferrals = 1
                return metrics
            }

            let artworkStartedAt = ProcessInfo.processInfo.systemUptime
            let identity = DownloadVerificationCache.Artifacts(
                source: ctx.sourceCompositeKey, track: ctx.trackRatingKey, modified: ctx.domainTrack.dateModified,
                trackThumb: ctx.trackThumbPath, album: ctx.albumRatingKey, albumThumb: ctx.albumThumbPath
            )
            let artworkMetrics = await self.cacheArtworkForDownloadedTrack(identity)
            metrics.artworkElapsed = ProcessInfo.processInfo.systemUptime - artworkStartedAt
            metrics.artworkChecks = artworkMetrics.checks
            metrics.artworkHits = artworkMetrics.hits
            metrics.artworkRecoveryAttempts = artworkMetrics.attempts
            metrics.artworkDeferred = artworkMetrics.deferred

            let lyricsMetrics = await self.lyricsService.fetchAndCacheLyricsWithMetrics(for: ctx.domainTrack)
            metrics.lyricStateChecks = lyricsMetrics.stateChecks
            metrics.lyricStateHits = lyricsMetrics.stateHits
            metrics.lyricMetadataCalls = lyricsMetrics.metadataCalls
            metrics.lyricContentCalls = lyricsMetrics.contentCalls
            metrics.lyricStateCheckElapsed = lyricsMetrics.stateCheckDuration
            metrics.lyricResolutionElapsed = lyricsMetrics.resolutionDuration
            if let stamp, artworkMetrics.checks == artworkMetrics.hits, artworkMetrics.checkedSource,
                lyricsMetrics.stateHits == 1
            {
                await self.verificationCache.recordArtifacts(identity, for: filename, stamp: stamp)
            }
            return metrics
        }
    }

    private func waitUntilArtifactWorkIsAllowed() async -> Bool {
        guard let foregroundWorkScheduler else { return !Task.isCancelled }
        return await foregroundWorkScheduler.waitUntilAllowed(.artworkRetry, policy: .idleOnly)
    }

    /// Best-effort artwork repair for completed downloads so offline surfaces retain artwork.
    private func cacheArtworkForDownloadedTrack(
        _ artifacts: DownloadVerificationCache.Artifacts
    ) async -> DownloadArtworkReconciliationMetrics {
        var metrics = DownloadArtworkReconciliationMetrics()
        guard
            let persistenceWork = syncCoordinator.beginCurrentSourcePersistenceWork(
                sourceKey: artifacts.source
            )
        else {
            return metrics
        }
        defer { syncCoordinator.finishSourcePersistenceWork(persistenceWork) }

        metrics.checkedSource = true
        for candidate in artifacts.artwork {
            metrics.checks += 1
            if await artworkDownloadManager.localArtwork(for: candidate, allowStale: false)?.satisfiesRequest == true {
                metrics.hits += 1
                continue
            }
            metrics.attempts += 1
            do {
                guard let path = candidate.sourcePath,
                    let artworkURL = try await syncCoordinator.getArtworkURL(
                        path: path,
                        sourceKey: artifacts.source,
                        size: ArtworkSize.detail.requestPixelDimension
                    )
                else {
                    continue
                }
                try await artworkDownloadManager.downloadAndCacheArtwork(from: artworkURL, identity: candidate)
                EnsembleLogger.debug(
                    "🖼️ Reconciled download artwork: track=\(artifacts.track) artworkKey=\(candidate.ratingKey)"
                )
            } catch let error as ArtworkDownloadError where error.isRequestDeferred {
                metrics.deferred += 1
                continue
            } catch {
                EnsembleLogger.debug(
                    "⚠️ Download artwork reconciliation failed for \(artifacts.track): \(error.localizedDescription)"
                )
            }
        }
        return metrics
    }

    private func reconcileCompletedDownloadArtifacts(_ snapshot: DownloadVerificationCache.Snapshot) async throws {
        let startedAt = ProcessInfo.processInfo.systemUptime
        let completed = try await downloadManager.fetchCompletedDownloads()
        let candidates = completed.compactMap { download -> (DownloadTransferContext, String, DownloadFileStamp)? in
            guard let track = download.track, let source = track.sourceCompositeKey,
                let filename = download.filePath, let stamp = snapshot.files[filename]
            else { return nil }
            let identity = DownloadVerificationCache.Artifacts(
                source: source, track: track.ratingKey, modified: track.dateModified,
                trackThumb: track.thumbPath, album: track.album?.ratingKey, albumThumb: track.album?.thumbPath
            )
            guard snapshot.verified[filename]?.artifacts != identity else { return nil }
            let ctx = DownloadTransferContext(
                downloadObjectID: download.objectID,
                trackRatingKey: track.ratingKey,
                sourceCompositeKey: source,
                trackDuration: track.duration,
                downloadQuality: download.quality,
                domainTrack: Track(from: track),
                safeSourceKey: source.replacingOccurrences(of: ":", with: "_"),
                trackThumbPath: identity.trackThumb,
                albumRatingKey: identity.album,
                albumThumbPath: identity.albumThumb
            )
            return (ctx, filename, stamp)
        }
        for (ctx, filename, stamp) in candidates {
            await enqueueArtifactReconciliation(ctx: ctx, filename: filename, stamp: stamp)
        }
        EnsembleLogger.debug(
            "[Performance] downloadArtifactEnqueue completed=\(completed.count) candidates=\(candidates.count) elapsedMs=\(Int((ProcessInfo.processInfo.systemUptime - startedAt) * 1_000))"
        )
    }

    /// Scan all completed downloads for truncated audio files and mark them as failed.
    /// Runs at startup (after DownloadManager's own self-healing) to catch truncated files
    /// that passed the basic HTML/empty payload checks but have significantly shorter audio
    /// duration than expected (e.g. interrupted network transfer that closed cleanly).
    private func scanForTruncatedDownloads(_ snapshot: DownloadVerificationCache.Snapshot) async throws {
        let startedAt = ProcessInfo.processInfo.systemUptime
        let completed = try await downloadManager.fetchCompletedDownloads()
        let candidates = completed.compactMap { download -> TruncationScanCandidate? in
            guard let filename = download.filePath, let stamp = snapshot.files[filename], let track = download.track,
                snapshot.verified[filename]?.duration != track.duration
            else { return nil }
            return TruncationScanCandidate(
                downloadObjectID: download.objectID, title: track.title, filename: filename,
                stamp: stamp, duration: track.duration
            )
        }

        let truncatedDownloads = await Self.findTruncatedDownloads(candidates, cache: verificationCache)
        EnsembleLogger.debug(
            "[Performance] downloadTruncationScan completed=\(completed.count) candidates=\(candidates.count) truncated=\(truncatedDownloads.count) elapsedMs=\(Int((ProcessInfo.processInfo.systemUptime - startedAt) * 1_000))"
        )

        for result in truncatedDownloads {
            EnsembleLogger.debug(
                "[OfflineDownloads] Truncated download detected: '\(result.title)' file=\(String(format: "%.1f", result.fileDuration))s expected=\(String(format: "%.1f", result.expectedSeconds))s — marking failed"
            )
            try await downloadManager.failDownload(
                result.downloadObjectID,
                error:
                    "Truncated (\(String(format: "%.0f", result.fileDuration))s vs \(String(format: "%.0f", result.expectedSeconds))s expected)"
            )
        }
    }

    nonisolated private static func findTruncatedDownloads(
        _ candidates: [TruncationScanCandidate], cache: DownloadVerificationCache
    ) async -> [TruncatedDownloadResult] {
        await Task.detached(priority: .utility) {
            var truncatedDownloads: [TruncatedDownloadResult] = []
            for candidate in candidates {
                let fileURL = DownloadManager.downloadsDirectory.appendingPathComponent(candidate.filename)
                if candidate.duration > 10_000 {
                    guard let audioFile = try? AVAudioFile(forReading: fileURL) else { continue }
                    let sampleRate = audioFile.processingFormat.sampleRate
                    guard sampleRate > 0 else { continue }
                    let duration = Double(audioFile.length) / sampleRate
                    if duration < candidate.expectedSeconds * 0.5 && duration < candidate.expectedSeconds - 10 {
                        guard (try? DownloadFileStamp(at: fileURL)) == candidate.stamp else { continue }
                        try? FileManager.default.removeItem(at: fileURL)
                        truncatedDownloads.append(
                            TruncatedDownloadResult(
                                downloadObjectID: candidate.downloadObjectID, title: candidate.title,
                                fileDuration: duration, expectedSeconds: candidate.expectedSeconds
                            ))
                        continue
                    }
                }
                await cache.recordAudio(candidate.filename, stamp: candidate.stamp, duration: candidate.duration)
            }
            return truncatedDownloads
        }.value
    }

    /// Cache artwork for a download target (album, artist, or playlist) so it's available offline.
    private func cacheArtworkForTarget(
        ratingKey: String,
        thumbPath: String?,
        sourceKey: String,
        type: ArtworkType
    ) async {
        guard let thumbPath, !thumbPath.isEmpty else { return }
        guard let persistenceWork = syncCoordinator.beginCurrentSourcePersistenceWork(
            sourceKey: sourceKey
        ) else { return }
        defer { syncCoordinator.finishSourcePersistenceWork(persistenceWork) }

        // Skip if already cached
        if let cachedPath = try? await artworkDownloadManager.getLocalArtworkPath(
            ratingKey: ratingKey,
            type: type,
            sourceCompositeKey: sourceKey,
            sourcePath: thumbPath,
            dateModifiedSeconds: nil
        ), ArtworkFileInspector.fileExists(
            atPath: cachedPath,
            minimumPixelDimension: ArtworkSize.detail.rawValue
        ) {
            return
        }

        do {
            guard let artworkURL = try await syncCoordinator.getArtworkURL(
                path: thumbPath,
                sourceKey: sourceKey,
                size: ArtworkSize.detail.requestPixelDimension
            ) else { return }

            try await artworkDownloadManager.downloadAndCacheArtwork(
                from: artworkURL,
                identity: ArtworkIdentity(
                    ratingKey: ratingKey,
                    type: type,
                    sourcePath: thumbPath,
                    dateModifiedSeconds: nil,
                    requestedPixelDimension: ArtworkSize.detail.rawValue,
                    sourceCompositeKey: sourceKey
                )
            )
            EnsembleLogger.debug("🖼️ Cached \(type.rawValue) artwork for download target: \(ratingKey)")
        } catch let error as ArtworkDownloadError where error.isRequestDeferred {
            return
        } catch {
            EnsembleLogger.debug("⚠️ Failed caching \(type.rawValue) artwork for target \(ratingKey): \(error.localizedDescription)")
        }
    }

    private func deferDownloadRetry(_ downloadID: NSManagedObjectID) {
        let delay = min((retryDelays[downloadID] ?? 15) * 2, 300)
        retryDelays[downloadID] = delay
        retryDeadlines[downloadID] = Date().addingTimeInterval(delay)
        scheduleRetryWake()
    }

    private func scheduleRetryWake() {
        retryWakeTask?.cancel()
        guard let deadline = retryDeadlines.values.min() else { return }
        retryWakeTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(nanoseconds: UInt64(max(0.01, deadline.timeIntervalSinceNow) * 1_000_000_000))
            } catch { return }
            guard let self else { return }
            self.retryDeadlines = self.retryDeadlines.filter { $0.value > Date() }
            self.startQueueIfNeeded()
            self.scheduleRetryWake()
        }
    }

    private func isTemporaryDownloadServerError(_ error: Error) -> Bool {
        let status: Int
        switch error {
        case DownloadProcessingError.invalidHTTPStatus(let code): status = code
        case PlexAPIError.httpError(let code): status = code
        default: return false
        }
        return status == 408 || status == 429 || (500...599).contains(status)
    }

    private func isRetryableTruncation(_ error: Error) -> Bool {
        if case DownloadProcessingError.truncatedPayload = error { return true }
        return false
    }

    /// One decision controls admission and the native restrictions on the admitted request.
    internal var effectiveDownloadNetworkPolicy: DownloadNetworkPolicy? {
        let override = isNetworkPolicyOverridden
        let policy = DownloadNetworkPolicy(
            allowsCellularAccess: override || DownloadSettingsPreference.storedAllowCellularDownloads(),
            allowsConstrainedNetworkAccess: override
        )
        guard !networkMonitor.isConstrained || policy.allowsConstrainedNetworkAccess else { return nil }
        switch networkMonitor.networkState {
        case .online(.wifi), .online(.wired): return policy
        case .online(.cellular): return policy.allowsCellularAccess ? policy : nil
        case .online(.other): return override && temporaryNetworkPolicyReason != nil ? policy : nil
        case .offline, .limited, .unknown: return nil
        }
    }

    private var canExecuteDownloads: Bool { effectiveDownloadNetworkPolicy != nil }

    private var canRunQueueAutomatically: Bool {
        canExecuteDownloads
            && !isInstallingNativeReceipts
            && backgroundHandoff == nil
            && !isUserPaused
            && !isLowPowerSuspended
            && !isPlaybackBufferLow
            && (!isAppInBackground || allowsBackgroundContinuation)
    }

    private var temporaryNetworkPolicyReason: QueueStatusReason? {
        if networkMonitor.isConstrained,
           case .online = networkMonitor.networkState {
            return .lowDataMode
        }

        if case .online(.cellular) = networkMonitor.networkState {
            return DownloadSettingsPreference.storedAllowCellularDownloads() ? nil : .waitingForWiFi
        }

        return nil
    }

    internal var currentDownloadWorkMode: DownloadWorkMode {
        if isAppInBackground {
            return .background
        }
        if isPlaybackSensitive {
            return .interactivePlayback
        }
        return .foregroundIdle
    }

    internal var shouldDeferForegroundHealthRefresh: Bool {
        currentDownloadWorkMode == .interactivePlayback
            && (queueCoordinator.hasActiveTask || isQueueRunning || !activeDownloadTrackIdentities.isEmpty || fullProgressRefreshTask != nil)
    }

    /// Maps current network state to a user-facing queue pause reason
    private func queueReasonForCurrentState() -> QueueStatusReason {
        if isNetworkPolicyOverridden && temporaryNetworkPolicyReason != nil {
            return .idle
        }

        guard !networkMonitor.isConstrained else { return .lowDataMode }

        switch networkMonitor.networkState {
        case .offline:
            return .offline
        case .online(.cellular):
            if DownloadSettingsPreference.storedAllowCellularDownloads() {
                return .idle
            }
            return .waitingForWiFi
        case .online(.other):
            return .waitingForWiFi
        case .unknown, .limited:
            return .offline
        case .online(.wifi), .online(.wired):
            return .idle
        }
    }

    /// Re-evaluates network policy and restarts the queue if conditions now allow downloads.
    /// Called when the user toggles the cellular download setting.
    public func reevaluateQueuePolicy() async {
        guard PlatformCapabilities.supportsOfflineDownloads else { return }
        try? await applyNetworkPolicy()
        refreshQueueStatusReason()
        if canExecuteDownloads {
            startQueueIfNeeded()
        }
    }

    private func startNetworkPolicyOverride() {
        networkPolicyOverrideTask?.cancel()
        isNetworkPolicyOverridden = true
        let duration = networkPolicyOverrideDuration

        EnsembleLogger.info("Temporary download network override started durationSeconds=\(Int(duration))")
        networkPolicyOverrideTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(max(duration, 0) * 1_000_000_000))
            guard let self, !Task.isCancelled else { return }

            self.isNetworkPolicyOverridden = false
            self.networkPolicyOverrideTask = nil
            if !self.canExecuteDownloads {
                await self.stopQueueForSuspension()
            }
            try? await self.applyNetworkPolicy()
            self.refreshQueueStatusReason()
            self.scheduleFullProgressRefresh()
            self.startQueueIfNeeded()
            EnsembleLogger.info("Temporary download network override expired")
        }
    }

    // MARK: - Progress / Snapshots

    private func refreshTargetSnapshots() async {
        if let snapshots = await targetProgressController.refreshTargetSnapshots() {
            targets = snapshots
        }
    }

    /// Refreshes only the targets that contain the given track.
    /// Much cheaper than refreshAllTargetProgresses() during bulk downloads — O(owning targets)
    /// instead of O(all targets × tracks per target).
    /// Note: activeDownloadTrackIdentities is NOT refreshed here — the debounced
    /// scheduleDownloadChangeNotification() handles that to batch spinner updates
    /// instead of firing per-track during bulk downloads.
    private func refreshTargetsForTrack(ratingKey: String, sourceCompositeKey: String) async {
        let result = await targetProgressController.refreshTargetsForTrack(
            ratingKey: ratingKey,
            sourceCompositeKey: sourceCompositeKey
        )
        switch result {
        case .snapshots(let snapshots):
            targets = snapshots
        case .requiresFullRefresh:
            await refreshAllTargetProgresses()
        }
    }

    private func refreshAllTargetProgresses() async {
        if let state = await targetProgressController.refreshAllTargetProgresses() {
            targets = state.snapshots
            if state.activeDownloadTrackIdentities != activeDownloadTrackIdentities {
                activeDownloadTrackIdentities = state.activeDownloadTrackIdentities
            }
        }
    }

    /// Recomputes the set of track source-scoped identities that are pending or actively downloading.
    private func refreshActiveDownloadTrackIdentities() async {
        if let keys = await targetProgressController.refreshActiveDownloadTrackIdentities() {
            if keys != activeDownloadTrackIdentities {
                activeDownloadTrackIdentities = keys
            }
        }
    }

    private func refreshTargetProgress(forTargetKey targetKey: String) async {
        await targetProgressController.refreshTargetProgress(forTargetKey: targetKey)
    }

    // MARK: - Sync / Network Reconciliation

    /// Runs the best-effort healing steps that keep persisted downloads aligned
    /// with target memberships before the UI recomputes its snapshots.
    private func runDownloadHealing(force: Bool = false) async {
        guard !isHealing else { return }
        isHealing = true
        defer { isHealing = false }
        if !isAppInBackground {
            if let foregroundWorkScheduler {
                guard await foregroundWorkScheduler.waitUntilAllowed(.offlineHealing, policy: .idleOnly) else {
                    return
                }
            }
        }

        let runStartedAt = Date()
        let startedAt = ProcessInfo.processInfo.systemUptime
        do {
            let snapshot = try await verificationCache.inspect()
            guard force || !snapshot.recentlyHealed else { return }
            try await downloadManager.repairDownloads(
                files: snapshot.files, verified: snapshot.verified.mapValues(\.stamp))
            let repairFinishedAt = ProcessInfo.processInfo.systemUptime
            try await scanForTruncatedDownloads(snapshot)
            let scanFinishedAt = ProcessInfo.processInfo.systemUptime
            let removedCount = try await cleanupCoordinator.removeOrphanedCompletedDownloads()
            let cleanupFinishedAt = ProcessInfo.processInfo.systemUptime
            try await reconcileCompletedDownloadArtifacts(snapshot)
            await verificationCache.finish(snapshot)
            lastHealingSummary = OfflineDownloadHealingSummary(
                ranAt: runStartedAt,
                orphanedCompletedDownloadsRemoved: removedCount,
                errorDescription: nil
            )
            let finishedAt = ProcessInfo.processInfo.systemUptime
            EnsembleLogger.debug(
                "[Performance] downloadHealing repairMs=\(Int((repairFinishedAt - startedAt) * 1_000)) scanMs=\(Int((scanFinishedAt - repairFinishedAt) * 1_000)) cleanupMs=\(Int((cleanupFinishedAt - scanFinishedAt) * 1_000)) enqueueMs=\(Int((finishedAt - cleanupFinishedAt) * 1_000)) elapsedMs=\(Int((finishedAt - startedAt) * 1_000))"
            )
        } catch {
            lastHealingSummary = OfflineDownloadHealingSummary(
                ranAt: runStartedAt,
                orphanedCompletedDownloadsRemoved: 0,
                errorDescription: error.localizedDescription
            )
            EnsembleLogger.debug("Download healing failed: \(error.localizedDescription)")
        }
    }

    /// Reconciles interrupted work after launch, foreground, background URLSession wakes,
    /// and macOS sleep/wake. Persisted downloads should never remain stuck in `.downloading`
    /// after the process or execution window that owned them has ended.
    private func recoverInterruptedDownloads(
        reason: OfflineDownloadRecoveryReason,
        resumeEligibleWork: Bool
    ) async {
        if isRecoverySweepInFlight {
            if queuedRecoveryRequest?.resumeEligibleWork != true || resumeEligibleWork {
                queuedRecoveryRequest = (reason, resumeEligibleWork)
            }
            EnsembleLogger.debug("📦 Offline download recovery sweep queued reason=\(reason.logDescription)")
            return
        }

        isRecoverySweepInFlight = true
        var request = (reason: reason, resumeEligibleWork: resumeEligibleWork)
        repeat {
            queuedRecoveryRequest = nil
            await performInterruptedDownloadRecovery(
                reason: request.reason,
                resumeEligibleWork: request.resumeEligibleWork
            )
            guard let queuedRecoveryRequest else { break }
            request = queuedRecoveryRequest
        } while true
        isRecoverySweepInFlight = false
    }

    private func performInterruptedDownloadRecovery(
        reason: OfflineDownloadRecoveryReason,
        resumeEligibleWork: Bool
    ) async {
        if reason == .foreground,
           Date().timeIntervalSince(launchRecoveryStartedAt) < Self.launchForegroundRecoveryGrace,
           deferredLaunchHealingTask != nil {
            EnsembleLogger.debug("📦 Offline download foreground recovery coalesced with launch recovery")
            return
        }

        EnsembleLogger.debug("📦 Offline download recovery sweep started reason=\(reason.logDescription)")

        let shouldResume = resumeEligibleWork || (reason == .backgroundExpiration && !isAppInBackground)
        let recoveredStatus: CDDownload.Status = shouldResume && canRunQueueAutomatically ? .pending : .paused
        if queueCoordinator.hasActiveTask {
            EnsembleLogger.debug("📦 Offline download recovery preserved records owned by the live queue")
        } else {
            try? await downloadManager.updateDownloads(withStatuses: [.downloading], to: recoveredStatus)
        }

        await reconcileNativeTransfers(installCompleted: !queueCoordinator.hasActiveTask)

        if shouldResume {
            try? await applyNetworkPolicy()
        } else {
            refreshQueueStatusReason()
        }

        if shouldUseLightweightStartupRecovery(for: reason) {
            await refreshTargetSnapshots()
            scheduleDeferredLaunchHealing()
            if shouldResume {
                startQueueIfNeeded()
            }
            EnsembleLogger.debug(
                "📦 Offline download recovery sweep finished reason=\(reason.logDescription) resume=\(shouldResume) recoveredStatus=\(recoveredStatus.rawValue) deferredHealing=true"
            )
            return
        }

        await runDownloadHealing()
        await refreshAllTargetProgresses()
        scheduleFullProgressRefresh(forceImmediate: true)

        if shouldResume {
            startQueueIfNeeded()
        }

        EnsembleLogger.debug(
            "📦 Offline download recovery sweep finished reason=\(reason.logDescription) resume=\(shouldResume) recoveredStatus=\(recoveredStatus.rawValue)"
        )
    }

    private func didRemoveDownloads(_ references: [OfflineTrackReference]) async {
        guard !references.isEmpty else { return }
        await reconcileNativeTransfers()
        await lyricsService.clearCaches(for: references)
    }

    /// CoreData remains authoritative; a failed read must never discard retained bytes.
    func reconcileNativeTransfers(installCompleted: Bool = false) async {
        guard PlatformCapabilities.supportsOfflineDownloads else { return }
        guard !(await backgroundDownloads.identities()).isEmpty else { return }
        guard let downloads = try? await downloadManager.fetchDownloads() else { return }
        var allowed: Set<String> = []
        var eligible: [CDDownload] = []
        for download in downloads {
            guard let track = download.track, let source = track.sourceCompositeKey else { continue }
            let reference = OfflineTrackReference(trackRatingKey: track.ratingKey, trackSourceCompositeKey: source)
            guard let referenced = try? await targetRepository.hasAnyMembership(for: reference) else { return }
            guard referenced, download.status != CDDownload.Status.completed.rawValue else { continue }
            let requested = streamingQuality(from: download.quality)
            allowed.insert(DownloadTransferExecutor.transferIdentity(download.objectID, quality: requested))
            allowed.insert(DownloadTransferExecutor.transferIdentity(download.objectID, quality: .original))
            eligible.append(download)
        }
        await backgroundDownloads.retain(identities: allowed)
        if isUserPaused || isLowPowerSuspended || isPlaybackBufferLow || effectiveDownloadNetworkPolicy == nil {
            await backgroundDownloads.pause()
        }
        let completed = await backgroundDownloads.completedIdentities()
        guard installCompleted, !queueCoordinator.hasActiveTask else { return }
        isInstallingNativeReceipts = true
        defer { isInstallingNativeReceipts = false }
        for download in eligible where completed.contains(DownloadTransferExecutor.transferIdentity(download.objectID, quality: streamingQuality(from: download.quality)))
            || completed.contains(DownloadTransferExecutor.transferIdentity(download.objectID, quality: .original)) {
            await process(download: download)
        }
    }

    private func shouldUseLightweightStartupRecovery(for reason: OfflineDownloadRecoveryReason) -> Bool {
        switch reason {
        case .launch, .foreground, .backgroundExpiration, .backgroundURLSession:
            return true
        case .systemWillSleep, .systemDidWake:
            return false
        }
    }

    /// Defers disk and progress integrity sweeps until after launch has had time
    /// to render and accept interaction. Whole-library offline targets can own
    /// thousands of files, so startup must not synchronously parse them.
    private func scheduleDeferredLaunchHealing() {
        guard deferredLaunchHealingTask == nil else { return }

        deferredLaunchHealingTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: Self.deferredLaunchHealingDelayNs)
            guard let self, !Task.isCancelled else { return }
            guard !self.isAppInBackground else {
                self.deferredLaunchHealingTask = nil
                return
            }

            EnsembleLogger.info("📦 Offline download deferred healing started")
            await self.runDownloadHealing()
            await self.refreshAllTargetProgresses()
            self.deferredLaunchHealingTask = nil
            EnsembleLogger.info("📦 Offline download deferred healing finished")
        }
    }

    private func observeNetworkState() {
        subscriptions.append(networkMonitor.snapshots().observe(self) { service, _ in
            Task { await service.applyNetworkChange() }
        })
    }

    private func applyNetworkChange() async {
        do {
            if !canExecuteDownloads {
                await stopQueueForSuspension()
            }
            try await applyNetworkPolicy()
            scheduleFullProgressRefresh()
            startQueueIfNeeded()
        } catch {
            EnsembleLogger.debug("❌ Failed applying offline network policy: \(error.localizedDescription)")
        }
    }

    private func stopQueueForSuspension(finishBackgroundTask: Bool = true) async {
        await backgroundHandoff?.value
        await queueCoordinator.cancelCurrentTask()
        if finishBackgroundTask {
            backgroundExecutionCoordinator.finishCurrentTask(success: true)
            backgroundProgress = OfflineDownloadBatchProgress()
        }
        try? await downloadManager.updateDownloads(withStatuses: [.downloading], to: .paused)
        await backgroundDownloads.pause()
    }

    private func refreshQueueStatusReason() {
        if isQueueRunning {
            queueStatusReason = .downloading
        } else if isUserPaused || isLowPowerSuspended || isPlaybackBufferLow || (isAppInBackground && !allowsBackgroundContinuation) {
            queueStatusReason = .paused
        } else {
            queueStatusReason = queueReasonForCurrentState()
        }
    }

    private func queueWorkerCount(forPendingCount pendingCount: Int, workMode: DownloadWorkMode) -> Int {
        let limit: Int
        switch workMode {
        case .interactivePlayback:
            limit = Self.interactivePlaybackConcurrentDownloads
        case .foregroundIdle:
            limit = Self.maxConcurrentDownloads
        case .background:
            limit = 1
        }
        return max(1, min(limit, pendingCount))
    }

    private func scheduleFullProgressRefresh(forceImmediate: Bool = false) {
        if forceImmediate {
            fullProgressRefreshTask?.cancel()
            fullProgressRefreshTask = nil
            hasQueuedFullProgressRefresh = false
            Task { @MainActor [weak self] in
                guard let self else { return }
                if !self.isAppInBackground,
                   let foregroundWorkScheduler = self.foregroundWorkScheduler {
                    guard await foregroundWorkScheduler.waitUntilAllowed(.downloadProgressRecompute, policy: .idleOnly) else {
                        return
                    }
                }
                await self.refreshAllTargetProgresses()
            }
            return
        }

        guard fullProgressRefreshTask == nil else {
            hasQueuedFullProgressRefresh = true
            return
        }

        let delay = fullProgressRefreshDelay(for: currentDownloadWorkMode)
        fullProgressRefreshTask = Task { @MainActor [weak self] in
            guard let self else { return }

            if delay > 0 {
                try? await Task.sleep(nanoseconds: delay)
            }
            guard !Task.isCancelled else { return }

            if let foregroundWorkScheduler = self.foregroundWorkScheduler {
                guard await foregroundWorkScheduler.waitUntilAllowed(.downloadProgressRecompute, policy: .idleOnly) else {
                    self.fullProgressRefreshTask = nil
                    return
                }
            }
            await self.refreshAllTargetProgresses()
            self.fullProgressRefreshTask = nil

            if self.hasQueuedFullProgressRefresh {
                self.hasQueuedFullProgressRefresh = false
                self.scheduleFullProgressRefresh()
            }
        }
    }

    private func fullProgressRefreshDelay(for workMode: DownloadWorkMode) -> UInt64 {
        switch workMode {
        case .interactivePlayback:
            return Self.interactivePlaybackRefreshDelayNs
        case .foregroundIdle:
            return Self.foregroundIdleRefreshDelayNs
        case .background:
            return Self.backgroundRefreshDelayNs
        }
    }

    private func shouldAttemptDirectFallback(after error: Error, for ctx: DownloadTransferContext) -> Bool {
        switch retryPolicy.directFallbackDecision(
            for: .init(
                trackRatingKey: ctx.trackRatingKey,
                sourceCompositeKey: ctx.sourceCompositeKey,
                isOffline: syncCoordinator.isOffline,
                canExecuteDownloads: canExecuteDownloads,
                canRunQueueAutomatically: canRunQueueAutomatically,
                workMode: currentDownloadWorkMode
            )
        ) {
        case .blockedAfterPriorFailure:
            EnsembleLogger.debug(
                "⛔️ Skipping direct-original fallback for track=\(ctx.trackRatingKey) after an earlier fallback failure in this session"
            )
            return false
        case .blockedByNetwork:
            EnsembleLogger.debug(
                "⛔️ Skipping direct-original fallback for track=\(ctx.trackRatingKey) because the network is unavailable"
            )
            return false
        case .blockedWhileSuspended:
            EnsembleLogger.debug(
                "⛔️ Skipping direct-original fallback for track=\(ctx.trackRatingKey) while download work is suspended"
            )
            return false
        case .attempt:
            break
        }

        if PlexErrorClassification.classify(error).isRetryable {
            EnsembleLogger.debug(
                "⛔️ Skipping direct-original fallback for track=\(ctx.trackRatingKey) because the request failed transiently"
            )
            return false
        }

        return true
    }

    private func handlePlaybackSensitivityChange(_ isSensitive: Bool) async {
        guard isPlaybackSensitive != isSensitive else { return }
        isPlaybackSensitive = isSensitive

        if isSensitive {
            scheduleFullProgressRefresh()
        } else {
            scheduleFullProgressRefresh(forceImmediate: true)
            startQueueIfNeeded()
        }
    }

    private static func isPlaybackSensitiveState(_ state: PlaybackState) -> Bool {
        switch state {
        case .loading, .buffering, .playing:
            return true
        case .stopped, .paused, .failed:
            return false
        }
    }

    private func observeSyncCompletions() {
        subscriptions.append(syncCoordinator.snapshots().map(\.sourceStatuses).removeDuplicates().observe(self) { service, statuses in
            Task { await service.handleSourceSyncUpdate(statuses) }
        })
        subscriptions.append(syncCoordinator.events().observe(self) { service, event in
            switch event {
            case let .contentChanged(change):
                Task { await service.handleContentChange(change) }
            case let .playlistsRefreshed(serverSourceKey):
                    service.scheduleSyncReconcile(librarySyncs: [:], playlistServerSourceKeys: [serverSourceKey])
            case .playlistRenamedLocally, .sourceCleanedUp:
                break
            }
        })
    }

    func handleContentChange(_ change: SyncContentChange) async {
        guard change.libraryResult?.removedTracks ?? 0 > 0 else { return }

        let removedReferences = change.libraryResult?.removedTrackRatingKeys.map {
            OfflineTrackReference(
                trackRatingKey: $0,
                trackSourceCompositeKey: change.source.compositeKey
            )
        } ?? []
        await lyricsService.clearCaches(for: removedReferences)

        do {
            let removedFiles = try await downloadManager.removeOrphanedDownloadFiles()
            if removedFiles > 0 {
                EnsembleLogger.info("Removed \(removedFiles) orphaned download artifact(s) after library sync")
            }
        } catch {
            EnsembleLogger.error("Failed removing orphaned download artifacts after library sync: \(error.localizedDescription)")
        }
    }

    private func handleSourceSyncUpdate(_ statuses: [MusicSourceIdentifier: MusicSourceStatus]) async {
        // Background refresh awaits its own committed-phase reconciliation.
        // Keep this legacy observer as the idle foreground fallback.
        if let foregroundWorkScheduler {
            guard await foregroundWorkScheduler.waitUntilAllowed(.offlineHealing, policy: .idleOnly) else {
                return
            }
        }
        var updatedSources: [String: Date] = [:]
        for (source, status) in statuses {
            guard case .lastSynced(let syncDate) = status.syncStatus else { continue }

            let key = source.compositeKey
            if let existing = lastObservedSyncBySource[key], existing >= syncDate {
                continue
            }
            updatedSources[key] = syncDate
        }
        guard !updatedSources.isEmpty else { return }

        for (key, syncDate) in updatedSources {
            lastObservedSyncBySource[key] = syncDate
        }
        scheduleSyncReconcile(
            librarySyncs: updatedSources,
            playlistServerSourceKeys: Set(updatedSources.keys.compactMap(Self.serverSourceKey(fromLibrarySourceKey:)))
        )
    }

    // MARK: - Helpers

    private func currentDownloadQuality() -> String {
        let raw = AudioQualityPreference.storedDownloadQuality()
        switch raw {
        case "original", "high", "medium", "low":
            return raw
        default:
            return "high"
        }
    }

    private func streamingQuality(from raw: String?) -> StreamingQuality {
        switch raw {
        case "high":
            return .high
        case "medium":
            return .medium
        case "low":
            return .low
        case "original":
            return .original
        default:
            return .original
        }
    }

    private static func serverSourceKey(fromLibrarySourceKey sourceCompositeKey: String) -> String? {
        MediaSourceIdentity.serverSourceKey(from: sourceCompositeKey)
    }

    public static func targetKey(
        kind: CDOfflineDownloadTarget.Kind,
        ratingKey: String?,
        sourceCompositeKey: String?
    ) -> String {
        let ratingComponent = ratingKey ?? "*"
        let sourceComponent = sourceCompositeKey ?? "*"
        return "offline:\(kind.rawValue):\(sourceComponent):\(ratingComponent)"
    }
}

// MARK: - Derived Download Artifact Queue

private struct DownloadArtworkReconciliationMetrics {
    var checkedSource = false
    var checks = 0
    var hits = 0
    var attempts = 0
    var deferred = 0
}

struct DownloadArtifactWorkMetrics: Sendable {
    var schedulerWait: TimeInterval = 0
    var schedulerDeferrals = 0
    var artworkChecks = 0
    var artworkHits = 0
    var artworkRecoveryAttempts = 0
    var artworkDeferred = 0
    var artworkElapsed: TimeInterval = 0
    var lyricStateChecks = 0
    var lyricStateHits = 0
    var lyricMetadataCalls = 0
    var lyricContentCalls = 0
    var lyricStateCheckElapsed: TimeInterval = 0
    var lyricResolutionElapsed: TimeInterval = 0

    mutating func accumulate(_ other: Self) {
        schedulerWait += other.schedulerWait
        schedulerDeferrals += other.schedulerDeferrals
        artworkChecks += other.artworkChecks
        artworkHits += other.artworkHits
        artworkRecoveryAttempts += other.artworkRecoveryAttempts
        artworkDeferred += other.artworkDeferred
        artworkElapsed += other.artworkElapsed
        lyricStateChecks += other.lyricStateChecks
        lyricStateHits += other.lyricStateHits
        lyricMetadataCalls += other.lyricMetadataCalls
        lyricContentCalls += other.lyricContentCalls
        lyricStateCheckElapsed += other.lyricStateCheckElapsed
        lyricResolutionElapsed += other.lyricResolutionElapsed
    }
}

actor DownloadArtifactQueue {
    typealias Work = @MainActor @Sendable () async -> Void
    typealias MeasuredWork = @MainActor @Sendable () async -> DownloadArtifactWorkMetrics

    private let onDrain: @Sendable () async -> Void
    private var pending: [(key: String, work: MeasuredWork)] = []
    private var outstandingKeys = Set<String>()
    private var workerTask: Task<Void, Never>?
    private var isSuspended = false

    init(onDrain: @escaping @Sendable () async -> Void = {}) {
        self.onDrain = onDrain
    }

    func enqueue(key: String, work: @escaping Work) {
        enqueueMeasured(key: key) {
            await work()
            return DownloadArtifactWorkMetrics()
        }
    }

    func enqueueMeasured(key: String, work: @escaping MeasuredWork) {
        guard outstandingKeys.insert(key).inserted else { return }
        pending.append((key, work))
        startWorkerIfNeeded()
    }

    func suspend() {
        isSuspended = true
    }

    func resume() {
        isSuspended = false
        startWorkerIfNeeded()
    }

    private func startWorkerIfNeeded() {
        guard !isSuspended, workerTask == nil, !pending.isEmpty else { return }
        workerTask = Task { await drain() }
    }

    private func drain() async {
        let startedAt = ProcessInfo.processInfo.systemUptime
        var processedCount = 0
        var metrics = DownloadArtifactWorkMetrics()
        while !isSuspended, !pending.isEmpty {
            let item = pending.removeFirst()
            metrics.accumulate(await item.work())
            processedCount += 1
            outstandingKeys.remove(item.key)
        }
        EnsembleLogger.debug(
            "[Performance] downloadArtifactBatch processed=\(processedCount) pending=\(pending.count) suspended=\(isSuspended) schedulerWaitMs=\(Int(metrics.schedulerWait * 1_000)) schedulerDeferred=\(metrics.schedulerDeferrals) artworkChecks=\(metrics.artworkChecks) artworkHits=\(metrics.artworkHits) artworkMisses=\(metrics.artworkChecks - metrics.artworkHits) artworkRecoveryAttempts=\(metrics.artworkRecoveryAttempts) artworkDeferred=\(metrics.artworkDeferred) artworkMs=\(Int(metrics.artworkElapsed * 1_000)) lyricStateChecks=\(metrics.lyricStateChecks) lyricStateHits=\(metrics.lyricStateHits) lyricMetadataCalls=\(metrics.lyricMetadataCalls) lyricContentCalls=\(metrics.lyricContentCalls) lyricStateMs=\(Int(metrics.lyricStateCheckElapsed * 1_000)) lyricResolutionMs=\(Int(metrics.lyricResolutionElapsed * 1_000)) elapsedMs=\(Int((ProcessInfo.processInfo.systemUptime - startedAt) * 1_000))"
        )
        await onDrain()
        workerTask = nil
        startWorkerIfNeeded()
    }
}
