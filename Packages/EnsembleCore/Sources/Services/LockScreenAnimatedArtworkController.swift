#if os(iOS)
import CryptoKit
import EnsembleDomain
import EnsembleSupport
import Foundation
import MediaPlayer
import UIKit

final class LockScreenAnimatedArtworkController {
    private let artworkLoader: ArtworkLoaderProtocol
    private let syncCoordinator: SyncCoordinator
    private let renderer = LockScreenAnimatedArtworkRenderer()
    private let cache = LockScreenAnimatedArtworkCache()

    private var prepareTask: Task<Void, Never>?
    private var settingsTask: Task<Void, Never>?
    private var activeArtworkID: String?
    private var activeAttachments: [String: Any] = [:]
    private var publishedTrackID: String?
    private var didLogSupportedKeys = false
    private var cacheResetObserver: StreamSubscription?
    private var isSettingEnabled: Bool
    private var userAccent: AppAccentColor
    private var backdropMode: NowPlayingBackdropMode
    private var visualizerStyle: VisualizerStyle
    private var onChange: (() -> Void)?

    @MainActor
    init(
        artworkLoader: ArtworkLoaderProtocol,
        syncCoordinator: SyncCoordinator,
        settingsManager: SettingsManager,
        libraryChanges: LibraryChanges? = nil
    ) {
        self.artworkLoader = artworkLoader
        self.syncCoordinator = syncCoordinator
        isSettingEnabled = settingsManager.lockScreenAnimatedArtworkEnabled
        userAccent = settingsManager.accentColor
        backdropMode = settingsManager.nowPlayingBackdropMode
        visualizerStyle = settingsManager.visualizerStyle

        let snapshots = settingsManager.snapshots()
        settingsTask = Task { @MainActor [weak self] in
            for await snapshot in snapshots {
                guard let self else { break }
                let nextAccent = AppAccentColor(rawValue: snapshot.accentColorName) ?? .blue
                guard
                    snapshot.lockScreenAnimatedArtworkEnabled != self.isSettingEnabled
                        || nextAccent != self.userAccent
                        || snapshot.nowPlayingBackdropMode != self.backdropMode
                        || snapshot.visualizerStyle != self.visualizerStyle
                else { continue }
                self.isSettingEnabled = snapshot.lockScreenAnimatedArtworkEnabled
                self.userAccent = nextAccent
                self.backdropMode = snapshot.nowPlayingBackdropMode
                self.visualizerStyle = snapshot.visualizerStyle
                self.clear()
                self.onChange?()
            }
        }

        cacheResetObserver = libraryChanges?.events([.artworkCachesCleared]).observe(self) { controller, _ in
            controller.clearAll()
        }
    }

    deinit {
        prepareTask?.cancel()
        settingsTask?.cancel()
    }

