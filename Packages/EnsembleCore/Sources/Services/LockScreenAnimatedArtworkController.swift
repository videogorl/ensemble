import EnsembleSupport
import Foundation

#if os(iOS)
import CoreImage
import CryptoKit
import EnsembleDomain
import MediaPlayer
import UIKit
import os

final class LockScreenAnimatedArtworkController: @unchecked Sendable {
    private struct RenderGateState {
        var isForegroundActive: Bool
        var canContinue: Bool
    }

    private struct PendingVideoRetry: @unchecked Sendable {
        let artworkID: String
        let variantID: String
        let variant: LockScreenAnimatedArtworkVariant
        let scene: LockScreenAnimatedArtworkRenderer.PreparedScene
    }

    private let artworkLoader: ArtworkLoaderProtocol
    private let mergedAssetResolver: MergedAssetResolver?
    private let renderer = LockScreenAnimatedArtworkRenderer()
    private let cache: LockScreenAnimatedArtworkCache
    private let renderGate: OSAllocatedUnfairLock<RenderGateState>

    private var prepareTask: Task<Void, Never>?
    private var retryEncodeTask: Task<Void, Never>?
    private var settingsTask: Task<Void, Never>?
    private var activeArtworkID: String?
    private var activeAttachments: [String: Any] = [:]
    private var publishedTrackID: String?
    private var needsPrepareRetry = false
    private var isWaitingForArtistPhotos = false
    private var retryArtistPhotosOnActivation = false
    private var pendingVideoRetries: [String: PendingVideoRetry] = [:]
    private var didLogSupportedKeys = false
    private var artworkObservers: [StreamSubscription] = []
    private var poolChangeObservers: [StreamSubscription] = []
    private var lifecycleObservers: [NSObjectProtocol] = []
    private var isSettingEnabled: Bool
    private var userAccent: AppAccentColor
    private var backdropMode: NowPlayingBackdropMode
    private var visualizerStyle: VisualizerStyle
    private var assetPoolFingerprint: String = ""
    private var onChange: (() -> Void)?

