#if !os(tvOS)
import EnsembleCore
import SwiftUI

struct NowPlayingArtistBackdrop<Fallback: View>: View {
    let viewModel: NowPlayingViewModel
    let animates: Bool
    let reduceMotion: Bool
    let usesDarkPresentation: Bool
    let wash: Color
    @ViewBuilder let fallback: Fallback
    @Environment(DependencyContainer.self) private var dependencies
    @State private var artwork: Artwork?
    @State private var clock = NowPlayingBackdropClock()

    private struct Artwork {
        let reference: NowPlayingViewModel.ArtistBackdropReference
        let name: String
        let image: PlatformImage
    }

    var body: some View {
        let reference = viewModel.artistBackdropReference
        let isRunning = animates && artwork != nil
        ZStack {
            fallback
            GeometryReader { geometry in
                TimelineView(.animation(minimumInterval: 1.0 / 15, paused: !isRunning)) { context in
                    let time = clock.time(at: context.date, isRunning: isRunning)
                    let progress = reduceMotion ? 0.5 : (1 - cos(time * .pi / 48)) / 2
                    ZStack {
                        if let artwork {
                            artistArtwork(artwork, size: geometry.size, progress: progress)
                                .id(ObjectIdentifier(artwork.image))
                                .transition(.opacity)
                        }
                    }
                    .frame(width: geometry.size.width, height: geometry.size.height)
                    .clipped()
                    .animation(
                        reduceMotion ? nil : .easeInOut(duration: BlurredArtworkBackground.imageChangeDuration),
                        value: artwork.map { ObjectIdentifier($0.image) }
                    )
                    .onChange(of: time, initial: true) { _, time in
                        clock.recordFrame(at: time)
                    }
                }
            }
        }
        .overlay {
            Rectangle()
                .fill(.regularMaterial)
                .mask {
                    LinearGradient(
                        stops: [
                            .init(color: .clear, location: 0.42),
                            .init(color: .black, location: 0.72),
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                }
        }
        .onChange(of: isRunning, initial: true) { _, isRunning in
            clock.setRunning(isRunning)
        }
        .task(id: reference) {
            guard !Task.isCancelled else { return }
            guard let reference else {
                artwork = nil
                return
            }
            let changes = dependencies.libraryChanges.events([.artworkServersAvailable, .artworkCachesCleared])
            await loadArtwork(for: reference)
            for await change in changes where artwork?.reference != reference || change == .artworkCachesCleared {
                await loadArtwork(for: reference)
            }
        }
    }

    private func artistArtwork(_ artwork: Artwork, size: CGSize, progress: Double) -> some View {
        ZStack {
            ResolvedArtworkImageView(image: artwork.image)
                .frame(width: size.width, height: size.height)
                .clipped()
                .scaleEffect(1.08 + 0.12 * progress)
                .offset(x: size.width * (progress - 0.5) * 0.06, y: size.height * (0.5 - progress) * 0.04)

            RadialGradient(
                colors: [wash.opacity(0.08), wash.opacity(0.30)],
                center: .center,
                startRadius: 0,
                endRadius: max(size.width, size.height) * 0.72
            )
            Text(verbatim: artwork.name)
                .font(.system(size: min(size.width * 0.26, size.height * 0.27), weight: .black))
                .lineLimit(2)
                .minimumScaleFactor(0.3)
                .multilineTextAlignment(.center)
                .foregroundStyle((usesDarkPresentation ? Color.white : Color.black).opacity(0.32))
                .padding(.horizontal, 16)
        }
    }

    private func loadArtwork(for reference: NowPlayingViewModel.ArtistBackdropReference) async {
        guard !Task.isCancelled else { return }
        let resolved: Artwork?
        if let backdrop = await viewModel.artistBackdrop(for: reference), !Task.isCancelled,
            let image = await viewModel.image(for: backdrop)
        {
            resolved = Artwork(reference: reference, name: backdrop.name, image: image)
        } else {
            resolved = nil
        }
        guard !Task.isCancelled, viewModel.artistBackdropReference == reference else { return }
        artwork = resolved
    }
}
#endif
