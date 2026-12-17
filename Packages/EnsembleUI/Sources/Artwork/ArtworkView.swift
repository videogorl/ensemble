import EnsembleDesignTokens
import EnsembleCore
import SwiftUI

#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

extension Image {
    init(platformImage: PlatformImage) {
        #if canImport(UIKit)
        self.init(uiImage: platformImage)
        #elseif canImport(AppKit)
        self.init(nsImage: platformImage)
        #endif
    }
}

public struct ArtworkView: View {
    let request: ArtworkRequest
    let size: ArtworkSize
    let cornerRadius: CGFloat
    let isResponsive: Bool
    let allowsHiddenFallback: Bool

    @Environment(DependencyContainer.self) private var dependencies
    @State private var artworkURL: URL?
    /// Snapshot of the currently resolved image.
    @State private var resolvedImage: PlatformImage?
    /// Snapshot of the last successfully loaded image, shown during URL transitions
    /// to prevent placeholder flash when switching albums.
    @State private var previousImage: PlatformImage?
    @State private var currentArtworkIdentity: String?
    /// Incremented when artwork is invalidated to force a re-load
    @State private var invalidationToken: Int = 0
    @State private var serverRetryTask: Task<Void, Never>?
    
    private var activeRequest: ArtworkRequest {
        allowsHiddenFallback
            ? request
            : request.strippingHiddenAlbumFallback(in: dependencies.hiddenMediaStore.snapshot)
    }

    private var loadID: String {
        let current = activeRequest
        let fallbackPart = [current.fallbackSourceKey, current.fallbackRatingKey]
            .compactMap { $0 }
            .joined(separator: ":")
        return fallbackPart.isEmpty
            ? current.stableBlurCacheKey
            : "\(current.stableBlurCacheKey)|fb:\(fallbackPart)"
    }

    /// The load task's identity. `loadID` is stable across a re-signed URL, so a view that has no image yet also
    /// keys on the raw path: a failed load runs again when a refreshed URL arrives. A resolved view drops the
    /// path, so a later re-sign neither reloads it nor makes it flicker.
    static func loadTaskID(loadID: String, invalidationToken: Int, rawPath: String?, isResolved: Bool) -> String {
        "\(loadID)|\(invalidationToken)|\(isResolved ? "" : rawPath ?? "")"
    }

    private static func imagePriority(for size: ArtworkSize) -> ArtworkImagePriority {
        switch size {
        case .tiny, .thumbnail, .card, .small:
            return .low
        case .medium, .large, .extraLarge:
            return .normal
        case .detail:
            return .high
        }
    }

    public init(
        request: ArtworkRequest,
        size: ArtworkSize = .medium,
        cornerRadius: CGFloat? = nil,
        isResponsive: Bool = false,
        allowsHiddenFallback: Bool = true
    ) {
        self.request = request
        self.size = size
        self.cornerRadius = cornerRadius ?? ArtworkCornerRadius.square(for: size)
        self.isResponsive = isResponsive
        self.allowsHiddenFallback = allowsHiddenFallback
    }

    public init(
        path: String?,
        sourceKey: String? = nil,
        ratingKey: String? = nil,
        fallbackPath: String? = nil,
        fallbackRatingKey: String? = nil,
        fallbackSourceKey: String? = nil,
        identity: ArtworkRequest.Identity? = nil,
        fallbackIdentity: ArtworkRequest.Identity? = nil,
        size: ArtworkSize = .medium,
        cornerRadius: CGFloat? = nil,
        isResponsive: Bool = false,
        allowsHiddenFallback: Bool = true
    ) {
        self.request = ArtworkRequest(
            path: path,
            sourceKey: sourceKey,
            ratingKey: ratingKey,
            fallbackPath: fallbackPath,
            fallbackRatingKey: fallbackRatingKey,
            fallbackSourceKey: fallbackSourceKey,
            identity: identity,
            fallbackIdentity: fallbackIdentity,
            tier: size.requestTier,
            priority: Self.imagePriority(for: size)
        )
        self.size = size
        self.cornerRadius = cornerRadius ?? ArtworkCornerRadius.square(for: size)
        self.isResponsive = isResponsive
        self.allowsHiddenFallback = allowsHiddenFallback
    }

