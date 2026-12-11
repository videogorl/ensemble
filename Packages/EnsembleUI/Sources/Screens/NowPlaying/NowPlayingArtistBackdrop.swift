#if !os(tvOS)
import EnsembleCore
import SwiftUI
import Vision

struct NowPlayingArtistPhoto {
    let reference: NowPlayingViewModel.ArtistBackdropReference
    let name: String
    let image: PlatformImage
    let focalPoint: CGPoint?
}

extension EnvironmentValues {
    @Entry var nowPlayingArtistPhoto: NowPlayingArtistPhoto? = nil
}

extension Animation {
    static let nowPlayingArtistPhoto = Self.easeInOut(duration: 0.7)
}

struct NowPlayingArtistPhotoLoader: ViewModifier {
    let viewModel: NowPlayingViewModel
    @Environment(DependencyContainer.self) private var dependencies
    @Environment(\.nowPlayingUsesBackdropPicker) private var usesBackdropPicker
    @State private var photo: NowPlayingArtistPhoto?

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
        content
            .environment(\.nowPlayingArtistPhoto, reference == nil ? nil : photo)
            .task(id: reference) {
                guard let reference else {
                    photo = nil
                    return
                }
                let changes = dependencies.libraryChanges.events([.artworkServersAvailable, .artworkCachesCleared])
                await loadPhoto(for: reference)
                for await change in changes where photo?.reference != reference || change == .artworkCachesCleared {
                    await loadPhoto(for: reference)
                }
            }
    }

    private func loadPhoto(for reference: NowPlayingViewModel.ArtistBackdropReference) async {
        guard !Task.isCancelled else { return }
        var resolved: NowPlayingArtistPhoto?
        if let backdrop = await viewModel.artistBackdrop(for: reference), !Task.isCancelled,
            let image = await viewModel.image(for: backdrop), !Task.isCancelled
        {
            let focalPoint = await ArtistPhotoFocus.resolve(image, key: backdrop.cacheKey)
            resolved = NowPlayingArtistPhoto(
                reference: reference, name: backdrop.name, image: image, focalPoint: focalPoint)
        }
        guard !Task.isCancelled, viewModel.artistBackdropReference == reference else { return }
        photo = resolved
    }
}

@MainActor
enum ArtistPhotoFocus {
    private final class CachedFocus {
        let point: CGPoint?
        init(_ point: CGPoint?) { self.point = point }
    }

    private static let cache: NSCache<NSString, CachedFocus> = {
        let cache = NSCache<NSString, CachedFocus>()
        cache.countLimit = 12
        return cache
    }()

    static func cachedPoint(forKey key: String) -> CGPoint? {
        cache.object(forKey: key as NSString)?.point
    }

    static func hasCachedEntry(forKey key: String) -> Bool {
        cache.object(forKey: key as NSString) != nil
    }

    static func resolve(_ image: PlatformImage, key: String) async -> CGPoint? {
        let cacheKey = key as NSString
        if let cached = cache.object(forKey: cacheKey) { return cached.point }
        guard !Task.isCancelled else { return nil }
        #if os(macOS)
        let pixels = image.cgImage(forProposedRect: nil, context: nil, hints: nil)
        let orientation = CGImagePropertyOrientation.up
        #else
        let pixels = image.cgImage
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
        #endif
        guard let pixels else { return nil }
        let request = VNDetectFaceRectanglesRequest()
        let task = Task.detached(priority: .userInitiated) { () -> CGRect? in
            guard !Task.isCancelled else { return nil }
            do {
                try VNImageRequestHandler(cgImage: pixels, orientation: orientation).perform([request])
            } catch {
                return nil
            }
            return request.results?.map(\.boundingBox).max { $0.width * $0.height < $1.width * $1.height }
        }
        let face = await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
            request.cancel()
        }
        guard !Task.isCancelled else { return nil }
        let focalPoint = face.map { CGPoint(x: $0.midX, y: 1 - $0.midY) }
        cache.setObject(CachedFocus(focalPoint), forKey: cacheKey)
        return focalPoint
    }
}

struct ArtistBackdropFrame: Equatable {
    let baseSize: CGSize
    let scale: CGFloat
    let offset: CGSize
    let nameOffsetX: CGFloat
    let nameY: CGFloat

    static let sweepDuration: TimeInterval = 24

