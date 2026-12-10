#if !os(tvOS)
import EnsembleCore
import SwiftUI

struct NowPlayingArtistBackdrop<Fallback: View>: View {
    let viewModel: NowPlayingViewModel
    let animates: Bool
    let usesDarkPresentation: Bool
    let wash: Color
    @ViewBuilder let fallback: Fallback
    @Environment(DependencyContainer.self) private var dependencies
    @State private var artwork: Artwork?

    private struct Artwork {
        let reference: NowPlayingViewModel.ArtistBackdropReference
        let name: String
        let image: PlatformImage
    }

    var body: some View {
        let reference = viewModel.artistBackdropReference
        Group {
            if let artwork, artwork.reference == reference {
                GeometryReader { geometry in
                    ZStack {
                        TimelineView(.animation(minimumInterval: 1.0 / 15, paused: !animates)) { context in
                            let elapsed = context.date.timeIntervalSinceReferenceDate
                            let progress = animates ? (1 - cos(elapsed * .pi / 48)) / 2 : 0.5
                            ResolvedArtworkImageView(image: artwork.image)
                                .frame(width: geometry.size.width, height: geometry.size.height)
                                .clipped()
                                .scaleEffect(1.08 + 0.12 * progress)
                                .offset(
                                    x: geometry.size.width * (progress - 0.5) * 0.06,
                                    y: geometry.size.height * (0.5 - progress) * 0.04
                                )
                        }

                        wash.opacity(0.24)

                        Text(verbatim: artwork.name)
                            .font(
                                .system(
                                    size: min(geometry.size.width * 0.26, geometry.size.height * 0.27), weight: .black)
                            )
                            .lineLimit(2)
                            .minimumScaleFactor(0.3)
                            .multilineTextAlignment(.center)
                            .foregroundStyle((usesDarkPresentation ? Color.white : Color.black).opacity(0.18))
                            .padding(.horizontal, 16)
                    }
                    .clipped()
                }
            } else {
                fallback
            }
        }
        .task(id: reference) {
            guard !Task.isCancelled else { return }
            artwork = nil
            guard let reference else { return }
            let changes = dependencies.libraryChanges.events([.artworkServersAvailable, .artworkCachesCleared])
            await loadArtwork(for: reference)
            for await change in changes where artwork == nil || change == .artworkCachesCleared {
                if change == .artworkCachesCleared { artwork = nil }
                await loadArtwork(for: reference)
            }
        }
    }

    private func loadArtwork(for reference: NowPlayingViewModel.ArtistBackdropReference) async {
        guard !Task.isCancelled,
            let backdrop = await viewModel.artistBackdrop(for: reference),
            !Task.isCancelled,
            let image = await viewModel.image(for: backdrop),
            !Task.isCancelled
        else { return }
        artwork = Artwork(reference: reference, name: backdrop.name, image: image)
    }
}
#endif
