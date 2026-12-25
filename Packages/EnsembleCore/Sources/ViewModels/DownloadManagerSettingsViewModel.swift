import AsyncAlgorithms
import Combine
import EnsemblePersistence
import EnsembleSupport
import Foundation
import Observation

public struct DownloadManagerItem: Identifiable {
    public let id: String
    public let key: String
    public let kind: CDOfflineDownloadTarget.Kind
    public let title: String
    public let subtitle: String?
    public let status: CDOfflineDownloadTarget.Status
    public let progress: Float
    public let completedTrackCount: Int
    public let totalTrackCount: Int
}

/// Estimated download sizes per quality level for all offline targets
public struct QualitySizeEstimates {
    public let actualBytes: Int64      // Current on-disk usage
    public let highBytes: Int64        // 320 kbps AAC estimate
    public let mediumBytes: Int64      // 192 kbps AAC estimate
    public let lowBytes: Int64         // 128 kbps AAC estimate

    /// Formatted display string for a given quality key
    public func formattedSize(for quality: String) -> String {
        switch quality {
        case "high": return MediaFormatters.bytes(highBytes)
        case "medium": return MediaFormatters.bytes(mediumBytes)
        case "low": return MediaFormatters.bytes(lowBytes)
        case "original":
            let highEstimate = MediaFormatters.bytes(highBytes)
            return highBytes > 0 ? "> \(highEstimate)" : highEstimate
        default: return MediaFormatters.bytes(actualBytes)
        }
    }
}

@MainActor
@Observable
public final class DownloadManagerSettingsViewModel {
    public private(set) var items: [DownloadManagerItem] = []
    public private(set) var replacementCount = 0
    public private(set) var sizeEstimates: QualitySizeEstimates?

    private let offlineDownloadService: OfflineDownloadService
    private let targetRepository: OfflineDownloadTargetRepositoryProtocol
    private let downloadManager: DownloadManagerProtocol
    private var cancellables = Set<AnyCancellable>()
    @ObservationIgnored private var subscriptions: [StreamSubscription] = []
    @ObservationIgnored private var isStarted = false

    public init(
        offlineDownloadService: OfflineDownloadService,
        targetRepository: OfflineDownloadTargetRepositoryProtocol,
        downloadManager: DownloadManagerProtocol
    ) {
        self.offlineDownloadService = offlineDownloadService
        self.targetRepository = targetRepository
        self.downloadManager = downloadManager
        // Read the current targets synchronously so the first frame has them.
        self.items = Self.items(from: offlineDownloadService.targets)
    }

    /// Starts following target changes. Safe to call on every appearance.
    public func start() {
        guard !isStarted else { return }
        isStarted = true
        subscriptions.append(offlineDownloadService.snapshots().map(\.targets).removeDuplicates().dropFirst().observe(self) { model, targets in
            model.items = Self.items(from: targets)
        })
    }

    private static func items(from snapshots: [OfflineDownloadTargetSnapshot]) -> [DownloadManagerItem] {
        snapshots
            .filter { $0.kind != .library && $0.kind != .favorites }
            .map(mapItem(from:))
            .sorted { lhs, rhs in
                if lhs.progress != rhs.progress {
                    return lhs.progress < rhs.progress
                }
                return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
            }
    }

    public func refresh() async {
        await offlineDownloadService.refreshState()
        await loadSizeEstimates()
        replacementCount = ((try? await downloadManager.fetchDownloads()) ?? []).filter {
            $0.downloadStatus != .completed && $0.hasStoredFile
        }.count
    }

    /// True when there are any download targets or downloaded files
    public var hasDownloads: Bool {
        !offlineDownloadService.targets.isEmpty || (sizeEstimates?.actualBytes ?? 0) > 0
    }

    /// Remove all download targets, memberships, and files
    public func removeAllDownloads() async {
        await offlineDownloadService.removeAllDownloads()
        sizeEstimates = nil
    }

    public func cancelReplacements() async {
        await offlineDownloadService.cancelDownloadReplacements()
        await refresh()
    }

    // MARK: - Size Estimation

    /// Computes estimated download sizes for each quality level based on total duration
    /// of already-downloaded tracks (not the whole library).
    private func loadSizeEstimates() async {
        do {
            let totalDurationMs = try await targetRepository.totalTrackDurationMs()
            let actualBytes = try await downloadManager.getTotalDownloadSize()
            let durationSeconds = Double(totalDurationMs) / 1000.0

            // AAC bitrate estimates: kbps * 1000 / 8 = bytes per second
            sizeEstimates = QualitySizeEstimates(
                actualBytes: actualBytes,
                highBytes: Int64(durationSeconds * 320_000 / 8),
                mediumBytes: Int64(durationSeconds * 192_000 / 8),
                lowBytes: Int64(durationSeconds * 128_000 / 8)
            )
        } catch {
            EnsembleLogger.debug("❌ Failed to load size estimates: \(error.localizedDescription)")
        }
    }

    // MARK: - Private

    private static func mapItem(from snapshot: OfflineDownloadTargetSnapshot) -> DownloadManagerItem {
        let subtitle: String?
        if snapshot.totalTrackCount > 0 {
            subtitle = "\(snapshot.completedTrackCount) of \(snapshot.totalTrackCount) tracks"
        } else {
            subtitle = nil
        }

        return DownloadManagerItem(
            id: snapshot.id,
            key: snapshot.key,
            kind: snapshot.kind,
            title: snapshot.displayName,
            subtitle: subtitle,
            status: snapshot.status,
            progress: snapshot.progress,
            completedTrackCount: snapshot.completedTrackCount,
            totalTrackCount: snapshot.totalTrackCount
        )
    }
}
