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
            .opacity(motion?.isVisible == false ? 0 : 1)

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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let isHidden = motion?.isVisible == false
        content
            .opacity(isHidden ? 0 : 1)
            .offset(y: isHidden && !reduceMotion ? 12 : 0)
            .allowsHitTesting(!isHidden)
            .accessibilityHidden(isHidden)
    }
}

#if os(iOS)
@MainActor @Observable
final class NowPlayingArtworkHandoff {
    var miniFrame: CGRect?
    var sourceFrame: CGRect?
    var isAttached = false
}

extension EnvironmentValues {
    @Entry var nowPlayingCoverDrag: Binding<CGFloat>? = nil
}

struct NowPlayingCover: View {
    let viewModel: NowPlayingViewModel
    @Binding var isRequested: Bool
    let artworkHandoff: NowPlayingArtworkHandoff
    let requestDismissal: () -> Void
    let didOpen: () -> Void
    let didClose: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isVisible = false
    @State private var dragOffset: CGFloat = 0

    var body: some View {
        GeometryReader { geometry in
            let origin = geometry.frame(in: .global).origin
            let source = reduceMotion ? nil : artworkHandoff.sourceFrame?.offsetBy(dx: -origin.x, dy: -origin.y)
            let drag = reduceMotion ? 0 : dragOffset

            NowPlayingSheetView(viewModel: viewModel, dismissAction: requestDismissal)
                .coordinateSpace(name: NowPlayingCoverSpace.presentation)
                .environment(
                    \.nowPlayingPresentationMotion, NowPlayingPresentationMotion(source: source, isVisible: isVisible)
                )
                .environment(\.nowPlayingCoverDrag, $dragOffset)
                .scaleEffect(1 - min(0.16, drag / max(1, geometry.size.height)), anchor: .top)
                .offset(y: drag)
        }
        .presentationBackground(.clear)
        .interactiveDismissDisabled()
        .background {
            if isRequested && !isVisible {
                TimelineView(.animation) { timeline in
                    Color.clear
                        .onChange(of: timeline.date) { open() }
                }
            }
        }
        .onChange(of: isRequested) {
            guard !isRequested else { return }
            guard isVisible else {
                didClose()
                return
            }
            withAnimation(
                reduceMotion ? .easeInOut(duration: 0.2) : .smooth(duration: 0.36),
                completionCriteria: .removed
            ) {
                isVisible = false
                dragOffset = 0
            } completion: {
                didClose()
            }
        }
    }

    private func open() {
        guard isRequested, !isVisible else { return }
        artworkHandoff.isAttached = true
        withAnimation(
            reduceMotion ? .easeInOut(duration: 0.2) : .spring(duration: 0.52, bounce: 0.1),
            completionCriteria: .logicallyComplete
        ) {
            isVisible = true
        } completion: {
            if isRequested { didOpen() }
        }
    }
}

struct NowPlayingDismissDrag: ViewModifier {
    let enabled: Bool
    var includesTap = false
    let dismiss: () -> Void
    @Environment(\.nowPlayingCoverDrag) private var offset
    @GestureState private var isDragging = false
    @State private var isDismissing = false

    func body(content: Content) -> some View {
        gestureTarget(content)
            .onChange(of: isDragging) {
                guard !isDragging, !isDismissing, let offset, offset.wrappedValue > 0 else { return }
                withAnimation(.spring(duration: 0.3, bounce: 0.1)) { offset.wrappedValue = 0 }
            }
    }

    @ViewBuilder
    private func gestureTarget(_ content: Content) -> some View {
        if includesTap {
            content
                .gesture(drag.exclusively(before: TapGesture().onEnded { dismiss() }))
                .accessibilityElement()
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { dismiss() }
        } else {
            content.simultaneousGesture(drag, including: enabled ? .all : .subviews)
        }
    }

    private var drag: some Gesture {
        DragGesture(minimumDistance: 12, coordinateSpace: .global)
            .updating($isDragging) { _, active, _ in active = true }
            .onChanged { value in
                guard enabled, !isDismissing else { return }
                offset?.wrappedValue = max(0, value.translation.height - abs(value.translation.width))
            }
            .onEnded { value in
                guard enabled else { return }
                let downward = value.translation.height - abs(value.translation.width)
                guard downward >= 72 || (downward >= 24 && value.predictedEndTranslation.height >= 140) else { return }
                isDismissing = true
                dismiss()
            }
    }
}
#endif
#endif
