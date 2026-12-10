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
        Group {
            switch drawer {
            case .queue: QueueCard(viewModel: viewModel)
            case .lyrics: LyricsCard(viewModel: viewModel, isLowPowerMode: isLowPowerMode)
            case .info: InfoCard(viewModel: viewModel)
            }
        }
        #if !os(tvOS)
        .mask {
            VStack(spacing: 0) {
                Rectangle()
                LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                .frame(height: 14)
            }
        }
        #endif
    }
}
