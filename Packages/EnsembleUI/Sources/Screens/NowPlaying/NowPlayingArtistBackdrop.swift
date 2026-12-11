#if !os(tvOS)
import EnsembleCore
import SwiftUI
import Vision

struct NowPlayingArtistPhoto {
    let reference: NowPlayingViewModel.ArtistBackdropReference
    let name: String
    let image: PlatformImage
    let focalPoint: CGPoint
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
        let point: CGPoint
        init(_ point: CGPoint) { self.point = point }
    }

    static let defaultPoint = CGPoint(x: 0.5, y: 0.2)
    private static let cache: NSCache<NSString, CachedFocus> = {
        let cache = NSCache<NSString, CachedFocus>()
        cache.countLimit = 12
        return cache
    }()

    static func cachedPoint(forKey key: String) -> CGPoint? {
        cache.object(forKey: key as NSString)?.point
    }

    static func resolve(_ image: PlatformImage, key: String) async -> CGPoint {
        let cacheKey = key as NSString
        if let cached = cache.object(forKey: cacheKey) { return cached.point }
        guard !Task.isCancelled else { return defaultPoint }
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
        guard let pixels else { return defaultPoint }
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
        guard !Task.isCancelled else { return defaultPoint }
        let focalPoint = face.map { CGPoint(x: $0.midX, y: 1 - $0.midY) } ?? defaultPoint
        cache.setObject(CachedFocus(focalPoint), forKey: cacheKey)
        return focalPoint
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
        ZStack {
            fallback
            GeometryReader { geometry in
                TimelineView(.animation(minimumInterval: 1.0 / 15, paused: !isRunning)) { context in
                    let time = clock.time(at: context.date, isRunning: isRunning)
                    let progress = reduceMotion ? 0.5 : (1 - cos(time * .pi / 48)) / 2
                    ZStack {
                        if let photo {
                            artistArtwork(photo, size: geometry.size, progress: progress)
                                .id(ObjectIdentifier(photo.image))
                                .transition(.opacity)
                        }
                    }
                    .frame(width: geometry.size.width, height: geometry.size.height)
                    .clipped()
                    .animation(
                        reduceMotion ? nil : .nowPlayingArtistPhoto, value: photo.map { ObjectIdentifier($0.image) }
                    )
                    .onChange(of: time, initial: true) { _, time in
                        clock.recordFrame(at: time)
                    }
                }
            }
        }
        .onChange(of: isRunning, initial: true) { _, isRunning in
            clock.setRunning(isRunning)
        }
    }

    private func artistArtwork(_ photo: NowPlayingArtistPhoto, size: CGSize, progress: Double) -> some View {
        let image = positionedImage(photo, viewport: size, progress: progress)
        let usesFade = reduceTransparency || dependencies.powerStateMonitor.isLowPowerMode
        return ZStack {
            image
            if !usesFade {
                image.blur(radius: 30, opaque: true)
                    .mask { NowPlayingLowerBackdropMask() }
            }
            wash.opacity(usesFade ? 0.92 : 0.38)
                .mask { NowPlayingLowerBackdropMask() }

            RadialGradient(
                colors: [wash.opacity(0.08), wash.opacity(0.30)],
                center: .center,
                startRadius: 0,
                endRadius: max(size.width, size.height) * 0.72
            )
            Text(verbatim: photo.name)
                .font(.system(size: min(size.width * 0.26, size.height * 0.27), weight: .black))
                .lineLimit(2)
                .minimumScaleFactor(0.3)
                .multilineTextAlignment(.center)
                .foregroundStyle((usesDarkPresentation ? Color.white : Color.black).opacity(0.32))
                .padding(.horizontal, 16)
        }
    }

    private func positionedImage(_ photo: NowPlayingArtistPhoto, viewport: CGSize, progress: Double) -> some View {
        let original = photo.image.size
        let fill = max(viewport.width / max(1, original.width), viewport.height / max(1, original.height))
        let scale = fill * (1.08 + 0.12 * progress)
        let width = max(viewport.width, scale * original.width)
        let height = max(viewport.height, scale * original.height)
        let left = viewport.width * (0.5 + (progress - 0.5) * 0.06) - photo.focalPoint.x * width
        let top = viewport.height * (0.34 + (0.5 - progress) * 0.04) - photo.focalPoint.y * height
        return ResolvedArtworkImageView(image: photo.image)
            .frame(width: width, height: height)
            .position(
                x: width / 2 + max(viewport.width - width, min(left, 0)),
                y: height / 2 + max(viewport.height - height, min(top, 0))
            )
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
