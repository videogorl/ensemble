#if !os(tvOS)
import EnsembleCore
import SwiftUI

public struct NowPlayingSheetView: View {
    let viewModel: NowPlayingViewModel
    private let dismissAction: (() -> Void)?
    @Environment(\.nowPlayingPresentationMotion) private var motion
    @Environment(\.nowPlayingCoverInsets) private var coverInsets

    public init(viewModel: NowPlayingViewModel, dismissAction: (() -> Void)? = nil) {
        self.viewModel = viewModel
        self.dismissAction = dismissAction
    }

    public var body: some View {
        ZStack {
            NowPlayingBackdrop(
                viewModel: viewModel,
                consumer: .nowPlayingSheet,
                activeContentMaxWidth: nowPlayingSheetAuroraActiveContentMaxWidth,
                forceDarkPresentation: false
            )
            .nowPlayingAccentScope()
            .opacity(motion?.backdropOpacity ?? 1)

            #if os(iOS)
            Color.clear
                .contentShape(Rectangle())
                .modifier(NowPlayingDismissDrag())
                .accessibilityHidden(true)
                .allowsHitTesting(motion?.isVisible == true)
            #endif

            NowPlayingContent(viewModel: viewModel, dismissAction: dismissAction)
                .padding(coverInsets)
        }
        .modifier(NowPlayingArtistPhotoLoader(viewModel: viewModel))
        .modifier(NowPlayingAccent(artwork: viewModel.artworkProjection, playback: viewModel.playbackProjection))
        #if os(iOS)
        .statusBarHidden(true)
        #endif
    }

    private var nowPlayingSheetAuroraActiveContentMaxWidth: CGFloat? {
        #if os(iOS)
        return nil
        #else
        return EnsembleScaffold.NowPlaying.auroraActiveContentMaxWidth
        #endif
    }
}

enum NowPlayingCoverSpace: Hashable {
    case presentation
}

struct NowPlayingPresentationMotion {
    let source: CGRect?
    let isVisible: Bool
    let progress: CGFloat
    let surfaceTravel: CGFloat

    var backdropOpacity: Double {
        surfaceTravel == 0 ? progress : min(1, progress / 0.7)
    }

    var controlsOpacity: Double {
        surfaceTravel == 0 ? progress : min(1, max(0, (progress - 0.18) / 0.67))
    }
}

extension EnvironmentValues {
    @Entry var isNowPlayingCoverRequested = false
    @Entry var nowPlayingPresentationMotion: NowPlayingPresentationMotion? = nil
    @Entry var nowPlayingCoverInsets = EdgeInsets()
}

extension View {
    func nowPlayingPresentationControls() -> some View {
        modifier(NowPlayingPresentationControls())
    }
}

private struct NowPlayingPresentationControls: ViewModifier {
    @Environment(\.nowPlayingPresentationMotion) private var motion

    func body(content: Content) -> some View {
        let isHidden = motion?.isVisible == false
        content
            .opacity(motion?.controlsOpacity ?? 1)
            .allowsHitTesting(!isHidden)
            .accessibilityHidden(isHidden)
    }
}

#if os(iOS)
struct NowPlayingHeroFrames: Equatable {
    let surface: CGRect
    let artwork: CGRect?
    var showsWaveform = false

    func relative(to origin: CGPoint) -> Self {
        Self(
            surface: surface.offsetBy(dx: -origin.x, dy: -origin.y),
            artwork: artwork?.offsetBy(dx: -origin.x, dy: -origin.y),
            showsWaveform: showsWaveform
        )
    }
}

@MainActor @Observable
final class NowPlayingArtworkHandoff {
    var miniFrame: CGRect?
    var miniSurface: CGRect?
    var miniShowsWaveform = false
    var openingFrames: NowPlayingHeroFrames?
    var morphOwnsMiniPlayer = false

