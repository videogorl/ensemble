import EnsembleAPI
import EnsemblePersistence
import Foundation
import Nuke

public protocol ArtworkLoaderProtocol {
    func resolve(_ request: ArtworkRequest, policy: ArtworkResolutionPolicy) async -> ArtworkImageResolutionOutcome
    func synchronouslyCachedImage(for request: ArtworkRequest) -> ArtworkResolvedImage?
    func invalidateURLCache() async
    @MainActor func clearCaches() async throws
}

public extension ArtworkLoaderProtocol {
    func synchronouslyCachedImage(for request: ArtworkRequest) -> ArtworkResolvedImage? {
        nil
    }

    func resolve(_ request: ArtworkRequest) async -> ArtworkImageResolutionOutcome {
        await resolve(request, policy: .allowRemote)
    }

    func resolvedImage(for request: ArtworkRequest) async -> ArtworkResolvedImage? {
        guard case .resolved(let image) = await resolve(request) else { return nil }
        return image
    }

    func cachedImage(for request: ArtworkRequest) async -> ArtworkResolvedImage? {
        guard case .resolved(let image) = await resolve(request, policy: .cachedOnly) else { return nil }
        return image
    }

    func blurredImage(
        for image: PlatformImage?,
        cacheKey: String? = nil,
        scheduler: ForegroundWorkScheduling,
        requiresIdle: Bool = false
    ) async -> PlatformImage? {
        guard let image else { return nil }
        if let cacheKey,
            let cached = ArtworkBlurRenderer.memoryCachedBlurredImage(forStableKey: cacheKey)
        {
            return cached
        }
        if let cached = ArtworkBlurRenderer.cachedBlurredImage(for: image) {
            return cached
        }

        let kind: ForegroundWorkKind = requiresIdle ? .artworkRetry : .visibleArtworkRetry
        let policy: ForegroundWorkPolicy = requiresIdle ? .idleOnly : .immediate
        guard await scheduler.waitUntilAllowed(kind, policy: policy) else { return nil }

        let sendableImage = SendableArtworkPlatformImage(image)
        let blurred = await Task.detached(priority: .utility) {
            ArtworkBlurRenderer.blurredImage(from: sendableImage.value, stableKey: cacheKey)
                .map(SendableArtworkPlatformImage.init)
        }.value
        return blurred?.value
    }
}

public final class ArtworkLoader: ArtworkLoaderProtocol {
    /// Receives artwork invalidation and server-availability events.
    private let libraryChanges: LibraryChanges?

    private let syncCoordinator: SyncCoordinator
    private let artworkDownloadManager: ArtworkDownloadManagerProtocol
    private static let asyncArtworkURLCacheTTL: TimeInterval = 60
    private static let maximumArtworkRequestDimension = ArtworkSize.detail.rawValue
    private static let minimumPersistentArtworkWriteDimension = 500
    static let transientCacheDirectoryNames = [
        ArtworkThumbnailCache.directoryName,
        "com.ensemble.artwork",
        "com.github.kean.Nuke"
    ]

    private struct ArtworkLookup {
        let path: String
        let ratingKey: String?
    }

    enum RemoteArtworkCacheResult {
        case cached(URL)
        case unavailable
        case notAttempted
    }
    
    /// Tracks artwork URLs keyed by ratingKey so we can do targeted Nuke cache eviction
    /// instead of wiping the entire pipeline cache when a single artwork changes.
    private actor ArtworkURLTracker {
        private var urlsByRatingKey: [String: Set<URL>] = [:]
        private var generation: UInt64 = 0

        func currentGeneration() -> UInt64 {
            generation
        }

        func record(url: URL, forRatingKey ratingKey: String, generation expectedGeneration: UInt64) {
            guard generation == expectedGeneration else { return }
            urlsByRatingKey[ratingKey, default: []].insert(url)
        }

        func urls(forRatingKey ratingKey: String) -> Set<URL> {
            urlsByRatingKey[ratingKey] ?? []
        }

        func clear(forRatingKey ratingKey: String) {
            urlsByRatingKey.removeValue(forKey: ratingKey)
        }

        func clearAll() {
            generation &+= 1
            urlsByRatingKey.removeAll()
        }
    }

    private let artworkURLTracker = ArtworkURLTracker()
    private final class ResolvedImageCacheEntry {
        let value: ArtworkResolvedImage

