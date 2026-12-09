#if !os(tvOS)
import EnsembleCore
import EnsembleDesignTokens
import SwiftUI
#if os(iOS)
import UIKit
#endif

struct NowPlayingCarousel: View {
    @Bindable var viewModel: NowPlayingViewModel
    @Environment(DependencyContainer.self) private var dependencies

    var body: some View {
        GeometryReader { geometry in
            let m = NowPlayingMetrics(paneWidth: geometry.size.width, height: geometry.size.height)
            VStack(spacing: 0) {
                pager(metrics: m)
                NowPlayingPlaybackGroup(viewModel: viewModel)
                    .padding(.vertical, m.playbackGroupPadding)
                NowPlayingBar(viewModel: viewModel, navigation: viewModel.compactNavigation, onSwipe: page(by:))
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .environment(\.nowPlayingMetrics, m)
        }
        .onChange(of: viewModel.currentPage) {
            if let card = NowPlayingPanelPage(rawValue: viewModel.currentPage)?.card {
                viewModel.detailCard = card
                viewModel.isDetailVisible = true
            }
            dependencies.foregroundWorkScheduler.recordInteraction()
            playPageChangeHaptic()
        }
    }

    @ViewBuilder
    private func pager(metrics m: NowPlayingMetrics) -> some View {
        #if os(iOS)
        TabView(selection: $viewModel.currentPage) {
            ForEach(NowPlayingPanelPage.allCases, id: \.rawValue) { pageContent($0, metrics: m).tag($0.rawValue) }
        }
        .tabViewStyle(.page(indexDisplayMode: .never))
        #else
        if let selected = NowPlayingPanelPage(rawValue: viewModel.currentPage) {
            pageContent(selected, metrics: m)
        }
        #endif
    }

    @ViewBuilder
    private func pageContent(_ page: NowPlayingPanelPage, metrics m: NowPlayingMetrics) -> some View {
        if let card = page.card {
            VStack(spacing: m.gap) {
                NowPlayingCompactHeader(viewModel: viewModel)
                NowPlayingDetailPanel(
                    viewModel: viewModel,
                    card: card,
                    isLowPowerMode: dependencies.powerStateMonitor.isLowPowerMode
                )
                .presence(page.presence(currentPage: viewModel.currentPage))
            }
            .padding(.top, m.gap)
            .frame(width: m.column)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        } else {
            ControlsCard(viewModel: viewModel, navigation: viewModel.compactNavigation)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func page(by delta: Int) {
        let target = min(max(viewModel.currentPage + delta, 0), NowPlayingPanelPage.allCases.count - 1)
        guard target != viewModel.currentPage else { return }
        withAnimation(.easeInOut(duration: EnsembleDesign.Animation.standardDuration)) {
            viewModel.currentPage = target
        }
    }

    private func playPageChangeHaptic() {
        #if os(iOS)
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        #endif
    }
}
#endif
