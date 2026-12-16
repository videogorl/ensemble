#if !os(tvOS)
import EnsembleCore
import SwiftUI
import Vision

struct ArtistDetectedFace: Equatable {
    let center: CGPoint
    let area: CGFloat
}

struct NowPlayingArtistPhoto {
    let reference: NowPlayingViewModel.ArtistBackdropReference
    let cacheKey: String
    let name: String
    let image: PlatformImage
    let faces: [ArtistDetectedFace]
    let hasNextSlide: Bool
}

@MainActor
final class NowPlayingArtistSlideshowController {
    var onAdvance: (() -> Void)?

    func advance() {
        onAdvance?()
    }
}

extension EnvironmentValues {
    @Entry var nowPlayingArtistPhoto: NowPlayingArtistPhoto? = nil
    @Entry var nowPlayingArtistSlideshow: NowPlayingArtistSlideshowController? = nil
}

extension Animation {
    static let nowPlayingArtistPhoto = Self.easeInOut(duration: 0.7)
    static let nowPlayingArtistSlide = Self.easeInOut(duration: 1.5)
}

struct NowPlayingArtistPhotoLoader: ViewModifier {
    let viewModel: NowPlayingViewModel
    @Environment(DependencyContainer.self) private var dependencies
    @Environment(\.nowPlayingUsesBackdropPicker) private var usesBackdropPicker
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var photo: NowPlayingArtistPhoto?
    @State private var nextPhoto: NowPlayingArtistPhoto?
    @State private var items: [NowPlayingViewModel.ArtistBackdropItem] = []
    @State private var currentIndex = 0
    @State private var nextIndex: Int?
    @State private var artistName = ""
    @State private var rejectedKeys: Set<String> = []
    @State private var acceptedFingerprints: [String: Data] = [:]
    @State private var preloadTask: Task<Void, Never>?
    @State private var slideshowController = NowPlayingArtistSlideshowController()

    private static let maxSlideshowPhotos = 6
    @MainActor private static var lastFirstPhoto: (photo: NowPlayingArtistPhoto, artworkCacheRevision: UInt64)?

    func body(content: Content) -> some View {
        let showsLegacyVisualizer =
            !usesBackdropPicker
            && NowPlayingVisualizer.isShowing(
                settings: dependencies.settingsManager,
                track: viewModel.playbackProjection.currentTrack
            )
        let reference =
            !showsLegacyVisualizer && dependencies.settingsManager.nowPlayingBackdropMode == .artist
            ? viewModel.artistBackdropReference : nil
        let activePhoto = reference.flatMap { reference in
            photo
                ?? Self.lastFirstPhoto.flatMap {
                    $0.photo.reference == reference
                        && $0.artworkCacheRevision == dependencies.libraryChanges.artworkCacheRevision
                        ? $0.photo : nil
                }
        }
        content
            .environment(\.nowPlayingArtistPhoto, activePhoto)
            .environment(\.nowPlayingArtistSlideshow, slideshowController)
            .task(id: reference) {
                let poolChanged =
                    reference != nil
                    && photo != nil
                    && photo?.reference.poolRevision != reference?.poolRevision
                resetSlideshow(clearingCurrent: reference == nil || poolChanged)
                guard let reference else { return }
                let changes = dependencies.libraryChanges.events([.artworkServersAvailable, .artworkCachesCleared])
                await loadArtist(for: reference)
                for await change in changes where photo?.reference != reference || change == .artworkCachesCleared {
                    if change == .artworkCachesCleared {
                        resetSlideshow(clearingCurrent: true)
                    }
                    await loadArtist(for: reference)
                }
            }
            .onChange(of: reference, initial: true) { _, currentReference in
                slideshowController.onAdvance = {
                    guard let currentReference else { return }
                    advanceSlide(for: currentReference)
                }
            }
            .onChange(of: reduceMotion) { _, isReduced in
                guard let reference else { return }
                if isReduced {
                    preloadTask?.cancel()
                    preloadTask = nil
                    nextPhoto = nil
                    nextIndex = nil
                    updateHasNextSlide(false)
                } else if photo?.reference == reference, nextPhoto == nil, items.count > 1 {
                    schedulePreloadNext(for: reference)
                }
            }
            .onDisappear {
                preloadTask?.cancel()
                preloadTask = nil
                nextPhoto = nil
                nextIndex = nil
            }
    }

    private func resetSlideshow(clearingCurrent: Bool) {
        preloadTask?.cancel()
        preloadTask = nil
        if clearingCurrent {
            photo = nil
            Self.lastFirstPhoto = nil
        }
        nextPhoto = nil
        nextIndex = nil
        items = []
        currentIndex = 0
        artistName = ""
        rejectedKeys = []
        acceptedFingerprints = [:]
    }

