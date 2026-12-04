import EnsembleCore
import EnsembleUI
import SwiftUI

/// 10-foot sizes for the browse screens. Text uses the semantic text styles, which tvOS already sizes for the room.
enum TVMetrics {
    static let shelfCard: CGFloat = 260
    static let artistShelfCard: CGFloat = 220
    static let gridCard: CGFloat = 230
    static let detailArtwork: CGFloat = 480
    static let cardGap: CGFloat = 48
    static let rowHeight: CGFloat = 76
    static let categoryColumn: CGFloat = 380
    static let gutter: CGFloat = 80

    /// Corner radius for the artwork a poster of this width wraps.
    static func posterCornerRadius(width: CGFloat = shelfCard, isCircular: Bool = false) -> CGFloat {
        isCircular ? ArtworkCornerRadius.circle(for: width) : ArtworkCornerRadius.square(for: width)
    }
}

/// Poster lockup: artwork over a title and subtitle. The enclosing `NavigationLink` or `Button` takes focus.
struct TVPosterLabel<Artwork: View>: View {
    let artwork: Artwork
    let title: String
    var subtitle: String?
    var width = TVMetrics.shelfCard
    var isCircular = false

    var body: some View {
        VStack(alignment: isCircular ? .center : .leading, spacing: 12) {
            artwork
                .frame(width: width, height: width)
            Text(title)
                .font(.callout.weight(.medium))
                .lineLimit(1)
            // Always a second line, so a row of posters stays level.
            Text(subtitle ?? " ")
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(width: width)
        .multilineTextAlignment(isCircular ? .center : .leading)
    }
}

/// A horizontally scrolling shelf. Its focus section sends Up and Down to the nearest card of the next shelf.
struct TVShelf<Item: Identifiable, Card: View>: View {
    let title: String
    let items: [Item]
    @ViewBuilder let card: (Item) -> Card

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(title)
                .font(.title3.weight(.bold))
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: TVMetrics.cardGap) {
                    ForEach(items) { card($0) }
                }
                .padding(.vertical, 32)
            }
            .scrollClipDisabled()
        }
        .focusSection()
    }
}

/// A poster-sized grid of cards, five across.
struct TVPosterGrid<Item: Identifiable, Card: View>: View {
    let items: [Item]
    @ViewBuilder let card: (Item) -> Card

    var body: some View {
        ScrollView {
            LazyVGrid(
                columns: Array(repeating: GridItem(.fixed(TVMetrics.gridCard), spacing: TVMetrics.cardGap), count: 5),
                alignment: .leading,
                spacing: 40
            ) {
                ForEach(items) { card($0) }
            }
            .padding(.vertical, 32)
        }
        .scrollClipDisabled()
    }
}

/// Focus lift for poster cards: scale and shadow, like the system lockup. The prototype's `.borderless`
/// showed no lift for generated artwork; try it with real artwork on the TV.
struct TVPosterButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Styled(configuration: configuration)
    }

    private struct Styled: View {
        @Environment(\.isFocused) private var isFocused
        let configuration: Configuration

        var body: some View {
            configuration.label
                .scaleEffect(isFocused ? 1.1 : (configuration.isPressed ? 0.97 : 1), anchor: .top)
                .shadow(color: .black.opacity(isFocused ? 0.5 : 0), radius: 24, y: 16)
                .zIndex(isFocused ? 1 : 0)
                .animation(.easeOut(duration: 0.18), value: isFocused)
        }
    }
}

/// The focus platter of a list row.
struct TVRowButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Styled(configuration: configuration)
    }

    private struct Styled: View {
        @Environment(\.isFocused) private var isFocused
        let configuration: Configuration

        var body: some View {
            configuration.label
                .foregroundStyle(isFocused ? Color.black : Color.primary)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(isFocused ? Color.white : Color.clear)
                        .shadow(color: .black.opacity(isFocused ? 0.35 : 0), radius: 16, y: 8)
                )
                .scaleEffect(isFocused ? 1.02 : (configuration.isPressed ? 0.98 : 1))
                .animation(.easeOut(duration: 0.15), value: isFocused)
        }
    }
}

/// A track row. Click plays from it; long press opens the actions the iPhone puts in swipe actions and its row menu.
struct TVTrackRow: View {
    let track: Track
    var showsArtwork = true
    var number: Int?
    /// A Shared Playlist row stays selectable when its song is unavailable, so selecting it can say why, and has no
    /// long-press actions, which would queue the copy shown instead of choosing again.
    var isInSharedPlaylist = false
    /// Whether this row is the one playing, where the list decides it rather than the song.
    var isPlaying: Bool?
    let action: () -> Void

    @Environment(TVShell.self) private var shell

