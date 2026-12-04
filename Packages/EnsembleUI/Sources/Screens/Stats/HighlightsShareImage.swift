#if !os(tvOS)
import CoreTransferable
import EnsembleCore
import EnsembleDesignTokens
import SwiftUI
import UniformTypeIdentifiers

/// The story-sized card a reel ends on and shares: the period, minutes, top artist, top three songs and the top
/// album. Its backdrop is the top album's artwork, else the accent colour. Nothing about accounts, servers or
/// devices, no profile photo, and no hidden media.
struct HighlightsShareContent {
    static let size = CGSize(width: 1080, height: 1920)

    let periodTitle: String
    let minutes: Int
    let artist: String?
    let songs: [(title: String, artist: String)]
    let albumTitle: String?
    /// Resolved before rendering: `ImageRenderer` does not wait for images that load later.
    let albumArtwork: PlatformImage?

    init(reel: HighlightReel, albumArtwork: PlatformImage?) {
        let snapshot = reel.snapshot
        periodTitle = StatsFormat.periodTitle(for: snapshot, period: snapshot.period)
        minutes = StatsFormat.minuteCount(snapshot.totalSeconds)
        artist = reel.topArtist?.title
        songs = reel.songs.prefix(3).map { ($0.title, $0.subtitle ?? StatsService.unknownArtistName) }
        albumTitle = reel.topAlbum?.title
        self.albumArtwork = albumArtwork
    }

    /// The card in words, shared when the picture cannot be drawn.
    var text: String {
        var lines = ["My Ensemble Highlights, \(periodTitle): \(StatsFormat.counted(minutes, "minute", "minutes")) listened."]
        if let artist { lines.append("Top artist: \(artist)") }
        for (offset, song) in songs.enumerated() { lines.append("\(offset + 1). \(song.title) – \(song.artist)") }
        if let albumTitle { lines.append("Top album: \(albumTitle)") }
        return lines.joined(separator: "\n")
    }
}

struct HighlightsShareCard: View {
    let content: HighlightsShareContent

    /// Fixed type sizes and line limits, chosen so every block at its most lines fits the card (`tallest`): long
    /// titles truncate, nothing shrinks or overlaps, and song titles stay larger than the artist names under them.
    enum Layout {
        static let padding: CGFloat = 90
        static let gap: CGFloat = 36
        /// Generous: system font lines run about 1.2 times their size.
        static let lineHeight: CGFloat = 1.25
        static let brand: CGFloat = 44
        static let period: CGFloat = 36
        static let minutes: CGFloat = 230
        static let minutesCaption: CGFloat = 52
        static let label: CGFloat = 34
        static let labelGap: CGFloat = 14
        static let artist: CGFloat = 68
        static let songTitle: CGFloat = 46
        static let songArtist: CGFloat = 34
        static let songGap: CGFloat = 18
        static let album: CGFloat = 340
        static let albumTitle: CGFloat = 46

        static func lines(_ size: CGFloat, _ count: Int = 1) -> CGFloat { size * lineHeight * CGFloat(count) }

        /// The card's content with every block present and every text at its line limit.
        static var tallest: CGFloat {
            let header = lines(brand) + lines(period) + lines(minutes) + lines(minutesCaption)
            let artistBlock = lines(label) + labelGap + lines(artist, 2)
            let songsBlock = lines(label) + labelGap + 3 * (lines(songTitle, 2) + lines(songArtist)) + 2 * songGap
            return header + artistBlock + songsBlock + album + 4 * gap
        }

        static var fits: Bool { tallest <= HighlightsShareContent.size.height - 2 * padding }
    }

