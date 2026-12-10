#if !os(tvOS)
import EnsembleCore
import SwiftUI

public struct NowPlayingSheetView: View {
    let viewModel: NowPlayingViewModel
    private let dismissAction: (() -> Void)?
    @Environment(\.nowPlayingPresentationMotion) private var motion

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
            .opacity(motion?.surfaceOpacity ?? 1)

            NowPlayingContent(viewModel: viewModel, dismissAction: dismissAction)
        }
        .modifier(NowPlayingVisualizerColorScheme(playbackProjection: viewModel.playbackProjection))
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
    let surfaceTravel: CGFloat

    var surfaceOpacity: Double {
        isVisible || surfaceTravel > 0 ? 1 : 0
    }
}

extension EnvironmentValues {
    @Entry var nowPlayingPresentationMotion: NowPlayingPresentationMotion? = nil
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
            .opacity(motion?.surfaceOpacity ?? 1)
            .allowsHitTesting(!isHidden)
            .accessibilityHidden(isHidden)
    }
}

#if os(iOS)
@MainActor @Observable
final class NowPlayingArtworkHandoff {
    var miniFrame: CGRect?
    var openingFrame: CGRect?
    var isAttached = false
}

struct NowPlayingCoverDrag {
    let offset: Binding<CGFloat>
    let isRequested: Binding<Bool>
    let releaseVelocity: Binding<CGFloat>
}

extension EnvironmentValues {
    @Entry var nowPlayingCoverDrag: NowPlayingCoverDrag? = nil
}

struct NowPlayingCover: View {
    private enum Phase: Equatable {
        case waiting
        case visible(UUID)
        case closing(UUID, source: CGRect?, slides: Bool)
    }

    let viewModel: NowPlayingViewModel
    @Binding var isRequested: Bool
    let artworkHandoff: NowPlayingArtworkHandoff
    let hasMiniPlayer: Bool
    let requestDismissal: () -> Void
    let didOpen: () -> Void
    let didClose: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var phase = Phase.waiting
    @State private var dragOffset: CGFloat = 0
    @State private var releaseVelocity: CGFloat = 0

    private var isVisible: Bool {
        if case .visible = phase { return true }
        return false
    }

    var body: some View {
        GeometryReader { geometry in
            let origin = geometry.frame(in: .global).origin
            let travel = geometry.size.height + geometry.safeAreaInsets.top + geometry.safeAreaInsets.bottom
            let source = transitionSource?.offsetBy(dx: -origin.x, dy: -origin.y)
            let surfaceTravel = slidesWhenHidden ? travel : 0

            NowPlayingSheetView(viewModel: viewModel, dismissAction: requestDismissal)
                .coordinateSpace(name: NowPlayingCoverSpace.presentation)
                .environment(
                    \.nowPlayingPresentationMotion,
                    NowPlayingPresentationMotion(source: source, isVisible: isVisible, surfaceTravel: surfaceTravel)
                )
                .environment(
                    \.nowPlayingCoverDrag,
                    NowPlayingCoverDrag(
                        offset: $dragOffset, isRequested: $isRequested, releaseVelocity: $releaseVelocity)
                )
                .offset(y: isVisible ? (reduceMotion ? 0 : dragOffset) : surfaceTravel)
                .onChange(of: isRequested, initial: true) {
                    if isRequested {
                        if case .closing = phase { open() }
                    } else if isVisible {
                        close(travel: travel)
                    } else if phase == .waiting {
                        didClose()
                    }
                }
        }
        .presentationBackground(.clear)
        .interactiveDismissDisabled()
        .background {
            if isRequested && phase == .waiting {
                TimelineView(.animation) { timeline in
                    Color.clear
                        .onChange(of: timeline.date) { open() }
                }
            }
        }
    }

    private var transitionSource: CGRect? {
        guard !reduceMotion else { return nil }
        switch phase {
        case .waiting: return artworkHandoff.openingFrame ?? artworkHandoff.miniFrame
        case let .closing(_, source, _): return source
        case .visible: return nil
        }
    }

    private var slidesWhenHidden: Bool {
        guard !reduceMotion else { return false }
        if case let .closing(_, _, slides) = phase { return slides }
        return hasMiniPlayer || transitionSource != nil
    }

    private func presentationSpring(initialVelocity: Double = 0) -> Animation {
        reduceMotion
            ? .easeInOut(duration: 0.2)
            : .interpolatingSpring(duration: 0.34, bounce: 0, initialVelocity: initialVelocity)
    }

    private func close(travel: CGFloat) {
        let source = artworkHandoff.miniFrame
        let closing = Phase.closing(UUID(), source: source, slides: source != nil || dragOffset > 0)
        let velocity = Double(min(8, releaseVelocity / max(1, travel - dragOffset)))
        withAnimation(presentationSpring(initialVelocity: velocity), completionCriteria: .removed) {
            phase = closing
            dragOffset = 0
            releaseVelocity = 0
        } completion: {
            if phase == closing && !isRequested { didClose() }
        }
    }

    private func open() {
        guard isRequested, !isVisible else { return }
        let opening = Phase.visible(UUID())
        artworkHandoff.isAttached = true
        withAnimation(presentationSpring(), completionCriteria: .logicallyComplete) {
            phase = opening
        } completion: {
            if phase == opening && isRequested { didOpen() }
        }
    }
}

struct NowPlayingDismissDrag: ViewModifier {
    let enabled: Bool
    var tap: (() -> Void)?
    let dismiss: () -> Void
    @Environment(\.nowPlayingCoverDrag) private var coverDrag
    @Environment(\.nowPlayingPresentationMotion) private var motion
    @GestureState private var isDragging = false

    private var canDrag: Bool {
        enabled && motion?.isVisible == true && coverDrag?.isRequested.wrappedValue == true
    }

    func body(content: Content) -> some View {
        gestureTarget(content)
            .onChange(of: isDragging) {
                guard !isDragging, canDrag, let offset = coverDrag?.offset, offset.wrappedValue > 0 else { return }
                withAnimation(.spring(duration: 0.3, bounce: 0.1)) { offset.wrappedValue = 0 }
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
                guard canDrag else { return }
                coverDrag?.offset.wrappedValue = max(0, value.translation.height)
            }
            .onEnded { value in
                guard canDrag else { return }
                let downward = value.translation.height - abs(value.translation.width)
                guard downward >= 72 || (downward >= 24 && value.predictedEndTranslation.height >= 140) else { return }
                coverDrag?.releaseVelocity.wrappedValue = max(0, value.velocity.height)
                dismiss()
            }
    }
}
#endif
#endif
