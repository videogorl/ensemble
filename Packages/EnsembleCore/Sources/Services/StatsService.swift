import EnsembleDomain
import EnsemblePersistence
import Foundation

public enum StatsRange: String, CaseIterable, Identifiable, Sendable, Codable {
    case week
    case month
    case sixMonths
    case year
    case allTime

    public var id: String { rawValue }
    /// All time has no earlier period.
    public var isSteppable: Bool { self != .allTime }

    /// The span a chart bar covers: days for a week or month, weeks for six months, months for a year,
    /// years for all time.
    public var barUnit: Calendar.Component {
        switch self {
        case .week, .month: return .day
        case .sixMonths: return .weekOfYear
        case .year: return .month
        case .allTime: return .year
        }
    }
}

extension StatsRange {
    /// The Feed's Your Stats cards in order: week, month, year, except in the year's last month (December), when
    /// the year comes first.
    public static func feedOrder(on date: Date, calendar: Calendar) -> [StatsRange] {
        let lastMonth = calendar.range(of: .month, in: .year, for: date).map { $0.upperBound - 1 }
        return calendar.component(.month, from: date) == lastMonth ? [.year, .week, .month] : [.week, .month, .year]
    }
}

public enum StatsMetric: String, CaseIterable, Identifiable, Sendable {
    case minutes
    case plays

    public var id: String { rawValue }
}

/// A range and how many whole periods back it sits: 0 is the current one, -1 the one before.
public struct StatsPeriod: Equatable, Sendable {
    public var range: StatsRange
    public var offset: Int

    public init(range: StatsRange, offset: Int = 0) {
        self.range = range
        self.offset = offset
    }
}

/// The period before, over the same stretch as this period has run: all of it once this period is over, the same
/// length from its start while this one is still going (the first 10 days of last month against the first 10 of this).
public struct StatsPeriodComparison: Equatable, Sendable {
    /// Listening in that stretch of the previous period.
    public let previousSeconds: TimeInterval
    /// Calendar days the compared stretch of this period covers, today included.
    public let days: Int
    /// Whether this period is still going, so only its first part was compared.
    public let isPartial: Bool
}

/// Time listened in one bar of the hero chart.
public struct StatsBucket: Equatable, Identifiable, Sendable {
    public let start: Date
    public let seconds: TimeInterval

    public var id: Date { start }
    public var minutes: Double { seconds / 60 }
}

/// One ranked song, artist or album. Cross-source copies of a song are already one entry.
public struct StatsEntry: Equatable, Identifiable, Sendable {
    public enum Kind: String, Sendable {
        case song
        case artist
        case album
    }

    public let kind: Kind
    /// Unique across kinds.
    public let id: String
    public let title: String
    /// The artist, for a song or an album.
    public let subtitle: String?
    public let seconds: TimeInterval
    /// Completed listens only.
    public let plays: Int
    /// The copy heard longest, for artwork and playback.
    public let sourceCompositeKey: String
    public let trackKey: String

    public var minutes: Double { seconds / 60 }
}

public struct StatsSnapshot: Equatable, Sendable {
    public static let rankingLimit = 100

    public let period: StatsPeriod
    /// Nil when the log holds nothing to build a range from.
    public let interval: DateInterval?
    public let totalSeconds: TimeInterval
    /// Nil when there is no earlier period to compare with.
    public let previousSeconds: TimeInterval?
    public let songCount: Int
    public let artistCount: Int
    public let buckets: [StatsBucket]
    let songs: [StatsEntry]
    let artists: [StatsEntry]
    let albums: [StatsEntry]
    /// The source scope this snapshot was built for; the previous ranking and every detail reuse it.
    public let sources: Set<String>?
    /// The period just before this one, nil for all time and for the first period of history.
    public let previousInterval: DateInterval?
    /// How damaged artist spellings fold into clean ones, built from the names of this period and the
    /// previous one so that keys agree between them. Every card, breakdown and movement of one load uses it.
    let artistNames: ArtistNameResolver
    /// Nil when there is no previous period, or listening history does not reach back over all of the stretch compared.
    public var comparison: StatsPeriodComparison? = nil