    public var body: some View {
        // Cache CGSize to avoid recomputing on each access
        let frameSize = size.cgSize
        let cornerRadiusRatio = frameSize.width > 0 ? (cornerRadius / frameSize.width) : 0
        let defaultSquareCornerRadius = ArtworkCornerRadius.square(for: size)
        let defaultCircleCornerRadius = ArtworkCornerRadius.circle(for: frameSize.width)
        let shouldScaleCornerRadius =
            abs(cornerRadius - defaultSquareCornerRadius) < 0.5
            || abs(cornerRadius - defaultCircleCornerRadius) < 0.5
        let currentRequest = activeRequest
        let cachedImage = dependencies.artworkLoader.synchronouslyCachedImage(for: currentRequest)?.image

        Group {
            if isResponsive {
                GeometryReader { proxy in
                    let side = max(0, proxy.size.width)
                    let responsiveRadius = shouldScaleCornerRadius
                        ? min(max(side * cornerRadiusRatio, 0), side / 2)
                        : min(max(cornerRadius, 0), side / 2)
                    let artworkShape = RoundedRectangle(cornerRadius: responsiveRadius, style: .continuous)

                    artworkContent(cachedImage: cachedImage)
                        .frame(width: side, height: side)
                        .clipShape(artworkShape)
                        .contentShape(artworkShape)
                }
                .aspectRatio(1, contentMode: .fit)
            } else {
                let artworkShape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                artworkContent(cachedImage: cachedImage)
                    .frame(width: frameSize.width, height: frameSize.height)
                    .clipShape(artworkShape)
                    .contentShape(artworkShape)
            }
        }
        .task(id: Self.loadTaskID(
                loadID: loadID, invalidationToken: invalidationToken, rawPath: activeRequest.path,
                isResolved: resolvedImage != nil
        )) {
            guard resolvedImage == nil || currentArtworkIdentity != loadID else { return }
            await loadArtwork()
        }
        .task {
            for await invalidatedKeys in dependencies.libraryChanges.artworkInvalidations()
            where !invalidatedKeys.isDisjoint(with: activeRequest.ratingKeys) {
                artworkURL = nil
                resolvedImage = nil
                invalidationToken += 1
            }
        }
        .task {
            for await _ in dependencies.libraryChanges.events([.artworkServersAvailable]) {
                scheduleServerAvailabilityRetry()
            }
        }
        .task {
            for await _ in dependencies.libraryChanges.events([.artworkCachesCleared]) {
                artworkURL = nil
                resolvedImage = nil
                previousImage = nil
                invalidationToken += 1
            }
        }
        .onDisappear {
            serverRetryTask?.cancel()
            serverRetryTask = nil
        }
    }

    @ViewBuilder
    private func artworkContent(cachedImage: PlatformImage?) -> some View {
        ResolvedArtworkImageView(image: resolvedImage ?? previousImage ?? cachedImage)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
    }

    @MainActor
    private func loadArtwork() async {
        let requestedInvalidationToken = invalidationToken

        if loadID != currentArtworkIdentity {
            resolvedImage = nil
            previousImage = nil
            currentArtworkIdentity = loadID
        }

        let currentRequest = activeRequest
        if let cached = dependencies.artworkLoader.synchronouslyCachedImage(for: currentRequest) {
            artworkURL = cached.url
            resolvedImage = cached.image
            return
        }

        guard currentRequest.hasArtwork else {
            artworkURL = nil
            resolvedImage = nil
            return
        }

        let resolved = await dependencies.artworkLoader.resolvedImage(for: currentRequest)
        guard !Task.isCancelled,
              requestedInvalidationToken == invalidationToken,
              currentArtworkIdentity == loadID else { return }
        guard let resolved else {
            artworkURL = nil
            resolvedImage = nil
            return
        }

        if resolved.url != artworkURL {
            artworkURL = resolved.url
        }

        if currentRequest.prefersPrimaryPlaylistArtwork, resolved.identityKey != currentRequest.stableIdentityKey {
            previousImage = resolved.image
        } else {
            previousImage = resolvedImage ?? previousImage
            resolvedImage = resolved.image
        }
    }

    @MainActor
    private func scheduleServerAvailabilityRetry() {
        guard resolvedImage == nil || artworkURL == nil || artworkURL?.isFileURL == true else { return }

        serverRetryTask?.cancel()
        let jitter = UInt64(abs(loadID.hashValue % 700)) * 1_000_000
        let scheduler = dependencies.foregroundWorkScheduler
        serverRetryTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 300_000_000 + jitter)
            guard !Task.isCancelled else { return }
            let canRetry = await scheduler.waitUntilAllowed(.visibleArtworkRetry, policy: .immediate)
            guard canRetry else {
                serverRetryTask = nil
                return
            }
            guard !Task.isCancelled else { return }
            invalidationToken += 1
            serverRetryTask = nil
        }
    }
}