        init(_ value: ArtworkResolvedImage) {
            self.value = value
        }
    }
    private let resolvedImageCache = NSCache<NSString, ResolvedImageCacheEntry>()
    private actor Resolutions {
        private struct Key: Hashable {
            let identity: String
            let policy: ArtworkResolutionPolicy
        }

        private var tasks: [Key: Task<ArtworkImageResolutionOutcome, Never>] = [:]

        func resolve(_ request: ArtworkRequest, policy: ArtworkResolutionPolicy, loader: ArtworkLoader) async
            -> ArtworkImageResolutionOutcome
        {
            let key = Key(identity: request.resolutionKey, policy: policy)
            if let task = tasks[key] {
                let outcome = await task.value
                return task.isCancelled ? .unavailable(.noArtworkURL) : outcome
            }
            if policy != .transient, let cached = loader.resolvedImageCache.object(forKey: key.identity as NSString) {
                return .resolved(cached.value)
            }
            let task = Task { await loader.load(request, policy: policy) }
            tasks[key] = task
            let outcome = await task.value
            guard !task.isCancelled else { return .unavailable(.noArtworkURL) }
            guard tasks[key] == task else { return outcome }
            tasks[key] = nil
            if policy != .transient, case .resolved(let image) = outcome,
                !request.prefersPrimaryArtwork || image.identityKey == request.stableIdentityKey
            {
                loader.resolvedImageCache.setObject(
                    ResolvedImageCacheEntry(image), forKey: key.identity as NSString,
                    cost: ArtworkBlurRenderer.memoryCost(of: image.image)
                )
            }
            return outcome
        }

        func invalidate(cancel: Bool) {
            if cancel { tasks.values.forEach { $0.cancel() } }
            tasks.removeAll()
        }
    }

    private let resolutions = Resolutions()
    private var memoryWarningObserver: NSObjectProtocol?

    /// Batch counters for artwork load summary instead of per-item logs.
    /// After a burst of artwork loads settles, a single summary is logged.
    private actor ArtworkLoadStats {
        private var networkCount = 0
        private var localFallbackCount = 0
        private var unavailableCount = 0
        private var pendingSummaryTask: Task<Void, Never>?

        func recordNetwork() { networkCount += 1; scheduleSummary() }
        func recordLocalFallback() { localFallbackCount += 1; scheduleSummary() }
        func recordUnavailable() { unavailableCount += 1; scheduleSummary() }

        private func scheduleSummary() {
            pendingSummaryTask?.cancel()
            pendingSummaryTask = Task {
                try? await Task.sleep(nanoseconds: 2_000_000_000) // 2s after last load
                guard !Task.isCancelled else { return }
                let n = networkCount; let l = localFallbackCount; let u = unavailableCount
                networkCount = 0; localFallbackCount = 0; unavailableCount = 0
                EnsembleLogger.debug("🎨 ArtworkLoader batch: \(n) network, \(l) local-fallback, \(u) unavailable")
            }
        }
    }
    private let loadStats = ArtworkLoadStats()

    private actor PersistentArtworkCacheTracker {
        private var inFlight: Set<ArtworkRequest.Identity> = []
        private var storageGeneration: UInt64 = 0

        func begin(_ identity: ArtworkRequest.Identity) -> UInt64? {
            guard inFlight.insert(identity).inserted else { return nil }
            return storageGeneration
        }

        func invalidateStorage() {
            storageGeneration &+= 1
        }

        func isStorageCurrent(_ generation: UInt64) -> Bool {
            storageGeneration == generation
        }

        func finish(_ identity: ArtworkRequest.Identity) {
            inFlight.remove(identity)
        }
    }

    private let persistentCacheTracker = PersistentArtworkCacheTracker()

    private actor StalePersistentArtworkTracker {
        private struct Key: Hashable {
            let ratingKey: String
            let type: ArtworkType
            let sourceCompositeKey: String?
        }

        private var keys: Set<Key> = []

        func mark(ratingKey: String, type: ArtworkType, sourceCompositeKey: String? = nil) {
            keys.insert(Key(
                ratingKey: ratingKey,
                type: type,
                sourceCompositeKey: sourceCompositeKey
            ))
        }

        func clear(ratingKey: String, type: ArtworkType, sourceCompositeKey: String?) {
            keys.remove(Key(
                ratingKey: ratingKey,
                type: type,
                sourceCompositeKey: sourceCompositeKey
            ))
            keys.remove(Key(ratingKey: ratingKey, type: type, sourceCompositeKey: nil))
        }

        func contains(ratingKey: String, type: ArtworkType, sourceCompositeKey: String?) -> Bool {
            keys.contains(Key(
                ratingKey: ratingKey,
                type: type,
                sourceCompositeKey: sourceCompositeKey
            )) || keys.contains(Key(ratingKey: ratingKey, type: type, sourceCompositeKey: nil))
        }
    }

