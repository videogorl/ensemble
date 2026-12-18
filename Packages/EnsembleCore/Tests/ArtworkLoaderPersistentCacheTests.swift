import EnsembleAPI
import EnsemblePersistence
import CoreGraphics
import Foundation
import ImageIO
import Nuke
import UniformTypeIdentifiers
import XCTest
@testable import EnsembleCore

#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

@MainActor
final class ArtworkLoaderPersistentCacheTests: XCTestCase {
    private struct RecordedArtworkRequest: Equatable {
        let ratingKey: String
        let type: ArtworkType
        let sourceCompositeKey: String?

        init(ratingKey: String, type: ArtworkType, sourceCompositeKey: String? = nil) {
            self.ratingKey = ratingKey
            self.type = type
            self.sourceCompositeKey = sourceCompositeKey
        }
    }

    private final class RecordingArtworkDownloadManager: ArtworkDownloadManagerProtocol, @unchecked Sendable {
        let strictPath: String?
        let stalePath: String?

        var downloadExpectation: XCTestExpectation?

        private let lock = NSLock()
        private var _strictRequests: [RecordedArtworkRequest] = []
        private var _staleRequests: [RecordedArtworkRequest] = []
        private var _deletedRequests: [RecordedArtworkRequest] = []
        private var _downloadedIdentities: [ArtworkIdentity] = []

        var strictRequests: [RecordedArtworkRequest] {
            withLock { _strictRequests }
        }

        var staleRequests: [RecordedArtworkRequest] {
            withLock { _staleRequests }
        }

        var deletedRequests: [RecordedArtworkRequest] {
            withLock { _deletedRequests }
        }

        var downloadedIdentities: [ArtworkIdentity] {
            withLock { _downloadedIdentities }
        }

        init(strictPath: String?, stalePath: String?) {
            self.strictPath = strictPath
            self.stalePath = stalePath
        }

        func getLocalArtworkPath(for album: CDAlbum) async throws -> String? {
            try await getLocalArtworkPath(
                ratingKey: album.ratingKey,
                type: .album,
                sourceCompositeKey: album.sourceCompositeKey,
                sourcePath: album.thumbPath,
                dateModifiedSeconds: nil
            )
        }

        func getLocalArtworkPath(for artist: CDArtist) async throws -> String? {
            try await getLocalArtworkPath(
                ratingKey: artist.ratingKey,
                type: .artist,
                sourceCompositeKey: artist.sourceCompositeKey,
                sourcePath: artist.thumbPath,
                dateModifiedSeconds: nil
            )
        }

        func getLocalArtworkPath(for playlist: CDPlaylist) async throws -> String? {
            try await getLocalArtworkPath(
                ratingKey: playlist.ratingKey,
                type: .playlist,
                sourceCompositeKey: playlist.sourceCompositeKey,
                sourcePath: playlist.compositePath,
                dateModifiedSeconds: nil
            )
        }

        func getLocalArtworkPath(
            ratingKey: String,
            type: ArtworkType,
            sourcePath _: String?,
            dateModifiedSeconds _: Int?
        ) async throws -> String? {
            try await getLocalArtworkPath(
                ratingKey: ratingKey,
                type: type,
                sourceCompositeKey: nil,
                sourcePath: nil,
                dateModifiedSeconds: nil
            )
        }

        func getLocalArtworkPath(
            ratingKey: String,
            type: ArtworkType,
            sourceCompositeKey: String?,
            sourcePath _: String?,
            dateModifiedSeconds _: Int?
        ) async throws -> String? {
            withLock {
                _strictRequests.append(RecordedArtworkRequest(
                    ratingKey: ratingKey,
                    type: type,
                    sourceCompositeKey: sourceCompositeKey
                ))
            }
            return type == .album ? strictPath : nil
        }

        func getStaleLocalArtworkPath(ratingKey: String, type: ArtworkType) async throws -> String? {
            try await getStaleLocalArtworkPath(
                ratingKey: ratingKey,
                type: type,
                sourceCompositeKey: nil
            )
        }

        func getStaleLocalArtworkPath(
            ratingKey: String,
            type: ArtworkType,
            sourceCompositeKey: String?
        ) async throws -> String? {
            withLock {
                _staleRequests.append(RecordedArtworkRequest(
                    ratingKey: ratingKey,
                    type: type,
                    sourceCompositeKey: sourceCompositeKey
                ))
            }
            return type == .album ? stalePath : nil
        }

        func localArtworkExists(
            ratingKey: String,
            type: ArtworkType,
            sourceCompositeKey: String?,
            sourcePath: String?,
            dateModifiedSeconds: Int?,
            minimumPixelDimension: Int?
        ) async -> Bool {
            guard let path = try? await getLocalArtworkPath(
                ratingKey: ratingKey,
                type: type,
                sourceCompositeKey: sourceCompositeKey,
                sourcePath: sourcePath,
                dateModifiedSeconds: dateModifiedSeconds
            ) else {
                return false
            }
            return ArtworkFileInspector.fileExists(
                atPath: path,
                minimumPixelDimension: minimumPixelDimension
            )
        }

        func downloadAndCacheArtwork(from _: URL, ratingKey _: String, type _: ArtworkType) async throws {}
        func downloadAndCacheArtwork(from _: URL, identity: ArtworkIdentity) async throws {
            withLock {
                _downloadedIdentities.append(identity)
            }
            downloadExpectation?.fulfill()
        }

        func deleteArtwork(ratingKey: String, type: ArtworkType) {
            withLock {
                _deletedRequests.append(RecordedArtworkRequest(ratingKey: ratingKey, type: type))
            }
        }

        func deleteArtwork(forRatingKeys ratingKeys: Set<String>) {
            for ratingKey in ratingKeys {
                withLock {
                    _deletedRequests.append(RecordedArtworkRequest(ratingKey: ratingKey, type: .album))
                }
            }
        }

        func clearArtworkCache() async throws {}
        func getArtworkCacheSize() async throws -> Int64 { 0 }

        private func withLock<T>(_ body: () -> T) -> T {
            lock.lock()
            defer { lock.unlock() }
            return body()
        }
    }

