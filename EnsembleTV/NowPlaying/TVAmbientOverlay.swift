import EnsembleCore
import EnsembleUI
import SwiftUI
import UIKit

/// Ambient Now Playing: artwork, title, a thin progress line and the time over the lifted backdrop.
struct TVAmbientOverlay: View {
    let viewModel: NowPlayingViewModel
    let track: Track
    @State private var progress = 0.0

    var body: some View {
        VStack {
            Spacer()
            HStack(alignment: .bottom, spacing: 32) {
                TVArtwork(image: viewModel.artworkProjection.artworkImage, size: 180)
                VStack(alignment: .leading, spacing: 6) {
                    Text(track.title).font(.title2.weight(.bold)).lineLimit(1)
                    Text([track.artistName, track.albumName].compactMap { $0 }.joined(separator: " — "))
                        .font(.callout).foregroundStyle(.secondary).lineLimit(1)
                    ProgressView(value: progress).tint(.white).frame(width: 420)
                }
                .id(track.playbackIdentity)
                .transition(.opacity.combined(with: .move(edge: .bottom)))
                Spacer()
                TimelineView(.everyMinute) { context in
                    Text(context.date, format: .dateTime.hour().minute())
                        .font(.title3.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            .padding(80)
            .background(LinearGradient(colors: [.clear, .black.opacity(0.6)], startPoint: .top, endPoint: .bottom))
        }
        .animation(.easeInOut(duration: 1), value: track.playbackIdentity)
        .ignoresSafeArea()
        .onReceive(viewModel.playbackProjection.progressPublisher) { progress = $0 }
    }
}

/// Square artwork with the shared corner radius; a note glyph stands in until the image loads.
struct TVArtwork: View {
    let image: UIImage?
    let size: CGFloat

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Color.white.opacity(0.1).overlay { Image(systemName: "music.note").font(.largeTitle).foregroundStyle(.secondary) }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.08, style: .continuous))
        .shadow(color: .black.opacity(0.4), radius: 30, y: 12)
    }
}
