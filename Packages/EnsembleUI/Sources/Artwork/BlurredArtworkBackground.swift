import EnsembleCore
import SwiftUI

/// A background view that uses a heavily blurred version of artwork.
///
/// The blur is always bitmap-backed. Callers should pass `preBlurredImage` from
/// an artwork resolver so navigation/layout passes do not generate blur work.
public struct BlurredArtworkBackground: View {
    let image: PlatformImage?
    let preBlurredImage: PlatformImage?
    let preBlurredCacheKey: String?
    let opacity: Double
    let topDimming: Double
    let bottomDimming: Double
    let shouldIgnoreSafeArea: Bool
    let overlayColor: Color
    let animatesImageChanges: Bool
    let allowsLiveBlurRender: Bool
    let fadesInDelayedImages: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var cachedBlurredImage: PlatformImage?
    @State private var cachedBlurredImageIdentity: String?
    @State private var renderedArtworkOpacity: Double
    @State private var sourceStartedWithoutRenderableImage: Bool
    @State private var preparedBlurSourceIdentity: String?
    @State private var displayedImage: PlatformImage?
    @State private var previousImage: PlatformImage?
    @State private var transitionProgress: Double = 1
    @State private var transitionStartBlur: CGFloat = 0
    @State private var transitionStartedAt: Date?
    @State private var transitionGeneration = 0

    public init(
        image: PlatformImage?,
        preBlurredImage: PlatformImage? = nil,
        preBlurredCacheKey: String? = nil,
        opacity: Double = 1.0,
        topDimming: Double = 0.1,
        bottomDimming: Double = 0.5,
        shouldIgnoreSafeArea: Bool = true,
        overlayColor: Color = .black,
        animatesImageChanges: Bool = true,
        allowsLiveBlurRender: Bool = false,
        fadesInDelayedImages: Bool = false
    ) {
        let sourceIdentity = Self.blurSourceIdentity(
            image: image,
            preBlurredImage: preBlurredImage,
            preBlurredCacheKey: preBlurredCacheKey
        )
        let initialCachedImage = Self.synchronouslyCachedBlurredImage(
            image: image,
            preBlurredImage: preBlurredImage,
            preBlurredCacheKey: preBlurredCacheKey
        )
        self.image = image
        self.preBlurredImage = preBlurredImage
        self.preBlurredCacheKey = preBlurredCacheKey
        self.opacity = opacity
        self.topDimming = topDimming
        self.bottomDimming = bottomDimming
        self.shouldIgnoreSafeArea = shouldIgnoreSafeArea
        self.overlayColor = overlayColor
        self.animatesImageChanges = animatesImageChanges
        self.allowsLiveBlurRender = allowsLiveBlurRender
        self.fadesInDelayedImages = fadesInDelayedImages
        self._cachedBlurredImage = State(initialValue: initialCachedImage)
        self._cachedBlurredImageIdentity = State(initialValue: initialCachedImage == nil ? nil : sourceIdentity)
        self._renderedArtworkOpacity = State(initialValue: initialCachedImage == nil && fadesInDelayedImages ? 0 : 1)
        self._sourceStartedWithoutRenderableImage = State(initialValue: initialCachedImage == nil)
        self._preparedBlurSourceIdentity = State(initialValue: sourceIdentity)
        self._displayedImage = State(initialValue: initialCachedImage)
    }
    
    public var body: some View {
        Group {
            if shouldIgnoreSafeArea {
                content.ignoresSafeArea()
            } else {
                content
            }
        }
        .onAppear {
            updateRenderedArtworkOpacityForCurrentSource()
            syncDisplayedImage(animate: false)
        }
        .onChange(of: blurSourceIdentity) { _ in
            updateRenderedArtworkOpacityForCurrentSource()
        }
        .onChange(of: currentDisplayImage.map(ObjectIdentifier.init)) {
            syncDisplayedImage(animate: animatesImageChanges)
        }
        .task(id: blurSourceIdentity) {
            await updateCachedBlurredImage()
        }
    }
    
