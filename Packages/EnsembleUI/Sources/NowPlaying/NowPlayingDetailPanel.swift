import EnsembleCore
import SwiftUI

public struct NowPlayingDetailPanel: View {
    private let viewModel: NowPlayingViewModel
    private let drawer: NowPlayingDrawer
    private let isLowPowerMode: Bool
    private let queueContentInset: CGFloat

    public init(
        viewModel: NowPlayingViewModel, drawer: NowPlayingDrawer, isLowPowerMode: Bool, queueContentInset: CGFloat = 0
    ) {
        self.viewModel = viewModel
        self.drawer = drawer
        self.isLowPowerMode = isLowPowerMode
        self.queueContentInset = queueContentInset
    }

    public var body: some View {
        switch drawer {
        case .queue: QueueCard(viewModel: viewModel, contentInset: queueContentInset)
        case .lyrics: LyricsCard(viewModel: viewModel, isLowPowerMode: isLowPowerMode)
        case .info: InfoCard(viewModel: viewModel)
        }
    }
}

#if !os(tvOS)
extension View {
    func nowPlayingDrawerScrollFade() -> some View {
        mask {
            VStack(spacing: 0) {
                LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
                    .frame(height: 10)
                Rectangle()
                LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                    .frame(height: 24)
            }
        }
    }
}
#endif