    public var totalMinutes: Double { totalSeconds / 60 }
    public var isEmpty: Bool { totalSeconds <= 0 }

    /// How much more (positive) or less (negative) was heard than over the same stretch of the previous period, as a
    /// fraction; nil unless the change is worth saying (`StatsService.notableChange`).
    public var notableChange: Double? {
        comparison.flatMap { StatsService.notableChange(current: totalSeconds, previous: $0.previousSeconds, days: $0.days) }
    }

    /// The bar still filling at `now` (today, this month, this year), or nil once the period is over.
    public func inProgressBucket(at now: Date = Date()) -> StatsBucket? {
        guard let interval, interval.start <= now, now < interval.end else { return nil }
        return buckets.last { $0.start <= now }
    }

    public func topSongs(by metric: StatsMetric, limit: Int = rankingLimit) -> [StatsEntry] {
        Self.ranked(songs, by: metric, limit: limit)
    }

    public func topArtists(by metric: StatsMetric, limit: Int = rankingLimit) -> [StatsEntry] {
        Self.ranked(artists, by: metric, limit: limit)
    }

    public func topAlbums(by metric: StatsMetric, limit: Int = rankingLimit) -> [StatsEntry] {
        Self.ranked(albums, by: metric, limit: limit)
    }

    static func empty(_ period: StatsPeriod, interval: DateInterval? = nil) -> StatsSnapshot {
        StatsSnapshot(
            period: period, interval: interval, totalSeconds: 0, previousSeconds: nil,
            songCount: 0, artistCount: 0, buckets: [], songs: [], artists: [], albums: [],
            sources: nil, previousInterval: nil, artistNames: ArtistNameResolver(names: [String?]())
        )
    }

    static func ranked(_ entries: [StatsEntry], by metric: StatsMetric, limit: Int) -> [StatsEntry] {
        let candidates = metric == .plays ? entries.filter { $0.plays > 0 } : entries.filter { $0.seconds > 0 }
        let ordered = candidates.sorted { lhs, rhs in
            let (lhsPrimary, rhsPrimary) = metric == .plays
                ? (Double(lhs.plays), Double(rhs.plays)) : (lhs.seconds, rhs.seconds)
            if lhsPrimary != rhsPrimary { return lhsPrimary > rhsPrimary }
            let (lhsSecondary, rhsSecondary) = metric == .plays
                ? (lhs.seconds, rhs.seconds) : (Double(lhs.plays), Double(rhs.plays))
            if lhsSecondary != rhsSecondary { return lhsSecondary > rhsSecondary }
            return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
        }
        return Array(ordered.prefix(limit))
    }
}

/// Answers range questions over the listening log. Each question is a handful of grouped fetches:
/// one total per stored track in the range, and one sum per chart bar.
public struct StatsService: Sendable {
    public static let unknownSongTitle = "Unknown Song"
    public static let unknownArtistName = "Unknown Artist"

    let reader: ListeningTotalsReading
    let calendar: Calendar

    public init(reader: ListeningTotalsReading, calendar: Calendar = .current) {
        self.reader = reader
        self.calendar = calendar
    }

    /// The Feed's Your Stats card order for `date`, in the calendar the numbers are counted in.
    public func feedRanges(on date: Date = Date()) -> [StatsRange] {
        StatsRange.feedOrder(on: date, calendar: calendar)
    }

    /// Whether the log holds any listen; the Home card and the Stats screen hide when it does not.
    public func hasListens(sources: Set<String>? = nil) async throws -> Bool {
        try await reader.earliestListen(sources: sources) != nil
    }

    /// Changes whenever a listen is stored, so a screen can tell its numbers are stale.
    public var changeGeneration: Int { reader.changeGeneration }

