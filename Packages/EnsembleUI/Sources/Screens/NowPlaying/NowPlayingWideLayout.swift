#if !os(tvOS)
import EnsembleCore
import EnsembleDesignTokens
import SwiftUI

struct NowPlayingWideLayout: View {
    @Bindable var viewModel: NowPlayingViewModel
    @Environment(DependencyContainer.self) private var dependencies

    var body: some View {
        GeometryReader { geometry in
            let outer = min(max(geometry.size.width * 0.03, 20), 40)
            let availableWidth = geometry.size.width - outer * 2
            let m = NowPlayingMetrics(
                paneWidth: viewModel.isDetailVisible ? availableWidth * 0.46 : availableWidth,
                height: geometry.size.height - outer * 2
            )
            HStack(spacing: 0) {
                if !viewModel.isDetailVisible { Spacer(minLength: 0) }
                controlsPane
                    .frame(width: m.column + m.margin * 2)
                if viewModel.isDetailVisible {
                    detailPane
                } else {
                    Spacer(minLength: 0)
                }
            }
            .padding(outer)
            .environment(\.nowPlayingMetrics, m)
        }
    }

    private var controlsPane: some View {
        let navigation = viewModel.wideNavigation
        return WideControlsPane(viewModel: viewModel, navigation: navigation)
    }

    private var detailPane: some View {
        let shape = RoundedRectangle(cornerRadius: 28, style: .continuous)
        return NowPlayingDetailPanel(
            viewModel: viewModel,
            card: viewModel.detailCard,
            isLowPowerMode: dependencies.powerStateMonitor.isLowPowerMode
        )
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(EnsembleDesign.Color.primaryText.opacity(0.06), in: shape)
        .overlay(shape.strokeBorder(EnsembleDesign.Color.primaryText.opacity(0.08)))
    }
}

private struct WideControlsPane: View {
    let viewModel: NowPlayingViewModel
    let navigation: NowPlayingCardNavigation
    @Environment(\.nowPlayingMetrics) private var m

    var body: some View {
        VStack(spacing: 0) {
            ControlsCard(viewModel: viewModel, navigation: navigation)
            NowPlayingPlaybackGroup(viewModel: viewModel)
                .padding(.vertical, m.playbackGroupPadding)
            NowPlayingBar(viewModel: viewModel, navigation: navigation)
        }
    }
}
#endif