    @MainActor
    init(
        artworkLoader: ArtworkLoaderProtocol,
        settingsManager: SettingsManager,
        mergedAssetResolver: MergedAssetResolver? = nil,
        libraryChanges: LibraryChanges? = nil
    ) {
        self.artworkLoader = artworkLoader
        self.mergedAssetResolver = mergedAssetResolver
        let initialState = UIApplication.shared.applicationState
        let gate = OSAllocatedUnfairLock(
            initialState: RenderGateState(
                isForegroundActive: initialState == .active,
                canContinue: initialState != .background
            )
        )
        renderGate = gate
        cache = LockScreenAnimatedArtworkCache(
            styleVersion: LockScreenAnimatedArtworkRenderer.styleVersion,
            canStartRender: { gate.withLock { $0.isForegroundActive } }
        )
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

        if let libraryChanges {
            artworkObservers.append(
                libraryChanges.events([.artworkCachesCleared]).observe(self) { controller, _ in
                    controller.clearAll()
                })
            artworkObservers.append(
                libraryChanges.events([.artworkServersAvailable]).observe(self) { controller, _ in
                    guard controller.isWaitingForArtistPhotos else { return }
                    guard controller.isForegroundActive else {
                        controller.retryArtistPhotosOnActivation = true
                        return
                    }
                    controller.clear()
                    controller.onChange?()
                })
        }

        if let mergedAssetResolver {
            assetPoolFingerprint = mergedAssetResolver.poolFingerprint
            poolChangeObservers = mergedAssetResolver.observePoolChanges(for: self) { controller in
                controller.assetPoolFingerprint = mergedAssetResolver.poolFingerprint
                guard controller.backdropMode == .artist else { return }
                controller.clear()
                controller.onChange?()
            }
        }

        let center = NotificationCenter.default
        lifecycleObservers = [
            center.addObserver(
                forName: UIApplication.willResignActiveNotification,
                object: nil,
                queue: .main
            ) { _ in
                gate.withLock { $0.isForegroundActive = false }
            },
            center.addObserver(
                forName: UIApplication.didEnterBackgroundNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.handleAppEnteredBackground()
                }
            },
            center.addObserver(
                forName: UIApplication.didBecomeActiveNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.handleAppBecameActive()
                }
            },
        ]
    }

    deinit {
        prepareTask?.cancel()
        retryEncodeTask?.cancel()
        settingsTask?.cancel()
        let center = NotificationCenter.default
        for observer in lifecycleObservers {
            center.removeObserver(observer)
        }
    }

    private var isEnabled: Bool {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-EnsembleLockScreenAnimatedArtwork") {
            return true
        }
        #endif
        return isSettingEnabled
    }

    private var isForegroundActive: Bool {
        renderGate.withLock { $0.isForegroundActive }
    }

    @MainActor
    func handleAppEnteredBackground() {
        renderGate.withLock {
            $0.isForegroundActive = false
            $0.canContinue = false
        }
        if prepareTask != nil {
            prepareTask?.cancel()
            prepareTask = nil
            if activeAttachments.isEmpty {
                activeArtworkID = nil
                needsPrepareRetry = true
            }
        }
        if retryEncodeTask != nil {
            retryEncodeTask?.cancel()
            retryEncodeTask = nil
        }
        let cache = self.cache
        Task.detached(priority: .utility) {
            await cache.cancelInFlightEncodes()
        }
    }

    @MainActor
    func handleAppBecameActive() {
        let active = UIApplication.shared.applicationState == .active
        renderGate.withLock {
            $0.isForegroundActive = active
            $0.canContinue = active
        }
        guard active else { return }

        if retryArtistPhotosOnActivation {
            clear()
            onChange?()
            return
        }

        if needsPrepareRetry && activeAttachments.isEmpty {
            needsPrepareRetry = false
            activeArtworkID = nil
            onChange?()
            return
        }

        guard let currentArtworkID = activeArtworkID,
            !activeAttachments.isEmpty,
            retryEncodeTask == nil
        else { return }

        let matchingRetries = pendingVideoRetries.values.filter { $0.artworkID == currentArtworkID }
        pendingVideoRetries = pendingVideoRetries.filter { $0.value.artworkID == currentArtworkID }
        guard !matchingRetries.isEmpty else { return }

        for entry in matchingRetries {
            pendingVideoRetries.removeValue(forKey: entry.variantID)
        }

        let cache = self.cache
        let renderer = self.renderer
        let renderGate = self.renderGate
        retryEncodeTask = Task { @MainActor [weak self] in
            var encodedAny = false
            for entry in matchingRetries {
                guard !Task.isCancelled, let self, self.activeArtworkID == currentArtworkID else { return }
                guard self.isForegroundActive else {
                    self.pendingVideoRetries[entry.variantID] = entry
                    continue
                }
                let url = await cache.videoURL(
                    artworkID: entry.variantID,
                    label: "\(entry.variant.rawValue) \(entry.variant.width)x\(entry.variant.height)"
                ) { tempURL in
                    try await renderer.encodeVideo(
                        scene: entry.scene,
                        variant: entry.variant,
                        outputURL: tempURL,
                        shouldContinue: { renderGate.withLock { $0.canContinue } }
                    )
                }
                if url != nil {
                    encodedAny = true
                } else if self.activeArtworkID == currentArtworkID {
                    self.pendingVideoRetries[entry.variantID] = entry
                }
            }
            guard let self else { return }
            self.retryEncodeTask = nil
            if encodedAny, self.activeArtworkID == currentArtworkID {
                self.onChange?()
            }
        }
    }

    func clear() {
        prepareTask?.cancel()
        prepareTask = nil
        retryEncodeTask?.cancel()
        retryEncodeTask = nil
        activeArtworkID = nil
        activeAttachments = [:]
        publishedTrackID = nil
        needsPrepareRetry = false
        isWaitingForArtistPhotos = false
        retryArtistPhotosOnActivation = false
        pendingVideoRetries.removeAll()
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
        let artistKey =
            if mode == .artist {
                [track.artistRatingKey ?? "", track.artistName ?? "", track.albumArtistName ?? ""].joined(
                    separator: "\u{1F}")
            } else {
                track.artistRatingKey ?? track.albumArtistName ?? track.artistName ?? ""
            }
        let albumKey = track.albumRatingKey ?? track.albumName ?? track.id
        let currentPoolFingerprint = mode == .artist ? assetPoolFingerprint : ""
        let artworkID = Self.makeArtworkID(
            source: source,
            artist: artistKey,
            album: albumKey,
            accent: accent,
            mode: mode,
            visualizerStyle: style,
            assetPoolFingerprint: currentPoolFingerprint
        )

        if artworkID == activeArtworkID {
            if !activeAttachments.isEmpty {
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
            if prepareTask != nil { return }
        }

        clear()
        guard let cover, let coverImage = cover.image(at: cover.bounds.size)?.cgImage else { return }
        guard isForegroundActive else {
            needsPrepareRetry = true
            EnsembleLogger.info(
                "[LockScreenArtwork] Deferred preparation artworkID=\(artworkID) mode=\(mode.rawValue) (not foreground-active)"
            )
            return
        }
        renderGate.withLock { $0.canContinue = true }
        activeArtworkID = artworkID
        isWaitingForArtistPhotos = mode == .artist

        let renderer = self.renderer
        let cache = self.cache
        let renderGate = self.renderGate

        prepareTask = Task { @MainActor [weak self] in
            let artist = mode == .artist ? await self?.loadArtistSlideshow(for: track, source: source) : nil
            guard !Task.isCancelled, let self, self.activeArtworkID == artworkID else { return }
            self.isWaitingForArtistPhotos = mode == .artist && artist == nil
            guard self.isForegroundActive else {
                self.prepareTask = nil
                self.activeArtworkID = nil
                self.needsPrepareRetry = true
                return
            }

            let spec = LockScreenAnimatedArtworkSpec(
                artworkID: artworkID,
                mode: mode,
                visualizerStyle: style,
                artistName: artist?.name ?? "",
                cover: coverImage,
                artistPhotos: artist?.photos ?? [],
                userAccent: accent
            )

            do {
                let prepared = try await Task.detached(priority: .userInitiated) {
                    let shouldContinue: @Sendable () -> Bool = { renderGate.withLock { $0.canContinue } }
                    let scene = try renderer.prepareScene(for: spec, variants: variants)
                    var previews: [LockScreenAnimatedArtworkVariant: UIImage] = [:]
                    for variant in variants {
                        previews[variant] = try renderer.renderPreview(
                            scene: scene,
                            variant: variant,
                            shouldContinue: shouldContinue
                        )
                    }
                    return (scene, previews)
                }.value

                guard !Task.isCancelled, self.activeArtworkID == artworkID else { return }

                let scene = prepared.0
                let previews = prepared.1
                let artworkVersion = mode == .artist ? (artist == nil ? "-cover" : "-photos") : ""
                var attachments: [String: Any] = [:]
                for variant in variants {
                    guard let preview = previews[variant] else { continue }
                    let variantID = "\(artworkID)\(artworkVersion)-\(variant.rawValue)"
                    attachments[variant.infoKey] = MPMediaItemAnimatedArtwork(
                        artworkID: variantID,
                        previewImageRequestHandler: { size, completion in
                            EnsembleLogger.info("[LockScreenArtwork] Preview artworkID=\(variantID) requested=\(size)")
                            completion(preview)
                        },
                        videoAssetFileURLRequestHandler: { [weak self] size, completion in
                            EnsembleLogger.info("[LockScreenArtwork] Video artworkID=\(variantID) requested=\(size)")
                            Task.detached(priority: .utility) { [weak self] in
                                let url = await cache.videoURL(
                                    artworkID: variantID,
                                    label: "\(variant.rawValue) \(variant.width)x\(variant.height)"
                                ) { tempURL in
                                    try await renderer.encodeVideo(
                                        scene: scene,
                                        variant: variant,
                                        outputURL: tempURL,
                                        shouldContinue: { renderGate.withLock { $0.canContinue } }
                                    )
                                }
                                if url == nil {
                                    await MainActor.run {
                                        self?.recordPendingVideoRetry(
                                            artworkID: artworkID,
                                            variantID: variantID,
                                            variant: variant,
                                            scene: scene
                                        )
                                    }
                                }
                                completion(url)
                            }
                        }
                    )
                }

                guard !attachments.isEmpty else {
                    self.prepareTask = nil
                    self.activeArtworkID = nil
                    self.needsPrepareRetry = true
                    return
                }
                self.prepareTask = nil
                self.needsPrepareRetry = false
                self.activeAttachments = attachments
                let styleTag = mode == .visualizer ? " style=\(style.rawValue)" : ""
                EnsembleLogger.info(
                    "[LockScreenArtwork] Ready artworkID=\(artworkID) mode=\(mode.rawValue)\(styleTag) artistPhotos=\(spec.artistPhotos.count) variants=\(variants.map(\.rawValue)) accent=\(accent.rawValue)"
                )
                didUpdate()
            } catch {
                if self.activeArtworkID == artworkID {
                    self.prepareTask = nil
                    self.activeArtworkID = nil
                    self.needsPrepareRetry = true
                }
                guard !(error is CancellationError) else { return }
                EnsembleLogger.error("[LockScreenArtwork] Preparation failed artworkID=\(artworkID): \(error)")
            }
        }
    }

    @MainActor
    private func loadArtistSlideshow(
        for track: Track,
        source: String
    ) async -> (name: String, photos: [LockScreenArtistSlideshow.Photo])? {
        guard let mergedAssetResolver,
            let backdrop = await mergedAssetResolver.resolveArtistBackdrop(
                artistID: track.artistRatingKey ?? "",
                artistName: track.artistName,
                albumArtistName: track.albumArtistName,
                sourceKey: source
            )
        else { return nil }

        func load(
            _ request: ArtworkRequest,
            requiresMinimumSize: Bool
        ) async -> (photo: LockScreenArtistSlideshow.Photo, fingerprint: Data?)? {
            guard !Task.isCancelled, let path = request.path,
                case let .resolved(result) = await artworkLoader.resolve(request, policy: .transient),
                !requiresMinimumSize || ArtistPhotoFocus.isUsablePhoto(result.image),
                let (pixels, orientation) = ArtistPhotoFocus.cgImageAndOrientation(for: result.image)
            else { return nil }
            let key = "\(request.sourceKey ?? "")|\(path)"
            let analysis = await ArtistPhotoFocus.resolveAnalysis(result.image, key: key)
            guard !Task.isCancelled else { return nil }
            let image = CIImage(cgImage: pixels).oriented(orientation)
            return (LockScreenArtistSlideshow.Photo(image: image, faces: analysis.faces), analysis.fingerprint)
        }

        for request in backdrop.requests {
            guard let first = await load(request, requiresMinimumSize: backdrop.requests.count > 1) else { continue }
            let candidates = await mergedAssetResolver.resolveArtistSlideshowRequests(
                artistID: track.artistRatingKey ?? "",
                artistName: track.artistName,
                albumArtistName: track.albumArtistName,
                sourceKey: source,
                existingRequests: backdrop.requests
            )
            let firstIndex = candidates.firstIndex { $0.sourceKey == request.sourceKey && $0.path == request.path }
            let nextRequests =
                if let firstIndex {
                    Array(candidates.dropFirst(firstIndex + 1)) + candidates.prefix(firstIndex)
                } else {
                    candidates
                }
            for nextRequest in nextRequests {
                guard let second = await load(nextRequest, requiresMinimumSize: true) else { continue }
                if let lhs = first.fingerprint, let rhs = second.fingerprint,
                    ArtistPhotoFocus.isDuplicateFingerprint(lhs, rhs)
                {
                    continue
                }
                return (backdrop.name, [first.photo, second.photo])
            }
            return (backdrop.name, [first.photo])
        }
        return nil
    }

    @MainActor
    private func recordPendingVideoRetry(
        artworkID: String,
        variantID: String,
        variant: LockScreenAnimatedArtworkVariant,
        scene: LockScreenAnimatedArtworkRenderer.PreparedScene
    ) {
        guard activeArtworkID == artworkID else { return }
        pendingVideoRetries[variantID] = PendingVideoRetry(
            artworkID: artworkID,
            variantID: variantID,
            variant: variant,
            scene: scene
        )
    }

    private static func makeArtworkID(
        source: String,
        artist: String,
        album: String,
        accent: AppAccentColor,
        mode: NowPlayingBackdropMode,
        visualizerStyle: VisualizerStyle,
        assetPoolFingerprint: String = ""
    ) -> String {
        let stylePart = mode == .visualizer ? "|\(visualizerStyle.rawValue)" : ""
        let poolPart = assetPoolFingerprint.isEmpty ? "" : "|\(assetPoolFingerprint)"
        let input =
            "\(LockScreenAnimatedArtworkRenderer.styleVersion)|\(mode.rawValue)\(stylePart)|\(source)|\(artist)|\(album)|\(accent.rawValue)\(poolPart)"
        return SHA256.hash(data: Data(input.utf8))
            .prefix(16)
            .map { String(format: "%02x", $0) }
            .joined()
    }
}
#endif