    private var isEnabled: Bool {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-EnsembleLockScreenAnimatedArtwork") {
            return true
        }
        #endif
        return isSettingEnabled
    }

    func clear() {
        prepareTask?.cancel()
        prepareTask = nil
        activeArtworkID = nil
        activeAttachments = [:]
        publishedTrackID = nil
    }

    func clearAll() {
        clear()
        let cache = self.cache
        Task.detached(priority: .utility) {
            await cache.clearAll()
        }
        onChange?()
    }

    func update(
        track: Track,
        cover: MPMediaItemArtwork?,
        info: inout [String: Any],
        didUpdate: @escaping () -> Void
    ) {
        onChange = didUpdate
        guard #available(iOS 26.0, *) else { return }

        if !didLogSupportedKeys {
            didLogSupportedKeys = true
            EnsembleLogger.info(
                "[LockScreenArtwork] Supported keys: \(MPNowPlayingInfoCenter.supportedAnimatedArtworkKeys)"
            )
        }

        let variants = LockScreenAnimatedArtworkVariant.supportedVariants()
        guard isEnabled,
            !variants.isEmpty,
            let source = track.sourceCompositeKey,
            track.sourceCapabilities.supportsAnimatedLockScreenArtwork
        else {
            clear()
            return
        }

        let accent = userAccent
        let mode = backdropMode
        let style = visualizerStyle
        let artistKey = track.artistRatingKey ?? track.albumArtistName ?? track.artistName ?? ""
        let albumKey = track.albumRatingKey ?? track.albumName ?? track.id
        let artworkID = Self.makeArtworkID(
            source: source,
            artist: artistKey,
            album: albumKey,
            accent: accent,
            mode: mode,
            visualizerStyle: style
        )

        if artworkID == activeArtworkID {
            guard !activeAttachments.isEmpty else { return }
            info.merge(activeAttachments) { _, artwork in artwork }
            if publishedTrackID != track.id {
                let reused = publishedTrackID != nil
                publishedTrackID = track.id
                EnsembleLogger.info(
                    "[LockScreenArtwork] Published track=\(track.id) title=\"\(track.title)\" mode=\(mode.rawValue) artworkID=\(artworkID) variants=\(variants.map(\.rawValue)) reused=\(reused)"
                )
            }
            return
        }

        clear()
        guard let cover, let coverImage = cover.image(at: cover.bounds.size)?.cgImage else { return }
        activeArtworkID = artworkID

        let artistName = track.albumArtistName ?? track.artistName ?? ""
        let artistRatingKey = track.artistRatingKey
        let albumRatingKey = track.albumRatingKey
        let renderer = self.renderer
        let cache = self.cache
        let artworkLoader = self.artworkLoader
        let syncCoordinator = self.syncCoordinator

        prepareTask = Task { @MainActor [weak self] in
            var artistPhoto: CGImage?
            var tileImages: [CGImage] = []

            if mode != .visualizer {
                let candidateLimit = mode == .artist ? 8 : 2
                let candidateRequests = await syncCoordinator.lockScreenArtworkCandidates(
                    artistId: artistRatingKey,
                    sourceKey: source,
                    excludingAlbumId: albumRatingKey,
                    limit: candidateLimit
                )
                let targetImageCount = mode == .artist ? 6 : 1
                for request in candidateRequests where tileImages.count < targetImageCount {
                    guard !Task.isCancelled else { return }
                    if case .resolved(let result) = await artworkLoader.resolve(request, policy: .transient),
                        let cgImage = result.image.cgImage
                    {
                        if artistPhoto == nil {
                            artistPhoto = cgImage
                        }
                        if mode == .artist {
                            tileImages.append(cgImage)
                        } else {
                            break
                        }
                    }
                }
            }
            guard !Task.isCancelled else { return }

            let spec = LockScreenAnimatedArtworkSpec(
                artworkID: artworkID,
                mode: mode,
                visualizerStyle: style,
                artistName: artistName,
                cover: coverImage,
                artistPhoto: artistPhoto,
                tileImages: tileImages,
                userAccent: accent
            )

            do {
                let prepared = try await Task.detached(priority: .userInitiated) {
                    let scene = try renderer.prepareScene(for: spec, variants: variants)
                    var previews: [LockScreenAnimatedArtworkVariant: UIImage] = [:]
                    for variant in variants {
                        previews[variant] = try renderer.renderPreview(scene: scene, variant: variant)
                    }
                    return (scene, previews)
                }.value

                guard !Task.isCancelled, let self, self.activeArtworkID == artworkID else { return }

                let scene = prepared.0
                let previews = prepared.1
                var attachments: [String: Any] = [:]
                for variant in variants {
                    guard let preview = previews[variant] else { continue }
                    let variantID = "\(artworkID)-\(variant.rawValue)"
                    attachments[variant.infoKey] = MPMediaItemAnimatedArtwork(
                        artworkID: variantID,
                        previewImageRequestHandler: { size, completion in
                            EnsembleLogger.info("[LockScreenArtwork] Preview artworkID=\(variantID) requested=\(size)")
                            completion(preview)
                        },
                        videoAssetFileURLRequestHandler: { size, completion in
                            EnsembleLogger.info("[LockScreenArtwork] Video artworkID=\(variantID) requested=\(size)")
                            Task.detached(priority: .utility) {
                                let url = await cache.videoURL(
                                    artworkID: variantID,
                                    variant: variant,
                                    scene: scene,
                                    renderer: renderer
                                )
                                completion(url)
                            }
                        }
                    )
                }

                guard !attachments.isEmpty else { return }
                self.activeAttachments = attachments
                let styleTag = mode == .visualizer ? " style=\(style.rawValue)" : ""
                EnsembleLogger.info(
                    "[LockScreenArtwork] Ready artworkID=\(artworkID) mode=\(mode.rawValue)\(styleTag) artistPhoto=\(artistPhoto != nil) tiles=\(tileImages.count) variants=\(variants.map(\.rawValue)) accent=\(accent.rawValue)"
                )
                didUpdate()
            } catch {
                guard !Task.isCancelled else { return }
                EnsembleLogger.error("[LockScreenArtwork] Preparation failed artworkID=\(artworkID): \(error)")
            }
        }
    }

    private static func makeArtworkID(
        source: String,
        artist: String,
        album: String,
        accent: AppAccentColor,
        mode: NowPlayingBackdropMode,
        visualizerStyle: VisualizerStyle
    ) -> String {
        let stylePart = mode == .visualizer ? "|\(visualizerStyle.rawValue)" : ""
        let input =
            "\(LockScreenAnimatedArtworkRenderer.styleVersion)|\(mode.rawValue)\(stylePart)|\(source)|\(artist)|\(album)|\(accent.rawValue)"
        return SHA256.hash(data: Data(input.utf8))
            .prefix(16)
            .map { String(format: "%02x", $0) }
            .joined()
    }
}

