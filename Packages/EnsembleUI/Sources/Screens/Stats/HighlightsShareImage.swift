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

    var body: some View {
        ZStack {
            HighlightsBackdrop(photo: content.albumArtwork)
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
                    Text(content.minutes == 1 ? "minute listened" : "minutes listened")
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
                                        // Two lines, then smaller, rather than cut mid-word; the card has room for three songs either way.
                                        Text(song.title).font(.system(size: 46, weight: .bold)).lineLimit(2).minimumScaleFactor(0.6)
                                        Text(song.artist).font(.system(size: 34, weight: .medium)).opacity(0.75).lineLimit(1)
                                    }
                                }
                            }
                        }
                    }
                }
                Spacer(minLength: 0)
                if let title = content.albumTitle { albumBlock(title) }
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
            .frame(width: 420, height: 420)
            .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
            .shadow(color: .black.opacity(0.4), radius: 30, y: 16)
            block("Top Album") {
                Text(title).font(.system(size: 50, weight: .bold)).lineLimit(3).minimumScaleFactor(0.6)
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
