#if !os(tvOS)
import EnsembleCore
import SwiftUI

struct NowPlayingCompactLayout: View {
    let viewModel: NowPlayingViewModel
    @Environment(DependencyContainer.self) private var dependencies
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var titleHeight: CGFloat = 0
    @State private var scrubberHeight: CGFloat = 0

    var body: some View {
        GeometryReader { geometry in
            let m = NowPlayingMetrics(
                paneWidth: geometry.size.width,
                height: geometry.size.height,
                titleHeight: titleHeight,
                scrubberHeight: scrubberHeight
            )
            NowPlayingControlsStack(viewModel: viewModel, onScrubberHeightChange: { scrubberHeight = $0 }) {
                hero(metrics: m)
            } bar: {
                NowPlayingBar(viewModel: viewModel, supportsDrawerPull: true)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            .environment(\.nowPlayingMetrics, m)
        }
        .onDisappear { viewModel.finishDrawerPull(open: false) }
    }

    private func hero(metrics: NowPlayingMetrics) -> some View {
        let drawer = viewModel.displayedDrawer
        let progress = viewModel.drawerProgress
        let detailProgress = viewModel.drawerPull.map { CGFloat($0.progress) } ?? progress
        let drawerIsOpen = viewModel.drawer != nil && viewModel.drawerPull == nil
        let drawerHeight = max(0, metrics.heroHeight - NowPlayingMetrics.compactArtwork - metrics.gap)

        return ZStack(alignment: .bottom) {
            if let drawer {
                NowPlayingDetailPanel(
                    viewModel: viewModel,
                    drawer: drawer,
                    isLowPowerMode: dependencies.powerStateMonitor.isLowPowerMode
                )
                .environment(\.nowPlayingDismissDrawer, dismissDrawer)
                .frame(width: metrics.column, height: drawerHeight, alignment: .top)
                .offset(y: reduceMotion ? 0 : (1 - detailProgress) * drawerHeight)
                .opacity(detailProgress)
                .transition(reduceMotion ? .opacity : .offset(y: drawerHeight).combined(with: .opacity))
                .allowsHitTesting(drawerIsOpen)
                .accessibilityHidden(!drawerIsOpen)
                .frame(height: drawerHeight)
                .clipped()
            }

            ControlsCard(
                viewModel: viewModel,
                drawerProgress: progress,
                onDismissDrawer: drawerIsOpen ? dismissDrawer : nil,
                onTitleHeightChange: { titleHeight = $0 }
            )
        }
        .frame(width: metrics.column, height: metrics.heroHeight)
    }

    private func dismissDrawer() {
        withAnimation(.nowPlayingDrawer(reduceMotion: reduceMotion)) {
            viewModel.setDrawer(nil)
        }
    }
}
#endif
