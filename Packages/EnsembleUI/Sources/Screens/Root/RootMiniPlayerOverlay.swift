#if !os(tvOS)
import EnsembleCore
import SwiftUI

struct RootMiniPlayerOverlay: View {
    let nowPlayingVM: NowPlayingViewModel
    let layout: RootChromeLayout
    var surfaceStyle: MiniPlayer.SurfaceStyle = .automatic
    let presentNowPlaying: () -> Void
    let topChanged: (CGFloat) -> Void

    var body: some View {
        let miniPlayerWidth = Self.width(in: layout)
        let usesExpandedLayout = miniPlayerWidth >= 500

        if miniPlayerWidth > 0 {
            MiniPlayer(
                viewModel: nowPlayingVM,
                isFloating: true,
                showsWaveform: usesExpandedLayout,
                waveformColor: .accentColor,
                horizontalPadding: usesExpandedLayout ? 20 : 8,
                surfaceStyle: surfaceStyle
            ) {
                withAnimation(.interactiveSpring(response: 0.45, dampingFraction: 0.85)) {
                    presentNowPlaying()
                }
            }
            .modifier(NowPlayingArtistPhotoWarmer(viewModel: nowPlayingVM))
            .frame(width: miniPlayerWidth)
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGFloat.self) {
                $0.frame(in: .global).minY
            } action: {
                topChanged($0)
            }
            .frame(
                width: layout.frame.width,
                height: max(0, layout.frame.maxY - layout.bottomPadding),
                alignment: .bottom
            )
            .offset(x: layout.frame.minX + layout.horizontalOffset)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .transaction { transaction in
                transaction.animation = nil
                transaction.disablesAnimations = true
            }
            .transition(.identity)
        }
    }

    static func width(in layout: RootChromeLayout) -> CGFloat {
        guard layout.showsMiniPlayer, layout.hasRenderableFrame else { return 0 }
        return min(620, max(layout.frame.width - 28, 0))
    }
}
#endif