actor LockScreenAnimatedArtworkCache {
    private static let maxCacheBytes = 150 * 1024 * 1024
    private static let versionMarkerName = ".style-version"
    private let directory: URL
    private let styleVersion: String
    private let canStartRender: @Sendable () async -> Bool
    private var inFlight: [String: Task<URL?, Never>] = [:]
    private var didVerifyStyleVersion = false

    init(
        directory: URL = URL.cachesDirectory.appending(path: "LockScreenAnimatedArtwork", directoryHint: .isDirectory),
        styleVersion: String,
        canStartRender: @escaping @Sendable () async -> Bool = { true }
    ) {
        self.directory = directory
        self.styleVersion = styleVersion
        self.canStartRender = canStartRender
    }

    func cancelInFlightEncodes() {
        for task in inFlight.values { task.cancel() }
    }

    func clearAll() {
        for task in inFlight.values { task.cancel() }
        inFlight.removeAll()
        didVerifyStyleVersion = false
        try? FileManager.default.removeItem(at: directory)
    }

    func videoURL(
        artworkID: String,
        label: String,
        encode: @escaping @Sendable (URL) async throws -> (duration: Duration, bytes: Int)
    ) async -> URL? {
        purgeStaleStyleFilesIfNeeded()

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

        guard await canStartRender() else {
            EnsembleLogger.info("[LockScreenArtwork] Deferred encode artworkID=\(artworkID) (not foreground-active)")
            return nil
        }

        if let existing = inFlight[artworkID] {
            return await existing.value
        }

        let directory = self.directory
        let tempURL = directory.appending(path: "\(artworkID)-\(UUID().uuidString).tmp.mp4")
        let task = Task<URL?, Never> {
            do {
                let result = try await encode(tempURL)
                try Task.checkCancellation()
                try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
                if fileManager.fileExists(atPath: cachedURL.path) {
                    try? fileManager.removeItem(at: cachedURL)
                }
                try fileManager.moveItem(at: tempURL, to: cachedURL)
                EnsembleLogger.info(
                    "[LockScreenArtwork] Encoded \(label) artworkID=\(artworkID) in \(result.duration) bytes=\(result.bytes)"
                )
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
        if result != nil {
            writeStyleVersionMarker()
            trimIfNeeded()
        }
        return result
    }

    private func purgeStaleStyleFilesIfNeeded() {
        guard !didVerifyStyleVersion else { return }
        didVerifyStyleVersion = true
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: directory.path) else { return }
        let markerURL = directory.appending(path: Self.versionMarkerName)
        let storedVersion = try? String(contentsOf: markerURL, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard storedVersion != styleVersion else { return }
        if let urls = try? fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) {
            for url in urls where url.pathExtension == "mp4" {
                try? fileManager.removeItem(at: url)
            }
        }
        writeStyleVersionMarker()
    }

    private func writeStyleVersionMarker() {
        let fileManager = FileManager.default
        try? fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let markerURL = directory.appending(path: Self.versionMarkerName)
        try? styleVersion.write(to: markerURL, atomically: true, encoding: .utf8)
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