    private func loadArtist(for reference: NowPlayingViewModel.ArtistBackdropReference) async {
        guard !Task.isCancelled else { return }
        let artworkCacheRevision = dependencies.libraryChanges.artworkCacheRevision
        guard let backdrop = await viewModel.artistBackdrop(for: reference),
            !Task.isCancelled,
            viewModel.artistBackdropReference == reference
        else {
            if !Task.isCancelled, viewModel.artistBackdropReference == reference {
                resetSlideshow(clearingCurrent: true)
            }
            return
        }

        artistName = backdrop.name
        items = Array(backdrop.items.prefix(Self.maxSlideshowPhotos))
        var resolvedFirst: (index: Int, photo: NowPlayingArtistPhoto)?
        for (index, item) in items.enumerated() {
            guard !Task.isCancelled, viewModel.artistBackdropReference == reference else { return }
            if let loaded = await loadUsableSlide(
                item: item,
                reference: reference,
                name: backdrop.name,
                requireMinimumSize: items.count > 1
            ) {
                resolvedFirst = (index, loaded)
                break
            }
            rejectedKeys.insert(item.cacheKey)
        }
        guard !Task.isCancelled, viewModel.artistBackdropReference == reference,
            dependencies.libraryChanges.artworkCacheRevision == artworkCacheRevision
        else { return }
        guard let resolvedFirst else {
            resetSlideshow(clearingCurrent: true)
            return
        }

        currentIndex = resolvedFirst.index
        photo = resolvedFirst.photo
        Self.lastFirstPhoto = (resolvedFirst.photo, artworkCacheRevision)

        guard !reduceMotion else { return }
        let expanded = await viewModel.artistBackdropSlideshowItems(
            for: reference,
            existing: backdrop,
            limit: Self.maxSlideshowPhotos
        )
        guard !Task.isCancelled, viewModel.artistBackdropReference == reference else { return }
        items = Array(expanded.prefix(Self.maxSlideshowPhotos))
        currentIndex = items.firstIndex(where: { $0.cacheKey == resolvedFirst.photo.cacheKey }) ?? -1
        if items.count > 1 || (currentIndex < 0 && !items.isEmpty) {
            schedulePreloadNext(for: reference)
        }
    }

    private func advanceSlide(for reference: NowPlayingViewModel.ArtistBackdropReference) {
        guard !reduceMotion,
            let upcoming = nextPhoto,
            let upcomingIndex = nextIndex,
            upcoming.reference == reference,
            viewModel.artistBackdropReference == reference
        else { return }
        photo = NowPlayingArtistPhoto(
            reference: upcoming.reference,
            cacheKey: upcoming.cacheKey,
            name: upcoming.name,
            image: upcoming.image,
            faces: upcoming.faces,
            hasNextSlide: false
        )
        currentIndex = upcomingIndex
        nextPhoto = nil
        nextIndex = nil
        schedulePreloadNext(for: reference)
    }

    private func schedulePreloadNext(for reference: NowPlayingViewModel.ArtistBackdropReference) {
        preloadTask?.cancel()
        let startIndex = currentIndex
        let candidates = items
        let totalSteps = startIndex < 0 ? candidates.count : max(0, candidates.count - 1)
        guard !reduceMotion, totalSteps > 0 else {
            updateHasNextSlide(false)
            return
        }
        let name = artistName
        preloadTask = Task {
            for offset in 0..<totalSteps {
                guard !Task.isCancelled, viewModel.artistBackdropReference == reference else { return }
                let candidateIndex =
                    startIndex < 0
                    ? offset
                    : (startIndex + 1 + offset) % candidates.count
                let candidate = candidates[candidateIndex]
                if rejectedKeys.contains(candidate.cacheKey) { continue }
                if let loaded = await loadUsableSlide(
                    item: candidate,
                    reference: reference,
                    name: name,
                    requireMinimumSize: true
                ) {
                    guard !Task.isCancelled,
                        viewModel.artistBackdropReference == reference,
                        currentIndex == startIndex
                    else { return }
                    nextPhoto = loaded
                    nextIndex = candidateIndex
                    updateHasNextSlide(true)
                    return
                }
                rejectedKeys.insert(candidate.cacheKey)
            }
            if !Task.isCancelled, viewModel.artistBackdropReference == reference {
                nextPhoto = nil
                nextIndex = nil
                updateHasNextSlide(false)
            }
        }
    }

    private func loadUsableSlide(
        item: NowPlayingViewModel.ArtistBackdropItem,
        reference: NowPlayingViewModel.ArtistBackdropReference,
        name: String,
        requireMinimumSize: Bool
    ) async -> NowPlayingArtistPhoto? {
        guard let image = await viewModel.image(for: item), !Task.isCancelled else { return nil }
        if requireMinimumSize && !ArtistPhotoFocus.isUsablePhoto(image) { return nil }
        let analysis = await ArtistPhotoFocus.resolveAnalysis(image, key: item.cacheKey)
        guard !Task.isCancelled else { return nil }
        if let fingerprint = analysis.fingerprint {
            let isDuplicate = acceptedFingerprints.contains { key, existing in
                key != item.cacheKey && ArtistPhotoFocus.isDuplicateFingerprint(existing, fingerprint)
            }
            if isDuplicate { return nil }
            acceptedFingerprints[item.cacheKey] = fingerprint
        }
        return NowPlayingArtistPhoto(
            reference: reference,
            cacheKey: item.cacheKey,
            name: name,
            image: image,
            faces: analysis.faces,
            hasNextSlide: false
        )
    }

    private func updateHasNextSlide(_ hasNext: Bool) {
        guard let photo, photo.hasNextSlide != hasNext else { return }
        self.photo = NowPlayingArtistPhoto(
            reference: photo.reference,
            cacheKey: photo.cacheKey,
            name: photo.name,
            image: photo.image,
            faces: photo.faces,
            hasNextSlide: hasNext
        )
    }
}

@MainActor
enum ArtistPhotoFocus {
    private final class CachedFocus {
        let faces: [ArtistDetectedFace]
        init(_ faces: [ArtistDetectedFace]) { self.faces = faces }
    }

    static let minimumFaceAreaFraction: CGFloat = 0.20
    static let maxDetectedFaces = 6
    private static let minimumDimension: CGFloat = 200
    private static let cache: NSCache<NSString, CachedFocus> = {
        let cache = NSCache<NSString, CachedFocus>()
        cache.countLimit = 24
        return cache
    }()

    static func cachedFaces(forKey key: String) -> [ArtistDetectedFace]? {
        cache.object(forKey: key as NSString)?.faces
    }

    static func cachedPoint(forKey key: String) -> CGPoint? {
        cache.object(forKey: key as NSString)?.faces.first?.center
    }

    static func hasCachedEntry(forKey key: String) -> Bool {
        cache.object(forKey: key as NSString) != nil
    }

