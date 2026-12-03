import Foundation

/// The pages of the Stats highlight reel for one period and source, chosen once when the reel
/// opens. It holds everything the pages draw, so a later reload cannot change them mid-play.
public struct HighlightReel: Identifiable, Sendable {
    public enum Page: Equatable, Sendable {
        case total
        case artist
        case song
        case album
        case insight(InsightCard)
        case summary

        /// The accessibility identifier suffix.
        public var name: String {
            switch self {
            case .total: return "total"
            case .artist: return "artist"
            case .song: return "song"
            case .album: return "album"
            case .insight(let card): return "insight.\(card.kind.rawValue)"
            case .summary: return "summary"
            }
        }
    }

    /// A reel needs at least this many pages to be offered.
    public static let minimumPages = 3
    /// The most insight pages a reel shows.
    static let maxInsightPages = 2
    /// The lead entry and the four small ones after it.
    static let entriesPerPage = 5

    public let id = UUID()
    public let pages: [Page]
    public let snapshot: StatsSnapshot
    /// Visible entries by minutes, best first.
    public let artists: [StatsEntry]
    public let songs: [StatsEntry]
    public let albums: [StatsEntry]
    /// More visible songs by minutes, for the reel's music to choose from.
    public let songPool: [StatsEntry]
    /// The library rows for the entries, for artwork.
    public let items: StatsLibraryItems

    public var topArtist: StatsEntry? { artists.first }
    public var topSong: StatsEntry? { songs.first }
    public var topAlbum: StatsEntry? { albums.first }

    /// Builds the reel, or nil when fewer than `minimumPages` pages have data. `candidates` are the
    /// ranked entries `items` was resolved for; hidden media never appears, though its time counts
    /// in the total. `insights` are the cards the user has not hidden, in their order.
    public static func make(
        snapshot: StatsSnapshot,
        candidates: [StatsEntry],
        items: StatsLibraryItems,
        insights: [InsightCard]
    ) -> HighlightReel? {
        guard !snapshot.isEmpty else { return nil }
        func top(_ kind: StatsEntry.Kind) -> [StatsEntry] {
            Array(items.visible(candidates.filter { $0.kind == kind }).prefix(entriesPerPage))
        }
        let artists = top(.artist)
        let songs = top(.song)
        let albums = top(.album)
        let songPool = Array(items.visible(candidates.filter { $0.kind == .song }).prefix(20))

        var pages: [Page] = [.total]
        if !artists.isEmpty { pages.append(.artist) }
        if !songs.isEmpty { pages.append(.song) }
        if !albums.isEmpty { pages.append(.album) }
        pages += insightPages(from: insights, totalMinutes: StatsService.minuteCount(snapshot.totalSeconds)).map(Page.insight)
        // The summary repeats the top picks, so it needs at least one.
        if !(artists.isEmpty && songs.isEmpty && albums.isEmpty) { pages.append(.summary) }

        guard pages.count >= minimumPages else { return nil }
        return HighlightReel(
            pages: pages, snapshot: snapshot, artists: artists, songs: songs, albums: albums, songPool: songPool, items: items
        )
    }

    /// The insights that get pages, from the user's cards in their order: Sources first when Apple Music and Plex
    /// both had listening (the one fact only Ensemble has), then the rest as arranged. Top Album is left out, since
    /// the album page already says it, and so is Listening Time when its number is the total the first page shows.
    static func insightPages(from insights: [InsightCard], totalMinutes: String? = nil) -> [InsightCard] {
        let usable = insights.filter { $0.kind != .topAlbum && !($0.kind == .listeningTime && $0.number == totalMinutes) }
        let lead = usable.filter(\.mixesAppleMusicAndPlex)
        return Array((lead + usable.filter { !$0.mixesAppleMusicAndPlex }).prefix(maxInsightPages))
    }
}
