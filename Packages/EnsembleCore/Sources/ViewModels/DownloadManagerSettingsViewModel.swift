import EnsemblePersistence
import Foundation
import Observation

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
    public private(set) var replacementCount = 0
    public private(set) var sizeEstimates: QualitySizeEstimates?

    private let offlineDownloadService: OfflineDownloadService
    private let targetRepository: OfflineDownloadTargetRepositoryProtocol
    private let downloadManager: DownloadManagerProtocol

    public init(
        offlineDownloadService: OfflineDownloadService,
        targetRepository: OfflineDownloadTargetRepositoryProtocol,
        downloadManager: DownloadManagerProtocol
    ) {
        self.offlineDownloadService = offlineDownloadService
        self.targetRepository = targetRepository
        self.downloadManager = downloadManager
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
}