    private let stalePersistentArtworkTracker = StalePersistentArtworkTracker()

    // Using an actor for thread-safe cache access in Swift 6
    private actor URLCacheActor {
        private struct Entry {
            let url: URL
            let expiresAt: Date
        }

        private var cache: [String: Entry] = [:]
        private var generation: UInt64 = 0

        func currentGeneration() -> UInt64 {
            generation
        }

        func isCurrent(_ expectedGeneration: UInt64) -> Bool {
            generation == expectedGeneration
        }

        func get(_ key: String) -> URL? {
            guard let entry = cache[key] else { return nil }
            if entry.expiresAt <= Date() {
                cache.removeValue(forKey: key)
                return nil
            }
            return entry.url
        }

        func set(
            _ key: String,
            url: URL,
            ttl: TimeInterval,
            generation expectedGeneration: UInt64
        ) {
            guard generation == expectedGeneration else { return }
            cache[key] = Entry(url: url, expiresAt: Date().addingTimeInterval(ttl))
        }

        /// Clear all cached URL entries (used when server connection changes)
        func clearAll() {
            generation &+= 1
            cache.removeAll()
        }

        /// Clear cached URL entries whose key contains the given substring (e.g. a ratingKey)
        func clearEntries(matching substring: String) {
            for key in cache.keys where key.contains(substring) {
                cache.removeValue(forKey: key)
            }
        }
    }
    
    private let urlCache = URLCacheActor()

    public init(
        syncCoordinator: SyncCoordinator,
        artworkDownloadManager: ArtworkDownloadManagerProtocol = ArtworkDownloadManager(),
        libraryChanges: LibraryChanges? = nil
    ) {
        self.syncCoordinator = syncCoordinator
        self.artworkDownloadManager = artworkDownloadManager
        self.libraryChanges = libraryChanges
        resolvedImageCache.countLimit = 40
        resolvedImageCache.totalCostLimit = 20 * 1024 * 1024
        configurePipeline()
        installMemoryWarningObserver()
    }

    public func synchronouslyCachedImage(for request: ArtworkRequest) -> ArtworkResolvedImage? {
        resolvedImageCache.object(forKey: request.resolutionKey as NSString)?.value
    }

    public func resolve(
        _ request: ArtworkRequest,
        policy: ArtworkResolutionPolicy
    ) async -> ArtworkImageResolutionOutcome {
        guard !Task.isCancelled else { return .unavailable(.noArtworkURL) }
        return await resolutions.resolve(request, policy: policy, loader: self)
    }

    private func load(_ request: ArtworkRequest, policy: ArtworkResolutionPolicy) async -> ArtworkImageResolutionOutcome
    {
        if policy == .transient {
            guard
                let url = await artworkURLAsync(
                    for: request.path, sourceKey: request.sourceKey, ratingKey: request.ratingKey,
                    size: request.tier.rawValue
                )
            else {
                return .unavailable(.noArtworkURL)
            }
            guard let resolved = await image(at: url, for: request, policy: policy) else {
                return .unavailable(.imageLoadFailed(url))
            }
            return .resolved(resolved)
        }
        let tryPreferredCoverFirst = policy == .allowRemote && request.prefersPrimaryArtwork
        var pending: [(candidate: ArtworkRequest, fallback: URL?)] = []
        var failure = ArtworkImageResolutionUnavailableReason.noArtworkURL
        for (index, candidate) in request.candidates.enumerated() {
            guard !Task.isCancelled else { return .unavailable(.noArtworkURL) }
            let local = await localMatch(for: candidate)
            if let local, local.satisfiesRequest,
                let resolved = await image(at: local.url, for: candidate, localMinimum: local.minimumPixelDimension)
            {
                return .resolved(resolved)
            }
            if tryPreferredCoverFirst, index == 0 {
                switch await resolveRemoteArtwork(for: candidate) {
                case .resolved(let image): return .resolved(image)
                case .unavailable(let reason): failure = reason
                }
            }
            pending.append((candidate, local?.url))
        }
        guard policy == .allowRemote else { return .unavailable(.noArtworkURL) }

        for (index, entry) in pending.enumerated() {
            guard !Task.isCancelled else { return .unavailable(.noArtworkURL) }
            if !tryPreferredCoverFirst || index > 0 {
                switch await resolveRemoteArtwork(for: entry.candidate) {
                case .resolved(let image): return .resolved(image)
                case .unavailable(.noArtworkURL): break
                case .unavailable(let reason): failure = reason
                }
            }
            if let fallback = entry.fallback, let resolved = await image(at: fallback, for: entry.candidate) {
                return .resolved(resolved)
            }
        }

        return .unavailable(failure)
    }