    var body: some View {
        ZStack {
            HighlightsBackdrop(photo: content.albumArtwork)
            VStack(alignment: .leading, spacing: Layout.gap) {
                Text("Ensemble")
                    .font(.system(size: Layout.brand, weight: .heavy, design: .rounded))
                    .opacity(0.9)
                VStack(alignment: .leading, spacing: 0) {
                    Text(content.periodTitle)
                        .font(.system(size: Layout.period, weight: .bold))
                        .textCase(.uppercase)
                        .opacity(0.8)
                    // Narrower for a long number only; its height never grows.
                    Text(content.minutes.formatted())
                        .font(.system(size: Layout.minutes, weight: .heavy, design: .rounded))
                        .lineLimit(1)
                        .minimumScaleFactor(0.4)
                    Text(content.minutes == 1 ? "minute listened" : "minutes listened")
                        .font(.system(size: Layout.minutesCaption, weight: .bold))
                }
                if let artist = content.artist {
                    block("Top Artist") {
                        Text(artist).font(.system(size: Layout.artist, weight: .heavy)).lineLimit(2)
                    }
                }
                if !content.songs.isEmpty {
                    block("Top Songs") {
                        VStack(alignment: .leading, spacing: Layout.songGap) {
                            ForEach(Array(content.songs.enumerated()), id: \.offset) { offset, song in
                                HStack(alignment: .firstTextBaseline, spacing: 22) {
                                    Text("\(offset + 1)").font(.system(size: 52, weight: .heavy, design: .rounded)).frame(width: 44)
                                    VStack(alignment: .leading, spacing: 0) {
                                        Text(song.title).font(.system(size: Layout.songTitle, weight: .bold)).lineLimit(2)
                                        Text(song.artist).font(.system(size: Layout.songArtist, weight: .medium)).opacity(0.75).lineLimit(1)
                                    }
                                }
                            }
                        }
                    }
                }
                // Straight after the songs: no band of empty space above it when the lists are short.
                if let title = content.albumTitle { albumBlock(title) }
            }
            .truncationMode(.tail)
            .padding(Layout.padding)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .foregroundColor(.white)
        .environment(\.colorScheme, .dark)
        .frame(width: HighlightsShareContent.size.width, height: HighlightsShareContent.size.height)
    }

    private func block<Body: View>(_ label: String, @ViewBuilder _ body: () -> Body) -> some View {
        VStack(alignment: .leading, spacing: Layout.labelGap) {
            Text(label).font(.system(size: Layout.label, weight: .bold)).textCase(.uppercase).opacity(0.75)
            body()
        }
    }

    private func albumBlock(_ title: String) -> some View {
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
            .frame(width: Layout.album, height: Layout.album)
            .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
            .shadow(color: .black.opacity(0.4), radius: 30, y: 16)
            block("Top Album") {
                Text(title).font(.system(size: Layout.albumTitle, weight: .bold)).lineLimit(3)
            }
        }
    }
}

/// The card drawn for one reel. The reel's summary page shows this very picture and Share sends it, so what is seen is
/// what is sent; it is used only for the reel it was drawn for.
struct HighlightsRenderedCard {
    let reelID: UUID
    let content: HighlightsShareContent
    /// Nil when the picture could not be drawn; the card is then shared as text.
    let image: PlatformImage?
}

enum HighlightsShareImage {
    /// The top album's artwork, as the album tile shows it: the album's, else the track it was heard as.
    @MainActor
    static func albumArtwork(for reel: HighlightReel, deps: DependencyContainer) async -> PlatformImage? {
        guard let album = reel.topAlbum, let request = HighlightsHeroArtwork.request(.albums, album, items: reel.items) else { return nil }
        return await deps.artworkLoader.resolvedImage(for: request)?.image
    }

    @MainActor
    static func render(_ content: HighlightsShareContent, for reel: HighlightReel) -> HighlightsRenderedCard {
        assert(HighlightsShareCard.Layout.fits, "the share card's longest content no longer fits; reduce a size in Layout")
        let renderer = ImageRenderer(content: HighlightsShareCard(content: content))
        renderer.proposedSize = ProposedViewSize(HighlightsShareContent.size)
        renderer.scale = 1
        #if canImport(UIKit)
        let image = renderer.uiImage
        #elseif canImport(AppKit)
        let image = renderer.nsImage
        #endif
        if image == nil { EnsembleLogger.info("Highlights: the share card could not be drawn; sharing it as text") }
        return HighlightsRenderedCard(reelID: reel.id, content: content, image: image)
    }
}

/// Share for the card on the summary page. While the card is drawn (nil) it shows progress; if it could not be drawn
/// it shares the card as text.
struct HighlightsShareButton: View {
    let card: HighlightsRenderedCard?

    var body: some View {
        if let card {
            if let image = card.image.map(Image.init(platformImage:)) {
                ShareLink(item: image, preview: SharePreview("My Ensemble Highlights", image: image)) {
                    label("Share", systemImage: "square.and.arrow.up")
                }
            } else {
                ShareLink(item: card.content.text, preview: SharePreview("My Ensemble Highlights")) {
                    label("Share as Text", systemImage: "text.quote")
                }
            }
        } else {
            Button {} label: {
                HStack(spacing: EnsembleDesign.Spacing.sm) {
                    ProgressView().tint(.white)
                    Text("Share")
                }
                .font(.headline)
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity, minHeight: 44)
            }
            .disabled(true)
            .accessibilityLabel("Share, preparing the picture")
        }
    }

    /// White, as the Close button's icon is: under the tinted glass the label took the tint and vanished.
    private func label(_ title: String, systemImage: String) -> some View {
        Label(title, systemImage: systemImage)
            .labelStyle(.titleAndIcon)
            .font(.headline)
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, minHeight: 44)
    }
}
#endif
