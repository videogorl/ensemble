#if !os(tvOS)
import EnsembleCore
import SwiftUI

struct NowPlayingCompactLayout: View {
    let viewModel: NowPlayingViewModel
    @Environment(DependencyContainer.self) private var dependencies
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.nowPlayingShowsArtworkRow) private var showsArtworkRow

    private var dynamicType = NowPlayingDynamicType()

    var body: some View {
        GeometryReader { geometry in
            let m = NowPlayingMetrics(
                paneWidth: geometry.size.width,
                height: geometry.size.height - NowPlayingMetrics.topInset,
                fontSizes: dynamicType.fontSizes,
                artworkTopExtension: artworkTopExtension
            )
            NowPlayingControlsStack(viewModel: viewModel) {
                hero(metrics: m, paneWidth: geometry.size.width)
            } bar: {
                NowPlayingBar(viewModel: viewModel, supportsDrawerPull: true)
            }
            .padding(.top, NowPlayingMetrics.topInset)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .environment(\.nowPlayingMetrics, m)
        }
        .onDisappear { viewModel.finishDrawerPull(open: false) }
    }

    private var artworkTopExtension: CGFloat {
        #if os(iOS)
        NowPlayingMetrics.topInset
            + (NowPlayingMetrics.grabberHitHeight - EnsembleScaffold.NowPlaying.dismissPillHeight) / 2
        #else
        0
        #endif
    }

    private func hero(metrics: NowPlayingMetrics, paneWidth: CGFloat) -> some View {
        let drawer = viewModel.displayedDrawer
        let progress = viewModel.drawerProgress
        let detailProgress = viewModel.drawerRevealProgress
        let drawerIsOpen = viewModel.drawer != nil && viewModel.drawerPull == nil
        let drawerTop = showsArtworkRow ? 0 : NowPlayingMetrics.compactArtwork + NowPlayingMetrics.drawerSpacing
        let drawerBottom = showsArtworkRow ? metrics.artworkRowTop : metrics.heroHeight + metrics.groupGap
        let drawerHeight = max(0, drawerBottom - drawerTop - NowPlayingMetrics.drawerSpacing)

        return ZStack(alignment: .top) {
            ZStack(alignment: .top) {
                if let drawer {
                    let width = drawerWidth(drawer, column: metrics.column, paneWidth: paneWidth)
                    NowPlayingDetailPanel(
                        viewModel: viewModel,
                        drawer: drawer,
                        isLowPowerMode: dependencies.powerStateMonitor.isLowPowerMode,
                        queueContentInset: max(0, (width - metrics.column) / 2)
                    )
                    .environment(\.nowPlayingDismissDrawer, dismissDrawer)
                    .environment(\.nowPlayingDrawerClipsBottomExternally, true)
                    .frame(width: width, height: drawerHeight, alignment: .top)
                    .offset(y: reduceMotion ? 0 : (1 - detailProgress) * drawerHeight)
                    .opacity(detailProgress)
                    .transition(reduceMotion ? .opacity : .offset(y: drawerHeight).combined(with: .opacity))
                    .allowsHitTesting(drawerIsOpen)
                    .accessibilityHidden(!drawerIsOpen)
                }
            }
            .frame(width: paneWidth, height: drawerHeight, alignment: .top)
            .clipped()
            .nowPlayingDrawerBottomFade()
            .offset(y: drawerTop)
            .animation(.nowPlayingDrawer(reduceMotion: reduceMotion), value: showsArtworkRow)
            .nowPlayingPresentationControls()
            .allowsHitTesting(drawer != nil && drawerIsOpen)

            ControlsCard(
                viewModel: viewModel,
                drawerProgress: progress,
                onDismissDrawer: drawerIsOpen ? dismissDrawer : nil
            )
            #if os(iOS)
            .modifier(NowPlayingDismissDrag())
            #endif
        }
    }

    private func drawerWidth(_ drawer: NowPlayingDrawer, column: CGFloat, paneWidth: CGFloat) -> CGFloat {
        #if os(iOS)
        if drawer == .queue { return paneWidth }
        #endif
        return column
    }

    private func dismissDrawer() {
        withAnimation(.nowPlayingDrawer(reduceMotion: reduceMotion)) {
            viewModel.setDrawer(nil)
        }
    }
}
#endif