struct ResolvedArtworkImageView: View {
    let image: PlatformImage?
    var placeholderSystemName = EnsembleDesign.Icon.musicNote

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                EnsembleDesign.Color.placeholderArtwork
                if let image {
                    Image(platformImage: image)
                        .resizable()
                        .scaledToFill()
                } else {
                    Image(systemName: placeholderSystemName)
                        .font(.system(size: min(proxy.size.width, proxy.size.height) * 0.3))
                        .foregroundColor(EnsembleDesign.Color.placeholderArtworkIcon)
                }
            }
        }
    }
}

// MARK: - Convenience Initializers

public extension ArtworkView {
    init(track: Track, size: ArtworkSize = .medium, cornerRadius: CGFloat? = nil, isResponsive: Bool = false) {
        self.init(
            request: ArtworkRequest(track: track, tier: size.requestTier, priority: Self.imagePriority(for: size)),
            size: size,
            cornerRadius: cornerRadius,
            isResponsive: isResponsive
        )
    }

    init(album: Album, size: ArtworkSize = .medium, cornerRadius: CGFloat? = nil, isResponsive: Bool = false) {
        self.init(
            path: album.thumbPath,
            sourceKey: album.sourceCompositeKey,
            ratingKey: album.id,
            fallbackPath: nil,
            fallbackRatingKey: nil,
            identity: ArtworkRequest.Identity(album: album),
            size: size,
            cornerRadius: cornerRadius,
            isResponsive: isResponsive
        )
    }

    init(
        displayAlbum: DisplayAlbum, size: ArtworkSize = .medium, cornerRadius: CGFloat? = nil,
        isResponsive: Bool = false
    ) {
        let candidates = displayAlbum.artworkCandidates
        let primary = candidates[0]
        let secondary = candidates.dropFirst().first
        self.init(
            path: primary.thumbPath,
            sourceKey: primary.sourceCompositeKey,
            ratingKey: primary.id,
            fallbackPath: secondary?.thumbPath,
            fallbackRatingKey: secondary?.id,
            fallbackSourceKey: secondary?.sourceCompositeKey,
            identity: ArtworkRequest.Identity(album: primary),
            fallbackIdentity: secondary.flatMap(ArtworkRequest.Identity.init(album:)),
            size: size,
            cornerRadius: cornerRadius,
            isResponsive: isResponsive
        )
    }

    init(artist: Artist, size: ArtworkSize = .medium, cornerRadius: CGFloat? = nil, isResponsive: Bool = false) {
        self.init(
            request: .artist(artist, tier: size.requestTier, priority: Self.imagePriority(for: size)),
            size: size,
            cornerRadius: cornerRadius,
            isResponsive: isResponsive,
            allowsHiddenFallback: false
        )
    }

    init(playlist: Playlist, size: ArtworkSize = .medium, cornerRadius: CGFloat? = nil, isResponsive: Bool = false) {
        self.init(
            path: playlist.compositePath,
            sourceKey: playlist.sourceCompositeKey,
            ratingKey: playlist.id,
            fallbackPath: playlist.fallbackArtworkPath,
            fallbackRatingKey: playlist.fallbackArtworkRatingKey,
            fallbackSourceKey: playlist.fallbackArtworkSourceCompositeKey,
            identity: ArtworkRequest.Identity(playlist: playlist),
            fallbackIdentity: ArtworkRequest.Identity(
                ratingKey: playlist.fallbackArtworkRatingKey,
                kind: .album,
                sourcePath: playlist.fallbackArtworkPath,
                sourceCompositeKey: playlist.fallbackArtworkSourceCompositeKey
            ),
            size: size,
            cornerRadius: cornerRadius,
            isResponsive: isResponsive,
            allowsHiddenFallback: false
        )
    }

    init(
        displayPlaylist: DisplayPlaylist, size: ArtworkSize = .medium, cornerRadius: CGFloat? = nil,
        isResponsive: Bool = false
    ) {
        let candidates = displayPlaylist.artworkCandidates
        let primary = candidates[0]
        if let secondary = candidates.dropFirst().first {
            self.init(
                path: primary.compositePath,
                sourceKey: primary.sourceCompositeKey,
                ratingKey: primary.id,
                fallbackPath: secondary.compositePath,
                fallbackRatingKey: secondary.id,
                fallbackSourceKey: secondary.sourceCompositeKey,
                identity: ArtworkRequest.Identity(playlist: primary),
                fallbackIdentity: ArtworkRequest.Identity(playlist: secondary),
                size: size,
                cornerRadius: cornerRadius,
                isResponsive: isResponsive
            )
        } else {
            self.init(playlist: primary, size: size, cornerRadius: cornerRadius, isResponsive: isResponsive)
        }
    }
}