    static func isUsablePhoto(_ image: PlatformImage) -> Bool {
        let dimensions = pixelDimensions(of: image)
        return min(dimensions.width, dimensions.height) >= minimumDimension
    }

    static func isDuplicateFingerprint(_ lhs: Data, _ rhs: Data) -> Bool {
        guard lhs.count == rhs.count, !lhs.isEmpty else { return false }
        var totalDifference = 0
        for (a, b) in zip(lhs, rhs) {
            totalDifference += abs(Int(a) - Int(b))
        }
        return Double(totalDifference) / Double(lhs.count) < 8
    }

    static func resolve(_ image: PlatformImage, key: String) async -> CGPoint? {
        await resolveAnalysis(image, key: key, includeFingerprint: false).faces.first?.center
    }

    static func resolveAnalysis(
        _ image: PlatformImage,
        key: String,
        includeFingerprint: Bool = true
    ) async -> (faces: [ArtistDetectedFace], fingerprint: Data?) {
        let cacheKey = key as NSString
        let cached = cache.object(forKey: cacheKey)
        if let cached, !includeFingerprint {
            return (cached.faces, nil)
        }
        guard !Task.isCancelled else { return ([], nil) }
        guard let (pixels, orientation) = cgImageAndOrientation(for: image) else {
            return (cached?.faces ?? [], nil)
        }
        if let cached {
            let fingerprintTask = Task.detached(priority: .utility) { () -> Data? in
                guard !Task.isCancelled else { return nil }
                return Self.makeFingerprint(pixels)
            }
            let fingerprint = await withTaskCancellationHandler {
                await fingerprintTask.value
            } onCancel: {
                fingerprintTask.cancel()
            }
            return (cached.faces, fingerprint)
        }

        let request = VNDetectFaceRectanglesRequest()
        let task = Task.detached(priority: .userInitiated) { () -> ([CGRect], Data?) in
            guard !Task.isCancelled else { return ([], nil) }
            let fingerprint = includeFingerprint ? Self.makeFingerprint(pixels) : nil
            do {
                try VNImageRequestHandler(cgImage: pixels, orientation: orientation).perform([request])
            } catch {
                return ([], fingerprint)
            }
            let boxes = request.results?.map(\.boundingBox) ?? []
            return (boxes, fingerprint)
        }
        let (boxes, fingerprint) = await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
            request.cancel()
        }
        guard !Task.isCancelled else { return ([], nil) }
        let faces = Self.filterFaces(from: boxes)
        cache.setObject(CachedFocus(faces), forKey: cacheKey)
        return (faces, fingerprint)
    }

    static func filterFaces(from boundingBoxes: [CGRect]) -> [ArtistDetectedFace] {
        let raw = boundingBoxes.map { box in
            ArtistDetectedFace(
                center: CGPoint(x: box.midX, y: 1 - box.midY),
                area: max(0, box.width * box.height)
            )
        }
        guard let largestArea = raw.map(\.area).max(), largestArea > 0 else { return [] }
        let threshold = largestArea * minimumFaceAreaFraction
        return Array(
            raw.filter { $0.area >= threshold }
                .sorted { importance(of: $0) > importance(of: $1) }
                .prefix(maxDetectedFaces)
        )
    }

    static func importance(of face: ArtistDetectedFace) -> CGFloat {
        let distanceFromCenter = hypot(face.center.x - 0.5, face.center.y - 0.5)
        return max(0.0001, face.area) * max(0.2, 1 - 0.4 * distanceFromCenter)
    }

    private static func pixelDimensions(of image: PlatformImage) -> CGSize {
        if let pixels = cgImageAndOrientation(for: image)?.0 {
            return CGSize(width: pixels.width, height: pixels.height)
        }
        return image.size
    }

    private static func cgImageAndOrientation(for image: PlatformImage) -> (CGImage, CGImagePropertyOrientation)? {
        #if os(macOS)
        guard let pixels = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        return (pixels, .up)
        #else
        guard let pixels = image.cgImage else { return nil }
        let orientation: CGImagePropertyOrientation =
            switch image.imageOrientation {
            case .up: .up
            case .down: .down
            case .left: .left
            case .right: .right
            case .upMirrored: .upMirrored
            case .downMirrored: .downMirrored
            case .leftMirrored: .leftMirrored
            case .rightMirrored: .rightMirrored
            @unknown default: .up
            }
        return (pixels, orientation)
        #endif
    }

    nonisolated private static func makeFingerprint(_ pixels: CGImage) -> Data? {
        let side = 8
        var bytes = [UInt8](repeating: 0, count: side * side)
        guard
            let context = CGContext(
                data: &bytes,
                width: side,
                height: side,
                bitsPerComponent: 8,
                bytesPerRow: side,
                space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGImageAlphaInfo.none.rawValue
            )
        else { return nil }
        context.interpolationQuality = .low
        context.draw(pixels, in: CGRect(x: 0, y: 0, width: side, height: side))
        return Data(bytes)
    }
}

struct ArtistBackdropFrame: Equatable {
    let baseSize: CGSize
    let scale: CGFloat
    let scaleAnchor: UnitPoint
    let offset: CGSize
    let nameOffsetX: CGFloat
    let nameY: CGFloat

    static let sweepDuration: TimeInterval = 24
    static let maxPanSpeedViewportFraction: CGFloat = 0.04
    static let maxSingleFaceZoomDelta: CGFloat = 0.24
    static let multiFaceScale: CGFloat = 1.12
    static let closeFaceMaxWidthFraction: CGFloat = 0.40
    static let closeFaceMaxHeightFraction: CGFloat = 0.28
    static let mirroredSeamMinYFraction: CGFloat = 0.78

    static func maxPanSpeed(for viewport: CGSize) -> CGFloat {
        maxPanSpeedViewportFraction * viewport.width
    }