private actor LockScreenAnimatedArtworkCache {
    private static let maxCacheBytes = 150 * 1024 * 1024
    private let directory: URL
    private var inFlight: [String: Task<URL?, Never>] = [:]

    init() {
        directory = URL.cachesDirectory.appending(path: "LockScreenAnimatedArtwork", directoryHint: .isDirectory)
    }

    func clearAll() {
        for task in inFlight.values { task.cancel() }
        inFlight.removeAll()
        try? FileManager.default.removeItem(at: directory)
    }

    func videoURL(
        artworkID: String,
        variant: LockScreenAnimatedArtworkVariant,
        scene: LockScreenAnimatedArtworkRenderer.PreparedScene,
        renderer: LockScreenAnimatedArtworkRenderer
    ) async -> URL? {
        let cachedURL = directory.appending(path: "\(artworkID).mp4")
        let fileManager = FileManager.default
        if fileManager.fileExists(atPath: cachedURL.path) {
            try? fileManager.setAttributes([.modificationDate: Date()], ofItemAtPath: cachedURL.path)
            EnsembleLogger.info("[LockScreenArtwork] Cache hit artworkID=\(artworkID)")
            return cachedURL
        }

        let processInfo = ProcessInfo.processInfo
        if processInfo.isLowPowerModeEnabled
            || processInfo.thermalState == .serious
            || processInfo.thermalState == .critical
        {
            EnsembleLogger.info(
                "[LockScreenArtwork] Skipped encode artworkID=\(artworkID) lowPower=\(processInfo.isLowPowerModeEnabled) thermal=\(processInfo.thermalState.rawValue)"
            )
            return nil
        }

        if let existing = inFlight[artworkID] {
            return await existing.value
        }

        let tempURL = directory.appending(path: "\(artworkID)-\(UUID().uuidString).tmp.mp4")
        let task = Task<URL?, Never> {
            do {
                let result = try await renderer.encodeVideo(scene: scene, variant: variant, outputURL: tempURL)
                try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
                if fileManager.fileExists(atPath: cachedURL.path) {
                    try? fileManager.removeItem(at: cachedURL)
                }
                try fileManager.moveItem(at: tempURL, to: cachedURL)
                EnsembleLogger.info(
                    "[LockScreenArtwork] Encoded \(variant.rawValue) \(variant.width)x\(variant.height) artworkID=\(artworkID) in \(result.duration) bytes=\(result.bytes)"
                )
                trimIfNeeded()
                return cachedURL
            } catch {
                try? fileManager.removeItem(at: tempURL)
                if !(error is CancellationError) {
                    EnsembleLogger.error("[LockScreenArtwork] Encode failed artworkID=\(artworkID): \(error)")
                }
                return nil
            }
        }
        inFlight[artworkID] = task
        let result = await task.value
        inFlight[artworkID] = nil
        return result
    }

    private func trimIfNeeded() {
        let fileManager = FileManager.default
        guard
            let urls = try? fileManager.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey],
                options: [.skipsHiddenFiles]
            )
        else { return }

        struct Entry {
            let url: URL
            let size: Int
            let modified: Date
        }

        var entries: [Entry] = []
        var totalBytes = 0
        for url in urls where url.pathExtension == "mp4" && !url.lastPathComponent.contains(".tmp.") {
            guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]),
                let size = values.fileSize
            else { continue }
            totalBytes += size
            entries.append(Entry(url: url, size: size, modified: values.contentModificationDate ?? .distantPast))
        }

        guard totalBytes > Self.maxCacheBytes else { return }
        entries.sort { $0.modified < $1.modified }
        for entry in entries where totalBytes > Self.maxCacheBytes {
            try? fileManager.removeItem(at: entry.url)
            totalBytes -= entry.size
        }
    }
}
#endif