    private func resolveRemoteArtwork(for candidate: ArtworkRequest) async -> ArtworkImageResolutionOutcome {
        let identity = candidate.identity?.scoped(to: candidate.sourceKey)
        let dimension = candidate.tier.rawValue
        if let persistentIdentity = identity?.persistentIdentity(requestedPixelDimension: dimension),
            case .deferred = await artworkDownloadManager.remoteArtworkRequestDecision(for: persistentIdentity)
        {
            return .unavailable(.noArtworkURL)
        }
        guard
            let url = await artworkURLAsync(
                for: candidate.path, sourceKey: candidate.sourceKey, ratingKey: candidate.ratingKey,
                size: dimension, usesPersistentCache: false
            )
        else { return .unavailable(.noArtworkURL) }

        let cacheResult = await cacheRemoteArtwork(
            from: url, identity: identity, minimumPixelDimension: dimension, checkedLocalCache: true
        )
        switch cacheResult {
        case .cached(let localURL):
            if let resolved = await image(at: localURL, for: candidate) { return .resolved(resolved) }
        case .unavailable:
            return .unavailable(.imageLoadFailed(url))
        case .notAttempted:
            break
        }
        if let resolved = await image(at: url, for: candidate) { return .resolved(resolved) }
        return .unavailable(.imageLoadFailed(url))
    }

    @MainActor
    public func clearCaches() async throws {
        await persistentCacheTracker.invalidateStorage()
        try await resetTransientCaches()
        try await artworkDownloadManager.clearArtworkCache()
    }

    private func localMatch(for candidate: ArtworkRequest) async -> LocalArtworkMatch? {
        let dimension = candidate.tier.rawValue
        if let identity = candidate.identity?.scoped(to: candidate.sourceKey) {
            let key = identity.persistentIdentity(requestedPixelDimension: dimension)
            if let match = await artworkDownloadManager.localArtwork(for: key, allowStale: true) {
                if await stalePersistentArtworkTracker.contains(
                    ratingKey: key.ratingKey, type: key.type, sourceCompositeKey: key.sourceCompositeKey
                ) {
                    return LocalArtworkMatch(url: match.url, satisfiesRequest: false)
                }
                return match
            }
            guard identity.kind == .track, let source = key.sourceCompositeKey else { return nil }
            let path = identity.sourcePath
            let legacy = ArtworkIdentity(
                ratingKey: key.ratingKey, type: .album, sourcePath: path, dateModifiedSeconds: nil,
                requestedPixelDimension: dimension, sourceCompositeKey: source
            )
            if let match = await artworkDownloadManager.localArtwork(for: legacy, allowStale: false) {
                let metadata = match.url.deletingPathExtension().appendingPathExtension("identity.json")
                if let data = try? Data(contentsOf: metadata),
                    let stored = try? JSONDecoder().decode(ArtworkIdentity.self, from: data),
                    stored.ratingKey == key.ratingKey, stored.type == .album,
                    stored.matches(sourceCompositeKey: source),
                    stored.matches(sourcePath: path, dateModifiedSeconds: nil)
                {
                    return match
                }
            }
            guard let albumID = Self.extractRatingKey(from: path), albumID != identity.ratingKey else { return nil }
            let album = ArtworkIdentity(
                ratingKey: albumID, type: .album, sourcePath: path, dateModifiedSeconds: nil,
                requestedPixelDimension: dimension, sourceCompositeKey: key.sourceCompositeKey
            )
            return await artworkDownloadManager.localArtwork(for: album, allowStale: true)
        }
        return await localCachedArtwork(
            ratingKey: candidate.ratingKey, sourceCompositeKey: candidate.sourceKey, path: candidate.path,
            allowStaleIdentity: true, minimumPixelDimension: dimension
        )
    }

    private func image(
        at url: URL,
        for request: ArtworkRequest,
        localMinimum: Int? = nil,
        policy: ArtworkResolutionPolicy = .allowRemote
    ) async -> ArtworkResolvedImage? {
        let isTransient = policy == .transient
        let image: PlatformImage?
        if !isTransient, request.tier == .thumbnail, url.isFileURL, let cache = ArtworkThumbnailCache.shared {
            image = try? await cache.image(
                at: url, revision: request.stableIdentityKey, priority: request.priority.nukePriority, pipeline: .shared
            )
        } else {
            var imageRequest = ArtworkImageRequest.resized(
                url: url,
                size: request.tier.decodeDimension(forLocalMinimum: localMinimum),
                revision: request.stableIdentityKey,
                contentMode: isTransient ? .aspectFit : .aspectFill,
                priority: request.priority.nukePriority
            )
            if isTransient {
                imageRequest.options.formUnion([.disableMemoryCacheWrites, .disableDiskCacheWrites])
            }
            image = try? await ArtworkImageRequest.image(for: imageRequest)
        }
        return image.map {
            ArtworkResolvedImage(
                url: url,
                image: $0,
                blurCacheKey: request.stableBlurCacheKey,
                identityKey: request.stableIdentityKey
            )
        }
    }