    static func maxCosineSweepTravel(for viewport: CGSize) -> CGFloat {
        maxPanSpeed(for: viewport) * (2 * sweepDuration / .pi)
    }

    static func maxSineHalfSpan(for viewport: CGSize) -> CGFloat {
        maxPanSpeed(for: viewport) * (sweepDuration / .pi)
    }

    static func compute(
        imageSize: CGSize,
        viewport: CGSize,
        focalPoint: CGPoint?,
        time: TimeInterval,
        reduceMotion: Bool,
        reversePan: Bool = false,
        allowsMirroredBottomExtension: Bool = false
    ) -> Self {
        compute(
            imageSize: imageSize,
            viewport: viewport,
            faces: focalPoint.map { [ArtistDetectedFace(center: $0, area: 0.1)] } ?? [],
            time: time,
            reduceMotion: reduceMotion,
            reversePan: reversePan,
            allowsMirroredBottomExtension: allowsMirroredBottomExtension
        )
    }

    static func compute(
        imageSize: CGSize,
        viewport: CGSize,
        faces: [ArtistDetectedFace],
        time: TimeInterval,
        reduceMotion: Bool,
        reversePan: Bool = false,
        allowsMirroredBottomExtension: Bool = false
    ) -> Self {
        let fill = max(viewport.width / max(1, imageSize.width), viewport.height / max(1, imageSize.height))
        let baseWidth = max(viewport.width, imageSize.width * fill)
        let baseHeight = max(viewport.height, imageSize.height * fill)
        let baseSize = CGSize(width: baseWidth, height: baseHeight)
        let phase = time * .pi / sweepDuration
        let nameTravel = min(viewport.width * 0.22, maxSineHalfSpan(for: viewport))
        let allowedBottom = allowsMirroredBottomExtension ? viewport.height * mirroredSeamMinYFraction : viewport.height

        if faces.count == 1 {
            return singleFaceFrame(
                focalPoint: faces[0].center,
                baseSize: baseSize,
                viewport: viewport,
                allowedBottom: allowedBottom,
                phase: phase,
                nameTravel: nameTravel,
                reduceMotion: reduceMotion
            )
        }

        if faces.count >= 2 {
            let xs = faces.map(\.center.x)
            let ys = faces.map(\.center.y)
            let minX = xs.min() ?? 0.5
            let maxX = xs.max() ?? 0.5
            let minY = ys.min() ?? 0.5
            let maxY = ys.max() ?? 0.5
            let groupCenter = CGPoint(x: (minX + maxX) / 2, y: (minY + maxY) / 2)
            let horizontalSpread = (maxX - minX) * baseWidth
            let verticalSpread = (maxY - minY) * baseHeight

            if horizontalSpread <= viewport.width * closeFaceMaxWidthFraction,
                verticalSpread <= viewport.height * closeFaceMaxHeightFraction
            {
                return singleFaceFrame(
                    focalPoint: groupCenter,
                    baseSize: baseSize,
                    viewport: viewport,
                    allowedBottom: allowedBottom,
                    phase: phase,
                    nameTravel: nameTravel,
                    reduceMotion: reduceMotion
                )
            }

            let scale = multiFaceScale
            let scaledW = baseWidth * scale
            let scaledH = baseHeight * scale
            let originX = (viewport.width - scaledW) / 2
            let originY = (viewport.height - scaledH) / 2
            let minDx = viewport.width - scaledW - originX
            let maxDx = -originX
            let minDy = allowedBottom - scaledH - originY
            let maxDy = -originY

            func clampedTarget(for point: CGPoint) -> CGSize {
                let faceX = originX + point.x * scaledW
                let faceY = originY + point.y * scaledH
                return CGSize(
                    width: clamp(viewport.width * 0.5 - faceX, min: minDx, max: maxDx),
                    height: clamp(viewport.height * 0.34 - faceY, min: minDy, max: maxDy)
                )
            }

            let ordered = faces.sorted { lhs, rhs in
                if horizontalSpread >= verticalSpread {
                    return lhs.center.x == rhs.center.x ? lhs.center.y < rhs.center.y : lhs.center.x < rhs.center.x
                }
                return lhs.center.y == rhs.center.y ? lhs.center.x < rhs.center.x : lhs.center.y < rhs.center.y
            }
            let targets = ordered.map { clampedTarget(for: $0.center) }
            let importances = ordered.map { face in
                let dist = hypot(face.center.x - 0.5, face.center.y - 0.5)
                return max(0.0001, face.area) * max(0.2, 1 - 0.4 * dist)
            }
            let maxTravel = maxCosineSweepTravel(for: viewport)
            var waypoints = selectMultiFaceWaypoints(
                targets: targets,
                faces: ordered,
                importances: importances,
                maxTravel: maxTravel
            )
            if reversePan { waypoints.reverse() }

            let offset: CGSize
            if reduceMotion {
                offset = clampedTarget(for: groupCenter)
            } else {
                let progress = (1 - cos(phase)) / 2
                offset = samplePolyline(waypoints, progress: progress)
            }

            let midOffset = samplePolyline(waypoints, progress: 0.5)
            let groupScreenY = originY + groupCenter.y * scaledH + midOffset.height
            let nameY = groupScreenY < viewport.height * 0.48 ? viewport.height * 0.56 : viewport.height * 0.18
            let direction: CGFloat = reversePan ? -1 : 1
            let nameOffsetX = reduceMotion ? 0 : sin(phase) * direction * nameTravel

            return Self(
                baseSize: baseSize,
                scale: scale,
                scaleAnchor: .center,
                offset: offset,
                nameOffsetX: nameOffsetX,
                nameY: nameY
            )
        }

        let overflowX = baseWidth - viewport.width
        let overflowY = baseHeight - viewport.height
        let pansHorizontally =
            abs(overflowX - overflowY) > 1 ? overflowX > overflowY : imageSize.width >= imageSize.height
        let direction: CGFloat = reversePan ? -1 : 1
        let wave = reduceMotion ? 0 : sin(phase) * direction
        let maxHalfSpan = maxSineHalfSpan(for: viewport)
        let scale: CGFloat
        let offset: CGSize
        if pansHorizontally {
            scale = max(1, (viewport.width * 1.06) / max(1, baseWidth))
            let maxX = min(max(0, (baseWidth * scale - viewport.width) / 2), maxHalfSpan)
            offset = CGSize(width: -wave * maxX, height: 0)
        } else {
            scale = max(1, (viewport.height * 1.06) / max(1, baseHeight))
            let maxY = min(max(0, (baseHeight * scale - viewport.height) / 2), maxHalfSpan)
            offset = CGSize(width: 0, height: -wave * maxY)
        }
        return Self(
            baseSize: baseSize,
            scale: scale,
            scaleAnchor: .center,
            offset: offset,
            nameOffsetX: wave * nameTravel,
            nameY: viewport.height * 0.44
        )
    }

