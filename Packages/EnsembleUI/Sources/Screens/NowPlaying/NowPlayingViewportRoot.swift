#if !os(tvOS)
import EnsembleCore
import SwiftUI

struct NowPlayingViewportRoot: View {
    let viewModel: NowPlayingViewModel
    let dismissAction: () -> Void

    var body: some View {
        ZStack {
            NowPlayingBackdrop(
                viewModel: viewModel,
                consumer: .nowPlayingViewport,
                activeContentMaxWidth: EnsembleScaffold.NowPlaying.auroraActiveContentMaxWidth,
                forceDarkPresentation: false
            )
            NowPlayingContent(viewModel: viewModel, dismissAction: dismissAction)
        }
        .modifier(NowPlayingArtistPhotoLoader(viewModel: viewModel))
        .modifier(NowPlayingAccent(artwork: viewModel.artworkProjection))
        .modifier(NowPlayingVisualizerColorScheme(playbackProjection: viewModel.playbackProjection))
    }
}
#endif
