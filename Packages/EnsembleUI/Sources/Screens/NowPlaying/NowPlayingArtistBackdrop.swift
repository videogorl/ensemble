#if !os(tvOS)
import EnsembleCore
import SwiftUI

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
    static let nowPlayingArtistSlide = Self.easeInOut(duration: ArtistBackdropFrame.crossfadeDuration)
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
        let updateAdvanceAction = {
            slideshowController.onAdvance = {
                guard let reference else { return }
                advanceSlide(for: reference)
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
            .onChange(of: reference, initial: true, updateAdvanceAction)
            .onChange(of: reduceMotion) {
                updateAdvanceAction()
                guard let reference else { return }
                if reduceMotion {
                    preloadTask?.cancel()
                    preloadTask = nil
                    nextPhoto = nil
                    nextIndex = nil
                    updateHasNextSlide(false)
                } else if photo?.reference == reference, nextPhoto == nil, items.count > 1 {
                    schedulePreloadNext(for: reference)
                }
            }
            .onAppear(perform: updateAdvanceAction)
            .onDisappear {
                slideshowController.onAdvance = nil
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
        let first = await Self.firstPhoto(
            for: reference,
            viewModel: viewModel,
            artworkCacheRevision: artworkCacheRevision
        )
        guard !Task.isCancelled, viewModel.artistBackdropReference == reference,
            dependencies.libraryChanges.artworkCacheRevision == artworkCacheRevision
        else { return }
        guard let first else {
            photo = nil
            return
        }

        artistName = first.name
        photo = first
        if let fingerprint = await ArtistPhotoFocus.resolveAnalysis(first.image, key: first.cacheKey).fingerprint {
            acceptedFingerprints[first.cacheKey] = fingerprint
        }
        guard !Task.isCancelled, viewModel.artistBackdropReference == reference,
            let backdrop = await viewModel.artistBackdrop(for: reference),
            !Task.isCancelled, viewModel.artistBackdropReference == reference
        else { return }
        items = Array(backdrop.items.prefix(Self.maxSlideshowPhotos))
        currentIndex = items.firstIndex(where: { $0.cacheKey == first.cacheKey }) ?? -1

        guard !reduceMotion else { return }
        let expanded = await viewModel.artistBackdropSlideshowItems(
            for: reference,
            existing: backdrop,
            limit: Self.maxSlideshowPhotos
        )
        guard !Task.isCancelled, viewModel.artistBackdropReference == reference else { return }
        items = Array(expanded.prefix(Self.maxSlideshowPhotos))
        currentIndex = items.firstIndex(where: { $0.cacheKey == first.cacheKey }) ?? -1
        if items.count > 1 || (currentIndex < 0 && !items.isEmpty) {
            schedulePreloadNext(for: reference)
        }
    }

    @MainActor static func firstPhoto(
        for reference: NowPlayingViewModel.ArtistBackdropReference,
        viewModel: NowPlayingViewModel,
        artworkCacheRevision: UInt64
    ) async -> NowPlayingArtistPhoto? {
        if let last = lastFirstPhoto, last.photo.reference == reference,
            last.artworkCacheRevision == artworkCacheRevision
        {
            return last.photo
        }
        let backdrop = await viewModel.artistBackdrop(for: reference)
        if let backdrop {
            let candidates = backdrop.items.prefix(maxSlideshowPhotos)
            for item in candidates {
                guard !Task.isCancelled, viewModel.artistBackdropReference == reference else { return nil }
                guard let image = await viewModel.image(for: item), !Task.isCancelled,
                    candidates.count == 1 || ArtistPhotoFocus.isUsablePhoto(image)
                else { continue }
                let analysis = await ArtistPhotoFocus.resolveAnalysis(
                    image, key: item.cacheKey, includeFingerprint: false)
                let photo = NowPlayingArtistPhoto(
                    reference: reference,
                    cacheKey: item.cacheKey,
                    name: backdrop.name,
                    image: image,
                    faces: analysis.faces,
                    hasNextSlide: false
                )
                lastFirstPhoto = (photo, artworkCacheRevision)
                return photo
            }
        }
        guard !Task.isCancelled else { return nil }
        EnsembleLogger.info(
            "[NowPlayingArtist] No artist photo loaded artist=\"\(backdrop?.name ?? "unresolved")\" candidates=\(backdrop?.items.count ?? 0)"
        )
        return nil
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

struct NowPlayingArtistPhotoWarmer: ViewModifier {
    let viewModel: NowPlayingViewModel
    @Environment(DependencyContainer.self) private var dependencies

    func body(content: Content) -> some View {
        let reference =
            dependencies.settingsManager.nowPlayingBackdropMode == .artist ? viewModel.artistBackdropReference : nil
        content.task(id: reference) {
            guard let reference else { return }
            _ = await NowPlayingArtistPhotoLoader.firstPhoto(
                for: reference,
                viewModel: viewModel,
                artworkCacheRevision: dependencies.libraryChanges.artworkCacheRevision
            )
        }
    }
}

enum NowPlayingArtistBackdropAdvance: Equatable {
    case nextSlide(cacheKey: String)
    case replayFace(startFaceOffset: Int)

    static func action(
        hasNextSlide: Bool,
        cacheKey: String,
        faceCount: Int,
        currentFaceOffset: Int,
        startedAt: TimeInterval,
        time: TimeInterval,
        advanceRequestedKey: String?,
        randomStep: (Range<Int>) -> Int = { Int.random(in: $0) }
    ) -> Self? {
        guard time - startedAt >= ArtistBackdropFrame.sweepDuration,
            advanceRequestedKey != cacheKey
        else { return nil }
        if hasNextSlide {
            return .nextSlide(cacheKey: cacheKey)
        }
        guard faceCount > 1 else { return nil }
        return .replayFace(startFaceOffset: currentFaceOffset + randomStep(1..<faceCount))
    }
}

struct NowPlayingArtistBackdrop<Fallback: View>: View {
    private struct Slide {
        var photo: NowPlayingArtistPhoto
        let startedAt: TimeInterval
        let reversePan: Bool
        let startFaceOffset: Int

        var canAdvance: Bool { photo.hasNextSlide || photo.faces.count > 1 }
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
                            && activeSlide?.canAdvance == true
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
                            guard shouldAdvance, let current = activeSlide else { return }
                            switch NowPlayingArtistBackdropAdvance.action(
                                hasNextSlide: current.photo.hasNextSlide,
                                cacheKey: current.photo.cacheKey,
                                faceCount: current.photo.faces.count,
                                currentFaceOffset: current.startFaceOffset,
                                startedAt: current.startedAt,
                                time: time,
                                advanceRequestedKey: advanceRequestedKey
                            ) {
                            case let .nextSlide(cacheKey):
                                advanceRequestedKey = cacheKey
                                slideshow?.advance()
                            case let .replayFace(startFaceOffset):
                                crossfade(from: current, to: current.photo, startFaceOffset: startFaceOffset)
                            case nil:
                                break
                            }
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
            guard let photo, activeSlide?.photo.cacheKey == photo.cacheKey else { return }
            activeSlide?.photo = photo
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
                activeSlide?.photo = photo
            } else {
                crossfade(from: current, to: photo, startFaceOffset: Int.random(in: 0..<max(1, photo.faces.count)))
            }
            return
        }
        slideGeneration &+= 1
        outgoingSlide = nil
        activeSlide = Slide(
            photo: photo,
            startedAt: 0,
            reversePan: false,
            startFaceOffset: Int.random(in: 0..<max(1, photo.faces.count))
        )
        slideOpacity = 1
        advanceRequestedKey = nil
        clock.reset(isRunning: isRunning)
    }

    private func crossfade(from current: Slide, to photo: NowPlayingArtistPhoto, startFaceOffset: Int) {
        let sameArtist = current.photo.reference == photo.reference
        slideGeneration &+= 1
        let generation = slideGeneration
        let startTime = clock.currentTime
        withTransaction(Transaction(animation: nil)) {
            advanceRequestedKey = nil
            outgoingSlide = current
            activeSlide = Slide(
                photo: photo,
                startedAt: startTime,
                reversePan: sameArtist ? !current.reversePan : false,
                startFaceOffset: startFaceOffset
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
                time: time
            )
        }
    }

    private func artistNameOverlay(name: String, nameY: CGFloat, size: CGSize, time: TimeInterval) -> some View {
        let layout = ArtistNameLayout.compute(name: name, viewport: size, reduceMotion: reduceMotion)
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
        .offset(x: layout.horizontalOffset(at: time, reduceMotion: reduceMotion))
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
                stops: ArtistBackdropScrim.stops(usesFade: usesFade).map { stop in
                    .init(color: stop.opacity == 0 ? .clear : wash.opacity(stop.opacity), location: stop.location)
                },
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
            startFaceOffset: slide.startFaceOffset,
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
        .scaleEffect(frame.scale, anchor: UnitPoint(x: frame.scaleAnchor.x, y: frame.scaleAnchor.y))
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
                .init(color: .clear, location: ArtistBackdropScrim.blurStart),
                .init(color: .black, location: ArtistBackdropScrim.blurEnd),
            ],
            startPoint: .top,
            endPoint: .bottom
        )
    }
}
#endif