    private static func singleFaceFrame(
        focalPoint: CGPoint,
        baseSize: CGSize,
        viewport: CGSize,
        allowedBottom: CGFloat,
        phase: Double,
        nameTravel: CGFloat,
        reduceMotion: Bool
    ) -> Self {
        let baseWidth = baseSize.width
        let baseHeight = baseSize.height
        let maxEdgeDistance = max(1, max(viewport.width, viewport.height))
        let zoomDelta = min(maxSingleFaceZoomDelta, maxCosineSweepTravel(for: viewport) / maxEdgeDistance)
        let zoomProgress = reduceMotion ? 0 : (1 - cos(phase)) / 2
        let scale = 1 + zoomDelta * zoomProgress
        let anchor = UnitPoint(x: focalPoint.x, y: focalPoint.y)
        let x0 = (viewport.width - baseWidth) / 2
        let y0 = (viewport.height - baseHeight) / 2
        let anchorX = x0 + focalPoint.x * baseWidth
        let anchorY = y0 + focalPoint.y * baseHeight
        let scaledLeft = anchorX - focalPoint.x * baseWidth * scale
        let scaledTop = anchorY - focalPoint.y * baseHeight * scale
        let minDx = viewport.width - baseWidth * scale - scaledLeft
        let maxDx = -scaledLeft
        let minDy = allowedBottom - baseHeight * scale - scaledTop
        let maxDy = -scaledTop
        let dx = clamp(viewport.width * 0.5 - anchorX, min: minDx, max: maxDx)
        let dy = clamp(viewport.height * 0.34 - anchorY, min: minDy, max: maxDy)
        let faceScreenY = anchorY + dy
        let nameY = faceScreenY < viewport.height * 0.48 ? viewport.height * 0.56 : viewport.height * 0.18
        let nameOffsetX = reduceMotion ? 0 : sin(phase) * nameTravel
        return Self(
            baseSize: baseSize,
            scale: scale,
            scaleAnchor: anchor,
            offset: CGSize(width: dx, height: dy),
            nameOffsetX: nameOffsetX,
            nameY: nameY
        )
    }

    private static func selectMultiFaceWaypoints(
        targets: [CGSize],
        faces: [ArtistDetectedFace],
        importances: [CGFloat],
        maxTravel: CGFloat
    ) -> [CGSize] {
        guard targets.count > 1 else { return targets }

        var bestStart = 0
        var bestEnd = 0
        var bestImportance: CGFloat = -1
        var bestCount = 0
        var bestCenterProximity: CGFloat = -.infinity

        for start in 0..<targets.count {
            var length: CGFloat = 0
            var importanceSum: CGFloat = 0
            var centerDistanceSum: CGFloat = 0
            for end in start..<targets.count {
                if end > start {
                    length += distance(targets[end - 1], targets[end])
                }
                if length > maxTravel { break }
                importanceSum += importances[end]
                centerDistanceSum += hypot(faces[end].center.x - 0.5, faces[end].center.y - 0.5)
                let count = end - start + 1
                let centerProximity = -centerDistanceSum / CGFloat(count)
                let isBetter =
                    importanceSum > bestImportance + 1e-6
                    || (abs(importanceSum - bestImportance) <= 1e-6 && count > bestCount)
                    || (abs(importanceSum - bestImportance) <= 1e-6 && count == bestCount
                        && centerProximity > bestCenterProximity)
                if isBetter {
                    bestStart = start
                    bestEnd = end
                    bestImportance = importanceSum
                    bestCount = count
                    bestCenterProximity = centerProximity
                }
            }
        }

        if bestEnd > bestStart {
            return Array(targets[bestStart...bestEnd])
        }

        let anchorIndex = bestStart
        let leftCandidate = anchorIndex > 0 ? anchorIndex - 1 : nil
        let rightCandidate = anchorIndex + 1 < targets.count ? anchorIndex + 1 : nil
        let neighborIndex: Int?
        switch (leftCandidate, rightCandidate) {
        case (let l?, let r?):
            neighborIndex = importances[l] >= importances[r] ? l : r
        case (let l?, nil):
            neighborIndex = l
        case (nil, let r?):
            neighborIndex = r
        case (nil, nil):
            neighborIndex = nil
        }

        guard let neighborIndex else { return [targets[anchorIndex]] }
        let start = targets[anchorIndex]
        let neighbor = targets[neighborIndex]
        let span = distance(start, neighbor)
        guard span > 0 else { return [start] }
        let fraction = min(1, maxTravel / span)
        let cappedEnd = CGSize(
            width: start.width + (neighbor.width - start.width) * fraction,
            height: start.height + (neighbor.height - start.height) * fraction
        )
        return anchorIndex < neighborIndex ? [start, cappedEnd] : [cappedEnd, start]
    }