    deinit {
        if let memoryWarningObserver {
            NotificationCenter.default.removeObserver(memoryWarningObserver)
        }
    }

    private func configurePipeline() {
        ImagePipeline.shared = Self.makeImagePipeline()
    }

    private static func makeImagePipeline() -> ImagePipeline {
        var config = ImagePipeline.Configuration.withDataCache(
            name: "com.ensemble.artwork",
            sizeLimit: 100 * 1024 * 1024  // 100 MB disk cache
        )
        
        // Limit memory cache for decoded images in RAM.
        // 20 MB / 40 images keeps ~30 MB of CG raster headroom free on 2 GB devices
        // (iPhone 6s measured 50 MB CG raster at idle with the previous 50 MB limit).
        // Disk cache still holds 100 MB so evicted images reload from local storage, not network.
        let memoryCache = ImageCache()
        memoryCache.costLimit = 20 * 1024 * 1024  // 20 MB in memory
        memoryCache.countLimit = 40  // Max 40 decoded images in memory
        config.imageCache = memoryCache
        #if os(macOS)
        config.imageDecodingQueue.maxConcurrentOperationCount = 4
        #elseif os(iOS)
        config.imageDecodingQueue.maxConcurrentOperationCount = 2
        #endif

        return ImagePipeline(configuration: config)
    }