    var miniFrames: NowPlayingHeroFrames? {
        miniSurface.map { NowPlayingHeroFrames(surface: $0, artwork: miniFrame, showsWaveform: miniShowsWaveform) }
    }
}

struct NowPlayingCoverDrag {
    let offset: Binding<CGFloat>
    let isRequested: Binding<Bool>
    let releaseVelocity: Binding<CGFloat>
    let height: CGFloat
    let dismiss: () -> Void
}

extension EnvironmentValues {
    @Entry var nowPlayingCoverDrag: NowPlayingCoverDrag? = nil
}

struct NowPlayingCover: View {
    private enum Phase: Equatable {
        case waiting
        case visible(UUID)
        case closing(UUID)
    }

    let viewModel: NowPlayingViewModel
    @Binding var isRequested: Bool
    let artworkHandoff: NowPlayingArtworkHandoff
    let requestDismissal: () -> Void
    let didOpen: () -> Void
    let didClose: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var phase = Phase.waiting
    @State private var transitionFrames: NowPlayingHeroFrames?
    @State private var progress: CGFloat = 0
    @State private var releaseOffset: CGFloat = 0
    @State private var dragOffset: CGFloat = 0
    @State private var releaseVelocity: CGFloat = 0

    private var isVisible: Bool {
        if case .visible = phase { return true }
        return false
    }

    private var showsMorph: Bool {
        switch phase {
        case .waiting:
            return false
        case .visible:
            return true
        case .closing:
            return reduceMotion || transitionFrames == nil || artworkHandoff.morphOwnsMiniPlayer
        }
    }

    var body: some View {
        GeometryReader { geometry in
            let safeOrigin = geometry.frame(in: .global).origin
            let safeArea = geometry.safeAreaInsets
            let origin = CGPoint(x: safeOrigin.x - safeArea.leading, y: safeOrigin.y - safeArea.top)
            let viewport = CGRect(
                x: 0, y: 0,
                width: geometry.size.width + safeArea.leading + safeArea.trailing,
                height: geometry.size.height + safeArea.top + safeArea.bottom
            )
            let source = transitionSource(origin: origin, viewport: viewport)

            NowPlayingSheetView(viewModel: viewModel, dismissAction: requestDismissal)
                .environment(\.nowPlayingCoverInsets, safeArea)
                .frame(width: viewport.width, height: viewport.height)
                .coordinateSpace(name: NowPlayingCoverSpace.presentation)
                .modifier(
                    NowPlayingCoverMorph(
                        progress: progress, source: source, viewport: viewport, showsMorph: showsMorph,
                        isVisible: isVisible, viewModel: viewModel,
                        dragOffset: reduceMotion ? 0 : dragOffset, releaseOffset: releaseOffset)
                )
                .environment(
                    \.nowPlayingCoverDrag,
                    NowPlayingCoverDrag(
                        offset: $dragOffset, isRequested: $isRequested, releaseVelocity: $releaseVelocity,
                        height: viewport.height, dismiss: requestDismissal)
                )
                .offset(x: -safeArea.leading, y: -safeArea.top)
                .onChange(of: isRequested, initial: true) {
                    if isRequested {
                        if case .closing = phase { open(viewport: viewport, origin: origin) }
                    } else if isVisible {
                        close(viewport: viewport, origin: origin)
                    } else if phase == .waiting {
                        didClose()
                    }
                }
                .background {
                    if isRequested && phase == .waiting {
                        TimelineView(.animation) { timeline in
                            Color.clear
                                .onChange(of: timeline.date) {
                                    open(viewport: viewport, origin: origin)
                                }
                        }
                    }
                }
        }
        .presentationBackground(.clear)
        .interactiveDismissDisabled()
    }