    private static func distance(_ lhs: CGSize, _ rhs: CGSize) -> CGFloat {
        hypot(rhs.width - lhs.width, rhs.height - lhs.height)
    }

    private static func samplePolyline(_ points: [CGSize], progress: CGFloat) -> CGSize {
        guard let first = points.first else { return .zero }
        guard points.count > 1 else { return first }
        var segmentLengths: [CGFloat] = []
        var totalLength: CGFloat = 0
        for index in 0..<(points.count - 1) {
            let length = distance(points[index], points[index + 1])
            segmentLengths.append(length)
            totalLength += length
        }
        guard totalLength > 0 else { return first }
        let targetDistance = clamp(progress, min: 0, max: 1) * totalLength
        var accumulated: CGFloat = 0
        for index in 0..<segmentLengths.count {
            let segmentLength = segmentLengths[index]
            if accumulated + segmentLength >= targetDistance || index == segmentLengths.count - 1 {
                let localProgress = segmentLength > 0 ? (targetDistance - accumulated) / segmentLength : 0
                let a = points[index]
                let b = points[index + 1]
                return CGSize(
                    width: a.width + (b.width - a.width) * localProgress,
                    height: a.height + (b.height - a.height) * localProgress
                )
            }
            accumulated += segmentLength
        }
        return points.last ?? first
    }

    private static func clamp(_ value: CGFloat, min lower: CGFloat, max upper: CGFloat) -> CGFloat {
        Swift.min(upper, Swift.max(lower, value))
    }
}

struct ArtistNameLayout: Equatable {
    static let targetWidthMultiplier: CGFloat = 1.38
    static let reduceMotionWidthFraction: CGFloat = 0.88
    static let minimumFontSize: CGFloat = 56
    static let minimumReduceMotionFontSize: CGFloat = 32
    static let maximumFontSizeWidthFraction: CGFloat = 0.44
    static let maximumFontSizeCap: CGFloat = 220
    static let maximumStackHeightFraction: CGFloat = 0.46
    static let traversalEdgeMargin: CGFloat = 16
    static let capGapRatio: CGFloat = 0.08
    private static let referenceFontSize: CGFloat = 100

    let lines: [String]
    let fontSize: CGFloat
    let maxLineWidth: CGFloat
    let lineSpacing: CGFloat
    let driftAmplitude: CGFloat

    static func compute(name: String, viewport: CGSize, reduceMotion: Bool) -> Self {
        let lines = name.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !lines.isEmpty, viewport.width > 0, viewport.height > 0 else {
            return Self(lines: [], fontSize: minimumFontSize, maxLineWidth: 0, lineSpacing: 0, driftAmplitude: 0)
        }

        let targetWidth = viewport.width * (reduceMotion ? reduceMotionWidthFraction : targetWidthMultiplier)
        let referenceWidth = maxWidth(of: lines, at: referenceFontSize)
        let minSize = reduceMotion ? minimumReduceMotionFontSize : minimumFontSize
        let widthCappedMax = min(maximumFontSizeCap, viewport.width * maximumFontSizeWidthFraction)
        let heightCappedMax =
            lines.count > 1
            ? (viewport.height * maximumStackHeightFraction) / (CGFloat(lines.count) * 0.78)
            : widthCappedMax
        let maxSize = max(minSize, min(widthCappedMax, heightCappedMax))

        var fontSize: CGFloat
        if referenceWidth > 0 {
            let scaled = referenceFontSize * (targetWidth / referenceWidth)
            fontSize = min(maxSize, max(minSize, scaled))
        } else {
            fontSize = minSize
        }

        var measuredWidth = maxWidth(of: lines, at: fontSize)
        if reduceMotion, measuredWidth > targetWidth, measuredWidth > 0 {
            fontSize = max(minimumReduceMotionFontSize, fontSize * (targetWidth / measuredWidth))
            measuredWidth = maxWidth(of: lines, at: fontSize)
        }

        let metrics = verticalMetrics(at: fontSize)
        let lineSpacing = -(metrics.lineHeight - metrics.capHeight) + fontSize * capGapRatio

        let maxAmplitude = ArtistBackdropFrame.maxSineHalfSpan(for: viewport)
        let driftAmplitude: CGFloat
        if reduceMotion {
            driftAmplitude = 0
        } else if measuredWidth > viewport.width {
            driftAmplitude = min((measuredWidth - viewport.width) / 2 + traversalEdgeMargin, maxAmplitude)
        } else {
            driftAmplitude = min(min(viewport.width * 0.12, max(0, (viewport.width - measuredWidth) / 2)), maxAmplitude)
        }

        return Self(
            lines: lines,
            fontSize: fontSize,
            maxLineWidth: measuredWidth,
            lineSpacing: lineSpacing,
            driftAmplitude: driftAmplitude
        )
    }

    private static func maxWidth(of lines: [String], at fontSize: CGFloat) -> CGFloat {
        #if canImport(UIKit)
        let font = UIFont.systemFont(ofSize: fontSize, weight: .black)
        #elseif canImport(AppKit)
        let font = NSFont.systemFont(ofSize: fontSize, weight: .black)
        #endif
        let attributes: [NSAttributedString.Key: Any] = [.font: font]
        return lines.reduce(0) { widest, line in
            max(widest, ceil((line as NSString).size(withAttributes: attributes).width))
        }
    }

    private static func verticalMetrics(at fontSize: CGFloat) -> (lineHeight: CGFloat, capHeight: CGFloat) {
        #if canImport(UIKit)
        let font = UIFont.systemFont(ofSize: fontSize, weight: .black)
        return (font.lineHeight, font.capHeight)
        #elseif canImport(AppKit)
        let font = NSFont.systemFont(ofSize: fontSize, weight: .black)
        return (ceil(font.ascender - font.descender + font.leading), font.capHeight)
        #endif
    }
}