    var body: some View {
        let availability = availability
        let reason = track.unavailableReason ?? track.platformUnplayableReason ?? availability?.userMessage
        Button(action: action) {
            HStack(spacing: 24) {
                if showsArtwork {
                    ArtworkView(track: track, size: .thumbnail, cornerRadius: 8, isResponsive: true)
                        .frame(width: 56, height: 56)
                } else {
                    Text(number.map(String.init) ?? "")
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(width: 44, alignment: .trailing)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(track.title).font(.callout).lineLimit(1)
                    if showsArtwork || reason != nil {
                        Text(subtitle(reason: reason)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer(minLength: 24)
                if isPlaying ?? (shell.nowPlaying.currentTrack?.playbackIdentity == track.playbackIdentity) {
                    Image(systemName: "speaker.wave.3.fill").foregroundStyle(.tint)
                }
                if shell.nowPlaying.isTrackFavorited(track) {
                    Image(systemName: "heart.fill").font(.caption).foregroundStyle(.pink)
                }
                Text(Self.clock(track.duration))
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 24)
            .frame(minHeight: TVMetrics.rowHeight)
        }
        .buttonStyle(TVRowButtonStyle())
        .contextMenu { if track.isPlayable && !isInSharedPlaylist { TVTrackActions(track: track) } }
        .disabled(!track.isPlayable && !isInSharedPlaylist)
        .opacity(track.isPlayable && availability?.canPlay != false ? 1 : 0.5)
        .accessibilityIdentifier("tv.track.\(track.title)")
    }

    private var availability: TrackAvailability? {
        guard isInSharedPlaylist else { return nil }
        let resolver = shell.dependencies.trackAvailabilityResolver
        _ = resolver.availabilityGeneration
        return resolver.availability(for: track)
    }

    private func subtitle(reason: String?) -> String {
        let detail = showsArtwork ? [track.artistName, track.albumName].compactMap { $0 }.joined(separator: " · ") : ""
        return [detail, reason].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private static func clock(_ seconds: TimeInterval) -> String {
        let total = Int(max(0, seconds))
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

/// The long-press actions for a track: the queue actions, favorite, and the way to its album and artist.
/// Add to Playlist is the one playlist mutation the TV offers.
struct TVTrackActions: View {
    let track: Track
    @Environment(TVShell.self) private var shell

    var body: some View {
        let isFavorited = shell.nowPlaying.isTrackFavorited(track)
        Button("Play Next", systemImage: "text.insert") { shell.playNext([track]) }
        Button("Play Last", systemImage: "text.append") { shell.playLast([track]) }
        Button("Add to Playlist…", systemImage: "text.badge.plus") { shell.addToPlaylist([track]) }
        Button(isFavorited ? "Unfavorite" : "Favorite", systemImage: isFavorited ? "heart.slash" : "heart") {
            Task { await shell.nowPlaying.toggleTrackFavorite(track) }
        }
        if let album = NavigationCoordinator.Destination.album(for: track) {
            Button("Go to Album", systemImage: "square.stack") { shell.open(album) }
        }
        if let artistId = track.artistRatingKey {
            Button("Go to Artist", systemImage: "music.mic") {
                shell.open(.artist(id: artistId, sourceKey: track.sourceCompositeKey))
            }
        }
    }
}

/// What Pin to Home pins: every source copy of a merged item, under one title, as the iPhone's menus do.
struct TVPinTarget {
    let type: PinnedItemType
    let title: String
    let items: [(id: String, sourceKey: String)]

    init(album: DisplayAlbum) {
        self.init(type: .album, title: album.title, items: album.albums.map { ($0.id, $0.sourceCompositeKey ?? "") })
    }

    init(artist: DisplayArtist) {
        self.init(type: .artist, title: artist.name, items: artist.artists.map { ($0.id, $0.sourceCompositeKey ?? "") })
    }

    init(playlist: DisplayPlaylist) {
        self.init(type: .playlist, title: playlist.title, items: playlist.playlists.map { ($0.id, $0.sourceCompositeKey ?? "") })
    }

    private init(type: PinnedItemType, title: String, items: [(id: String, sourceKey: String)]) {
        self.type = type
        self.title = title
        self.items = items
    }
}

/// Pin to Home or Unpin, on the shared pin store the iPhone uses.
struct TVPinButton: View {
    let target: TVPinTarget
    @Environment(TVShell.self) private var shell

    var body: some View {
        let manager = shell.dependencies.pinManager
        let isPinned = target.items.allSatisfy { manager.isPinned(id: $0.id, sourceKey: $0.sourceKey) }
        Button(isPinned ? "Unpin from Home" : "Pin to Home", systemImage: isPinned ? "pin.slash" : "pin") {
            if isPinned {
                manager.unpinAll(identities: Set(target.items.map { PinnedItem.sourceScopedID(id: $0.id, sourceKey: $0.sourceKey) }))
            } else {
                manager.pinAll(items: target.items.map { (id: $0.id, sourceKey: $0.sourceKey, type: target.type, title: target.title) })
            }
        }
    }
}

/// The long-press actions for an album, playlist or artist.
struct TVCollectionActions: View {
    var pin: TVPinTarget?
    /// A playlist's Add to Playlist… copies it as the iPhone does, rather than adding `tracks`.
    var copying: DisplayPlaylist?
    let tracks: () async -> [Track]
    @Environment(TVShell.self) private var shell

    var body: some View {
        Button("Play", systemImage: "play.fill") { Task { shell.play(await tracks()) } }
        Button("Shuffle", systemImage: "shuffle") { Task { shell.shuffle(await tracks()) } }
        Button("Play Next", systemImage: "text.insert") { Task { shell.playNext(await tracks()) } }
        Button("Play Last", systemImage: "text.append") { Task { shell.playLast(await tracks()) } }
        Button("Add to Playlist…", systemImage: "text.badge.plus") {
            Task {
                if let copying { await shell.addToPlaylist(copying: copying) } else { shell.addToPlaylist(await tracks()) }
            }
        }
        if let pin { TVPinButton(target: pin) }
    }
}
