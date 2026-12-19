import Foundation

/// How an entry's place in a ranked list changed against the previous period.
public enum RankMovement: Equatable, Sendable {
    /// Ranks higher than before, by `places`.
    case up(places: Int, from: Int)
    case down(places: Int, from: Int)
    /// Same place, or listened to before but not ranked by this measure: no marker.
    case same
    /// Not listened to in the previous period.
    case new
}

/// The previous period's full ranking by id, for each kind and measure, so a list can mark movement.
/// Ranks are not capped at the list's 100: an entry that was ranked 140th and is now 60th moved up.
public struct StatsPreviousRanking: Equatable, Sendable {
    /// Rank (1 is first) by `StatsEntry.id`, keyed `"<kind>|<metric>"`.
    let ranks: [String: [String: Int]]
    /// Everything heard in the previous period, by either measure: a play of unknown length still counts.
    let heard: Set<String>
    /// The period on screen is in its first days, when nearly everything heard is new to it.
    var isEarly = false

    /// "New" says nothing against a previous list this short.
    static let newMarkerMinimumEntries = 10
    /// …or while the period on screen is this many days old or younger.
    static let newMarkerQuietDays = 3

    init(ranks: [String: [String: Int]], heard: Set<String>) {
        self.ranks = ranks
        self.heard = heard
    }

    /// Nil when the previous period holds no listening (of either measure). Entries in `hidden` are left out,
    /// so previous places count the same visible entries the current lists show.
    init?(_ previous: StatsSnapshot, hidden: Set<String> = []) {
        guard !previous.songs.isEmpty else { return nil }
        var ranks: [String: [String: Int]] = [:]
        var heard = Set<String>()
        for metric in StatsMetric.allCases {
            let lists: [(StatsEntry.Kind, [StatsEntry])] = [
                (.song, previous.topSongs(by: metric, limit: .max)),
                (.artist, previous.topArtists(by: metric, limit: .max)),
                (.album, previous.topAlbums(by: metric, limit: .max)),
            ]
            for (kind, all) in lists {
                let entries = all.filter { !hidden.contains($0.id) }
                ranks["\(kind.rawValue)|\(metric.rawValue)"] = Dictionary(
                    uniqueKeysWithValues: entries.enumerated().map { ($1.id, $0 + 1) }
                )
                heard.formUnion(entries.map(\.id))
            }
        }
        self.init(ranks: ranks, heard: heard)
    }

    /// The movement of `entry`, now at `rank` (1 is first) under `metric`.
    public func movement(of entry: StatsEntry, rank: Int, by metric: StatsMetric) -> RankMovement {
        if let before = ranks["\(entry.kind.rawValue)|\(metric.rawValue)"]?[entry.id] {
            if before > rank { return .up(places: before - rank, from: before) }
            if before < rank { return .down(places: rank - before, from: before) }
            return .same
        }
        return heard.contains(entry.id) ? .same : .new
    }

    /// The marker a list shows: `movement`, without "new" while it would mark nearly every row (`marksNew`).
    public func marker(of entry: StatsEntry, rank: Int, by metric: StatsMetric) -> RankMovement {
        let movement = movement(of: entry, rank: rank, by: metric)
        return movement == .new && !marksNew(entry.kind, by: metric) ? .same : movement
    }

    /// Whether a list of `kind` ranked by `metric` marks new entries: not in the period's first days, and not
    /// when the previous period ranked fewer than `newMarkerMinimumEntries`.
    public func marksNew(_ kind: StatsEntry.Kind, by metric: StatsMetric) -> Bool {
        !isEarly && (ranks["\(kind.rawValue)|\(metric.rawValue)"]?.count ?? 0) >= Self.newMarkerMinimumEntries
    }
}

extension StatsService {
    /// How far down each previous list is checked for hidden entries.
    static let previousCheckedRanks = 200

    /// The ranking of the period before `snapshot`'s, from one grouped fetch over the span and sources the
    /// snapshot was built for, with its artist identities. Nil for all time, and when the previous period
    /// has no listening (the first period of history), so nothing is flagged new.
    public func previousRanking(
        for snapshot: StatsSnapshot,
        now: Date = Date(),
        hiddenIDs: @Sendable ([StatsEntry]) async -> Set<String> = { _ in [] }
    ) async throws -> StatsPreviousRanking? {
        guard let interval = snapshot.previousInterval else { return nil }
        let fetched = try await reader.trackTotals(in: interval, sources: snapshot.sources)
        let totals = snapshot.artistNames.resolving(fetched)
        let songs = Self.songs(from: totals)
        let previous = StatsSnapshot(
            period: snapshot.period, interval: interval, totalSeconds: totals.reduce(0) { $0 + $1.seconds }, previousSeconds: nil,
            songCount: songs.count, artistCount: 0, buckets: [],
            songs: songs, artists: Self.artists(from: totals), albums: Self.albums(from: totals),
            sources: snapshot.sources, previousInterval: nil, artistNames: snapshot.artistNames
        )
        // Hidden entries are not on the lists, so they hold no previous place either. The top of each list is
        // checked, which is every place a visible entry's rank could shift by.
        let top = Self.previousCheckedRanks
        let candidates = StatsMetric.allCases.flatMap {
            previous.topSongs(by: $0, limit: top) + previous.topArtists(by: $0, limit: top) + previous.topAlbums(by: $0, limit: top)
        }
        let unique = Dictionary(candidates.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var ranking = StatsPreviousRanking(previous, hidden: await hiddenIDs(Array(unique.values)))
        if let current = snapshot.interval, current.start <= now, now < current.end {
            let age = (calendar.dateComponents([.day], from: current.start, to: calendar.startOfDay(for: now)).day ?? 0) + 1
            ranking?.isEarly = age <= StatsPreviousRanking.newMarkerQuietDays
        }
        return ranking
    }
}
