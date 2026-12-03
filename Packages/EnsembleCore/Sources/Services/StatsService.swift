import EnsembleDomain
import EnsemblePersistence
import Foundation

public enum StatsRange: String, CaseIterable, Identifiable, Sendable {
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
    let sources: Set<String>?
    /// The period just before this one, nil for all time and for the first period of history.
    let previousInterval: DateInterval?
    /// How damaged artist spellings fold into clean ones, built from the names of this period and the
    /// previous one so that keys agree between them. Every card, breakdown and movement of one load uses it.
    let artistNames: ArtistNameResolver

    public var totalMinutes: Double { totalSeconds / 60 }
    public var isEmpty: Bool { totalSeconds <= 0 }

    /// How much more (positive) or less (negative) was heard than in the previous period, as a fraction.
    /// Nil when there is nothing to compare with.
    public var changeFraction: Double? {
        guard let previousSeconds, previousSeconds > 0 else { return nil }
        return (totalSeconds - previousSeconds) / previousSeconds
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

    private static func ranked(_ entries: [StatsEntry], by metric: StatsMetric, limit: Int) -> [StatsEntry] {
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
        if period.range.isSteppable, let earliest, earliest < interval.start,
           let previous = self.interval(for: StatsPeriod(range: period.range, offset: period.offset - 1), now: now, earliest: earliest) {
            previousInterval = previous
            previousSeconds = try await reader.secondsTotals(in: [previous], sources: sources).first
            previousNames = try await reader.groups(by: ["artistName"], matching: .all, in: previous, sources: sources)
                .map { $0.values["artistName"] }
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
            artistNames: artistNames
        )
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
        let unit = range.barUnit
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