    /// `sources` limits every number to those sources; nil counts every stored listen.
    public func snapshot(
        for period: StatsPeriod,
        sources: Set<String>? = nil,
        now: Date = Date()
    ) async throws -> StatsSnapshot {
        let earliest = try await reader.earliestListen(sources: sources)
        guard let interval = interval(for: period, now: now, earliest: earliest) else {
            return .empty(period)
        }
        try Task.checkCancellation()
        let fetched = try await reader.trackTotals(in: interval, sources: sources)
        try Task.checkCancellation()
        // All time shows at least five yearly bars, empty ones included, so one year of history
        // does not stand alone as a single bar.
        var barInterval = interval
        if period.range == .allTime, let floor = shifted(interval.end, .year, -Self.minimumAllTimeYears), floor < interval.start {
            barInterval = DateInterval(start: floor, end: interval.end)
        }
        let bars = buckets(for: period.range, in: barInterval)
        let barSeconds = try await reader.secondsTotals(in: bars, sources: sources)

        var previousSeconds: TimeInterval?
        var previousInterval: DateInterval?
        var previousNames: [String?] = []
        var comparison: StatsPeriodComparison?
        if period.range.isSteppable, let earliest, earliest < interval.start,
           let previous = self.interval(for: StatsPeriod(range: period.range, offset: period.offset - 1), now: now, earliest: earliest) {
            previousInterval = previous
            let seconds = try await reader.secondsTotals(in: [previous], sources: sources).first
            previousSeconds = seconds
            previousNames = try await reader.groups(by: ["artistName"], matching: .all, in: previous, sources: sources)
                .map { $0.values["artistName"] }
            comparison = try await self.comparison(
                of: interval, with: previous, previousSeconds: seconds ?? 0, earliest: earliest, now: now, sources: sources
            )
        }
        let artistNames = ArtistNameResolver(names: fetched.map(\.artistName) + previousNames)
        let totals = artistNames.resolving(fetched)

        let songs = Self.songs(from: totals)
        let artists = Self.artists(from: totals)
        return StatsSnapshot(
            period: period,
            interval: interval,
            totalSeconds: totals.reduce(0) { $0 + $1.seconds },
            previousSeconds: previousSeconds,
            songCount: songs.count,
            artistCount: artists.count,
            buckets: zip(bars, barSeconds).map { StatsBucket(start: $0.start, seconds: $1) },
            songs: songs,
            artists: artists,
            albums: Self.albums(from: totals),
            sources: sources,
            previousInterval: previousInterval,
            artistNames: artistNames,
            comparison: comparison
        )
    }

    // MARK: - Comparisons

    /// A comparison is voiced only when each side covers at least a week…
    static let comparisonMinimumDays = 7
    /// …and the two differ by at least this many percent, as the screen rounds it.
    static let notablePercent = 10

    /// The change from `previous` to `current` as a fraction, or nil when it is not worth saying: either side
    /// covers fewer than `comparisonMinimumDays`, there was nothing before, or the change rounds to under 10%.
    static func notableChange(current: Double, previous: Double, days: Int) -> Double? {
        guard days >= comparisonMinimumDays, previous > 0 else { return nil }
        let change = (current - previous) / previous
        return Int((abs(change) * 100).rounded()) >= notablePercent ? change : nil
    }

    /// The previous period over the stretch this one has run, so a period half over is never set against a whole
    /// one. Nil when the first listen came after that stretch began: history that starts partway through it would
    /// make the earlier side look smaller than it was.
    private func comparison(
        of current: DateInterval,
        with previous: DateInterval,
        previousSeconds: TimeInterval,
        earliest: Date,
        now: Date,
        sources: Set<String>?
    ) async throws -> StatsPeriodComparison? {
        guard calendar.startOfDay(for: earliest) <= previous.start else { return nil }
        let isPartial = now < current.end
        let lastMoment = isPartial ? now : current.end.addingTimeInterval(-1)
        let days = (calendar.dateComponents([.day], from: current.start, to: calendar.startOfDay(for: lastMoment)).day ?? 0) + 1
        guard isPartial else { return StatsPeriodComparison(previousSeconds: previousSeconds, days: days, isPartial: false) }
        let end = min(previous.start.addingTimeInterval(now.timeIntervalSince(current.start)), previous.end)
        let seconds = try await reader.secondsTotals(in: [DateInterval(start: previous.start, end: end)], sources: sources).first
        return StatsPeriodComparison(previousSeconds: seconds ?? 0, days: days, isPartial: true)
    }

    // MARK: - Periods

    static let minimumAllTimeYears = 5

