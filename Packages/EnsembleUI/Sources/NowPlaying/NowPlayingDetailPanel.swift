import EnsembleCore
import SwiftUI

public struct NowPlayingDetailPanel: View {
    private let viewModel: NowPlayingViewModel
    private let drawer: NowPlayingDrawer
    private let isLowPowerMode: Bool

    public init(viewModel: NowPlayingViewModel, drawer: NowPlayingDrawer, isLowPowerMode: Bool) {
        self.viewModel = viewModel
        self.drawer = drawer
        self.isLowPowerMode = isLowPowerMode
    }

    public var body: some View {
        switch drawer {
        case .queue: QueueCard(viewModel: viewModel)
        case .lyrics: LyricsCard(viewModel: viewModel, isLowPowerMode: isLowPowerMode)
        case .info: InfoCard(viewModel: viewModel)
        }
    }
}
