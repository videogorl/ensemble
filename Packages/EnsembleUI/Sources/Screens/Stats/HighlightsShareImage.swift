#if !os(tvOS)
import CoreTransferable
import EnsembleCore
import EnsembleDesignTokens
import SwiftUI
import UniformTypeIdentifiers

/// The story-sized card a reel shares: the period, minutes, top artist, top three songs and the
/// top album's artwork. Nothing about accounts, servers or devices, and no hidden media.
struct HighlightsShareContent {
    static let size = CGSize(width: 1080, height: 1920)

    let periodTitle: String
    let minutes: Int
    let artist: String?
    let songs: [(title: String, artist: String)]
    let albumTitle: String?
    /// Resolved before rendering: `ImageRenderer` does not wait for images that load later.
    let albumArtwork: PlatformImage?
    let photo: PlatformImage?
}

struct HighlightsShareCard: View {
    let content: HighlightsShareContent

    var body: some View {
        ZStack {
            HighlightsBackdrop(photo: content.photo)
            VStack(alignment: .leading, spacing: 44) {
                Text("Ensemble")
                    .font(.system(size: 44, weight: .heavy, design: .rounded))
                    .opacity(0.9)
                VStack(alignment: .leading, spacing: 0) {
                    Text(content.periodTitle)
                        .font(.system(size: 36, weight: .bold))
                        .textCase(.uppercase)
                        .opacity(0.8)
                    Text(content.minutes.formatted())
                        .font(.system(size: 230, weight: .heavy, design: .rounded))
                        .lineLimit(1)
                        .minimumScaleFactor(0.4)
                    Text("minutes listened")
                        .font(.system(size: 52, weight: .bold))
                }
                if let artist = content.artist {
                    block("Top Artist") {
                        Text(artist).font(.system(size: 76, weight: .heavy)).lineLimit(2).minimumScaleFactor(0.5)
                    }
                }
                if !content.songs.isEmpty {
                    block("Top Songs") {
                        VStack(alignment: .leading, spacing: 18) {
                            ForEach(Array(content.songs.enumerated()), id: \.offset) { offset, song in
                                HStack(alignment: .firstTextBaseline, spacing: 22) {
                                    Text("\(offset + 1)").font(.system(size: 52, weight: .heavy, design: .rounded)).frame(width: 44)
                                    VStack(alignment: .leading, spacing: 0) {
                                        Text(song.title).font(.system(size: 46, weight: .bold)).lineLimit(1)
                                        Text(song.artist).font(.system(size: 34, weight: .medium)).opacity(0.75).lineLimit(1)
                                    }
                                }
                            }
                        }
                    }
                }
                Spacer(minLength: 0)
                albumBlock
            }
            .padding(90)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .foregroundColor(.white)
        .environment(\.colorScheme, .dark)
        .frame(width: HighlightsShareContent.size.width, height: HighlightsShareContent.size.height)
    }

    private func block<Body: View>(_ label: String, @ViewBuilder _ body: () -> Body) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(label).font(.system(size: 34, weight: .bold)).textCase(.uppercase).opacity(0.75)
            body()
        }
    }

    @ViewBuilder
    private var albumBlock: some View {
        HStack(alignment: .bottom, spacing: 36) {
            Group {
                if let image = content.albumArtwork {
                    Image(platformImage: image).resizable().scaledToFill()
                } else {
                    // The album left the library or its artwork would not load.
                    ZStack {
                        EnsembleDesign.Color.placeholderArtwork
                        Image(systemName: EnsembleDesign.Icon.album)
                            .font(.system(size: 120))
                            .foregroundColor(EnsembleDesign.Color.placeholderArtworkIcon)
                    }
                }
            }
            .frame(width: 420, height: 420)
            .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
            .shadow(color: .black.opacity(0.4), radius: 30, y: 16)
            if let title = content.albumTitle {
                block("Top Album") {
                    Text(title).font(.system(size: 50, weight: .bold)).lineLimit(3).minimumScaleFactor(0.6)
                }
            }
        }
    }
}

/// The share card as an image, rendered once the summary page is up so artwork can load first. It is shared as a
/// real `Image` item, which the share sheet treats as a picture (Save Image, Copy, AirDrop) rather than as data.
enum HighlightsShareImage {
    @MainActor
    static func render(for reel: HighlightReel, deps: DependencyContainer) async -> PlatformImage? {
        let snapshot = reel.snapshot
        var artwork: PlatformImage?
        if let album = reel.topAlbum, let request = artworkRequest(for: album, items: reel.items) {
            artwork = await deps.artworkLoader.resolvedImage(for: request)?.image
        }
        let content = HighlightsShareContent(
            periodTitle: StatsFormat.periodTitle(for: snapshot, period: snapshot.period),
            minutes: StatsFormat.minuteCount(snapshot.totalSeconds),
            artist: reel.topArtist?.title,
            songs: reel.songs.prefix(3).map { ($0.title, $0.subtitle ?? StatsService.unknownArtistName) },
            albumTitle: reel.topAlbum?.title,
            albumArtwork: artwork,
            photo: StatsProfilePhoto.load(in: deps)
        )
        let renderer = ImageRenderer(content: HighlightsShareCard(content: content))
        renderer.proposedSize = ProposedViewSize(HighlightsShareContent.size)
        renderer.scale = 1
        #if canImport(UIKit)
        return renderer.uiImage
        #elseif canImport(AppKit)
        return renderer.nsImage
        #endif
    }

    /// The same artwork the album tile shows: the album's, else the track it was heard as.
    @MainActor
    private static func artworkRequest(for entry: StatsEntry, items: StatsLibraryItems) -> ArtworkRequest? {
        if let album = items.albums[entry.id] { return ArtworkView(album: album, size: .detail).request }
        if let track = items.tracks[entry.id] { return ArtworkView(track: track, size: .detail).request }
        return nil
    }
}

/// Share for a reel: the card is drawn when the button appears and shared as an `Image`, so the share sheet offers
/// it as a picture. The button waits, disabled, until the picture exists.
struct HighlightsShareLink<Label: View>: View {
    let reel: HighlightReel
    @ViewBuilder let label: () -> Label
    @Environment(DependencyContainer.self) private var deps
    @State private var image: Image?

    var body: some View {
        Group {
            if let image {
                ShareLink(item: image, preview: SharePreview("My Ensemble Highlights", image: image)) { label() }
            } else {
                Button {} label: { label() }.disabled(true)
            }
        }
        .task(id: reel.id) {
            guard let picture = await HighlightsShareImage.render(for: reel, deps: deps) else { return }
            image = Image(platformImage: picture)
        }
    }
}
#endif