    private actor DelayedArtworkWriteGate {
        private var events: [String] = []
        private var isReleased = false
        private var releaseContinuation: CheckedContinuation<Void, Never>?

        func performWrite() async {
            if !isReleased {
                await withCheckedContinuation { continuation in
                    releaseContinuation = continuation
                }
            }
            events.append("write")
        }

        func releaseWrite() {
            isReleased = true
            releaseContinuation?.resume()
            releaseContinuation = nil
        }

        func recordCleanup() {
            events.append("cleanup")
        }

        func recordedEvents() -> [String] {
            events
        }
    }

    private actor PlaylistArtworkProvider: MusicSourceConnector {
        let sourceIdentifier = MusicSourceIdentifier(
            type: .plex, accountId: "account-1", serverId: "server-1", libraryId: "library-1"
        )
        let coverURL: URL
        private(set) var artworkPaths: [String] = []

        init(coverURL: URL) {
            self.coverURL = coverURL
        }

        func fetchLibrary(plan: LibrarySyncPlan) async throws -> LibraryBatch { LibraryBatch(queryStartedAt: Date()) }
        func fetchPlaylistHeaders() async throws -> PlaylistHeaderList {
            PlaylistHeaderList(headers: [], inventory: nil, queryStartedAt: Date())
        }
        func fetchPlaylistBodies(for headers: [PlaylistUpsertInput]) async throws -> [PlaylistEntry] { [] }

        func getArtworkURL(path: String?, size: Int) async throws -> URL? {
            guard let path else { return nil }
            artworkPaths.append(path)
            return coverURL
        }
    }

    private final class DelayedArtworkDownloadManager: ArtworkDownloadManagerProtocol, @unchecked Sendable {
        private let gate: DelayedArtworkWriteGate
        private let writeStarted: XCTestExpectation

        init(gate: DelayedArtworkWriteGate, writeStarted: XCTestExpectation) {
            self.gate = gate
            self.writeStarted = writeStarted
        }

        func getLocalArtworkPath(for album: CDAlbum) async throws -> String? { nil }
        func getLocalArtworkPath(for artist: CDArtist) async throws -> String? { nil }
        func getLocalArtworkPath(for playlist: CDPlaylist) async throws -> String? { nil }
        func getLocalArtworkPath(
            ratingKey _: String,
            type _: ArtworkType,
            sourcePath _: String?,
            dateModifiedSeconds _: Int?
        ) async throws -> String? { nil }
        func getLocalArtworkPath(
            ratingKey _: String,
            type _: ArtworkType,
            sourceCompositeKey _: String?,
            sourcePath _: String?,
            dateModifiedSeconds _: Int?
        ) async throws -> String? { nil }
        func downloadAndCacheArtwork(from _: URL, ratingKey _: String, type _: ArtworkType) async throws {}
        func downloadAndCacheArtwork(from _: URL, identity _: ArtworkIdentity) async throws {
            writeStarted.fulfill()
            await gate.performWrite()
        }
        func deleteArtwork(ratingKey _: String, type _: ArtworkType) {}
        func deleteArtwork(forRatingKeys _: Set<String>) {}
        func clearArtworkCache() async throws {}
        func getArtworkCacheSize() async throws -> Int64 { 0 }
    }

    private actor RecordingSourceCacheCleaner: SourceCacheCleaning {
        private let gate: DelayedArtworkWriteGate

        init(gate: DelayedArtworkWriteGate) {
            self.gate = gate
        }

        func cleanupSource(_ sourceKey: String) async throws -> SourceCacheCleanupResult {
            await gate.recordCleanup()
            return result(sourceKeys: [sourceKey])
        }

        func cleanupAllLibraryData(cachedSourceKeys: Set<String>) async throws -> SourceCacheCleanupResult {
            await gate.recordCleanup()
            return result(sourceKeys: cachedSourceKeys)
        }

        private func result(sourceKeys: Set<String>) -> SourceCacheCleanupResult {
            SourceCacheCleanupResult(
                sourceKeys: sourceKeys,
                deletedAllLibraryData: false,
                libraryItemCount: 0,
                downloadRecordCount: 0,
                targetCount: 0,
                artworkItemCount: 0,
                lyricsItemCount: 0,
                duration: 0
            )
        }
    }

    func testBlurMemoryCacheCanBePurgedWithoutDeletingPersistentFiles() throws {
        let url = try makeTemporaryJPEG(width: 32, height: 32)
        defer { try? FileManager.default.removeItem(at: url) }

        #if canImport(UIKit)
        let image = try XCTUnwrap(UIImage(contentsOfFile: url.path))
        #elseif canImport(AppKit)
        let image = try XCTUnwrap(NSImage(contentsOf: url))
        #endif

        XCTAssertNotNil(ArtworkBlurRenderer.blurredImage(from: image))
        XCTAssertNotNil(ArtworkBlurRenderer.cachedBlurredImage(for: image))

        ArtworkBlurRenderer.clearMemoryCache()

        XCTAssertNil(ArtworkBlurRenderer.cachedBlurredImage(for: image))
    }