    static func compute(
        imageSize: CGSize,
        viewport: CGSize,
        focalPoint: CGPoint?,
        time: TimeInterval,
        reduceMotion: Bool
    ) -> Self {
        let fill = max(viewport.width / max(1, imageSize.width), viewport.height / max(1, imageSize.height))
        let baseWidth = max(viewport.width, imageSize.width * fill)
        let baseHeight = max(viewport.height, imageSize.height * fill)
        let baseSize = CGSize(width: baseWidth, height: baseHeight)
        let phase = time * .pi / sweepDuration
        let nameTravel = viewport.width * 0.22

        if let focalPoint {
            let zoomProgress = reduceMotion ? 0 : (1 - cos(phase)) / 2
            let scale = 1 + 0.24 * zoomProgress
            let width = baseWidth * scale
            let height = baseHeight * scale
            let maxX = max(0, (width - viewport.width) / 2)
            let maxY = max(0, (height - viewport.height) / 2)
            let dx = clamp(-(focalPoint.x - 0.5) * width, min: -maxX, max: maxX)
            let dy = clamp(viewport.height * -0.16 - (focalPoint.y - 0.5) * height, min: -maxY, max: maxY)
            let faceScreenY = viewport.height / 2 + dy + (focalPoint.y - 0.5) * height
            let nameY = faceScreenY < viewport.height * 0.48 ? viewport.height * 0.56 : viewport.height * 0.18
            let nameOffsetX = reduceMotion ? 0 : sin(phase) * nameTravel
            return Self(
                baseSize: baseSize,
                scale: scale,
                offset: CGSize(width: dx, height: dy),
                nameOffsetX: nameOffsetX,
                nameY: nameY
            )
        }

        let overflowX = baseWidth - viewport.width
        let overflowY = baseHeight - viewport.height
        let pansHorizontally =
            abs(overflowX - overflowY) > 1 ? overflowX > overflowY : imageSize.width >= imageSize.height
        let wave = reduceMotion ? 0 : sin(phase)
        let scale: CGFloat
        let offset: CGSize
        if pansHorizontally {
            scale = max(1, (viewport.width * 1.14) / max(1, baseWidth))
            let maxX = max(0, (baseWidth * scale - viewport.width) / 2)
            offset = CGSize(width: -wave * maxX, height: 0)
        } else {
            scale = max(1, (viewport.height * 1.14) / max(1, baseHeight))
            let maxY = max(0, (baseHeight * scale - viewport.height) / 2)
            offset = CGSize(width: 0, height: -wave * maxY)
        }
        return Self(
            baseSize: baseSize,
            scale: scale,
            offset: offset,
            nameOffsetX: wave * nameTravel,
            nameY: viewport.height * 0.44
        )
    }

    private static func clamp(_ value: CGFloat, min lower: CGFloat, max upper: CGFloat) -> CGFloat {
        Swift.min(upper, Swift.max(lower, value))
    }
}

struct NowPlayingArtistBackdrop<Fallback: View>: View {
    let animates: Bool
    let reduceMotion: Bool
    let usesDarkPresentation: Bool
    let wash: Color
    @ViewBuilder let fallback: Fallback
    @Environment(DependencyContainer.self) private var dependencies
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.nowPlayingArtistPhoto) private var photo
    @State private var clock = NowPlayingBackdropClock()

    var body: some View {
        let isRunning = animates && photo != nil
        let photoID = photo.map { ObjectIdentifier($0.image) }
        ZStack {
            fallback
            GeometryReader { geometry in
                TimelineView(.animation(minimumInterval: 1.0 / 60, paused: !isRunning)) { context in
                    let time = clock.time(at: context.date, isRunning: isRunning)
                    ZStack {
                        if let photo {
                            artistArtwork(photo, size: geometry.size, time: time)
                                .id(ObjectIdentifier(photo.image))
                                .transition(.opacity)
                        }
                    }
                    .frame(width: geometry.size.width, height: geometry.size.height)
                    .clipped()
                    .animation(reduceMotion ? nil : .nowPlayingArtistPhoto, value: photoID)
                    .onChange(of: time, initial: true) { _, time in
                        clock.recordFrame(at: time)
                    }
                }
            }
        }
        .onChange(of: isRunning, initial: true) { _, isRunning in
            clock.setRunning(isRunning)
        }
        .onChange(of: photoID) {
            clock.reset(isRunning: isRunning)
        }
    }

    private func artistArtwork(_ photo: NowPlayingArtistPhoto, size: CGSize, time: TimeInterval) -> some View {
        let frame = ArtistBackdropFrame.compute(
            imageSize: photo.image.size,
            viewport: size,
            focalPoint: photo.focalPoint,
            time: time,
            reduceMotion: reduceMotion
        )
        let image = positionedImage(photo, viewport: size, frame: frame)
        let usesFade = reduceTransparency || dependencies.powerStateMonitor.isLowPowerMode
        return ZStack {
            image
            Text(verbatim: photo.name)
                .font(.system(size: max(size.width * 0.42, size.height * 0.24), weight: .black))
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .foregroundStyle((usesDarkPresentation ? Color.white : Color.black).opacity(0.24))
                .offset(x: frame.nameOffsetX)
                .position(x: size.width / 2, y: frame.nameY)
            if !usesFade {
                image.blur(radius: 30, opaque: true)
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

    private func positionedImage(
        _ photo: NowPlayingArtistPhoto, viewport: CGSize, frame: ArtistBackdropFrame
    ) -> some View {
        ResolvedArtworkImageView(image: photo.image)
            .frame(width: frame.baseSize.width, height: frame.baseSize.height)
            .scaleEffect(frame.scale)
            .offset(frame.offset)
            .frame(width: viewport.width, height: viewport.height)
            .clipped()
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
