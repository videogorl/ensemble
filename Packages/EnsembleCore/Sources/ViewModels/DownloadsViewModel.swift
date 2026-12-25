import AsyncAlgorithms
import Combine
import EnsemblePersistence
import EnsembleSupport
import Foundation
import Observation

// MARK: - Library Download Summary

/// Aggregated download info for a single sync-enabled library
public struct LibraryDownloadSummary: Identifiable, Equatable {
    public let id: String  // sourceCompositeKey
    public let sourceCompositeKey: String
    public let serverName: String
    public let libraryName: String
    public let accountName: String
    /// Whether a library-level download target exists
    public let isEnabled: Bool
    public let downloadedTrackCount: Int
    public let totalTrackCount: Int
    public let downloadedBytes: Int64
    public let estimatedTotalBytes: Int64
    public let status: CDOfflineDownloadTarget.Status?
    public let progress: Float
}

// MARK: - Downloaded Item Summary

public struct DownloadedItemSummary: Identifiable, Equatable {
    public let id: String
    public let key: String
    public let kind: CDOfflineDownloadTarget.Kind
    public let ratingKey: String?
    public let sourceCompositeKey: String?
    public let title: String
    public let status: CDOfflineDownloadTarget.Status
    public let progress: Float
    public let completedTrackCount: Int
    public let totalTrackCount: Int
    public let downloadedBytes: Int64
    public let sourceDisplayText: String?
    /// Resolved artwork path for display — populated asynchronously from library/playlist repositories
    public var thumbPath: String?
}

@MainActor
@Observable
public final class DownloadsViewModel {
    public private(set) var items: [DownloadedItemSummary] = []
    public private(set) var isLoading = false
    public private(set) var error: String?
    /// Per-target removal progress — mirrors OfflineDownloadService state
    public private(set) var removalInProgress: [String: RemovalProgress] = [:]
    /// Number of pending offline mutations (favorites, playlist adds) awaiting sync
    public private(set) var pendingMutationCount: Int = 0
    /// Whether the download queue is actively processing tracks
    public private(set) var isQueueRunning = false
    /// Current queue policy state used by the Downloads toolbar.
    public private(set) var queueStatusReason: QueueStatusReason = .idle
    /// Aggregated download stats for each sync-enabled library
    public private(set) var librarySummaries: [LibraryDownloadSummary] = []
    /// Library sourceCompositeKeys currently toggling (for spinner feedback)
    public private(set) var libraryTogglesInProgress: Set<String> = []

    private let offlineDownloadService: OfflineDownloadService
    private let libraryRepository: LibraryRepositoryProtocol
    private let playlistRepository: PlaylistRepositoryProtocol
    private let accountManager: AccountManager
    private let downloadManager: DownloadManagerProtocol
    private let mutationCoordinator: MutationCoordinator
    private var cancellables = Set<AnyCancellable>()
    @ObservationIgnored private var isStarted = false
    @ObservationIgnored private var subscriptions: [StreamSubscription] = []
    @ObservationIgnored private var summaryRebuildTask: Task<Void, Never>?
    @ObservationIgnored private var needsSummaryRebuild = false
    @ObservationIgnored private var visibleScreens: Set<UUID> = []

    public init(
        offlineDownloadService: OfflineDownloadService,
        libraryRepository: LibraryRepositoryProtocol,
        playlistRepository: PlaylistRepositoryProtocol,
        mutationCoordinator: MutationCoordinator,
        accountManager: AccountManager,
        downloadManager: DownloadManagerProtocol
    ) {
        self.offlineDownloadService = offlineDownloadService
        self.libraryRepository = libraryRepository
        self.playlistRepository = playlistRepository
        self.accountManager = accountManager
        self.downloadManager = downloadManager
        self.mutationCoordinator = mutationCoordinator

        // Read current values synchronously so the first frame is complete.
        items = Self.mapItems(from: offlineDownloadService.targets, accountManager: accountManager)
        removalInProgress = offlineDownloadService.removalInProgress
        pendingMutationCount = mutationCoordinator.pendingCount
        isQueueRunning = offlineDownloadService.isQueueRunning
        queueStatusReason = offlineDownloadService.queueStatusReason
        publishLibrarySummaryShells()
    }

