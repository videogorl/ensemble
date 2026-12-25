import AsyncAlgorithms
import Combine
import CoreData
import EnsembleAPI
import EnsemblePersistence
import EnsembleSupport
import Foundation
import Observation

/// Per-track row model for the download target detail view
public struct TrackDownloadRow: Identifiable {
    public let id: String  // membershipID
    public let trackRatingKey: String
    public let sourceCompositeKey: String
    public let title: String
    public let artistName: String?
    /// Track-level thumb path (may be nil for most tracks — use fallbackThumbPath)
    public let thumbPath: String?
    /// Album artwork path used as fallback when track has no own thumb
    public let fallbackThumbPath: String?
    /// Album ratingKey for local artwork cache lookup
    public let albumRatingKey: String?
    public let status: CDDownload.Status
    public let progress: Float
    public let fileSize: Int64
    public let errorMessage: String?
    /// Quality string stored on the completed download (e.g. "original", "high", "medium", "low")
    public let downloadedQuality: String?
    /// Disc number from track metadata (for sort ordering)
    public let discNumber: Int32
    /// Track number from track metadata (for sort ordering)
    public let trackNumber: Int32
    /// Index within parent container (used for playlist ordering)
    public let index: Int
    public var hasStoredFile = false

    public var sourceScopedID: String {
        sourceScopedIdentity(ratingKey: trackRatingKey, sourceCompositeKey: sourceCompositeKey)
    }

    public func playableTrackIndex(in tracks: [Track]) -> Int? {
        tracks.firstIndex { $0.sourceScopedID == sourceScopedID }
    }

    var statusSortPriority: Int {
        switch status {
        case .downloading: return 0
        case .pending: return 1
        case .paused: return 2
        case .failed: return 3
        case .completed: return 4
        }
    }

    func isOrderedBeforeByDiscTrackTitle(_ other: TrackDownloadRow) -> Bool {
        if discNumber != other.discNumber { return discNumber < other.discNumber }
        if trackNumber != other.trackNumber { return trackNumber < other.trackNumber }
        return title.localizedCaseInsensitiveCompare(other.title) == .orderedAscending
    }
}

struct TrackDownloadRowStats {
    let failedCount: Int
    let completedCount: Int
    let totalCount: Int
    let downloadedBytes: Int64
    let status: CDOfflineDownloadTarget.Status

    var progress: Float {
        guard totalCount > 0 else { return 0 }
        return Float(completedCount) / Float(totalCount)
    }

    init() {
        failedCount = 0
        completedCount = 0
        totalCount = 0
        downloadedBytes = 0
        status = .pending
    }

    init(rows: [TrackDownloadRow]) {
        var failedCount = 0
        var completedCount = 0
        var downloadedBytes: Int64 = 0
        var hasDownloading = false
        var hasPaused = false

        for row in rows {
            if row.status == .completed || row.hasStoredFile {
                completedCount += 1
                downloadedBytes += row.fileSize
            }
            switch row.status {
            case .failed:
                failedCount += 1
            case .completed:
                break
            case .downloading:
                hasDownloading = true
            case .paused:
                hasPaused = true
            case .pending:
                break
            }
        }

        self.failedCount = failedCount
        self.completedCount = completedCount
        self.totalCount = rows.count
        self.downloadedBytes = downloadedBytes

        if failedCount > 0 {
            status = .failed
        } else if !rows.isEmpty && rows.allSatisfy({ $0.status == .completed }) {
            status = .completed
        } else if hasDownloading {
            status = .downloading
        } else if hasPaused {
            status = .paused
        } else {
            status = .pending
        }
    }
}

extension OfflineDownloadService {
    func retryDownload(row: TrackDownloadRow) async {
        await retryDownload(
            trackRatingKey: row.trackRatingKey,
            sourceCompositeKey: row.sourceCompositeKey
        )
    }

    func retryFailedDownloads(in rows: [TrackDownloadRow]) async {
        for row in rows where row.status == .failed {
            await retryDownload(row: row)
        }
    }
}

/// ViewModel for the per-track download detail view of a single offline target
@MainActor
@Observable
public final class DownloadTargetDetailViewModel {
    public private(set) var tracks: [TrackDownloadRow] = [] {
        didSet { trackStats = TrackDownloadRowStats(rows: tracks) }
    }
    public private(set) var playableTracks: [Track] = []
    /// The playlist the songs of a playlist target came from.
    public private(set) var playlistOrigins = PlaylistQueueOrigins()
    public private(set) var isLoading = false
    /// Resolved thumb path for the target entity (album/artist/playlist artwork)
    public private(set) var thumbPath: String?
    /// Why the download queue is currently paused (observed from OfflineDownloadService)
    public private(set) var queueStatusReason: QueueStatusReason = .idle

