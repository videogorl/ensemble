import Foundation

/// One part of a period: a month of a year or of six months, a week of a month, a day of a week.
public struct StatsPeriodPart: Equatable, Identifiable, Sendable {
    public let interval: DateInterval
    public let seconds: TimeInterval
    /// Completed listens only.
    public let plays: Int
    /// The part's leaders by minutes, best first, a few of each so hidden media can be passed over. Empty when the
    /// part had too little listening to name one (`StatsInsightMinimums.partTopMinimumSeconds`), and for a week's days.
    public let artists: [StatsEntry]
    public let songs: [StatsEntry]
    public let albums: [StatsEntry]

    public var id: Date { interval.start }

    public func top(_ kind: StatsEntry.Kind) -> [StatsEntry] {
        switch kind {
        case .artist: return artists
        case .song: return songs
        case .album: return albums
        }
    }
}

/// A period split into its parts, for the highlight reel's month-by-month and busiest-parts pages.
public struct StatsPeriodParts: Equatable, Sendable {
    public enum Unit: String, Sendable {
        case month
        case week
        case day

        var component: Calendar.Component {
            switch self {
            case .month: return .month
            case .week: return .weekOfYear
            case .day: return .day
            }
        }
    }

    public let unit: Unit
    /// In order, up to now: parts still to come are left out, the one in progress is kept.
    public let parts: [StatsPeriodPart]

    /// The parts that had at least a minute of listening, most first; ties go to the earlier part.
    public func ranked(limit: Int) -> [StatsPeriodPart] {
        Array(parts.filter { $0.seconds >= 60 }.sorted { ($0.seconds, $1.interval.start) > ($1.seconds, $0.interval.start) }.prefix(limit))
    }
}

extension StatsService {
    /// How a reel splits a range: a year and six months by month, a month by week, a week by day. All time is not split.
    public static func partUnit(for range: StatsRange) -> StatsPeriodParts.Unit? {
        switch range {
        case .week: return .day
        case .month: return .week
        case .sixMonths, .year: return .month
        case .allTime: return nil
        }
    }

    /// Entries kept per kind and part, so the leader can still be named when the first few are hidden.
    static let partTopLimit = 3

    /// The snapshot's period split into parts, each with its time and (except for a week's days) its leading artists,
    /// songs and albums by minutes. One grouped read per part answers all three kinds, over the snapshot's sources and
    /// through its artist-name resolver, so a part's leader is the one Stats ranks first for that stretch.
    public func periodParts(for snapshot: StatsSnapshot, now: Date = Date()) async throws -> StatsPeriodParts? {
        guard let interval = snapshot.interval, let unit = Self.partUnit(for: snapshot.period.range) else { return nil }
        let intervals = buckets(of: unit.component, in: interval).filter { $0.start <= now }
        guard !intervals.isEmpty else { return nil }
        if unit == .day {
            let seconds = try await reader.secondsTotals(in: intervals, sources: snapshot.sources)
            return StatsPeriodParts(unit: unit, parts: zip(intervals, seconds).map {
                StatsPeriodPart(interval: $0, seconds: $1, plays: 0, artists: [], songs: [], albums: [])
            })
        }
        var parts: [StatsPeriodPart] = []
        for part in intervals {
            try Task.checkCancellation()
            let totals = snapshot.artistNames.resolving(try await reader.trackTotals(in: part, sources: snapshot.sources))
            parts.append(Self.part(part, totals: totals))
        }
        return StatsPeriodParts(unit: unit, parts: parts)
    }

    /// A part from its track totals: its leaders only once it clears the minimum, so a single play is never crowned.
    static func part(_ interval: DateInterval, totals: [ListenTrackTotal]) -> StatsPeriodPart {
        let seconds = totals.reduce(0) { $0 + $1.seconds }
        let plays = totals.reduce(0) { $0 + $1.plays }
        let names = StatsInsightMinimums.partCanNameLeaders(seconds: seconds, plays: plays)
        func top(_ entries: @autoclosure () -> [StatsEntry]) -> [StatsEntry] {
            names ? StatsSnapshot.ranked(entries(), by: .minutes, limit: partTopLimit) : []
        }
        return StatsPeriodPart(
            interval: interval, seconds: seconds, plays: plays,
            artists: top(artists(from: totals)), songs: top(songs(from: totals)), albums: top(albums(from: totals))
        )
    }
}