    private var content: some View {
        GeometryReader { geometry in
            ZStack {
                if let activeImage = displayedImage ?? currentDisplayImage,
                    geometry.size.width > 0, geometry.size.height > 0
                {
                    BlurredArtworkCrossfade(
                        previousImage: previousImage,
                        activeImage: activeImage,
                        size: geometry.size,
                        opacity: opacity * renderedArtworkOpacity,
                        progress: transitionProgress,
                        peakBlur: reduceMotion ? 0 : Self.transitionBlurPeak,
                        startBlur: reduceMotion ? 0 : transitionStartBlur
                    )

                    LinearGradient(
                        stops: [
                            .init(color: overlayColor.opacity(topDimming), location: 0),
                            .init(color: overlayColor.opacity(topDimming * 0.5), location: 0.4),
                            .init(color: overlayColor.opacity(bottomDimming * 0.7), location: 0.7),
                            .init(color: overlayColor.opacity(bottomDimming), location: 1.0)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                } else {
                    overlayColor
                }
            }
            .clipped()
        }
    }

    private var blurSourceIdentity: String {
        Self.blurSourceIdentity(
            image: image,
            preBlurredImage: preBlurredImage,
            preBlurredCacheKey: preBlurredCacheKey
        )
    }

    private var cachedStableBlurredImage: PlatformImage? {
        guard let preBlurredCacheKey else { return nil }
        return ArtworkBlurRenderer.memoryCachedBlurredImage(forStableKey: preBlurredCacheKey)
    }

    static let imageChangeDuration = 1.1
    private static let reduceMotionChangeDuration = 0.25
    private static let transitionBlurPeak: CGFloat = 24

    @MainActor
    private func syncDisplayedImage(animate: Bool) {
        let next = currentDisplayImage
        guard next !== displayedImage else { return }
        guard let next else {
            if preBlurredCacheKey != nil, cachedBlurredImageIdentity != blurSourceIdentity { return }
            transitionGeneration &+= 1
            previousImage = nil
            displayedImage = nil
            transitionProgress = 1
            transitionStartBlur = 0
            transitionStartedAt = nil
            return
        }
        guard animate, let outgoing = displayedImage else {
            transitionGeneration &+= 1
            previousImage = nil
            displayedImage = next
            transitionProgress = 1
            transitionStartBlur = 0
            transitionStartedAt = nil
            return
        }
        let duration = reduceMotion ? Self.reduceMotionChangeDuration : Self.imageChangeDuration
        let elapsedFraction: Double
        if let startedAt = transitionStartedAt, previousImage != nil {
            elapsedFraction = min(1, max(0, Date.now.timeIntervalSince(startedAt) / duration))
        } else {
            elapsedFraction = 1
        }
        let retainedPrevious = elapsedFraction < 0.5 ? (previousImage ?? outgoing) : outgoing
        let carryBlur: CGFloat =
            reduceMotion || elapsedFraction >= 1 ? 0 : sin(elapsedFraction * .pi) * Self.transitionBlurPeak

        transitionGeneration &+= 1
        let generation = transitionGeneration
        withTransaction(Transaction(animation: nil)) {
            previousImage = retainedPrevious
            displayedImage = next
            transitionStartBlur = carryBlur
            transitionStartedAt = Date.now
            transitionProgress = 0
        }
        withAnimation(.easeInOut(duration: duration), completionCriteria: .logicallyComplete) {
            transitionProgress = 1
        } completion: {
            if transitionGeneration == generation {
                previousImage = nil
                transitionStartBlur = 0
                transitionStartedAt = nil
            }
        }
    }

    private var currentDisplayImage: PlatformImage? {
        if let preBlurredImage {
            return preBlurredImage
        }
        if cachedBlurredImageIdentity == blurSourceIdentity,
           let cachedBlurredImage {
            return cachedBlurredImage
        }
        return cachedStableBlurredImage
    }

    private var currentSourceHasSynchronousCachedImage: Bool {
        if cachedBlurredImageIdentity == blurSourceIdentity,
           cachedBlurredImage != nil {
            return true
        }
        if cachedStableBlurredImage != nil {
            return true
        }
        if let image,
           ArtworkBlurRenderer.cachedBlurredImage(for: image) != nil {
            return true
        }
        return false
    }

    @MainActor
    private func updateCachedBlurredImage() async {
        let sourceIdentity = blurSourceIdentity

        if let preBlurredImage {
            setCachedBlurredImage(preBlurredImage, identity: sourceIdentity)
            return
        }

        if let preBlurredCacheKey {
            let cached = await ArtworkBlurRenderer.loadCachedBlurredImage(forStableKey: preBlurredCacheKey)
            guard !Task.isCancelled, sourceIdentity == blurSourceIdentity else { return }
            if let cached {
                setCachedBlurredImage(cached, identity: sourceIdentity)
                return
            }
        }

        guard let image else {
            setCachedBlurredImage(nil, identity: sourceIdentity)
            return
        }

        if let cached = ArtworkBlurRenderer.cachedBlurredImage(for: image) {
            setCachedBlurredImage(cached, identity: sourceIdentity)
            return
        }

        guard allowsLiveBlurRender else {
            setCachedBlurredImage(nil, identity: sourceIdentity)
            return
        }

        let imageIdentity = ObjectIdentifier(image)
        let sendableImage = SendablePlatformImage(image)
        let blurred = await Task.detached(priority: .utility) {
            ArtworkBlurRenderer.blurredImage(from: sendableImage.value)
                .map(SendablePlatformImage.init)
        }.value

        guard !Task.isCancelled, ObjectIdentifier(image) == imageIdentity, blurSourceIdentity == sourceIdentity else {
            return
        }
        if let blurred {
            setCachedBlurredImage(blurred.value, identity: sourceIdentity)
        }
    }

    @MainActor
    private func setCachedBlurredImage(_ image: PlatformImage?, identity: String) {
        cachedBlurredImage = image
        cachedBlurredImageIdentity = identity
        if image == nil { syncDisplayedImage(animate: false) }
        updateRenderedArtworkOpacityForCurrentSource()
    }

    @MainActor
    private func updateRenderedArtworkOpacityForCurrentSource() {
        guard fadesInDelayedImages else {
            renderedArtworkOpacity = 1
            sourceStartedWithoutRenderableImage = false
            preparedBlurSourceIdentity = blurSourceIdentity
            return
        }

        let sourceIdentity = blurSourceIdentity
        let sourceChanged = preparedBlurSourceIdentity != sourceIdentity
        let hasDisplayImage = currentDisplayImage != nil

        if sourceChanged {
            preparedBlurSourceIdentity = sourceIdentity
            if !hasDisplayImage, displayedImage != nil, preBlurredCacheKey != nil { return }
            if !hasDisplayImage {
                sourceStartedWithoutRenderableImage = true
                renderedArtworkOpacity = 0
                return
            }
            if preBlurredImage == nil, currentSourceHasSynchronousCachedImage {
                sourceStartedWithoutRenderableImage = false
                renderedArtworkOpacity = 1
                return
            }
        }

        guard hasDisplayImage else {
            sourceStartedWithoutRenderableImage = true
            renderedArtworkOpacity = 0
            return
        }

        if !sourceStartedWithoutRenderableImage {
            renderedArtworkOpacity = 1
            return
        }

        guard renderedArtworkOpacity == 0 else {
            sourceStartedWithoutRenderableImage = false
            return
        }

        sourceStartedWithoutRenderableImage = false
        withAnimation(.easeInOut(duration: 0.28)) {
            renderedArtworkOpacity = 1
        }
    }

    private static func blurSourceIdentity(
        image: PlatformImage?,
        preBlurredImage: PlatformImage?,
        preBlurredCacheKey: String?
    ) -> String {
        if let preBlurredImage {
            return "pre:\(ObjectIdentifier(preBlurredImage).hashValue)"
        }
        if let preBlurredCacheKey {
            return "stable:\(preBlurredCacheKey)"
        }
        return image.map { "source:\(ObjectIdentifier($0).hashValue)" } ?? "nil"
    }

    private static func synchronouslyCachedBlurredImage(
        image: PlatformImage?,
        preBlurredImage: PlatformImage?,
        preBlurredCacheKey: String?
    ) -> PlatformImage? {
        if let preBlurredImage {
            return preBlurredImage
        }
        if let preBlurredCacheKey,
            let stableImage = ArtworkBlurRenderer.memoryCachedBlurredImage(forStableKey: preBlurredCacheKey)
        {
            return stableImage
        }
        if let image,
           let cachedImage = ArtworkBlurRenderer.cachedBlurredImage(for: image) {
            return cachedImage
        }
        return nil
    }
}

private struct SendablePlatformImage: @unchecked Sendable {
    let value: PlatformImage

    init(_ value: PlatformImage) {
        self.value = value
    }
}

@Animatable
private struct BlurredArtworkCrossfade: View {
    @AnimatableIgnored let previousImage: PlatformImage?
    @AnimatableIgnored let activeImage: PlatformImage
    @AnimatableIgnored let size: CGSize
    @AnimatableIgnored let opacity: Double
    var progress: Double
    @AnimatableIgnored let peakBlur: CGFloat
    @AnimatableIgnored let startBlur: CGFloat

    var body: some View {
        let clamped = min(1, max(0, progress))
        let extraBlur =
            previousImage != nil && peakBlur > 0
            ? min(peakBlur, startBlur * (1 - clamped) + sin(clamped * .pi) * peakBlur)
            : 0
        ZStack {
            if let previousImage {
                platformImage(previousImage)
                    .opacity(opacity)
            }
            platformImage(activeImage)
                .opacity(opacity * (previousImage != nil ? clamped : 1))
        }
        .blur(radius: extraBlur, opaque: true)
    }

    private func platformImage(_ image: PlatformImage) -> some View {
        #if os(macOS)
        Image(nsImage: image)
            .resizable()
            .aspectRatio(contentMode: .fill)
            .frame(width: size.width, height: size.height)
            .clipped()
        #else
        Image(uiImage: image)
            .resizable()
            .aspectRatio(contentMode: .fill)
            .frame(width: size.width, height: size.height)
            .clipped()
        #endif
    }
}