    public let summary: DownloadedItemSummary

    private let offlineDownloadTargetRepository: OfflineDownloadTargetRepositoryProtocol
    private let downloadManager: DownloadManagerProtocol
    private let libraryRepository: LibraryRepositoryProtocol
    private let playlistRepository: PlaylistRepositoryProtocol
    private let offlineDownloadService: OfflineDownloadService
    private var cancellables = Set<AnyCancellable>()
    @ObservationIgnored private var subscriptions: [StreamSubscription] = []
    @ObservationIgnored private var isStarted = false
    private var trackStats = TrackDownloadRowStats()
    private var playlistPositions: [String: Int] = [:]

    public init(
        summary: DownloadedItemSummary,
        offlineDownloadTargetRepository: OfflineDownloadTargetRepositoryProtocol,
        downloadManager: DownloadManagerProtocol,
        libraryRepository: LibraryRepositoryProtocol,
        playlistRepository: PlaylistRepositoryProtocol,
        offlineDownloadService: OfflineDownloadService
    ) {
        self.summary = summary
        self.offlineDownloadTargetRepository = offlineDownloadTargetRepository
        self.downloadManager = downloadManager
        self.libraryRepository = libraryRepository
        self.playlistRepository = playlistRepository
        self.offlineDownloadService = offlineDownloadService
        queueStatusReason = offlineDownloadService.queueStatusReason
    }

    /// Starts following queue status and download changes. Safe to call on
    /// every appearance.
    public func start() {
        guard !isStarted else { return }
        isStarted = true

        // Observe queue status reason from the download service
        subscriptions.append(offlineDownloadService.snapshots().map(\.queueStatusReason).removeDuplicates().dropFirst().observe(self) { model, reason in
            model.queueStatusReason = reason
        })

        // Re-load track rows when the view context merges background download changes.
        // This fires AFTER CoreData merges background saves to the view context, ensuring
        // loadTrackRows() reads up-to-date CDDownload records. Debounced to coalesce
        // rapid successive track completions.
        NotificationCenter.default.publisher(for: .NSManagedObjectContextObjectsDidChange, object: CoreDataStack.shared.viewContext)
            .debounce(for: .milliseconds(300), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self else { return }
                Task { await self.loadTrackRows() }
            }
            .store(in: &cancellables)
    }

    // MARK: - Public

    public func refresh() async {
        isLoading = true
        defer { isLoading = false }
        await resolveHeaderThumb()
        // Not on every download change: the list is long, and removal checks the stored one again.
        await loadPlaylistMetadata()
        await loadTrackRows()
    }

    /// Retry a single failed download
    public func retryDownload(row: TrackDownloadRow) async {
        await offlineDownloadService.retryDownload(row: row)
        await loadTrackRows()
    }

    /// Retry all tracks in a failed state
    public func retryAllFailed() async {
        await offlineDownloadService.retryFailedDownloads(in: tracks)
        await loadTrackRows()
    }

    public var failedCount: Int {
        trackStats.failedCount
    }

    // MARK: - Live Target Stats (derived from tracks, updated reactively)

    /// Live completed track count computed from current track rows
    public var liveCompletedCount: Int {
        trackStats.completedCount
    }

    /// Live total track count from current track rows
    public var liveTotalCount: Int {
        trackStats.totalCount
    }

    /// Live overall progress (0.0–1.0) computed from track rows
    public var liveProgress: Float {
        trackStats.progress
    }

    /// Live downloaded bytes total from completed tracks
    public var liveDownloadedBytes: Int64 {
        trackStats.downloadedBytes
    }

    /// Live target-level status derived from individual track statuses
    public var liveStatus: CDOfflineDownloadTarget.Status {
        trackStats.status
    }

    /// Explicitly redownload completed tracks whose quality differs from the current setting.
    public func redownloadAtCurrentQuality() async -> OfflineDownloadQualityRefreshResult {
        let result = await offlineDownloadService.redownloadTargetAtCurrentQuality(key: summary.key)
        await loadTrackRows()
        return result
    }

    // MARK: - Private

    /// Look up the entity (album/artist/playlist) from CoreData to resolve its artwork path
    private func resolveHeaderThumb() async {
        guard let ratingKey = summary.ratingKey else { return }
        let sourceKey = summary.sourceCompositeKey
        switch summary.kind {
        case .album:
            let album = try? await libraryRepository.fetchAlbum(ratingKey: ratingKey, sourceCompositeKey: sourceKey)
            thumbPath = album?.thumbPath
        case .artist:
            let artist = try? await libraryRepository.fetchArtist(ratingKey: ratingKey, sourceCompositeKey: sourceKey)
            thumbPath = artist?.thumbPath
        case .playlist:
            let playlist = try? await playlistRepository.fetchPlaylist(ratingKey: ratingKey, sourceCompositeKey: sourceKey)
            thumbPath = playlist?.compositePath
        case .library, .favorites:
            thumbPath = nil
        }
    }

