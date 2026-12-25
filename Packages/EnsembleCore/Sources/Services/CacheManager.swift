import EnsemblePersistence
import Foundation
import Observation

public enum CacheType: String, CaseIterable {
    case libraryMetadata = "Library Metadata"
    case albumArtwork = "Album Artwork"
    case downloadedTracks = "Downloaded Tracks"
    case playbackAudio = "Playback Audio Cache"
    case nukeImageCache = "Image Cache (Nuke)"
    
}

public struct CacheInfo {
    public let size: Int64
}

/// Privacy-safe cleanup snapshot used to verify destructive cache operations.
public struct CacheCleanupSnapshot: Sendable, Equatable {
    public let libraryItemCount: Int
    public let sourceCount: Int
    public let downloadRecordCount: Int
    public let completedDownloadCount: Int
    public let downloadFileCount: Int
    public let downloadSize: Int64
    public let artworkSize: Int64
    public let playbackAudioSize: Int64
    public let nukeImageCacheSize: Int64

    public var totalFileCacheSize: Int64 {
        downloadSize + artworkSize + playbackAudioSize + nukeImageCacheSize
    }

    public var logDescription: String {
        "libraryItems=\(libraryItemCount), sources=\(sourceCount), downloads=\(downloadRecordCount), completedDownloads=\(completedDownloadCount), downloadFiles=\(downloadFileCount), downloadBytes=\(downloadSize), artworkBytes=\(artworkSize), playbackAudioBytes=\(playbackAudioSize), nukeBytes=\(nukeImageCacheSize), totalFileBytes=\(totalFileCacheSize)"
    }
}

/// Coordinates all cache management across the app
@MainActor
@Observable
public final class CacheManager {
    @ObservationIgnored private let libraryChanges: LibraryChanges?

    public private(set) var cacheInfos: [CacheType: CacheInfo] = [:]
    public private(set) var artworkCacheInvalidationGeneration: UInt64 = 0
    
    private let libraryRepository: LibraryRepositoryProtocol
    private let artworkDownloadManager: ArtworkDownloadManagerProtocol
    private let downloadManager: DownloadManagerProtocol
    private let artworkCacheClear: @MainActor () async throws -> Void
    private let playbackArtifactCache = PlaybackArtifactCache.shared
    private let sourceCacheCleanupService: SourceCacheCleaning

    public init(
        libraryRepository: LibraryRepositoryProtocol,
        artworkDownloadManager: ArtworkDownloadManagerProtocol,
        downloadManager: DownloadManagerProtocol,
        sourceCacheCleanupService: SourceCacheCleaning,
        artworkCacheClear: (@MainActor () async throws -> Void)? = nil,
        libraryChanges: LibraryChanges? = nil
    ) {
        self.libraryChanges = libraryChanges
        self.libraryRepository = libraryRepository
        self.artworkDownloadManager = artworkDownloadManager
        self.downloadManager = downloadManager
        self.sourceCacheCleanupService = sourceCacheCleanupService
        self.artworkCacheClear = artworkCacheClear ?? {
            try await ArtworkLoader.resetSharedPipelineCaches()
            try await artworkDownloadManager.clearArtworkCache()
        }
    }
    
    public func refreshCacheInfo() async {
        
        var infos: [CacheType: CacheInfo] = [:]
        
        do {
            let metadataSize = try await getLibraryMetadataSize()
            _ = try await libraryRepository.countLibraryMetadataItems()
            infos[.libraryMetadata] = CacheInfo(size: metadataSize)
        } catch {
            EnsembleLogger.debug("Failed to get library metadata size: \(error)")
        }
        
        do {
            let artworkSize = try await artworkDownloadManager.getArtworkCacheSize()
            infos[.albumArtwork] = CacheInfo(size: artworkSize)
        } catch {
            EnsembleLogger.debug("Failed to get artwork cache size: \(error)")
        }
        
        do {
            let downloadSize = try getDownloadDirectoryStats().size
            _ = try await downloadManager.countCompletedDownloads()
            infos[.downloadedTracks] = CacheInfo(size: downloadSize)
        } catch {
            EnsembleLogger.debug("Failed to get download size: \(error)")
        }
        
        // Nuke image cache (estimate)
        do {
            let nukeSize = try await getNukeImageCacheSize()
            infos[.nukeImageCache] = CacheInfo(size: nukeSize)
        } catch {
            EnsembleLogger.debug("Failed to get Nuke cache size: \(error)")
        }

        let playbackAudioSize = playbackArtifactCache.size()
        infos[.playbackAudio] = CacheInfo(size: playbackAudioSize)
        
        cacheInfos = infos
    }
    
    /// Completed download size and song count per library, keyed by `sourceCompositeKey`.
    /// The empty key holds downloads whose track or library is unknown.
    public func downloadUsageBySource() async throws -> [String: DownloadUsage] {
        try await downloadManager.downloadUsageBySource()
    }

