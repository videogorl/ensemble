import Foundation

/// The pages of the Stats highlight reel for one period and source, chosen once when the reel
/// opens. It holds everything the pages draw, so a later reload cannot change them mid-play.
public struct HighlightReel: Identifiable, Sendable {
    public enum Page: Equatable, Sendable {
        case total
        /// The period's parts with the most listening.
        case busiestParts
        case artist
        case song
        case album
        /// Each part's top artist, song or album.
        case byPart(StatsEntry.Kind)
        case insight(InsightCard)
        case summary

        /// The accessibility identifier suffix.
        public var name: String {
            switch self {
            case .total: return "total"
            case .busiestParts: return "busiestParts"
            case .artist: return "artist"
            case .song: return "song"
            case .album: return "album"
            case .byPart(let kind): return "byPart.\(kind.rawValue)"
            case .insight(let card): return "insight.\(card.kind.rawValue)"
            case .summary: return "summary"
            }
        }
    }

    /// One part's tile on a by-part page: the part, and its top visible entry, nil when it has none to name.
    public struct PartTile: Equatable, Identifiable, Sendable {
        public let part: StatsPeriodPart
        public let entry: StatsEntry?
        public var id: Date { part.id }
    }

    /// A reel needs at least this many pages to be offered.
    public static let minimumPages = 3
    /// The most insight pages a reel shows; one when it has by-part pages, so the reel does not run long.
    static let maxInsightPages = 2
    /// The lead entry and the four small ones after it.
    static let entriesPerPage = 5
    /// The top artist and up to eight around it, as the Artist Orbit draws them.
    static let orbitArtistCount = 9
    /// Covers behind the first page.
    static let mosaicCoverCount = 24
    /// Parts listed on the busiest-parts page.
    public static let busiestPartsShown = 5
    /// A by-part page needs at least this many parts with someone to name.
    static let minimumNamedParts = 2

    public let id = UUID()
    public let pages: [Page]
    public let snapshot: StatsSnapshot
    /// Visible entries by minutes, best first.
    public let artists: [StatsEntry]
    public let songs: [StatsEntry]
    public let albums: [StatsEntry]
    /// The visible artists the artist page's orbit draws, the top one first.
    public let orbitArtists: [StatsEntry]
    /// Visible albums, then artists, for the first page's mosaic.
    public let mosaicEntries: [StatsEntry]
    /// More visible songs by minutes, for the reel's music to choose from.
    public let songPool: [StatsEntry]
    /// The library rows for the entries, for artwork.
    public let items: StatsLibraryItems
    /// How the period was split, when it was.
    public let partUnit: StatsPeriodParts.Unit?
    /// The parts with listening, most first, for the busiest-parts page.
    public let busiestParts: [StatsPeriodPart]
    /// Each kind's tiles for its by-part page, one per part in order.
    public let partTiles: [StatsEntry.Kind: [PartTile]]
    /// How much of the period had passed when the reel opened; nil for all time.
    public let elapsed: TimeInterval?

    public var topArtist: StatsEntry? { artists.first }
    public var topSong: StatsEntry? { songs.first }
    public var topAlbum: StatsEntry? { albums.first }

    /// The sentence that sets the total against something as long, for the first page.
    public func timeComparison(periodPhrase: String) -> String? {
        let minutes = Int((snapshot.totalSeconds / 60).rounded())
        let start = snapshot.interval.map { Int($0.start.timeIntervalSince1970) } ?? 0
        return ListeningTimeComparison.sentence(
            seconds: snapshot.totalSeconds, elapsed: elapsed, periodPhrase: periodPhrase,
            seed: "\(snapshot.period.range.rawValue)|\(start)|\(minutes)"
        )
    }

    /// Builds the reel, or nil when fewer than `minimumPages` pages have data. `candidates` are the
    /// ranked entries `items` was resolved for; hidden media never appears, though its time counts
    /// in the total. `insights` are the cards the user has not hidden, in their order. `parts` is the period
    /// split by `StatsService.periodParts`, its entries resolved in `items` too.
    public static func make(
        snapshot: StatsSnapshot,
        candidates: [StatsEntry],
        items: StatsLibraryItems,
        insights: [InsightCard],
        parts: StatsPeriodParts? = nil,
        now: Date = Date()
    ) -> HighlightReel? {
        guard !snapshot.isEmpty else { return nil }
        func visible(_ kind: StatsEntry.Kind, _ limit: Int) -> [StatsEntry] {
            Array(items.visible(candidates.filter { $0.kind == kind }).prefix(limit))
        }
        let artists = visible(.artist, entriesPerPage)
        let songs = visible(.song, entriesPerPage)
        let albums = visible(.album, entriesPerPage)

        // A week's days have no leaders; the other units name one per part.
        let partTiles: [StatsEntry.Kind: [PartTile]] = parts.map { parts in
            guard parts.unit != .day else { return [:] }
            var tiles: [StatsEntry.Kind: [PartTile]] = [:]
            for kind in [StatsEntry.Kind.artist, .song, .album] {
                let row = parts.parts.map { PartTile(part: $0, entry: items.visible($0.top(kind)).first) }
                if row.filter({ $0.entry != nil }).count >= minimumNamedParts { tiles[kind] = row }
            }
            return tiles
        } ?? [:]
        let busiest = parts?.ranked(limit: busiestPartsShown) ?? []

        var pages: [Page] = [.total]
        if busiest.count >= 2 { pages.append(.busiestParts) }
        for (page, kind, entries) in [(Page.artist, StatsEntry.Kind.artist, artists), (.song, .song, songs), (.album, .album, albums)] {
            if !entries.isEmpty { pages.append(page) }
            if partTiles[kind] != nil { pages.append(.byPart(kind)) }
        }
        let insightLimit = partTiles.isEmpty ? maxInsightPages : 1
        pages += insightPages(from: insights, totalMinutes: StatsService.minuteCount(snapshot.totalSeconds), limit: insightLimit)
            .map(Page.insight)
        // The summary repeats the top picks, so it needs at least one.
        if !(artists.isEmpty && songs.isEmpty && albums.isEmpty) { pages.append(.summary) }

        guard pages.count >= minimumPages else { return nil }
        let elapsed = snapshot.period.range == .allTime ? nil : snapshot.interval.map { min(now, $0.end).timeIntervalSince($0.start) }
        return HighlightReel(
            pages: pages, snapshot: snapshot, artists: artists, songs: songs, albums: albums,
            orbitArtists: visible(.artist, orbitArtistCount),
            mosaicEntries: visible(.album, mosaicCoverCount) + visible(.artist, mosaicCoverCount),
            songPool: visible(.song, 20), items: items,
            partUnit: parts?.unit, busiestParts: busiest, partTiles: partTiles, elapsed: elapsed
        )
    }

    /// The insights that get pages, from the user's cards in their order. Sources stays in Insights only. Top Album
    /// is left out, since the album page already says it, and so is Listening Time when its number is the total the
    /// first page shows.
    static func insightPages(from insights: [InsightCard], totalMinutes: String? = nil, limit: Int = maxInsightPages) -> [InsightCard] {
        let usable = insights.filter {
            $0.kind != .sources && $0.kind != .topAlbum && !($0.kind == .listeningTime && $0.number == totalMinutes)
        }
        return Array(usable.prefix(limit))
    }
}