    private func loadTrackRows() async {
        do {
            var references = try await offlineDownloadTargetRepository.fetchTrackReferences(targetKey: summary.key)
            if !playlistPositions.isEmpty {
                references.sort {
                    (playlistPositions[$0.membershipID] ?? Int.max) < (playlistPositions[$1.membershipID] ?? Int.max)
                }
            }
            async let downloadsByKeyTask = downloadManager.fetchDownloadsBatch(forReferences: references)
            async let tracksByKeyTask = libraryRepository.fetchTracksBatch(forReferences: references)
            let (downloadsByKey, tracksByKey) = try await (downloadsByKeyTask, tracksByKeyTask)

            var rows: [TrackDownloadRow] = []
            var resolved: [Track] = []
            rows.reserveCapacity(references.count)
            resolved.reserveCapacity(references.count)

            for (index, ref) in references.enumerated() {
                let lookupKey = ref.membershipID
                let download = downloadsByKey[lookupKey]
                let cdTrack = tracksByKey[lookupKey]

                let status = download?.downloadStatus ?? .pending
                let row = TrackDownloadRow(
                    id: ref.membershipID,
                    trackRatingKey: ref.trackRatingKey,
                    sourceCompositeKey: ref.trackSourceCompositeKey,
                    title: cdTrack?.title ?? ref.trackRatingKey,
                    artistName: cdTrack?.artistName,
                    thumbPath: cdTrack?.thumbPath,
                    fallbackThumbPath: cdTrack?.album?.thumbPath,
                    albumRatingKey: cdTrack?.album?.ratingKey,
                    status: status,
                    progress: download?.progress ?? 0,
                    fileSize: download?.fileSize ?? 0,
                    errorMessage: download?.error,
                    downloadedQuality: download?.installedQuality,
                    discNumber: cdTrack?.discNumber ?? 0,
                    trackNumber: cdTrack?.trackNumber ?? 0,
                    index: index,
                    hasStoredFile: download?.hasStoredFile ?? false
                )
                rows.append(row)

                // Collect playable (downloaded) tracks as full domain models
                if let cdTrack, download?.hasStoredFile == true {
                    resolved.append(Track(from: cdTrack))
                }
            }

            // Sort completed tracks by metadata order; in-progress/pending/failed float to top by status
            tracks = rows.sorted { lhs, rhs in
                let lp = lhs.statusSortPriority
                let rp = rhs.statusSortPriority
                if lp != rp { return lp < rp }
                // Within same status, sort by metadata order
                return metadataOrder(lhs, rhs)
            }

            // Playable tracks ordered by metadata order for natural playback
            playableTracks =
                summary.kind == .playlist
                ? resolved
                : resolved.sorted {
                if $0.discNumber != $1.discNumber { return $0.discNumber < $1.discNumber }
                return $0.trackNumber < $1.trackNumber
            }
        } catch {
            EnsembleLogger.debug("❌ DownloadTargetDetailViewModel: Failed to load tracks: \(error)")
        }
    }

    private func loadPlaylistMetadata() async {
        guard summary.kind == .playlist, let ratingKey = summary.ratingKey,
              let cached = try? await playlistRepository.fetchPlaylist(ratingKey: ratingKey, sourceCompositeKey: summary.sourceCompositeKey)
        else { return }
        let playlist = Playlist(from: cached)
        // Every stored row counts, including those whose track is not downloaded or not in a synced library.
        let items = cached.playlistItemsArray.map(PlaylistItem.init(from:))
        playlistPositions = Dictionary(
            items.enumerated().compactMap { index, item -> (String, Int)? in
                guard let sourceKey = item.track.sourceCompositeKey else { return nil }
                let reference = OfflineTrackReference(trackRatingKey: item.track.id, trackSourceCompositeKey: sourceKey)
                return (reference.membershipID, index)
            },
            uniquingKeysWith: min
        )
        playlistOrigins = PlaylistQueueOrigins(title: playlist.title, playlists: [(playlist, items)])
    }

    /// Sort by metadata order: playlist targets use index, album/artist use disc+track number
    private func metadataOrder(_ lhs: TrackDownloadRow, _ rhs: TrackDownloadRow) -> Bool {
        switch summary.kind {
        case .playlist:
            return lhs.index < rhs.index
        case .album, .artist, .library, .favorites:
            return lhs.isOrderedBeforeByDiscTrackTitle(rhs)
        }
    }
}