    private func installMemoryWarningObserver() {
        // Enable aggressive memory cache trimming on warnings
        #if canImport(UIKit)
        memoryWarningObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            ImagePipeline.shared.configuration.imageCache?.removeAll()
            self?.resolvedImageCache.removeAllObjects()
            ArtworkBlurRenderer.clearMemoryCache()
            EnsembleLogger.debug("⚠️ Memory warning: Cleared artwork and blur caches")
        }
        #endif
    }

    /// Cancels transient image work, clears bounded render caches, and installs a fresh pipeline.
    @MainActor
    func resetTransientCaches() async throws {
        await resolutions.invalidate(cancel: true)
        resolvedImageCache.removeAllObjects()
        await urlCache.clearAll()
        await artworkURLTracker.clearAll()
        try await Self.resetSharedPipelineCaches()
    }

    @MainActor
    static func resetSharedPipelineCaches() async throws {
        let oldPipeline = ImagePipeline.shared
        oldPipeline.invalidate()
        defer { ImagePipeline.shared = makeImagePipeline() }

        // Enqueueing a request after invalidation provides a barrier for Nuke's
        // pipeline queue, so cancelled work cannot repopulate the cache we clear.
        let barrierURL = URL(fileURLWithPath: "/dev/null")
        _ = try? await oldPipeline.image(for: ImageRequest(url: barrierURL))
        oldPipeline.cache.removeAll()
        ArtworkThumbnailCache.shared?.clear()
        if let dataCache = oldPipeline.configuration.dataCache as? DataCache {
            dataCache.flush()
        }

        let cacheDirectory = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        for directoryName in transientCacheDirectoryNames {
            let directory = cacheDirectory.appendingPathComponent(directoryName)
            if FileManager.default.fileExists(atPath: directory.path) {
                try FileManager.default.removeItem(at: directory)
            }
        }

        ArtworkBlurRenderer.clearCache()
    }

    /// Invalidate all cached artwork URLs.
    /// Called when server connection changes to clear stale URLs pointing to unreachable endpoints.
    public func invalidateURLCache() async {
        await urlCache.clearAll()
        // Connection changed — all tracked URLs are stale
        await artworkURLTracker.clearAll()
        EnsembleLogger.debug("🎨 ArtworkLoader: Invalidated URL cache after connection change")
        await MainActor.run { [libraryChanges] in
            libraryChanges?.send(.artworkServersAvailable)
        }
    }

    /// Invalidate a specific artwork so views re-fetch from the server.
    /// Clears in-memory URL/image cache and marks the persistent file stale, then posts a notification.
    /// The disk file is intentionally preserved so offline sessions can keep showing the last
    /// resolved artwork until a replacement is downloaded.
    public func invalidateArtwork(
        ratingKey: String,
        type: ArtworkType,
        sourceCompositeKey: String? = nil
    ) async {
        await invalidateArtwork([
            ArtworkInvalidationInfo(
                ratingKey: ratingKey,
                type: type,
                reason: .metadataModified,
                sourceCompositeKey: sourceCompositeKey
            )
        ])
    }

    public func invalidateArtwork(_ invalidations: [ArtworkInvalidationInfo]) async {
        let invalidations = Array(Set(invalidations))
        guard !invalidations.isEmpty else { return }

        await resolutions.invalidate(cancel: false)
        resolvedImageCache.removeAllObjects()
        var trackedURLs = Set<URL>()
        let ratingKeys = Set(invalidations.map(\.ratingKey))
        for invalidation in invalidations {
            await urlCache.clearEntries(matching: invalidation.ratingKey)
            await stalePersistentArtworkTracker.mark(
                ratingKey: invalidation.ratingKey,
                type: invalidation.type,
                sourceCompositeKey: invalidation.sourceCompositeKey
            )
            trackedURLs.formUnion(
                await artworkURLTracker.urls(forRatingKey: invalidation.ratingKey)
            )
            await artworkURLTracker.clear(forRatingKey: invalidation.ratingKey)
        }

        if trackedURLs.isEmpty {
            if invalidations.contains(where: { $0.reason != .pathChanged }) {
                ImagePipeline.shared.cache.removeAll()
            }
        } else {
            for url in trackedURLs {
                ImagePipeline.shared.cache.removeCachedImage(for: ImageRequest(url: url))
                for size in [160, 512, 1_000] {
                    ImagePipeline.shared.cache.removeCachedImage(
                        for: ArtworkImageRequest.resized(url: url, size: size)
                    )
                }
            }
        }

        await MainActor.run { [libraryChanges] in
            libraryChanges?.send(.artworkInvalidated(ratingKeys: ratingKeys))
        }
        EnsembleLogger.debug("🎨 ArtworkLoader: Marked \(invalidations.count) artwork item(s) stale")
    }

    func cacheRemoteArtwork(
        from url: URL,
        identity: ArtworkRequest.Identity?,
        minimumPixelDimension: Int? = nil,
        checkedLocalCache: Bool = false
    ) async -> RemoteArtworkCacheResult {
        guard let identity, !url.isFileURL else { return .notAttempted }
        let scopedIdentity = identity.scoped(to: identity.sourceCompositeKey)
        if let minimumPixelDimension,
           minimumPixelDimension < Self.minimumPersistentArtworkWriteDimension {
            return .notAttempted
        }
        guard let storageGeneration = await persistentCacheTracker.begin(scopedIdentity) else { return .notAttempted }

        guard let sourceCompositeKey = scopedIdentity.sourceCompositeKey,
              let persistenceHandle = await syncCoordinator.beginCurrentSourcePersistenceWork(
                  sourceKey: sourceCompositeKey
              ) else {
            await persistentCacheTracker.finish(scopedIdentity)
            return .notAttempted
        }

        let generation = await urlCache.currentGeneration()
        let artworkType = scopedIdentity.kind.artworkType
        var result = RemoteArtworkCacheResult.unavailable

        if !checkedLocalCache,
            let local = await artworkDownloadManager.localArtwork(
                for: scopedIdentity.persistentIdentity(requestedPixelDimension: minimumPixelDimension),
                allowStale: false
            ), local.satisfiesRequest
        {
            result = .cached(local.url)
        } else {
            do {
                try await artworkDownloadManager.downloadAndCacheArtwork(
                    from: url,
                    identity: ArtworkIdentity(
                        ratingKey: scopedIdentity.ratingKey,
                        type: artworkType,
                        sourcePath: scopedIdentity.sourcePath,
                        dateModifiedSeconds: scopedIdentity.dateModifiedSeconds,
                        requestedPixelDimension: minimumPixelDimension,
                        sourceCompositeKey: scopedIdentity.sourceCompositeKey
                    )
                )
                if !(await persistentCacheTracker.isStorageCurrent(storageGeneration)) {
                    artworkDownloadManager.deleteArtwork(
                        ratingKey: scopedIdentity.ratingKey,
                        type: artworkType,
                        sourceCompositeKey: scopedIdentity.sourceCompositeKey
                    )
                } else if await urlCache.isCurrent(generation),
                   let localPath = try? await artworkDownloadManager.getLocalArtworkPath(
                       ratingKey: scopedIdentity.ratingKey,
                       type: artworkType,
                       sourceCompositeKey: scopedIdentity.sourceCompositeKey,
                       sourcePath: scopedIdentity.sourcePath,
                       dateModifiedSeconds: scopedIdentity.dateModifiedSeconds
                   ) {
                    await stalePersistentArtworkTracker.clear(
                        ratingKey: scopedIdentity.ratingKey,
                        type: artworkType,
                        sourceCompositeKey: scopedIdentity.sourceCompositeKey
                    )
                    result = .cached(URL(fileURLWithPath: localPath))
                    EnsembleLogger.debug("🎨 ArtworkLoader: Persisted \(scopedIdentity.kind.rawValue) artwork for ratingKey=\(scopedIdentity.ratingKey)")
                }
            } catch let error as ArtworkDownloadError where error.isRequestDeferred {
                // A prior response already established the retry window for this exact asset.
            } catch {
                EnsembleLogger.debug("🎨 ArtworkLoader: Failed to persist \(scopedIdentity.kind.rawValue) artwork for ratingKey=\(scopedIdentity.ratingKey): \(error.localizedDescription)")
            }
        }

        await persistentCacheTracker.finish(scopedIdentity)
        await syncCoordinator.finishSourcePersistenceWork(persistenceHandle)
        return result
    }

    /// Async version for modern Swift concurrency
    /// Checks local cache first if ratingKey is provided, otherwise fetches from network
    /// Supports fallback artwork (e.g., album artwork for tracks without specific artwork)
    func artworkURLAsync(
        for path: String?, 
        sourceKey: String? = nil, 
        ratingKey: String? = nil,
        fallbackPath: String? = nil,
        fallbackRatingKey: String? = nil,
        size: Int = 300,
        usesPersistentCache: Bool = true
    ) async -> URL? {
        // Cap size to avoid excessive memory usage while still serving retina detail headers.
        let cappedSize = min(size, Self.maximumArtworkRequestDimension)
        guard let lookup = Self.artworkLookup(
            path: path,
            ratingKey: ratingKey,
            fallbackPath: fallbackPath,
            fallbackRatingKey: fallbackRatingKey
        ) else { return nil }
        let urlCacheGeneration = await urlCache.currentGeneration()
        let artworkURLTrackerGeneration = await artworkURLTracker.currentGeneration()

        let local =
            usesPersistentCache
            ? await localCachedArtwork(
                ratingKey: lookup.ratingKey, sourceCompositeKey: sourceKey, path: lookup.path,
                allowStaleIdentity: true, minimumPixelDimension: cappedSize
            ) : nil
        guard await urlCache.isCurrent(urlCacheGeneration) else { return nil }
        if let local, local.satisfiesRequest { return local.url }

        let isOffline = await syncCoordinator.isOffline
        // Artwork should wait for a confirmed healthy endpoint. Returning a remote URL
        // while the server is still in .unknown/.connecting can hand the UI a stale
        // pre-health-check endpoint that never resolves, especially on macOS Feed startup.
        let serverAvailable = await syncCoordinator.isServerAvailable(sourceKey: sourceKey)
        let connectivityTag = isOffline ? "offline" : (serverAvailable ? "online" : "server-offline")
        let cacheKey = "\(sourceKey ?? ""):\(lookup.path):\(lookup.ratingKey ?? ""):\(cappedSize):\(connectivityTag)"

        if let cachedURL = await urlCache.get(cacheKey) {
            return cachedURL
        }

        if !isOffline, serverAvailable,
            let url = try? await syncCoordinator.getArtworkURL(
                path: lookup.path, sourceKey: sourceKey, size: cappedSize)
        {
            guard await urlCache.isCurrent(urlCacheGeneration) else { return nil }
            #if DEBUG
            await loadStats.recordNetwork()
            #endif
            // Track the URL for targeted cache eviction on invalidation
            if let key = lookup.ratingKey {
                await artworkURLTracker.record(
                    url: url,
                    forRatingKey: key,
                    generation: artworkURLTrackerGeneration
                )
            }
            await urlCache.set(
                cacheKey,
                url: url,
                ttl: Self.asyncArtworkURLCacheTTL,
                generation: urlCacheGeneration
            )
            return url
        }

        guard await urlCache.isCurrent(urlCacheGeneration) else { return nil }
        #if DEBUG
        if local != nil { await loadStats.recordLocalFallback() } else { await loadStats.recordUnavailable() }
        #endif
        return local?.url
    }

    func localArtworkURLAsync(
        for path: String?,
        sourceKey: String? = nil,
        ratingKey: String? = nil,
        fallbackPath: String? = nil,
        fallbackRatingKey: String? = nil,
        minimumPixelDimension: Int? = nil,
        allowStaleIdentity: Bool = true
    ) async -> URL? {
        guard let lookup = Self.artworkLookup(
            path: path,
            ratingKey: ratingKey,
            fallbackPath: fallbackPath,
            fallbackRatingKey: fallbackRatingKey
        ) else { return nil }

        guard
            let match = await localCachedArtwork(
                ratingKey: lookup.ratingKey, sourceCompositeKey: sourceKey, path: lookup.path,
                allowStaleIdentity: allowStaleIdentity, minimumPixelDimension: minimumPixelDimension
            ), match.satisfiesRequest || (allowStaleIdentity && minimumPixelDimension == nil)
        else { return nil }
        return match.url
    }

    private static func artworkLookup(
        path: String?,
        ratingKey: String?,
        fallbackPath: String?,
        fallbackRatingKey: String?
    ) -> ArtworkLookup? {
        if let path, !path.isEmpty {
            return ArtworkLookup(path: path, ratingKey: ratingKey)
        }

        if let fallbackPath, !fallbackPath.isEmpty {
            return ArtworkLookup(path: fallbackPath, ratingKey: fallbackRatingKey)
        }

        return nil
    }
    
    /// Extract ratingKey from an artwork path like `/library/metadata/{ratingKey}/thumb/...`
    private static func extractRatingKey(from path: String) -> String? {
        let components = path.split(separator: "/")
        // Expected: ["library", "metadata", "{ratingKey}", "thumb", ...]
        guard components.count >= 3,
              components[0] == "library",
              components[1] == "metadata" else { return nil }
        return String(components[2])
    }

    private func localCachedArtwork(
        ratingKey: String?, sourceCompositeKey: String?, path: String?,
        allowStaleIdentity: Bool, minimumPixelDimension: Int?
    ) async -> LocalArtworkMatch? {
        var keys = [ratingKey].compactMap { $0 }
        if let path, let pathKey = Self.extractRatingKey(from: path), pathKey != ratingKey {
            keys.append(pathKey)
        }
        var fallback: LocalArtworkMatch?
        for key in keys {
            for type in [ArtworkType.track, .album, .artist, .playlist] {
                let markedStale = await stalePersistentArtworkTracker.contains(
                    ratingKey: key, type: type, sourceCompositeKey: sourceCompositeKey
                )
                if markedStale && !allowStaleIdentity { continue }
                let identity = ArtworkIdentity(
                    ratingKey: key, type: type, sourcePath: path, dateModifiedSeconds: nil,
                    requestedPixelDimension: minimumPixelDimension, sourceCompositeKey: sourceCompositeKey
                )
                if markedStale {
                    if let stale = try? await artworkDownloadManager.getStaleLocalArtworkPath(
                        ratingKey: key, type: type, sourceCompositeKey: sourceCompositeKey
                    ), ArtworkFileInspector.fileExists(atPath: stale) {
                        fallback = LocalArtworkMatch(
                            url: URL(fileURLWithPath: stale, isDirectory: false), satisfiesRequest: false)
                    }
                    continue
                }
                guard
                    let match = await artworkDownloadManager.localArtwork(for: identity, allowStale: allowStaleIdentity)
                else { continue }
                if match.satisfiesRequest { return match }
                if fallback == nil { fallback = match }
            }
        }
        return fallback
    }
}

