#if !os(tvOS)
import EnsembleCore
import SwiftUI

public struct NowPlayingSheetView: View {
    let viewModel: NowPlayingViewModel
    private let dismissAction: (() -> Void)?

    public init(
        viewModel: NowPlayingViewModel,
        dismissAction: (() -> Void)? = nil
    ) {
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
            NowPlayingContent(viewModel: viewModel, dismissAction: dismissAction)
        }
        .modifier(NowPlayingVisualizerColorScheme(playbackProjection: viewModel.playbackProjection))
    }

    private var nowPlayingSheetAuroraActiveContentMaxWidth: CGFloat? {
        #if os(iOS)
        return nil
        #else
        return EnsembleScaffold.NowPlaying.auroraActiveContentMaxWidth
        #endif
    }
}
#endif