    /// The span a period covers. A week is the seven days ending with the current day; the other
    /// ranges follow the calendar: month, the six months ending with this one, and year. All time
    /// runs from the first listen's year to this year.
    func interval(for period: StatsPeriod, now: Date, earliest: Date?) -> DateInterval? {
        let today = calendar.startOfDay(for: now)
        let start: Date?
        let end: Date?
        switch period.range {
        case .week:
            end = shifted(today, .day, 1 + period.offset * 7)
            start = end.flatMap { shifted($0, .day, -7) }
        case .month:
            let thisMonth = calendar.dateInterval(of: .month, for: now)?.start
            start = thisMonth.flatMap { shifted($0, .month, period.offset) }
            end = start.flatMap { shifted($0, .month, 1) }
        case .sixMonths:
            let thisMonth = calendar.dateInterval(of: .month, for: now)?.start
            end = thisMonth.flatMap { shifted($0, .month, 1 + period.offset * 6) }
            start = end.flatMap { shifted($0, .month, -6) }
        case .year:
            let thisYear = calendar.dateInterval(of: .year, for: now)?.start
            start = thisYear.flatMap { shifted($0, .year, period.offset) }
            end = start.flatMap { shifted($0, .year, 1) }
        case .allTime:
            guard let earliest else { return nil }
            start = calendar.dateInterval(of: .year, for: earliest)?.start
            end = calendar.dateInterval(of: .year, for: now)?.end
        }
        guard let start, let end, start < end else { return nil }
        return DateInterval(start: start, end: end)
    }

    /// A date moved by whole calendar units and put back on the start of its day. Adding to a midnight
    /// that a daylight-saving change skipped lands on 01:00, and that would leave a sliver bar.
    func shifted(_ date: Date, _ unit: Calendar.Component, _ value: Int) -> Date? {
        calendar.date(byAdding: unit, value: value, to: date).map(calendar.startOfDay(for:))
    }

    /// The chart's bars: days for a week or month, weeks for six months, months for a year, years for all time.
    func buckets(for range: StatsRange, in interval: DateInterval) -> [DateInterval] {
        buckets(of: range.barUnit, in: interval)
    }

    /// The interval cut at each start of `unit`, the first and last pieces clipped to it.
    func buckets(of unit: Calendar.Component, in interval: DateInterval) -> [DateInterval] {
        var bars: [DateInterval] = []
        var cursor = interval.start
        while cursor < interval.end, let unitInterval = calendar.dateInterval(of: unit, for: cursor) {
            bars.append(DateInterval(start: cursor, end: min(unitInterval.end, interval.end)))
            cursor = unitInterval.end
        }
        return bars
    }

    // MARK: - Grouping

    /// A running total for one song, artist or album, with the time heard under each spelling.
    private struct Accumulator {
        struct Spelling: Hashable {
            let title: String
            let subtitle: String?
        }

        /// Per spelling: time heard, and the copy of the item heard longest under it.
        var spellings: [Spelling: (seconds: TimeInterval, copy: ListenTrackTotal)] = [:]
        var seconds: TimeInterval = 0
        var plays = 0

        mutating func add(_ total: ListenTrackTotal, title: String, subtitle: String?) {
            seconds += total.seconds
            plays += total.plays
            let spelling = Spelling(title: title, subtitle: subtitle)
            let known = spellings[spelling]
            spellings[spelling] = (
                (known?.seconds ?? 0) + total.seconds,
                known.map { Self.heavier($0.copy, total) } ?? total
            )
        }

        private static func heavier(_ lhs: ListenTrackTotal, _ rhs: ListenTrackTotal) -> ListenTrackTotal {
            (rhs.seconds, lhs.trackKey, lhs.sourceCompositeKey) > (lhs.seconds, rhs.trackKey, rhs.sourceCompositeKey) ? rhs : lhs
        }