    func testRapidCredentialChangesRefreshArtworkURLsAndNotifyVisibleArtwork() async throws {
        let fixture = AccountConnectionFixture()
        defer { fixture.close() }
        let accountManager = AccountManager(keychain: TestKeychain(), urlSession: fixture.session)
        func account(token: String) -> PlexAccountConfig {
            PlexAccountConfig(
                id: "account-1", displayTitle: "tester", authToken: "auth",
                servers: [PlexServerConfig(
                    id: "server-1", name: "Server", url: "https://example.com", token: token,
                    libraries: [PlexLibraryConfig(id: "library-1", key: "1", title: "Music", isEnabled: true)]
                )]
            )
        }
        accountManager.addPlexAccount(account(token: "token-1"))
        let artworkManager = RecordingArtworkDownloadManager(strictPath: nil, stalePath: nil)
        let syncCoordinator = await makeOfflineSyncCoordinator(
            artworkManager: artworkManager, accountManager: accountManager
        )
        syncCoordinator.networkMonitor.injectNetworkStateForTesting(.online(.wifi), debounced: false)
        await syncCoordinator.handleAppWillEnterForeground()
        defer { syncCoordinator.networkMonitor.injectNetworkStateForTesting(.offline, debounced: false) }
        let libraryChanges = LibraryChanges()
        let artworkLoader = ArtworkLoader(
            syncCoordinator: syncCoordinator,
            artworkDownloadManager: artworkManager,
            libraryChanges: libraryChanges
        )
        let retryNotifications = expectation(description: "visible artwork retry")
        retryNotifications.expectedFulfillmentCount = 2
        retryNotifications.assertForOverFulfill = true
        let retries = libraryChanges.events([.artworkServersAvailable])
        let listener = Task { @MainActor in
            for await _ in retries { retryNotifications.fulfill() }
        }
        defer { listener.cancel() }

        var changeStartedAt: Date?
        for token in ["token-1", "token-2", "token-3"] {
            if token != "token-1" {
                if changeStartedAt == nil { changeStartedAt = Date() }
                accountManager.updatePlexAccount(account(token: token))
            }
            _ = await syncCoordinator.serverHealthChecker.checkServer(
                accountId: "account-1", serverId: "server-1", forceRefresh: true
            )
            if token != "token-1" { await artworkLoader.invalidateURLCache() }
            let resolvedURL = await artworkLoader.artworkURLAsync(
                for: "/library/metadata/album-1/thumb", sourceKey: "plex:account-1:server-1:1",
                ratingKey: "album-1", size: 300
            )
            let url = try XCTUnwrap(resolvedURL)
            let queryItems = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
            XCTAssertEqual(queryItems.first { $0.name == "X-Plex-Token" }?.value, token)
        }
        XCTAssertLessThan(Date().timeIntervalSince(try XCTUnwrap(changeStartedAt)), 5)

        await fulfillment(of: [retryNotifications], timeout: 1)
    }

    func testInvalidatedArtworkKeepsPersistentFileAsOfflineFallback() async throws {
        let localURL = try makeTemporaryJPEG(width: 300, height: 300)
        defer { try? FileManager.default.removeItem(at: localURL) }

        let artworkManager = RecordingArtworkDownloadManager(
            strictPath: localURL.path,
            stalePath: localURL.path
        )
        let syncCoordinator = await makeOfflineSyncCoordinator(artworkManager: artworkManager)
        let artworkLoader = ArtworkLoader(
            syncCoordinator: syncCoordinator,
            artworkDownloadManager: artworkManager
        )

        await artworkLoader.invalidateArtwork(ratingKey: "album-1", type: .album)

        let resolvedURL = await artworkLoader.artworkURLAsync(
            for: "/library/metadata/album-1/thumb/2000",
            sourceKey: "plex:account-1:server-1:1",
            ratingKey: "album-1",
            size: 300
        )

        XCTAssertEqual(resolvedURL, localURL)
        XCTAssertTrue(
            artworkManager.staleRequests.contains(RecordedArtworkRequest(
                ratingKey: "album-1",
                type: .album,
                sourceCompositeKey: "plex:account-1:server-1:1"
            )),
            "Offline artwork should fall back to the preserved stale file."
        )
        XCTAssertTrue(
            artworkManager.deletedRequests.isEmpty,
            "Invalidation must not remove the persistent artwork file needed for offline fallback."
        )
    }

    func testMergedPlaylistPrefersAvailableCoverOverCachedSecondary() async throws {
        let preferredCover = try makeTemporaryJPEG(width: 320, height: 320)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let artworkManager = ArtworkDownloadManager(storageDirectory: directory)
        defer {
            try? FileManager.default.removeItem(at: preferredCover)
            try? FileManager.default.removeItem(at: directory)
        }
        let provider = PlaylistArtworkProvider(coverURL: preferredCover)
        let preferredSource = "plex:account-1:server-1"
        let secondarySource = "plex:account-1:server-2"
        let playlistID = "p1"
        let path = "/library/metadata/p1/thumb"
        let request = ArtworkRequest(
            path: path, sourceKey: preferredSource, ratingKey: playlistID,
            fallbackPath: path, fallbackRatingKey: playlistID, fallbackSourceKey: secondarySource,
            identity: .init(ratingKey: playlistID, kind: .playlist, sourcePath: path, dateModifiedSeconds: 2),
            fallbackIdentity: .init(ratingKey: playlistID, kind: .playlist, sourcePath: path, dateModifiedSeconds: 1),
            tier: .standard, priority: .normal
        )
        let secondaryCover = directory.appendingPathComponent(
            ArtworkDownloadManager.cacheFilename(
                ratingKey: playlistID, type: .playlist, sourceCompositeKey: secondarySource
            ))
        let secondaryJPEG = try makeTemporaryJPEG(width: 512, height: 512, red: 0.8)
        defer { try? FileManager.default.removeItem(at: secondaryJPEG) }
        try FileManager.default.copyItem(at: secondaryJPEG, to: secondaryCover)
        try JSONEncoder().encode(
            ArtworkIdentity(
                ratingKey: playlistID, type: .playlist, sourcePath: path, dateModifiedSeconds: 1,
                sourceCompositeKey: secondarySource
            )
        ).write(to: secondaryCover.deletingPathExtension().appendingPathExtension("identity.json"))

        let syncCoordinator = await makeOfflineSyncCoordinator(
            artworkManager: artworkManager, accountManager: AccountManager(keychain: TestKeychain())
        )
        syncCoordinator.setSyncProvidersForTesting([provider.sourceIdentifier.compositeKey: provider])
        let loader = ArtworkLoader(syncCoordinator: syncCoordinator, artworkDownloadManager: artworkManager)

        let cached = await loader.cachedImage(for: request)
        XCTAssertEqual(cached?.url, secondaryCover)

        syncCoordinator.networkMonitor.injectNetworkStateForTesting(.online(.wifi), debounced: false)
        await syncCoordinator.handleAppWillEnterForeground()
        syncCoordinator.serverHealthChecker.setServerStateForTesting(
            .offline, accountId: "account-1", serverId: "server-1")
        let offline = await loader.resolvedImage(for: request)
        XCTAssertEqual(offline?.url, secondaryCover)
        let offlinePaths = await provider.artworkPaths
        XCTAssertEqual(offlinePaths, [])

        syncCoordinator.serverHealthChecker.setServerStateForTesting(
            .connected(url: "https://example.com"), accountId: "account-1", serverId: "server-1"
        )
        let resolved = await loader.resolvedImage(for: request)
        XCTAssertEqual(resolved?.identityKey, request.stableIdentityKey)
        XCTAssertEqual(resolved?.url, preferredCover)
        XCTAssertEqual(resolved.flatMap { pixelWidth(of: $0.image) }, 320)
        let repeated = await loader.resolvedImage(for: request)
        XCTAssertEqual(repeated?.url, preferredCover)
        let onlinePaths = await provider.artworkPaths
        XCTAssertEqual(onlinePaths, [path])
    }

