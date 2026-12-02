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
    /// Everything heard in the previous period, whatever the measure.
    let heard: Set<String>

    init(ranks: [String: [String: Int]], heard: Set<String>) {
        self.ranks = ranks
        self.heard = heard
    }

    /// Nil when the previous period holds no listening.
    init?(_ previous: StatsSnapshot) {
        guard !previous.isEmpty else { return nil }
        var ranks: [String: [String: Int]] = [:]
        var heard = Set<String>()
        for metric in StatsMetric.allCases {
            let lists: [(StatsEntry.Kind, [StatsEntry])] = [
                (.song, previous.topSongs(by: metric, limit: .max)),
                (.artist, previous.topArtists(by: metric, limit: .max)),
                (.album, previous.topAlbums(by: metric, limit: .max)),
            ]
            for (kind, entries) in lists {
                ranks["\(kind.rawValue)|\(metric.rawValue)"] = Dictionary(
                    uniqueKeysWithValues: entries.enumerated().map { ($1.id, $0 + 1) }
                )
                if metric == .minutes { heard.formUnion(entries.map(\.id)) }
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
}

extension StatsService {
    /// The ranking of the period before `snapshot`'s, from one grouped fetch. Nil for all time, and when the
    /// previous period has no listening (the first period of history), so nothing is flagged new.
    public func previousRanking(
        for snapshot: StatsSnapshot,
        sources: Set<String>? = nil,
        now: Date = Date()
    ) async throws -> StatsPreviousRanking? {
        let period = snapshot.period
        guard period.range.isSteppable, let earliest = try await reader.earliestListen(sources: sources),
              let interval = interval(for: StatsPeriod(range: period.range, offset: period.offset - 1), now: now, earliest: earliest),
              interval.end > earliest else { return nil }
        let fetched = try await reader.trackTotals(in: interval, sources: sources)
        let totals = ArtistNameResolver(names: fetched.map(\.artistName)).resolving(fetched)
        let songs = Self.songs(from: totals)
        let previous = StatsSnapshot(
            period: period, interval: interval, totalSeconds: totals.reduce(0) { $0 + $1.seconds }, previousSeconds: nil,
            songCount: songs.count, artistCount: 0, buckets: [],
            songs: songs, artists: Self.artists(from: totals), albums: Self.albums(from: totals)
        )
        return StatsPreviousRanking(previous)
    }
}