struct NowPlayingArtistBackdrop<Fallback: View>: View {
    private struct Slide {
        let photo: NowPlayingArtistPhoto
        let startedAt: TimeInterval
        let reversePan: Bool
    }

    let viewModel: NowPlayingViewModel
    let animates: Bool
    let reduceMotion: Bool
    let wash: Color
    @ViewBuilder let fallback: Fallback
    @Environment(DependencyContainer.self) private var dependencies
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.nowPlayingArtistPhoto) private var photo
    @Environment(\.nowPlayingArtistSlideshow) private var slideshow
    @Environment(\.nowPlayingAccentColor) private var nowPlayingAccentColor
    @State private var clock = NowPlayingBackdropClock()
    @State private var activeSlide: Slide?
    @State private var outgoingSlide: Slide?
    @State private var slideOpacity: Double = 1
    @State private var slideGeneration = 0
    @State private var advanceRequestedKey: String?

    var body: some View {
        let isRunning = animates && activeSlide != nil
        let usesFade = reduceTransparency || dependencies.powerStateMonitor.isLowPowerMode
        ZStack {
            ZStack {
                wash
                fallback
                GeometryReader { geometry in
                    TimelineView(.animation(minimumInterval: 1.0 / 15, paused: !isRunning)) { context in
                        let time = clock.time(at: context.date, isRunning: isRunning)
                        let shouldAdvance =
                            isRunning && !reduceMotion
                            && activeSlide?.photo.hasNextSlide == true
                            && time - (activeSlide?.startedAt ?? 0) >= ArtistBackdropFrame.sweepDuration
                            && advanceRequestedKey != activeSlide?.photo.cacheKey
                        ZStack {
                            if let activeSlide {
                                artistArtwork(
                                    active: activeSlide,
                                    outgoing: outgoingSlide,
                                    size: geometry.size,
                                    time: time,
                                    allowsMirroredBottomExtension: !usesFade
                                )
                                .transition(.opacity)
                            }
                        }
                        .frame(width: geometry.size.width, height: geometry.size.height)
                        .clipped()
                        .onChange(of: time, initial: true) { _, time in
                            clock.recordFrame(at: time)
                        }
                        .onChange(of: shouldAdvance) { _, shouldAdvance in
                            guard shouldAdvance, let key = activeSlide?.photo.cacheKey else { return }
                            advanceRequestedKey = key
                            slideshow?.advance()
                        }
                    }
                }
            }
            .modifier(NowPlayingDrawerBlur(viewModel: viewModel, isActive: !reduceTransparency && activeSlide != nil))

            lowerBackdropScrim(usesFade: usesFade)
                .opacity(activeSlide != nil ? 1 : 0)
        }
        .animation(reduceMotion ? nil : .nowPlayingArtistPhoto, value: activeSlide != nil)
        .onChange(of: isRunning, initial: true) { _, isRunning in
            clock.setRunning(isRunning)
        }
        .onChange(of: photo?.cacheKey, initial: true) {
            syncPhoto(isRunning: animates && photo != nil)
        }
        .onChange(of: photo?.hasNextSlide) {
            guard let photo, let current = activeSlide, current.photo.cacheKey == photo.cacheKey else { return }
            activeSlide = Slide(photo: photo, startedAt: current.startedAt, reversePan: current.reversePan)
        }
    }

    private func syncPhoto(isRunning: Bool) {
        guard let photo else {
            slideGeneration &+= 1
            outgoingSlide = nil
            activeSlide = nil
            slideOpacity = 1
            advanceRequestedKey = nil
            clock.reset(isRunning: false)
            return
        }
        if let current = activeSlide {
            if current.photo.reference == photo.reference, current.photo.cacheKey == photo.cacheKey {
                activeSlide = Slide(photo: photo, startedAt: current.startedAt, reversePan: current.reversePan)
                return
            }
            let sameArtist = current.photo.reference == photo.reference
            slideGeneration &+= 1
            let generation = slideGeneration
            let startTime = clock.currentTime
            advanceRequestedKey = nil
            withTransaction(Transaction(animation: nil)) {
                outgoingSlide = current
                activeSlide = Slide(
                    photo: photo,
                    startedAt: startTime,
                    reversePan: sameArtist ? !current.reversePan : false
                )
                slideOpacity = 0
            }
            withAnimation(
                reduceMotion ? nil : (sameArtist ? .nowPlayingArtistSlide : .nowPlayingArtistPhoto),
                completionCriteria: .logicallyComplete
            ) {
                slideOpacity = 1
            } completion: {
                if slideGeneration == generation {
                    outgoingSlide = nil
                }
            }
            return
        }
        slideGeneration &+= 1
        outgoingSlide = nil
        activeSlide = Slide(photo: photo, startedAt: 0, reversePan: false)
        slideOpacity = 1
        advanceRequestedKey = nil
        clock.reset(isRunning: isRunning)
    }

    private var artistNameColor: Color {
        nowPlayingAccentColor.opacity(0.60)
    }

    @ViewBuilder
    private func artistArtwork(
        active: Slide,
        outgoing: Slide?,
        size: CGSize,
        time: TimeInterval,
        allowsMirroredBottomExtension: Bool
    ) -> some View {
        if let outgoing, outgoing.photo.reference != active.photo.reference {
            ZStack {
                artistLayer(
                    slide: outgoing,
                    size: size,
                    time: time,
                    allowsMirroredBottomExtension: allowsMirroredBottomExtension
                )
                artistLayer(
                    slide: active,
                    size: size,
                    time: time,
                    allowsMirroredBottomExtension: allowsMirroredBottomExtension
                )
                .opacity(slideOpacity)
            }
        } else {
            let activeFrame = slideFrame(
                for: active,
                size: size,
                time: time,
                allowsMirroredBottomExtension: allowsMirroredBottomExtension
            )
            ZStack {
                slideLayer(
                    active: active,
                    activeFrame: activeFrame,
                    outgoing: outgoing,
                    size: size,
                    time: time,
                    allowsMirroredBottomExtension: allowsMirroredBottomExtension
                )
                artistNameOverlay(name: active.photo.name, nameY: activeFrame.nameY, size: size, time: time)
            }
        }
    }

    private func artistLayer(
        slide: Slide,
        size: CGSize,
        time: TimeInterval,
        allowsMirroredBottomExtension: Bool
    ) -> some View {
        let frame = slideFrame(
            for: slide,
            size: size,
            time: time,
            allowsMirroredBottomExtension: allowsMirroredBottomExtension
        )
        return ZStack {
            positionedImage(
                slide.photo,
                viewport: size,
                frame: frame,
                allowsMirroredBottomExtension: allowsMirroredBottomExtension
            )
            artistNameOverlay(
                name: slide.photo.name,
                nameY: frame.nameY,
                size: size,
                time: max(0, time - slide.startedAt)
            )
        }
    }

    private func artistNameOverlay(name: String, nameY: CGFloat, size: CGSize, time: TimeInterval) -> some View {
        let layout = ArtistNameLayout.compute(name: name, viewport: size, reduceMotion: reduceMotion)
        let phase = time * .pi / ArtistBackdropFrame.sweepDuration
        let nameOffsetX = reduceMotion ? 0 : -cos(phase) * layout.driftAmplitude
        return VStack(spacing: layout.lineSpacing) {
            ForEach(Array(layout.lines.enumerated()), id: \.offset) { _, word in
                Text(verbatim: word)
                    .font(.system(size: layout.fontSize, weight: .black))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: true)
            }
        }
        .foregroundStyle(artistNameColor)
        .blendMode(.overlay)
        .offset(x: nameOffsetX)
        .position(x: size.width / 2, y: nameY)
        .animation(reduceMotion ? nil : .nowPlayingArtistSlide, value: nameY)
    }

    private func lowerBackdropScrim(usesFade: Bool) -> some View {
        ZStack {
            if !usesFade {
                Rectangle()
                    .fill(.ultraThinMaterial)
                    .mask { NowPlayingLowerBackdropMask() }
            }
            LinearGradient(
                stops: [
                    .init(color: wash.opacity(0.30), location: 0),
                    .init(color: .clear, location: 0.14),
                    .init(color: .clear, location: 0.36),
                    .init(color: wash.opacity(usesFade ? 0.72 : 0.56), location: 0.56),
                    .init(color: wash.opacity(usesFade ? 0.90 : 0.78), location: 0.76),
                    .init(color: wash.opacity(usesFade ? 0.94 : 0.84), location: 1),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        }
    }

    private func slideLayer(
        active: Slide,
        activeFrame: ArtistBackdropFrame,
        outgoing: Slide?,
        size: CGSize,
        time: TimeInterval,
        allowsMirroredBottomExtension: Bool
    ) -> some View {
        ZStack {
            if let outgoing {
                positionedImage(
                    outgoing.photo,
                    viewport: size,
                    frame: slideFrame(
                        for: outgoing,
                        size: size,
                        time: time,
                        allowsMirroredBottomExtension: allowsMirroredBottomExtension
                    ),
                    allowsMirroredBottomExtension: allowsMirroredBottomExtension
                )
            }
            positionedImage(
                active.photo,
                viewport: size,
                frame: activeFrame,
                allowsMirroredBottomExtension: allowsMirroredBottomExtension
            )
            .opacity(outgoing != nil ? slideOpacity : 1)
        }
    }

    private func slideFrame(
        for slide: Slide,
        size: CGSize,
        time: TimeInterval,
        allowsMirroredBottomExtension: Bool
    ) -> ArtistBackdropFrame {
        ArtistBackdropFrame.compute(
            imageSize: slide.photo.image.size,
            viewport: size,
            faces: slide.photo.faces,
            time: max(0, time - slide.startedAt),
            reduceMotion: reduceMotion,
            reversePan: slide.reversePan,
            allowsMirroredBottomExtension: allowsMirroredBottomExtension
        )
    }

    private func positionedImage(
        _ photo: NowPlayingArtistPhoto,
        viewport: CGSize,
        frame: ArtistBackdropFrame,
        allowsMirroredBottomExtension: Bool
    ) -> some View {
        ZStack(alignment: .top) {
            ResolvedArtworkImageView(image: photo.image)
                .frame(width: frame.baseSize.width, height: frame.baseSize.height)
            if allowsMirroredBottomExtension {
                ResolvedArtworkImageView(image: photo.image)
                    .frame(width: frame.baseSize.width, height: frame.baseSize.height)
                    .scaleEffect(x: 1, y: -1)
                    .offset(y: frame.baseSize.height - 0.5)
            }
        }
        .frame(width: frame.baseSize.width, height: frame.baseSize.height, alignment: .top)
        .scaleEffect(frame.scale, anchor: frame.scaleAnchor)
        .offset(frame.offset)
        .frame(width: viewport.width, height: viewport.height)
        .clipped()
    }
}

private struct NowPlayingDrawerBlur: ViewModifier {
    let viewModel: NowPlayingViewModel
    let isActive: Bool

    func body(content: Content) -> some View {
        content.blur(radius: isActive ? 50 * max(0, viewModel.drawerProgress) : 0, opaque: true)
    }
}

struct NowPlayingLowerBackdropMask: View {
    var body: some View {
        LinearGradient(
            stops: [
                .init(color: .clear, location: 0.42),
                .init(color: .black, location: 0.78),
            ],
            startPoint: .top,
            endPoint: .bottom
        )
    }
}
#endif