    /// Starts following download, account, and mutation changes, and fills in
    /// thumbnails and library summaries. Safe to call on every appearance.
    public func start() {
        guard !isStarted else { return }
        isStarted = true
        subscriptions.append(offlineDownloadService.snapshots().map(\.targets).removeDuplicates().dropFirst().observe(self) { model, targets in
            model.targetsOrAccountsChanged(targets)
        })
        subscriptions.append(accountManager.snapshots().map(\.plexAccounts).removeDuplicates().dropFirst().observe(self) { model, _ in
            model.targetsOrAccountsChanged(model.offlineDownloadService.targets)
        })
        startMirroring()
    }

    private func targetsOrAccountsChanged(_ snapshots: [OfflineDownloadTargetSnapshot]) {
        applyTargets(snapshots)
        publishLibrarySummaryShells()
        needsSummaryRebuild = true
        scheduleSummaryRebuild()
    }

    public func setVisible(_ isVisible: Bool, screenID: UUID) {
        if isVisible {
            visibleScreens.insert(screenID)
            scheduleSummaryRebuild()
        } else {
            visibleScreens.remove(screenID)
        }
    }

    private func scheduleSummaryRebuild() {
        guard needsSummaryRebuild, !visibleScreens.isEmpty else { return }
        summaryRebuildTask?.cancel()
        summaryRebuildTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(200))
            guard let self, !Task.isCancelled, !self.visibleScreens.isEmpty else { return }
            self.needsSummaryRebuild = false
            await self.rebuildLibrarySummaries()
        }
    }

    /// Maps snapshots to summaries, preserving previously resolved thumbPaths.
    /// Without this, every publish creates items with thumbPath=nil which always
    /// differs from existing items that have resolved paths, causing artwork flashing.
    private func applyTargets(_ snapshots: [OfflineDownloadTargetSnapshot]) {
        var mapped = Self.mapItems(from: snapshots, accountManager: accountManager)

        // Carry forward thumbPaths from existing items to avoid nil→resolved flicker
        let existingThumbs = Dictionary(
            self.items.compactMap { item in
                item.thumbPath.map { (item.id, $0) }
            },
            uniquingKeysWith: { first, _ in first }
        )
        for i in mapped.indices {
            if mapped[i].thumbPath == nil, let existing = existingThumbs[mapped[i].id] {
                mapped[i].thumbPath = existing
            }
        }

        if mapped != self.items {
            self.items = mapped
            // Still resolve thumbs for any new items that don't have paths yet
            Task { [weak self] in
                await self?.resolveThumbPaths()
            }
        }
    }

    private func startMirroring() {
        // Mirror removal progress, pending mutations, queue state, and status reason
        subscriptions.append(offlineDownloadService.snapshots().dropFirst().observe(self) { model, downloads in
            if model.removalInProgress != downloads.removalInProgress { model.removalInProgress = downloads.removalInProgress }
            if model.isQueueRunning != downloads.isQueueRunning { model.isQueueRunning = downloads.isQueueRunning }
            if model.queueStatusReason != downloads.queueStatusReason { model.queueStatusReason = downloads.queueStatusReason }
        })
        subscriptions.append(mutationCoordinator.pendingCounts().dropFirst().observe(self) { model, count in
            model.pendingMutationCount = count
        })

        Task { [weak self] in
            await self?.resolveThumbPaths()
            await self?.rebuildLibrarySummaries()
        }
    }

    public func refresh() async {
        isLoading = true
        error = nil
        // Use healing variant: verifies download files on disk and
        // reconciles orphaned targets with missing memberships.
        await offlineDownloadService.refreshStateWithHealing()
        isLoading = false
    }

    public func removeDownloadTarget(key: String) async {
        await offlineDownloadService.removeTarget(key: key)
        await refresh()
    }

    /// Pauses the download queue — active downloads are stopped and marked paused.
    public func pauseQueue() async {
        await offlineDownloadService.pauseQueue()
    }

    /// Resumes a paused download queue.
    public func resumeQueue() async {
        await offlineDownloadService.resumeQueue()
    }

    /// The network policy that Resume can temporarily override.
    public var temporaryResumeQueueReason: QueueStatusReason? {
        offlineDownloadService.temporaryResumeQueueReason
    }

    /// Whether any target still owns pending or paused work.
    public var hasResumableDownloads: Bool {
        offlineDownloadService.targets.contains {
            $0.totalTrackCount > $0.completedTrackCount + $0.failedTrackCount
        }
    }

    /// Whether a library-level download target exists for the given sourceCompositeKey
    public func isLibraryEnabled(sourceCompositeKey: String) -> Bool {
        offlineDownloadService.isLibraryDownloadEnabled(sourceCompositeKey: sourceCompositeKey)
    }

    public var librarySummariesPlaceholderText: String {
        if accountManager.isAwaitingCloudSources {
            return "Loading libraries..."
        }
        if !accountManager.hasAnySources {
            return "No music sources configured"
        }
        if accountManager.enabledSources().isEmpty {
            return "No sync-enabled libraries"
        }
        return "Loading libraries..."
    }

    /// Returns a privacy-safe, unique account label when rendered library names collide.
    public func disambiguatingAccountLabel(
        for library: LibraryDownloadSummary,
        demoModeEnabled: Bool
    ) -> String? {
        let serverName = DemoModeRedaction.serverName(library.serverName, isEnabled: demoModeEnabled)
        // ponytail: library lists are small; precompute collision keys if that ever changes.
        let collisions = librarySummaries.filter {
            DemoModeRedaction.serverName($0.serverName, isEnabled: demoModeEnabled)
                .caseInsensitiveCompare(serverName) == .orderedSame
                && $0.libraryName.caseInsensitiveCompare(library.libraryName) == .orderedSame
        }
        guard collisions.count > 1,
              let index = collisions.firstIndex(where: { $0.id == library.id }) else { return nil }

        let accountLabels = collisions.map {
            DemoModeRedaction.accountIdentifier($0.accountName, isEnabled: demoModeEnabled)
        }
        let accountLabel = accountLabels[index]
        guard Set(accountLabels.map(\.localizedLowercase)).count < accountLabels.count else {
            return accountLabel
        }
        return "\(accountLabel) \(index + 1)"
    }

    /// Toggle library-level download on or off
    public func setLibraryEnabled(sourceCompositeKey: String, title: String, isEnabled: Bool) async {
        libraryTogglesInProgress.insert(sourceCompositeKey)
        await offlineDownloadService.setLibraryDownloadEnabled(
            sourceCompositeKey: sourceCompositeKey,
            displayName: title,
            isEnabled: isEnabled
        )
        libraryTogglesInProgress.remove(sourceCompositeKey)
        await rebuildLibrarySummaries()
    }

    // MARK: - Library Summaries

    private func publishLibrarySummaryShells() {
        let existingByID = Dictionary(uniqueKeysWithValues: librarySummaries.map { ($0.id, $0) })
        let summaries = accountManager.plexAccounts.flatMap { account in
            account.servers.flatMap { server in
                server.libraries.filter(\.isEnabled).map { library in
                    let sourceCompositeKey = MusicSourceIdentifier(
                        type: .plex,
                        accountId: account.id,
                        serverId: server.id,
                        libraryId: library.key
                    ).compositeKey
                    let existing = existingByID[sourceCompositeKey]
                    let targetSnapshot = offlineDownloadService.targets.first {
                        $0.kind == .library && $0.sourceCompositeKey == sourceCompositeKey
                    }

                    return LibraryDownloadSummary(
                        id: sourceCompositeKey,
                        sourceCompositeKey: sourceCompositeKey,
                        serverName: server.name,
                        libraryName: library.title,
                        accountName: account.accountIdentifier,
                        isEnabled: offlineDownloadService.isLibraryDownloadEnabled(
                            sourceCompositeKey: sourceCompositeKey
                        ),
                        downloadedTrackCount: existing?.downloadedTrackCount ?? 0,
                        totalTrackCount: existing?.totalTrackCount ?? library.trackCount ?? 0,
                        downloadedBytes: existing?.downloadedBytes ?? 0,
                        estimatedTotalBytes: existing?.estimatedTotalBytes ?? 0,
                        status: targetSnapshot?.status ?? existing?.status,
                        progress: targetSnapshot?.progress ?? existing?.progress ?? 0
                    )
                }
            }
        }
        assignLibrarySummaries(summaries)
    }

    /// Rebuilds aggregated download stats for each sync-enabled library
    private func rebuildLibrarySummaries() async {
        var summaries: [LibraryDownloadSummary] = []
        let enabledLibrarySourceKeys = Set(accountManager.plexAccounts.flatMap { account in
            account.servers.flatMap { server in
                server.libraries.filter(\.isEnabled).map { library in
                    MusicSourceIdentifier(
                        type: .plex,
                        accountId: account.id,
                        serverId: server.id,
                        libraryId: library.key
                    ).compositeKey
                }
            }
        })
        let trackStatsBySource = (try? await libraryRepository.fetchTrackStatsBySource(
            sourceCompositeKeys: enabledLibrarySourceKeys
        )) ?? [:]
        let downloadsBySource = Dictionary(
            grouping: (try? await downloadManager.fetchDownloads()) ?? [],
            by: { $0.track?.sourceCompositeKey ?? "" }
        )
        let libraryTargetsBySource = Dictionary(
            offlineDownloadService.targets.compactMap { target -> (String, OfflineDownloadTargetSnapshot)? in
                guard target.kind == .library, let sourceCompositeKey = target.sourceCompositeKey else { return nil }
                return (sourceCompositeKey, target)
            },
            uniquingKeysWith: { first, _ in first }
        )
        let downloadQuality = AudioQualityPreference.storedDownloadQuality()

        for account in accountManager.plexAccounts {
            for server in account.servers {
                let enabledLibraries = server.libraries.filter { $0.isEnabled }
                for library in enabledLibraries {
                    let sourceCompositeKey = MusicSourceIdentifier(
                        type: .plex,
                        accountId: account.id,
                        serverId: server.id,
                        libraryId: library.key
                    ).compositeKey

                    let isEnabled = offlineDownloadService.isLibraryDownloadEnabled(
                        sourceCompositeKey: sourceCompositeKey
                    )

                    let downloads = downloadsBySource[sourceCompositeKey] ?? []
                    let completedDownloads = downloads.filter { $0.hasStoredFile || $0.downloadStatus == .completed }
                    let downloadedBytes = completedDownloads.reduce(Int64(0)) { $0 + $1.fileSize }

                    let trackStats = trackStatsBySource[sourceCompositeKey]
                    let cachedTrackCount = trackStats?.trackCount ?? 0
                    let totalTrackCount = cachedTrackCount > 0
                        ? cachedTrackCount
                        : library.trackCount ?? 0

                    // Estimate total size: sum of duration * bitrate for current quality
                    let totalDurationMs = trackStats?.totalDurationMs ?? 0
                    let durationSeconds = Double(totalDurationMs) / 1000.0
                    let estimatedTotalBytes = Self.estimateBytes(durationSeconds: durationSeconds, quality: downloadQuality, actualBytes: downloadedBytes)

                    // Determine status from library-level target snapshot
                    let targetSnapshot = libraryTargetsBySource[sourceCompositeKey]

                    // Compute progress
                    let progress: Float
                    if totalTrackCount > 0 {
                        progress = Float(completedDownloads.count) / Float(totalTrackCount)
                    } else {
                        progress = 0
                    }

                    summaries.append(LibraryDownloadSummary(
                        id: sourceCompositeKey,
                        sourceCompositeKey: sourceCompositeKey,
                        serverName: server.name,
                        libraryName: library.title,
                        accountName: account.accountIdentifier,
                        isEnabled: isEnabled,
                        downloadedTrackCount: completedDownloads.count,
                        totalTrackCount: totalTrackCount,
                        downloadedBytes: downloadedBytes,
                        estimatedTotalBytes: estimatedTotalBytes,
                        status: targetSnapshot?.status,
                        progress: progress
                    ))
                }
            }
        }

        assignLibrarySummaries(summaries)
    }

    private func assignLibrarySummaries(_ summaries: [LibraryDownloadSummary]) {
        let sorted = summaries.sorted {
            let lhs = "\($0.serverName): \($0.libraryName)"
            let rhs = "\($1.serverName): \($1.libraryName)"
            return lhs.localizedCaseInsensitiveCompare(rhs) == .orderedAscending
        }
        if librarySummaries != sorted {
            librarySummaries = sorted
        }
    }

    /// Estimate total bytes for a quality level given total track duration
    private static func estimateBytes(durationSeconds: Double, quality: String, actualBytes: Int64) -> Int64 {
        switch quality {
        case "high":
            return Int64(durationSeconds * 320_000 / 8)
        case "medium":
            return Int64(durationSeconds * 192_000 / 8)
        case "low":
            return Int64(durationSeconds * 128_000 / 8)
        default:
            // Original quality — use actual downloaded bytes as best estimate
            return actualBytes
        }
    }

    // MARK: - Private

    static func mapItems(
        from snapshots: [OfflineDownloadTargetSnapshot],
        accountManager: AccountManager
    ) -> [DownloadedItemSummary] {
        snapshots
            .filter { $0.kind != .library }
            .map {
                DownloadedItemSummary(
                    id: $0.id,
                    key: $0.key,
                    kind: $0.kind,
                    ratingKey: $0.ratingKey,
                    sourceCompositeKey: $0.sourceCompositeKey,
                    title: $0.displayName,
                    status: $0.status,
                    progress: $0.progress,
                    completedTrackCount: $0.completedTrackCount,
                    totalTrackCount: $0.totalTrackCount,
                    downloadedBytes: $0.downloadedBytes,
                    sourceDisplayText: sourceDisplayText(for: $0, accountManager: accountManager),
                    thumbPath: nil
                )
            }
            .sorted { lhs, rhs in
                let lhsPriority = statusPriority(lhs.status)
                let rhsPriority = statusPriority(rhs.status)
                if lhsPriority != rhsPriority {
                    return lhsPriority < rhsPriority
                }
                let titleOrder = lhs.title.localizedCaseInsensitiveCompare(rhs.title)
                if titleOrder != .orderedSame {
                    return titleOrder == .orderedAscending
                }
                return (lhs.sourceDisplayText ?? "").localizedCaseInsensitiveCompare(rhs.sourceDisplayText ?? "") == .orderedAscending
            }
    }

    private static func sourceDisplayText(
        for snapshot: OfflineDownloadTargetSnapshot,
        accountManager: AccountManager
    ) -> String? {
        guard snapshot.kind == .artist else { return nil }
        return accountManager.sourceLibraryContext(for: snapshot.sourceCompositeKey)?.displaySubtitle
    }

    /// Resolves missing artwork thumb paths from library/playlist repositories and updates the published list.
    private func resolveThumbPaths() async {
        let unresolvedItems = items.filter { $0.thumbPath == nil }
        guard !unresolvedItems.isEmpty else { return }
        let albumReferences = artworkReferences(from: unresolvedItems, kind: .album)
        let artistReferences = artworkReferences(from: unresolvedItems, kind: .artist)
        let playlistReferences = artworkReferences(from: unresolvedItems, kind: .playlist)

        async let albumThumbPathsTask = libraryRepository.fetchAlbumThumbPaths(forReferences: albumReferences)
        async let artistThumbPathsTask = libraryRepository.fetchArtistThumbPaths(forReferences: artistReferences)
        async let playlistCompositePathsTask = playlistRepository.fetchPlaylistCompositePaths(forReferences: playlistReferences)
        let albumThumbPaths = (try? await albumThumbPathsTask) ?? [:]
        let artistThumbPaths = (try? await artistThumbPathsTask) ?? [:]
        let playlistCompositePaths = (try? await playlistCompositePathsTask) ?? [:]

        var updated = items
        for i in updated.indices where updated[i].thumbPath == nil {
            guard let reference = artworkReference(for: updated[i]) else { continue }
            switch updated[i].kind {
            case .album:
                updated[i].thumbPath = albumThumbPaths[reference.lookupKey]
            case .artist:
                updated[i].thumbPath = artistThumbPaths[reference.lookupKey]
            case .playlist:
                updated[i].thumbPath = playlistCompositePaths[reference.lookupKey]
            case .library, .favorites:
                break
            }
        }

        // Only publish when thumb paths actually changed
        if updated != items {
            items = updated
        }
    }

    private func artworkReferences(
        from items: [DownloadedItemSummary],
        kind: CDOfflineDownloadTarget.Kind
    ) -> [SourceScopedArtworkReference] {
        items.compactMap { item in
            guard item.kind == kind else { return nil }
            return artworkReference(for: item)
        }
    }

    private func artworkReference(for item: DownloadedItemSummary) -> SourceScopedArtworkReference? {
        guard let ratingKey = item.ratingKey, let sourceKey = item.sourceCompositeKey else { return nil }
        return SourceScopedArtworkReference(ratingKey: ratingKey, sourceCompositeKey: sourceKey)
    }

    private static func statusPriority(_ status: CDOfflineDownloadTarget.Status) -> Int {
        switch status {
        case .downloading:
            return 0
        case .pending:
            return 1
        case .paused:
            return 2
        case .failed:
            return 3
        case .completed:
            return 4
        }
    }
}
