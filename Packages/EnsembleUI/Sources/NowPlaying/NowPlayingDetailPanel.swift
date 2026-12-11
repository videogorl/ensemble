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
        Group {
            switch drawer {
            case .queue: QueueCard(viewModel: viewModel, contentInset: queueContentInset)
            case .lyrics: LyricsCard(viewModel: viewModel, isLowPowerMode: isLowPowerMode)
            case .info: InfoCard(viewModel: viewModel)
            }
        }
        #if !os(tvOS)
        .nowPlayingAccentScope()
        #endif
    }
}

#if !os(tvOS)
extension EnvironmentValues {
    @Entry var nowPlayingDrawerClipsBottomExternally = false
}

extension View {
    func nowPlayingDrawerScrollFade() -> some View {
        modifier(NowPlayingDrawerScrollFadeModifier())
    }

    func nowPlayingDrawerBottomFade() -> some View {
        mask {
            VStack(spacing: 0) {
                Rectangle()
                LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                    .frame(height: 24)
            }
        }
    }
}

private struct NowPlayingDrawerScrollFadeModifier: ViewModifier {
    @Environment(\.nowPlayingDrawerClipsBottomExternally) private var clipsBottomExternally

    func body(content: Content) -> some View {
        content.mask {
            VStack(spacing: 0) {
                LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
                    .frame(height: 10)
                Rectangle()
                if !clipsBottomExternally {
                    LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                        .frame(height: 24)
                }
            }
        }
    }
}
#endif