    /// Clear artwork-only caches without deleting library metadata, downloads, lyrics, or account state.
    public func clearArtworkCaches() async throws {
        let before = try await cleanupSnapshot()
        EnsembleLogger.info("CacheManager: clearing artwork caches (before: \(before.logDescription))")

        try await clearArtworkStorageAndConsumers()
        await refreshCacheInfo()

        let after = try await cleanupSnapshot()
        EnsembleLogger.info("CacheManager: cleared artwork caches (after: \(after.logDescription))")
    }

    public func clearAllCaches() async throws {
        let before = try await cleanupSnapshot()
        EnsembleLogger.info("CacheManager: clearAllCaches starting (before: \(before.logDescription))")

        let sourceKeys = Set(try await libraryRepository.fetchMusicSources().compactMap(\.compositeKey))
        let result = try await sourceCacheCleanupService.cleanupAllLibraryData(cachedSourceKeys: sourceKeys)
        EnsembleLogger.info("CacheManager: source cleanup worker finished (\(result.logDescription))")
        try await clearNukeImageCache()
        await refreshCacheInfo()

        let after = try await cleanupSnapshot()
        EnsembleLogger.info("CacheManager: clearAllCaches finished (after: \(after.logDescription))")
        libraryChanges?.send(.libraryDataCleared)
    }

    /// Captures cache counts and file sizes for verification logs and tests.
    public func cleanupSnapshot() async throws -> CacheCleanupSnapshot {
        async let libraryCount = libraryRepository.countLibraryMetadataItems()
        async let sourceCount = libraryRepository.countMusicSources()
        async let allDownloadCount = downloadManager.countDownloads()
        async let completedDownloadCount = downloadManager.countCompletedDownloads()
        let downloadDirectoryStats = try getDownloadDirectoryStats()
        async let artworkSize = artworkDownloadManager.getArtworkCacheSize()
        async let nukeSize = getNukeImageCacheSize()
        let playbackAudioSize = playbackArtifactCache.size()

        return try await CacheCleanupSnapshot(
            libraryItemCount: libraryCount,
            sourceCount: sourceCount,
            downloadRecordCount: allDownloadCount,
            completedDownloadCount: completedDownloadCount,
            downloadFileCount: downloadDirectoryStats.fileCount,
            downloadSize: downloadDirectoryStats.size,
            artworkSize: artworkSize,
            playbackAudioSize: playbackAudioSize,
            nukeImageCacheSize: nukeSize
        )
    }
    
    // MARK: - Private Cache Size Calculations
    
    private func getLibraryMetadataSize() async throws -> Int64 {
        let storeURL = CoreDataStack.shared.persistentContainer.persistentStoreCoordinator.persistentStores.first?.url
        guard let url = storeURL else { return 0 }
        
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        let metadataSize = attributes[.size] as? Int64 ?? 0
        let walSize: Int64
        do {
            let walAttributes = try FileManager.default.attributesOfItem(atPath: url.path + "-wal")
            walSize = walAttributes[.size] as? Int64 ?? 0
        } catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {
            walSize = 0
        }
        return metadataSize + walSize
    }

    private func invalidateArtworkCacheConsumers() {
        artworkCacheInvalidationGeneration &+= 1
    }

    private func clearArtworkStorageAndConsumers() async throws {
        // Reset generations first so late requests cannot refill storage after deletion.
        try await artworkCacheClear()
        invalidateArtworkCacheConsumers()
        libraryChanges?.send(.artworkCachesCleared)
    }

    private func getDownloadDirectoryStats() throws -> (size: Int64, fileCount: Int) {
        let directory = DownloadManager.downloadsDirectory
        guard FileManager.default.fileExists(atPath: directory.path) else {
            return (0, 0)
        }

        let fileURLs = try FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: []
        )

        var totalSize: Int64 = 0
        var fileCount = 0
        for fileURL in fileURLs {
            let values = try fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard values.isRegularFile == true else { continue }
            fileCount += 1
            totalSize += Int64(values.fileSize ?? 0)
        }
        return (totalSize, fileCount)
    }

    private func getNukeImageCacheSize() async throws -> Int64 {
        let cacheDir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        var totalSize: Int64 = 0

        for directoryName in ArtworkLoader.transientCacheDirectoryNames {
            let nukeCacheDir = cacheDir.appendingPathComponent(directoryName)
            guard FileManager.default.fileExists(atPath: nukeCacheDir.path) else { continue }

            let contents = try FileManager.default.contentsOfDirectory(
                at: nukeCacheDir,
                includingPropertiesForKeys: [.fileSizeKey],
                options: [.skipsHiddenFiles]
            )

            for url in contents {
                let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
                if let size = attributes[.size] as? Int64 {
                    totalSize += size
                }
            }
        }
        
        return totalSize
    }
    
    // MARK: - Private Clear Methods
    
    private func clearNukeImageCache() async throws {
        try await ArtworkLoader.resetSharedPipelineCaches()
        invalidateArtworkCacheConsumers()
    }
}