        func entry(kind: StatsEntry.Kind, id: String) -> StatsEntry {
            var titleVotes: [String: TimeInterval] = [:], subtitleVotes: [String: TimeInterval] = [:]
            for (spelling, value) in spellings {
                titleVotes[spelling.title, default: 0] += value.seconds
                if let subtitle = spelling.subtitle { subtitleVotes[subtitle, default: 0] += value.seconds }
            }
            let title = StatsService.topSpelling(titleVotes) ?? "", subtitle = StatsService.topSpelling(subtitleVotes)
            // The copy used for artwork and playback belongs to the spelling shown when one does.
            let shown = spellings.filter { $0.key.title == title && $0.key.subtitle == subtitle }
            let candidates = shown.isEmpty ? spellings.filter { $0.key.title == title } : shown
            let copy = (candidates.isEmpty ? spellings : candidates).values.map(\.copy).reduce(nil) { best, copy in
                best.map { Self.heavier($0, copy) } ?? copy
            }
            return StatsEntry(
                kind: kind, id: "\(kind.rawValue):\(id)", title: title, subtitle: subtitle, seconds: seconds, plays: plays,
                sourceCompositeKey: copy?.sourceCompositeKey ?? "", trackKey: copy?.trackKey ?? ""
            )
        }
    }

    /// The spelling heard longest, ties going to the alphabetically first.
    static func topSpelling(_ votes: [String: TimeInterval]) -> String? {
        votes.max { ($0.value, $1.key) < ($1.value, $0.key) }?.key
    }

    private static func grouped(
        _ totals: [ListenTrackTotal],
        kind: StatsEntry.Kind,
        key: (ListenTrackTotal) -> String?,
        label: (ListenTrackTotal) -> (title: String, subtitle: String?)
    ) -> [StatsEntry] {
        var groups: [String: Accumulator] = [:]
        for total in totals {
            guard let id = key(total) else { continue }
            let names = label(total)
            groups[id, default: Accumulator()].add(total, title: names.title, subtitle: names.subtitle)
        }
        return groups.map { $0.value.entry(kind: kind, id: $0.key) }
    }

    static func artistLabel(_ name: String?) -> String {
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? unknownArtistName : trimmed
    }

    /// Normalized title, artist and album, which tells copies of one recording on different sources
    /// from two songs that share a title ("Intro" on two albums). Nil without a title.
    static func songKey(title: String?, artist: String?, album: String?) -> String? {
        guard let title = EnsembleMergeIdentity.normalized(title) else { return nil }
        return [
            title,
            StatsArtistKey.key(artist),
            EnsembleMergeIdentity.normalized(album) ?? "",
        ].joined(separator: "|")
    }

    /// The same song on two sources counts once. Listen rows carry no track or disc number or
    /// duration to build the library's `EnsembleMergeIdentity.track` from, so copies match on
    /// normalized title, artist and album. A row with no title stays its own song.
    static func songs(from totals: [ListenTrackTotal]) -> [StatsEntry] {
        grouped(totals, kind: .song) { total in
            songKey(title: total.title, artist: total.artistName, album: total.albumName)
                ?? "unknown|\(total.sourceCompositeKey)|\(total.trackKey)"
        } label: { total in
            let title = total.title.trimmingCharacters(in: .whitespacesAndNewlines)
            return (title.isEmpty ? unknownSongTitle : title, artistLabel(total.artistName))
        }
    }

    /// Normalized album and artist; nil without an album. The id of an album entry.
    static func albumKey(album: String?, artist: String?) -> String? {
        EnsembleMergeIdentity.normalized(album).map { "\($0)|\(StatsArtistKey.key(artist))" }
    }

    /// The song key of a completed-play count, with its artist read through the load's `resolver`.
    static func songKey(_ key: CompletedSongCount.Key, resolver: ArtistNameResolver) -> String {
        songKey(title: key.title, artist: resolver.resolve(key.artistName), album: key.albumName)
            ?? "unknown|\(key.sourceCompositeKey)|\(key.trackKey)"
    }

    static func artists(from totals: [ListenTrackTotal]) -> [StatsEntry] {
        grouped(totals, kind: .artist) { StatsArtistKey.key($0.artistName) } label: {
            (artistLabel($0.artistName), nil)
        }
    }

    static func albums(from totals: [ListenTrackTotal]) -> [StatsEntry] {
        grouped(totals, kind: .album) { albumKey(album: $0.albumName, artist: $0.artistName) } label: {
            ($0.albumName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "", artistLabel($0.artistName))
        }
    }
}
