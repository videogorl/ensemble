#if !os(tvOS)
import EnsembleCore
import EnsembleDesignTokens
import SwiftUI

struct NowPlayingWideLayout: View {
    let viewModel: NowPlayingViewModel
    var dismissNowPlaying: (() -> Void)? = nil
    @Environment(DependencyContainer.self) private var dependencies
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.layoutDirection) private var layoutDirection

    private var dynamicType = NowPlayingDynamicType()

    var body: some View {
        GeometryReader { geometry in
            let outer = NowPlayingMetrics.outerPadding(forWidth: geometry.size.width)
            let available = max(0, geometry.size.width - outer * 2)
            let m = NowPlayingMetrics.wide(in: geometry.size, fontSizes: dynamicType.fontSizes)
            let drawerWidth = max(0, available - m.controlsWidth)
            let direction: CGFloat = layoutDirection == .leftToRight ? 1 : -1
            let progress = viewModel.drawerProgress
            let detailProgress = viewModel.drawerPull.map { CGFloat($0.progress) } ?? progress

            HStack(spacing: 0) {
                NowPlayingControlsStack(viewModel: viewModel) {
                    ControlsCard(viewModel: viewModel)
                        #if os(iOS)
                    .modifier(
                        NowPlayingDismissDrag(enabled: dismissNowPlaying != nil, dismiss: { dismissNowPlaying?() }))
                        #endif
                } bar: {
                    NowPlayingBar(viewModel: viewModel)
                }
                .frame(width: m.controlsWidth, height: max(0, geometry.size.height - outer * 2), alignment: .bottom)
                .modifier(
                    WideControlsPlacement(
                        progress: progress,
                        centeredOffset: direction * drawerWidth / 2,
                        reduceMotion: reduceMotion
                    )
                )
                .zIndex(1)

                ZStack(alignment: .trailing) {
                    if let drawer = viewModel.displayedDrawer {
                        detailPane(drawer)
                            .opacity(detailProgress)
                            .offset(x: reduceMotion ? 0 : direction * drawerWidth * (1 - detailProgress))
                            .transition(reduceMotion ? .opacity : .move(edge: .trailing).combined(with: .opacity))
                    }
                }
                .frame(width: drawerWidth)
                .clipped()
                .allowsHitTesting(viewModel.drawerPull == nil)
                .accessibilityHidden(viewModel.drawerPull != nil)
                .nowPlayingPresentationControls()
            }
            .frame(width: available, height: max(0, geometry.size.height - outer * 2))
            .padding(outer)
            .environment(\.nowPlayingMetrics, m)
        }
    }

    private func detailPane(_ drawer: NowPlayingDrawer) -> some View {
        let shape = RoundedRectangle(cornerRadius: 28, style: .continuous)
        return NowPlayingDetailPanel(
            viewModel: viewModel,
            drawer: drawer,
            isLowPowerMode: dependencies.powerStateMonitor.isLowPowerMode
        )
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(EnsembleDesign.Color.primaryText.opacity(0.06), in: shape)
        .overlay(shape.strokeBorder(EnsembleDesign.Color.primaryText.opacity(0.08)))
    }
}

@Animatable
private struct WideControlsPlacement: ViewModifier {
    var progress: CGFloat
    @AnimatableIgnored var centeredOffset: CGFloat
    @AnimatableIgnored var reduceMotion: Bool

    func body(content: Content) -> some View {
        if reduceMotion {
            let isLeading = progress >= 0.5
            content
                .offset(x: isLeading ? 0 : centeredOffset)
                .animation(nil, value: isLeading)
                .opacity(min(1, abs(progress * 2 - 1)))
        } else {
            content.offset(x: centeredOffset * (1 - progress))
        }
    }
}
#endif