// MARK: - Artwork Size Presets

public enum ArtworkSize: Int {
    case tiny = 44
    case thumbnail = 100
    case card = 160
    case small = 200
    case medium = 300
    case large = 500
    case extraLarge = 800
    case detail = 1000

    public var cgSize: CGSize {
        CGSize(width: rawValue, height: rawValue)
    }

    public var requestPixelDimension: Int {
        requestTier.rawValue
    }

    public var requestTier: ArtworkRequest.Tier {
        switch self {
        case .tiny, .thumbnail, .card: return .thumbnail
        case .small, .medium, .large: return .standard
        case .extraLarge, .detail: return .hero
        }
    }
}

private extension ArtworkRequest.Identity.Kind {
    var artworkType: ArtworkType {
        switch self {
        case .album:
            return .album
        case .artist:
            return .artist
        case .track:
            return .track
        case .playlist:
            return .playlist
        }
    }
}

private extension ArtworkRequest.Identity {
    func persistentIdentity(requestedPixelDimension: Int?) -> ArtworkIdentity {
        ArtworkIdentity(
            ratingKey: ratingKey,
            type: kind.artworkType,
            sourcePath: sourcePath,
            dateModifiedSeconds: dateModifiedSeconds,
            requestedPixelDimension: requestedPixelDimension,
            sourceCompositeKey: sourceCompositeKey
        )
    }
}