    private func transitionSource(origin: CGPoint, viewport: CGRect) -> NowPlayingHeroFrames? {
        guard !reduceMotion else { return nil }
        let frames = phase == .waiting ? artworkHandoff.openingFrames ?? artworkHandoff.miniFrames : transitionFrames
        if let frames { return frames.relative(to: origin) }
        guard releaseOffset > 0 else { return nil }
        return NowPlayingHeroFrames(surface: viewport.offsetBy(dx: 0, dy: viewport.height), artwork: nil)
    }

    private func presentationSpring(initialVelocity: Double = 0) -> Animation {
        reduceMotion
            ? .easeInOut(duration: 0.2)
            : .interpolatingSpring(duration: 0.28, bounce: 0, initialVelocity: initialVelocity)
    }

    private func close(viewport: CGRect, origin: CGPoint) {
        let closing = Phase.closing(UUID())
        let drag = reduceMotion ? 0 : dragOffset
        let frames = artworkHandoff.miniFrames.flatMap {
            $0.surface.minY - origin.y - viewport.minY >= drag ? $0 : nil
        }
        let travel = frames.map { $0.surface.minY - origin.y - viewport.minY } ?? viewport.height
        let velocity = Double(min(8, releaseVelocity / max(1, travel - drag)))
        withTransaction(Transaction(animation: nil)) {
            transitionFrames = frames
            releaseOffset = drag
            dragOffset = 0
            releaseVelocity = 0
            if progress > 1 { progress = 1 }
        }
        withAnimation(presentationSpring(initialVelocity: velocity), completionCriteria: .removed) {
            phase = closing
            progress = 0
        } completion: {
            if phase == closing && !isRequested { didClose() }
        }
    }

    private func open(viewport: CGRect, origin: CGPoint) {
        guard isRequested, !isVisible else { return }
        if phase == .waiting {
            transitionFrames = artworkHandoff.openingFrames ?? artworkHandoff.miniFrames
        }
        artworkHandoff.morphOwnsMiniPlayer = !reduceMotion && transitionFrames != nil
        let opening = Phase.visible(UUID())
        let travel = transitionSource(origin: origin, viewport: viewport).map { $0.surface.minY - viewport.minY }
        let destination = travel.map { $0 / max(1, $0 - releaseOffset) } ?? 1
        withAnimation(presentationSpring(), completionCriteria: .logicallyComplete) {
            phase = opening
            progress = destination
        } completion: {
            if phase == opening && isRequested { didOpen() }
        }
    }
}

@Animatable
private struct NowPlayingCoverMorph: ViewModifier {
    var progress: CGFloat
    @AnimatableIgnored let source: NowPlayingHeroFrames?
    @AnimatableIgnored let viewport: CGRect
    @AnimatableIgnored let showsMorph: Bool
    @AnimatableIgnored let isVisible: Bool
    @AnimatableIgnored let viewModel: NowPlayingViewModel
    var dragOffset: CGFloat
    @AnimatableIgnored let releaseOffset: CGFloat