    func testCustomTrackCoverWinsOfflineWithAndWithoutAlbumFallback() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let manager = ArtworkDownloadManager(storageDirectory: directory)
        let jpeg = try makeTemporaryJPEG(width: 1_000, height: 1_000)
        defer {
            try? FileManager.default.removeItem(at: directory)
            try? FileManager.default.removeItem(at: jpeg)
        }
        let sync = await makeOfflineSyncCoordinator(artworkManager: manager)
        let loader = ArtworkLoader(syncCoordinator: sync, artworkDownloadManager: manager)
        let source = "plex:account-1:server-1:1"
        let modified = Date(timeIntervalSince1970: 123)
        func install(_ identity: ArtworkIdentity) throws -> URL {
            let url = directory.appendingPathComponent(
                ArtworkDownloadManager.cacheFilename(
                    ratingKey: identity.ratingKey, type: identity.type, sourceCompositeKey: source
                ))
            try FileManager.default.copyItem(at: jpeg, to: url)
            try JSONEncoder().encode(identity).write(
                to: url.deletingPathExtension().appendingPathExtension("identity.json"))
            return url
        }
        let albumPath = "/library/metadata/7/thumb/100"
        let albumURL = try install(
            ArtworkIdentity(
                ratingKey: "7", type: .album, sourcePath: albumPath, dateModifiedSeconds: nil,
                sourceCompositeKey: source
            ))
        enum Cover: String { case track, legacy, wrongPath, wrongSource }
        for coverType in [Cover.track, .legacy, .wrongPath, .wrongSource] {
            let id = coverType.rawValue
            let path = "/library/metadata/\(id)/thumb/123"
            let artifacts = DownloadVerificationCache.Artifacts(
                source: source, track: id, modified: modified, trackThumb: path, album: "7", albumThumb: albumPath
            )
            XCTAssertEqual(artifacts.artwork.map(\.type), [.track, .album])
            XCTAssertEqual(artifacts.artwork.map(\.dateModifiedSeconds), [123, nil])
            let cover = try install(
                coverType == .track
                    ? artifacts.artwork[0]
                    : ArtworkIdentity(
                        ratingKey: id, type: .album, sourcePath: coverType == .wrongPath ? albumPath : path,
                        dateModifiedSeconds: nil, sourceCompositeKey: coverType == .wrongSource ? "other" : source
                    ))
            for fallback in [nil, albumPath] {
                let track = Track(
                    id: id, key: "/library/metadata/\(id)", title: "Track", duration: 30,
                    thumbPath: path, fallbackThumbPath: fallback, fallbackRatingKey: "7",
                    dateModified: modified, sourceCompositeKey: source
                )
                let image = await loader.cachedImage(for: ArtworkRequest(track: track, tier: .hero, priority: .normal))
                let matches = coverType == .track || coverType == .legacy
                let expected = matches ? cover : (fallback == nil ? nil : albumURL)
                XCTAssertEqual(image?.url, expected, "track \(id) fallback \(fallback ?? "none")")
            }
        }
    }

    func testLocalStandardAndHeroReloadReplacementAtSameURLWithoutClearingNuke() async throws {
        let url = try makeTemporaryJPEG(width: 1_000, height: 1_000)
        let replacement = try makeTemporaryJPEG(width: 1_000, height: 1_000, red: 0.9)
        defer {
            try? FileManager.default.removeItem(at: url)
            try? FileManager.default.removeItem(at: replacement)
        }
        let manager = RecordingArtworkDownloadManager(strictPath: url.path, stalePath: nil)
        let sync = await makeOfflineSyncCoordinator(artworkManager: manager)
        let loader = ArtworkLoader(syncCoordinator: sync, artworkDownloadManager: manager)
        let cache = try XCTUnwrap(ImagePipeline.shared.configuration.imageCache as? ImageCache)
        let previousLimit = cache.entryCostLimit
        cache.entryCostLimit = 0.5
        defer { cache.entryCostLimit = previousLimit }
        func load(_ tier: ArtworkRequest.Tier, revision: Int) async throws -> Data {
            let path = "/library/metadata/7/thumb/\(revision)"
            let track = Track(
                id: "42", key: "/library/metadata/42", title: "Track", duration: 30,
                thumbPath: path, fallbackThumbPath: path, fallbackRatingKey: "7",
                sourceCompositeKey: "plex:account-1:server-1:1"
            )
            let request = ArtworkRequest(track: track, tier: tier, priority: .normal)
            let resolved = await loader.cachedImage(for: request)
            let image = try XCTUnwrap(resolved?.image)
            let size = tier == .standard ? 500 : 1_000
            XCTAssertEqual(pixelWidth(of: image), size)
            let cached = ArtworkImageRequest.resized(url: url, size: size, revision: request.stableIdentityKey)
            XCTAssertTrue(ImagePipeline.shared.cache[cached]?.image === image, "tier \(tier), revision \(revision)")
            return try XCTUnwrap(ImageEncoders.Default().encode(image))
        }
        let standard = try await load(.standard, revision: 1)
        let hero = try await load(.hero, revision: 1)
        let old = ArtworkImageRequest.resized(url: url, size: 500, revision: "same")
        try Data(contentsOf: replacement).write(to: url, options: .atomic)
        let current = ArtworkImageRequest.resized(url: url, size: 500, revision: "same")
        XCTAssertNotEqual(old.userInfo[.imageIdKey] as? String, current.userInfo[.imageIdKey] as? String)
        let newStandard = try await load(.standard, revision: 2)
        let newHero = try await load(.hero, revision: 2)
        XCTAssertNotEqual(standard, newStandard)
        XCTAssertNotEqual(hero, newHero)
    }

    func testLocalThumbnailSurvivesMemoryEvictionAndRespectsArtworkRevisions() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let jpeg = try makeTemporaryJPEG(width: 1_000, height: 1_000)
        defer {
            try? FileManager.default.removeItem(at: jpeg)
            try? FileManager.default.removeItem(at: directory)
        }
        let cache = try ArtworkThumbnailCache(directory: directory)
        var configuration = ImagePipeline.Configuration()
        configuration.imageCache = ImageCache()
        let pipeline = ImagePipeline(configuration: configuration)

        for revision in ["first", "first", "second"] {
            configuration.imageCache?.removeAll()
            let image = try await cache.image(at: jpeg, revision: revision, priority: .normal, pipeline: pipeline)
            XCTAssertEqual(pixelWidth(of: image), 160)
            await flushThumbnails(cache, pipeline: pipeline)
            XCTAssertEqual(cache.disk.totalCount, revision == "first" ? 1 : 2)
        }
        cache.clear()
        XCTAssertEqual(cache.disk.totalCount, 0)
    }

    func testCachedOriginalSuppliesDistinctArtworkSizesWithoutNetwork() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let jpeg = try makeTemporaryJPEG(width: 1_000, height: 1_000)
        defer {
            try? FileManager.default.removeItem(at: jpeg)
            try? FileManager.default.removeItem(at: directory)
        }
        var configuration = ImagePipeline.Configuration()
        let cache = try DataCache(path: directory)
        configuration.dataCache = cache
        configuration.imageCache = ImageCache()
        let pipeline = ImagePipeline(configuration: configuration)
        let url = try XCTUnwrap(URL(string: "offline-artwork://album/cover"))
        pipeline.cache.storeCachedData(try Data(contentsOf: jpeg), for: ImageRequest(url: url))
        cache.flush()

        for tier in [ArtworkRequest.Tier.thumbnail, .standard, .hero] {
            let request = ArtworkImageRequest.resized(url: url, size: tier.rawValue)
            let image = try await ArtworkImageRequest.image(for: request, pipeline: pipeline)
            XCTAssertEqual(pixelWidth(of: image), tier.rawValue)
            XCTAssertTrue(pipeline.cache[request]?.image === image)
        }
    }

    func testTransientArtistArtworkUsesPersistedFileWhileOffline() async throws {
        let manager = ArtworkDownloadManager()
        let artistID = UUID().uuidString
        let source = "plex:account-1:server-1:1"
        let path = "/library/metadata/\(artistID)/thumb"
        let cacheURL = ArtworkDownloadManager.artworkDirectory.appendingPathComponent(
            ArtworkDownloadManager.cacheFilename(ratingKey: artistID, type: .artist, sourceCompositeKey: source)
        )
        let metadata = cacheURL.deletingPathExtension().appendingPathExtension("identity.json")
        let jpeg = try makeTemporaryJPEG(width: 1_000, height: 1_000)
        defer {
            for url in [cacheURL, metadata, jpeg] { try? FileManager.default.removeItem(at: url) }
        }
        try FileManager.default.copyItem(at: jpeg, to: cacheURL)
        try JSONEncoder().encode(
            ArtworkIdentity(
                ratingKey: artistID, type: .artist, sourcePath: path, dateModifiedSeconds: nil,
                sourceCompositeKey: source
            )
        ).write(to: metadata)
        let sync = await makeOfflineSyncCoordinator(artworkManager: manager)
        let loader = ArtworkLoader(syncCoordinator: sync, artworkDownloadManager: manager)
        let request = ArtworkRequest(
            path: path, sourceKey: source, ratingKey: artistID, fallbackPath: nil, fallbackRatingKey: nil,
            identity: nil, fallbackIdentity: nil, tier: .hero, priority: .normal
        )

        guard case .resolved(let result) = await loader.resolve(request, policy: .transient) else {
            return XCTFail("Expected the persisted artist photo while Plex was unreachable")
        }
        XCTAssertEqual(result.url, cacheURL)
        XCTAssertNil(loader.synchronouslyCachedImage(for: request))
    }

    func testResolvedArtworkRemainsSynchronouslyAvailableUntilTransientCacheReset() async throws {
        let localURL = try makeTemporaryJPEG(width: 1_000, height: 1_000)
        defer { try? FileManager.default.removeItem(at: localURL) }

        let artworkManager = RecordingArtworkDownloadManager(strictPath: localURL.path, stalePath: nil)
        let syncCoordinator = await makeOfflineSyncCoordinator(artworkManager: artworkManager)
        let artworkLoader = ArtworkLoader(
            syncCoordinator: syncCoordinator,
            artworkDownloadManager: artworkManager
        )
        func artworkRequest(_ tier: ArtworkRequest.Tier) -> ArtworkRequest {
            ArtworkRequest(
                path: "/library/metadata/album-1/thumb",
                sourceKey: "plex:account-1:server-1:1",
                ratingKey: "album-1",
                fallbackPath: nil,
                fallbackRatingKey: nil,
                identity: ArtworkRequest.Identity(
                    ratingKey: "album-1",
                    kind: .album,
                    sourcePath: "/library/metadata/album-1/thumb",
                    sourceCompositeKey: "plex:account-1:server-1:1"
                ),
                fallbackIdentity: nil,
                tier: tier,
                priority: .low
            )
        }

        let thumbnails = try XCTUnwrap(ArtworkThumbnailCache.shared)
        thumbnails.clear()
        let request = artworkRequest(.thumbnail)
        XCTAssertNil(artworkLoader.synchronouslyCachedImage(for: request))
        async let first = artworkLoader.resolvedImage(for: request)
        async let second = artworkLoader.resolvedImage(for: request)
        let images = await (first, second)
        let resolvedImage = try XCTUnwrap(images.0)
        XCTAssertTrue(resolvedImage.image === images.1?.image)
        XCTAssertEqual(
            artworkManager.strictRequests,
            [
                RecordedArtworkRequest(ratingKey: "album-1", type: .album, sourceCompositeKey: request.sourceKey)
            ])
        XCTAssertTrue(artworkManager.staleRequests.isEmpty)
        XCTAssertEqual(pixelWidth(of: resolvedImage.image), request.tier.rawValue)
        let standard = await artworkLoader.cachedImage(for: artworkRequest(.standard))
        let hero = await artworkLoader.cachedImage(for: artworkRequest(.hero))
        XCTAssertEqual(standard.flatMap { pixelWidth(of: $0.image) }, 500)
        XCTAssertEqual(hero.flatMap { pixelWidth(of: $0.image) }, 1_000)
        XCTAssertNotNil(artworkLoader.synchronouslyCachedImage(for: request))

        await flushThumbnails(thumbnails, pipeline: .shared)
        XCTAssertEqual(thumbnails.disk.totalCount, 1)
        try await artworkLoader.resetTransientCaches()
        XCTAssertEqual(thumbnails.disk.totalCount, 0)
        XCTAssertNil(artworkLoader.synchronouslyCachedImage(for: request))
    }

    func testSourceScopedInvalidationDoesNotStaleAnotherSourcesMatchingKey() async throws {
        let localURL = try makeTemporaryJPEG(width: 300, height: 300)
        defer { try? FileManager.default.removeItem(at: localURL) }

        let artworkManager = RecordingArtworkDownloadManager(
            strictPath: localURL.path,
            stalePath: localURL.path
        )
        let syncCoordinator = await makeOfflineSyncCoordinator(artworkManager: artworkManager)
        let artworkLoader = ArtworkLoader(
            syncCoordinator: syncCoordinator,
            artworkDownloadManager: artworkManager
        )
        let sourceA = "plex:account:server:library-a"
        let sourceB = "plex:account:server:library-b"

        await artworkLoader.invalidateArtwork(
            ratingKey: "shared-album",
            type: .album,
            sourceCompositeKey: sourceA
        )
        let sourceBURL = await artworkLoader.artworkURLAsync(
            for: "/library/metadata/shared-album/thumb",
            sourceKey: sourceB,
            ratingKey: "shared-album",
            size: 300
        )

        XCTAssertEqual(sourceBURL, localURL)
        XCTAssertTrue(artworkManager.strictRequests.contains(RecordedArtworkRequest(
            ratingKey: "shared-album",
            type: .album,
            sourceCompositeKey: sourceB
        )))
    }

    func testPersistentCacheReplacesUndersizedArtworkForLargeRequest() async throws {
        let localURL = try makeTemporaryJPEG(width: 100, height: 100)
        defer { try? FileManager.default.removeItem(at: localURL) }

        let artworkManager = RecordingArtworkDownloadManager(
            strictPath: localURL.path,
            stalePath: nil
        )
        let syncCoordinator = await makeOfflineSyncCoordinator(artworkManager: artworkManager)
        let artworkLoader = ArtworkLoader(
            syncCoordinator: syncCoordinator,
            artworkDownloadManager: artworkManager
        )
        let downloadExpectation = expectation(description: "download replacement artwork")
        artworkManager.downloadExpectation = downloadExpectation

        _ = await artworkLoader.cacheRemoteArtwork(
            from: try XCTUnwrap(URL(string: "https://example.com/library/metadata/album-1/thumb/2000")),
            identity: ArtworkRequest.Identity(
                ratingKey: "album-1",
                kind: .album,
                sourcePath: "/library/metadata/album-1/thumb/2000",
                sourceCompositeKey: "plex:account-1:server-1:1"
            ),
            minimumPixelDimension: ArtworkSize.detail.rawValue
        )

        await fulfillment(of: [downloadExpectation], timeout: 1)
        XCTAssertEqual(artworkManager.downloadedIdentities.map(\.ratingKey), ["album-1"])
        XCTAssertEqual(
            artworkManager.downloadedIdentities.map(\.sourceCompositeKey),
            ["plex:account-1:server-1:1"]
        )
    }

    func testSourceCleanupWaitsForDelayedPersistentArtworkWrite() async throws {
        let gate = DelayedArtworkWriteGate()
        let writeStarted = expectation(description: "persistent artwork write started")
        let artworkManager = DelayedArtworkDownloadManager(
            gate: gate,
            writeStarted: writeStarted
        )
        let syncCoordinator = await makeOfflineSyncCoordinator(artworkManager: artworkManager)
        syncCoordinator.sourceCacheCleanupService = RecordingSourceCacheCleaner(gate: gate)
        let artworkLoader = ArtworkLoader(
            syncCoordinator: syncCoordinator,
            artworkDownloadManager: artworkManager
        )
        let source = MusicSourceIdentifier(
            type: .plex,
            accountId: "account-1",
            serverId: "server-1",
            libraryId: "1"
        )

        let cacheTask = Task {
            _ = await artworkLoader.cacheRemoteArtwork(
                from: try! XCTUnwrap(URL(string: "https://example.com/library/metadata/album-1/thumb/2000")),
                identity: ArtworkRequest.Identity(
                    ratingKey: "album-1",
                    kind: .album,
                    sourcePath: "/library/metadata/album-1/thumb/2000",
                    sourceCompositeKey: source.compositeKey
                ),
                minimumPixelDimension: ArtworkSize.detail.requestPixelDimension
            )
        }
        await fulfillment(of: [writeStarted], timeout: 1)

        syncCoordinator.accountManager.removeMusicSource(source)
        syncCoordinator.refreshProviders()
        let cleanupTask = Task { @MainActor in
            await syncCoordinator.cleanupRemovedSource(source)
        }
        for _ in 0..<5 { await Task.yield() }
        let eventsBeforeRelease = await gate.recordedEvents()
        XCTAssertEqual(eventsBeforeRelease, [])

        await gate.releaseWrite()
        await cacheTask.value
        let cleanupSucceeded = await cleanupTask.value
        let eventsAfterCleanup = await gate.recordedEvents()
        XCTAssertTrue(cleanupSucceeded)
        XCTAssertEqual(eventsAfterCleanup, ["write", "cleanup"])
    }

    func testTransientCacheResetInvalidatesOldPipelineAndInstallsFreshBoundedPipeline() async throws {
        let artworkManager = RecordingArtworkDownloadManager(strictPath: nil, stalePath: nil)
        let syncCoordinator = await makeOfflineSyncCoordinator(artworkManager: artworkManager)
        let artworkLoader = ArtworkLoader(
            syncCoordinator: syncCoordinator,
            artworkDownloadManager: artworkManager
        )
        let oldPipeline = ImagePipeline.shared
        let request = ImageRequest(
            url: try XCTUnwrap(URL(string: "https://example.com/\(UUID().uuidString).jpg")),
            options: [.returnCacheDataDontLoad]
        )

        try await artworkLoader.resetTransientCaches()

        let newPipeline = ImagePipeline.shared
        XCTAssertFalse(oldPipeline === newPipeline)
        do {
            _ = try await oldPipeline.image(for: request)
            XCTFail("The old pipeline should reject work after reset.")
        } catch ImagePipeline.Error.pipelineInvalidated {
            // Expected: invalidation prevents old in-flight work from refilling cleared caches.
        } catch {
            XCTFail("Expected the old pipeline to be invalidated, got \(error)")
        }

        do {
            _ = try await newPipeline.image(for: request)
            XCTFail("A cache-only request for a unique URL should miss.")
        } catch ImagePipeline.Error.dataMissingInCache {
            // Expected: the replacement pipeline accepts requests and starts empty.
        } catch {
            XCTFail("Expected a cache miss from the replacement pipeline, got \(error)")
        }

        let memoryCache = try XCTUnwrap(newPipeline.configuration.imageCache as? ImageCache)
        XCTAssertEqual(memoryCache.costLimit, 20 * 1024 * 1024)
        XCTAssertEqual(memoryCache.countLimit, 40)
        #if os(macOS)
        XCTAssertEqual(newPipeline.configuration.imageDecodingQueue.maxConcurrentOperationCount, 4)
        #elseif os(iOS)
        XCTAssertEqual(newPipeline.configuration.imageDecodingQueue.maxConcurrentOperationCount, 2)
        #endif
    }

    func testLocalArtworkExistsRequiresRequestedDimension() async throws {
        let localURL = try makeTemporaryJPEG(width: 500, height: 500)
        defer { try? FileManager.default.removeItem(at: localURL) }

        let stack = CoreDataStack.inMemory()
        let repository = LibraryRepository(coreDataStack: stack)
        try await repository.batchUpsertAlbums(
            [
                AlbumUpsertInput(
                    ratingKey: "album-1",
                    key: "/library/metadata/album-1",
                    title: "Album",
                    artistName: "Artist",
                    albumArtist: "Artist",
                    artistRatingKey: "artist-1",
                    summary: nil,
                    thumbPath: "/library/metadata/album-1/thumb/2000",
                    artPath: nil,
                    year: nil,
                    trackCount: nil,
                    dateAdded: nil,
                    dateModified: nil,
                    rating: nil
                )
            ],
            sourceCompositeKey: "plex:account-1:server-1:1"
        )
        let fetchedAlbum = try await repository.fetchAlbum(
            ratingKey: "album-1",
            sourceCompositeKey: "plex:account-1:server-1:1"
        )
        let album = try XCTUnwrap(fetchedAlbum)
        let artworkManager = RecordingArtworkDownloadManager(
            strictPath: localURL.path,
            stalePath: nil
        )

        let satisfiesLargeRequest = await artworkManager.localArtworkExists(
            for: album,
            minimumPixelDimension: ArtworkSize.large.rawValue
        )
        let satisfiesDetailRequest = await artworkManager.localArtworkExists(
            for: album,
            minimumPixelDimension: ArtworkSize.detail.rawValue
        )

        XCTAssertTrue(satisfiesLargeRequest)
        XCTAssertFalse(satisfiesDetailRequest)
    }

    func testFallbackAlbumArtworkLookupKeepsEqualIDsSourceScoped() async throws {
        let artworkManager = ArtworkDownloadManager()
        let ratingKey = "fallback-album-\(UUID().uuidString)"
        let sourceA = "plex:account-a:server:library"
        let sourceB = "appleMusic:device:local"
        let sourcePath = "/library/metadata/\(ratingKey)/thumb"
        let urlA = ArtworkDownloadManager.artworkDirectory.appendingPathComponent(
            ArtworkDownloadManager.cacheFilename(
                ratingKey: ratingKey,
                type: .album,
                sourceCompositeKey: sourceA
            )
        )
        let urlB = ArtworkDownloadManager.artworkDirectory.appendingPathComponent(
            ArtworkDownloadManager.cacheFilename(
                ratingKey: ratingKey,
                type: .album,
                sourceCompositeKey: sourceB
            )
        )
        defer {
            try? artworkManager.deleteArtwork(forSourceCompositeKey: sourceA)
            try? artworkManager.deleteArtwork(forSourceCompositeKey: sourceB)
        }
        let seededA = try makeTemporaryJPEG(width: 160, height: 160)
        let seededB = try makeTemporaryJPEG(width: 160, height: 160)
        defer {
            try? FileManager.default.removeItem(at: seededA)
            try? FileManager.default.removeItem(at: seededB)
        }
        try FileManager.default.copyItem(at: seededA, to: urlA)
        try FileManager.default.copyItem(at: seededB, to: urlB)
        try JSONEncoder().encode(ArtworkIdentity(
            ratingKey: ratingKey,
            type: .album,
            sourcePath: sourcePath,
            dateModifiedSeconds: nil,
            sourceCompositeKey: sourceA
        )).write(to: urlA.deletingPathExtension().appendingPathExtension("identity.json"))
        try JSONEncoder().encode(ArtworkIdentity(
            ratingKey: ratingKey,
            type: .album,
            sourcePath: sourcePath,
            dateModifiedSeconds: nil,
            sourceCompositeKey: sourceB
        )).write(to: urlB.deletingPathExtension().appendingPathExtension("identity.json"))
        let syncCoordinator = await makeOfflineSyncCoordinator(artworkManager: artworkManager)
        let artworkLoader = ArtworkLoader(
            syncCoordinator: syncCoordinator,
            artworkDownloadManager: artworkManager
        )

        let resolvedA = await artworkLoader.artworkURLAsync(
            for: nil,
            sourceKey: sourceA,
            ratingKey: "track-a",
            fallbackPath: sourcePath,
            fallbackRatingKey: ratingKey,
            size: 100
        )
        let resolvedB = await artworkLoader.artworkURLAsync(
            for: nil,
            sourceKey: sourceB,
            ratingKey: "track-b",
            fallbackPath: sourcePath,
            fallbackRatingKey: ratingKey,
            size: 100
        )

        XCTAssertEqual(resolvedA, urlA)
        XCTAssertEqual(resolvedB, urlB)
    }

    func testBestAvailableArtworkIsReusedAndCorruptReplacementIsRejected() async throws {
        let artworkManager = ArtworkDownloadManager()
        let ratingKey = "best-available-\(UUID().uuidString)"
        let sourceKey = "plex:account-1:server-1:1"
        let sourcePath = "/library/metadata/\(ratingKey)/thumb"
        let cachedURL = ArtworkDownloadManager.artworkDirectory.appendingPathComponent(
            ArtworkDownloadManager.cacheFilename(
                ratingKey: ratingKey,
                type: .album,
                sourceCompositeKey: sourceKey
            )
        )
        let identityURL = cachedURL.deletingPathExtension().appendingPathExtension("identity.json")
        defer {
            try? FileManager.default.removeItem(at: cachedURL)
            try? FileManager.default.removeItem(at: identityURL)
        }

        let seeded = try makeTemporaryJPEG(width: 500, height: 500)
        defer { try? FileManager.default.removeItem(at: seeded) }
        try FileManager.default.copyItem(at: seeded, to: cachedURL)
        try JSONEncoder().encode(ArtworkIdentity(
            ratingKey: ratingKey,
            type: .album,
            sourcePath: sourcePath,
            dateModifiedSeconds: nil,
            requestedPixelDimension: 1_000,
            sourceCompositeKey: sourceKey
        )).write(to: identityURL)

        let syncCoordinator = await makeOfflineSyncCoordinator(artworkManager: artworkManager)
        let artworkLoader = ArtworkLoader(
            syncCoordinator: syncCoordinator,
            artworkDownloadManager: artworkManager
        )
        let bestAvailable = await artworkLoader.localArtworkURLAsync(
            for: sourcePath,
            sourceKey: sourceKey,
            ratingKey: ratingKey,
            fallbackPath: nil,
            fallbackRatingKey: nil,
            minimumPixelDimension: 1_000,
            allowStaleIdentity: false
        )
        XCTAssertEqual(bestAvailable, cachedURL)

        try Data("not-an-image".utf8).write(to: cachedURL)
        let corrupt = await artworkLoader.localArtworkURLAsync(
            for: sourcePath,
            sourceKey: sourceKey,
            ratingKey: ratingKey,
            fallbackPath: nil,
            fallbackRatingKey: nil,
            minimumPixelDimension: 1_000,
            allowStaleIdentity: false
        )
        XCTAssertNil(corrupt)
        XCTAssertFalse(FileManager.default.fileExists(atPath: cachedURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: identityURL.path))
    }

    private func makeOfflineSyncCoordinator(
        artworkManager: ArtworkDownloadManagerProtocol,
        accountManager providedAccountManager: AccountManager? = nil
    ) async -> SyncCoordinator {
        let accountManager = providedAccountManager ?? AccountManager(keychain: TestKeychain())
        if providedAccountManager == nil {
            accountManager.addPlexAccount(
                PlexAccountConfig(
                    id: "account-1",
                    displayTitle: "tester",
                    authToken: "auth",
                    servers: [
                        PlexServerConfig(
                            id: "server-1",
                            name: "Server",
                            url: "https://example.com",
                            token: "token",
                            libraries: [
                                PlexLibraryConfig(id: "library-1", key: "1", title: "Music", isEnabled: true)
                            ]
                        )
                    ]
                )
            )
        }

        let networkMonitor = NetworkMonitor(
            defaults: .isolated(),
            debounceNanoseconds: 1_000,
            monitorQueue: DispatchQueue(label: "test.artwork.network-monitor"),
            monitorFactory: { SystemNetworkPathMonitor() }
        )
        networkMonitor.injectNetworkStateForTesting(.offline, debounced: false)

        let stack = CoreDataStack.inMemory()
        let syncCoordinator = SyncCoordinator(
            accountManager: accountManager,
            libraryRepository: LibraryRepository(coreDataStack: stack),
            playlistRepository: PlaylistRepository(coreDataStack: stack),
            artworkDownloadManager: artworkManager,
            networkMonitor: networkMonitor,
            serverHealthChecker: ServerHealthChecker(accountManager: accountManager, networkMonitor: networkMonitor)
        )
        syncCoordinator.refreshProviders()
        await syncCoordinator.handleAppWillEnterForeground()
        return syncCoordinator
    }

    private func flushThumbnails(_ cache: ArtworkThumbnailCache, pipeline: ImagePipeline) async {
        await withCheckedContinuation { completion in
            pipeline.configuration.imageEncodingQueue.addBarrierBlock {
                cache.disk.flush()
                completion.resume()
            }
        }
    }

    private func pixelWidth(of image: EnsembleCore.PlatformImage) -> Int? {
        #if canImport(UIKit)
        image.cgImage?.width
        #else
        image.cgImage(forProposedRect: nil, context: nil, hints: nil)?.width
        #endif
    }

    private func makeTemporaryJPEG(width: Int, height: Int, red: CGFloat = 0.2) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension("jpg")
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            throw TestImageError.context
        }
        context.setFillColor(CGColor(red: red, green: 0.4, blue: 0.8, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        guard let image = context.makeImage() else {
            throw TestImageError.image
        }
        guard let destination = CGImageDestinationCreateWithURL(
            url as CFURL,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else {
            throw TestImageError.destination
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else {
            throw TestImageError.destination
        }
        return url
    }

    private enum TestImageError: Error {
        case context
        case image
        case destination
    }
}