    func body(content: Content) -> some View {
        let open = min(1, max(0, progress))
        let travel = source.map { $0.surface.minY - viewport.minY } ?? 0
        let top = max(0, (1 - progress) * travel + progress * releaseOffset)
        let motion = NowPlayingPresentationMotion(
            source: source?.artwork, isVisible: isVisible, progress: open, surfaceTravel: travel)
        let drag = dragOffset + min(releaseOffset, top)
        let scrim = 0.17 * open * (1 - min(0.35, drag / max(1, viewport.height)))
        let inset = source == nil ? 0 : max(0, 1 - open / 0.35)
        let destination = source?.surface ?? viewport
        let width = viewport.width + (destination.width - viewport.width) * inset
        let left = viewport.minX + (destination.minX - viewport.minX) * inset
        let bottom = viewport.maxY + (destination.maxY - viewport.maxY) * inset
        let frame = CGRect(
            x: left, y: viewport.minY + top, width: width, height: max(0, bottom - viewport.minY - top))
        let cardRadius = EnsembleScaffold.MiniPlayer.cornerRadius
        let cornerRadius =
            cardRadius * inset
            + cardRadius * min(1, (top + dragOffset) / cardRadius) * (1 - inset)

        content
            .environment(\.nowPlayingPresentationMotion, motion)
            .geometryGroup()
            .offset(y: top)
            .clipShape(NowPlayingSurfaceMask(frame: frame, cornerRadius: cornerRadius))
            .background(alignment: .topLeading) {
                if let source, source.surface.minY < viewport.maxY, motion.backdropOpacity < 1 {
                    Color.clear
                        .overlay(alignment: .topLeading) {
                            MiniPlayerTrackInfo(
                                playbackProjection: viewModel.playbackProjection,
                                artworkProjection: viewModel.artworkProjection,
                                viewModel: viewModel,
                                showsWaveform: source.showsWaveform,
                                waveformColor: .accentColor,
                                onOpen: {},
                                showsArtwork: source.artwork == nil
                            )
                            .frame(width: destination.width, height: destination.height)
                            .opacity(max(0, 1 - open / 0.08))
                        }
                        .frame(width: frame.width, height: frame.height)
                        .modifier(MiniPlayerSurface(cornerRadius: cornerRadius))
                        .position(x: frame.midX, y: frame.midY)
                        .opacity(1 - motion.backdropOpacity)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .animation(nil) { $0.opacity(showsMorph ? 1 : 0) }
            .offset(y: dragOffset)
            .background { Color.black.opacity(scrim).ignoresSafeArea().allowsHitTesting(false) }
    }
}

private struct NowPlayingSurfaceMask: Shape {
    let frame: CGRect
    let cornerRadius: CGFloat

    func path(in rect: CGRect) -> Path {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .path(in: frame)
    }
}

struct NowPlayingDismissDrag: ViewModifier {
    var tap: (() -> Void)?
    @Environment(\.nowPlayingCoverDrag) private var coverDrag
    @Environment(\.nowPlayingPresentationMotion) private var motion
    @GestureState private var isDragging = false

    private var canDrag: Bool {
        motion?.isVisible == true && coverDrag?.isRequested.wrappedValue == true
    }

    func body(content: Content) -> some View {
        gestureTarget(content)
            .onChange(of: isDragging) {
                guard !isDragging, canDrag, let offset = coverDrag?.offset, offset.wrappedValue > 0 else { return }
                withAnimation(.interpolatingSpring(duration: 0.33, bounce: 0)) { offset.wrappedValue = 0 }
            }
    }

    @ViewBuilder
    private func gestureTarget(_ content: Content) -> some View {
        if let tap {
            content
                .gesture(drag.exclusively(before: TapGesture().onEnded { tap() }))
                .accessibilityElement()
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { tap() }
        } else {
            content.simultaneousGesture(drag, including: canDrag ? .all : .subviews)
        }
    }

    private var drag: some Gesture {
        DragGesture(minimumDistance: 10, coordinateSpace: .global)
            .updating($isDragging) { _, active, _ in active = true }
            .onChanged { value in
                guard canDrag, let coverDrag else { return }
                let downward = value.translation.height - abs(value.translation.width)
                coverDrag.offset.wrappedValue = max(0, downward - 10)
                if downward >= coverDrag.height * 0.35 {
                    commitDismissal(coverDrag, velocity: value.velocity.height)
                }
            }
            .onEnded { value in
                guard canDrag, let coverDrag else { return }
                let downward = value.translation.height - abs(value.translation.width)
                guard downward >= coverDrag.height * 0.35 || (downward >= 24 && value.velocity.height >= 1_000)
                else { return }
                commitDismissal(coverDrag, velocity: value.velocity.height)
            }
    }

    private func commitDismissal(_ coverDrag: NowPlayingCoverDrag, velocity: CGFloat) {
        coverDrag.releaseVelocity.wrappedValue = max(0, velocity)
        coverDrag.dismiss()
    }
}
#endif
#endif
