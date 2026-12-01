import EnsembleDomain
import EnsemblePersistence
import Foundation

public enum InsightKind: String, CaseIterable, Codable, Identifiable, Sendable {
    case listeningTime
    case listeningClock
    case streak
    case discovery
    case devices
    case genres
    case decades
    case sources
    case onRepeat
    case topAlbum
    case mostSkipped

    public var id: String { rawValue }

    /// The small label at the top of a card.
    public var label: String {
        switch self {
        case .listeningTime: return "Listening Time"
        case .listeningClock: return "Listening Clock"
        case .streak: return "Streak"
        case .discovery: return "Discovery"
        case .devices: return "Devices"
        case .genres: return "Genres"
        case .decades: return "Decades"
        case .sources: return "Sources"
        case .onRepeat: return "On Repeat"
        case .topAlbum: return "Top Album"
        case .mostSkipped: return "Most Skipped"
        }
    }
}

public struct InsightPoint: Equatable, Identifiable, Sendable {
    public let date: Date
    public let value: Double
    public var id: Date { date }
}

public struct InsightShare: Equatable, Identifiable, Sendable {
    public let label: String
    public let value: Double
    /// Of the total the card compares.
    public let fraction: Double
    public var id: String { label }
}

public enum InsightChartData: Equatable, Sendable {
    /// Bars per period with the average of the earlier stretch (before `splitIndex`) and the recent one.
    case trend(points: [InsightPoint], splitIndex: Int, earlierAverage: Double, recentAverage: Double, unit: Calendar.Component)
    /// Bars per day or period.
    case series(points: [InsightPoint], unit: Calendar.Component, valueName: String)
    /// Minutes per weekday and hour, indexed `(weekday - 1) * 24 + hour`, weekday 1 being Sunday.
    case clock(minutes: [Double], firstWeekday: Int)
    case shares(valueName: String, [InsightShare])
}

public struct InsightCard: Equatable, Identifiable, Sendable {
    public let kind: InsightKind
    /// One plain sentence saying what was found.
    public let headline: String
    /// The large number on the detail page, and what it counts.
    public let number: String
    public let numberCaption: String
    public let facts: [String]
    public let chart: InsightChartData

    public var id: InsightKind { kind }
}

/// Which insight cards show, and in what order. Kinds added later join the end, shown.
public struct InsightsLayout: Codable, Equatable, Sendable {
    public var order: [InsightKind]
    public var hidden: Set<InsightKind>

    public static let `default` = InsightsLayout(order: InsightKind.allCases, hidden: [])

    public init(order: [InsightKind], hidden: Set<InsightKind>) {
        self.order = order
        self.hidden = hidden
    }

    /// Every kind once: the saved order first, then any kind it does not know.
    public var fullOrder: [InsightKind] {
        var seen = Set<InsightKind>()
        return (order + InsightKind.allCases).filter { seen.insert($0).inserted }
    }

    public func arranged(_ cards: [InsightCard]) -> [InsightCard] {
        let byKind = Dictionary(uniqueKeysWithValues: cards.map { ($0.kind, $0) })
        return fullOrder.filter { !hidden.contains($0) }.compactMap { byKind[$0] }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        // An unknown kind from a newer build is dropped instead of failing the whole setting.
        let orderNames = try container.decodeIfPresent([String].self, forKey: .order) ?? []
        let hiddenNames = try container.decodeIfPresent([String].self, forKey: .hidden) ?? []
        order = orderNames.compactMap(InsightKind.init(rawValue:))
        hidden = Set(hiddenNames.compactMap(InsightKind.init(rawValue:)))
    }
}

extension StatsService {
    /// Every insight card with data for the snapshot's period, in the default order. Songs and albums
    /// the user hid are passed over (`hiddenIDs` names them) but still count toward the totals.
    public func insights(
        for snapshot: StatsSnapshot,
        sourceCompositeKey: String? = nil,
        sourceLabels: [String: String] = [:],
        now: Date = Date(),
        hiddenIDs: @Sendable ([StatsEntry]) async -> Set<String> = { _ in [] }
    ) async throws -> [InsightCard] {
        guard let interval = snapshot.interval, !snapshot.isEmpty else { return [] }
        let profile = try await reader.timeProfile(in: interval, sourceCompositeKey: sourceCompositeKey, calendar: calendar)
        let total = snapshot.totalSeconds
        var cards: [InsightCard?] = []

        cards.append(listeningTime(snapshot, profile: profile))
        cards.append(listeningClock(profile))
        cards.append(streak(snapshot, interval: interval, profile: profile, now: now))
        cards.append(try await discovery(snapshot, interval: interval, source: sourceCompositeKey))
        cards.append(try await devices(interval: interval, source: sourceCompositeKey, total: total))
        cards.append(try await genres(interval: interval, source: sourceCompositeKey))
        cards.append(try await decades(interval: interval, source: sourceCompositeKey))
        cards.append(try await sources(interval: interval, source: sourceCompositeKey, labels: sourceLabels, total: total))
        cards.append(try await onRepeat(snapshot, interval: interval, source: sourceCompositeKey, hiddenIDs: hiddenIDs))
        cards.append(await topAlbum(snapshot, hiddenIDs: hiddenIDs))
        cards.append(try await mostSkipped(interval: interval, source: sourceCompositeKey, hiddenIDs: hiddenIDs))
        return cards.compactMap { $0 }
    }

    // MARK: - Helpers

    private static func percent(_ fraction: Double) -> String {
        "\(Int((fraction * 100).rounded()))%"
    }

    private static func count(_ n: Int, _ noun: String) -> String {
        "\(n.formatted()) \(noun)\(n == 1 ? "" : "s")"
    }

    private static func minutes(_ seconds: TimeInterval) -> String {
        "\(Int((seconds / 60).rounded()).formatted()) min"
    }

    private func dayName(_ date: Date) -> String {
        date.formatted(Date.FormatStyle(calendar: calendar, timeZone: calendar.timeZone).month(.abbreviated).day().year())
    }

    private func hourName(_ hour: Int) -> String {
        guard let date = calendar.date(from: DateComponents(year: 2001, month: 1, day: 1, hour: hour)) else { return "\(hour):00" }
        return date.formatted(Date.FormatStyle(calendar: calendar, timeZone: calendar.timeZone).hour())
    }

    /// Normalizes a stored title and artist the way songs merge across sources.
    private static func songKey(title: String?, artist: String?) -> String? {
        guard let title = EnsembleMergeIdentity.normalized(title) else { return nil }
        return "\(title)|\(EnsembleMergeIdentity.normalizedArtist(artist) ?? "")"
    }

    // MARK: - Cards

    private func listeningTime(_ snapshot: StatsSnapshot, profile: ListenTimeProfile) -> InsightCard? {
        let bars = snapshot.buckets
        guard bars.count >= 2 else { return nil }
        let split = bars.count / 2
        let earlier = bars[..<split], recent = bars[split...]
        let earlierAverage = earlier.reduce(0) { $0 + $1.minutes } / Double(earlier.count)
        let recentAverage = recent.reduce(0) { $0 + $1.minutes } / Double(recent.count)
        let range = snapshot.period.range
        let (noun, unit): (String, Calendar.Component) = switch range {
        case .week, .month: ("day", .day)
        case .sixMonths: ("week", .weekOfYear)
        case .year: ("month", .month)
        case .allTime: ("year", .year)
        }
        let headline: String
        if recentAverage > earlierAverage * 1.05 {
            headline = "On average, you listened more over the past \(Self.count(recent.count, noun))."
        } else if recentAverage < earlierAverage * 0.95 {
            headline = "On average, you listened less over the past \(Self.count(recent.count, noun))."
        } else {
            headline = "You listened about the same throughout this period."
        }
        var facts = [
            "Earlier \(Self.count(earlier.count, noun)): \(Int(earlierAverage.rounded())) min a \(noun) on average.",
            "Past \(Self.count(recent.count, noun)): \(Int(recentAverage.rounded())) min a \(noun) on average.",
        ]
        if let busiest = profile.daySeconds.max(by: { $0.value < $1.value }) {
            facts.append("Busiest day: \(dayName(busiest.key)), \(Self.minutes(busiest.value)).")
        }
        let byMonth = Dictionary(grouping: profile.daySeconds, by: { calendar.dateInterval(of: .month, for: $0.key)?.start ?? $0.key })
            .mapValues { $0.reduce(0) { $0 + $1.value } }
        if byMonth.count > 1, let month = byMonth.max(by: { $0.value < $1.value }) {
            facts.append("Busiest month: \(month.key.formatted(Date.FormatStyle(calendar: calendar, timeZone: calendar.timeZone).month(.wide).year())), \(Self.minutes(month.value)).")
        }
        return InsightCard(
            kind: .listeningTime, headline: headline,
            number: "\(Int(((earlierAverage * Double(earlier.count) + recentAverage * Double(recent.count)) / Double(bars.count)).rounded()).formatted())",
            numberCaption: "minutes a \(noun), on average",
            facts: facts,
            chart: .trend(
                points: bars.map { InsightPoint(date: $0.start, value: $0.minutes) },
                splitIndex: split, earlierAverage: earlierAverage, recentAverage: recentAverage, unit: unit
            )
        )
    }

    private func listeningClock(_ profile: ListenTimeProfile) -> InsightCard? {
        guard let peak = profile.clockSeconds.enumerated().max(by: { $0.element < $1.element }), peak.element > 0 else { return nil }
        let weekday = peak.offset / 24 + 1, hour = peak.offset % 24
        let dayName = calendar.weekdaySymbols[weekday - 1]
        let byHour = (0..<24).map { hour in (0..<7).reduce(0.0) { $0 + profile.clockSeconds[$1 * 24 + hour] } }
        let byWeekday = (0..<7).map { day in (0..<24).reduce(0.0) { $0 + profile.clockSeconds[day * 24 + $1] } }
        var facts: [String] = []
        if let busiestWeekday = byWeekday.enumerated().max(by: { $0.element < $1.element }) {
            facts.append("Your busiest day of the week is \(calendar.weekdaySymbols[busiestWeekday.offset]).")
        }
        if let busiestHour = byHour.enumerated().max(by: { $0.element < $1.element }) {
            facts.append("Across all days, you listen most around \(hourName(busiestHour.offset)).")
        }
        return InsightCard(
            kind: .listeningClock,
            headline: "Your peak hour is \(hourName(hour)) on \(dayName)s.",
            number: hourName(hour), numberCaption: "peak hour, \(dayName)s",
            facts: facts,
            chart: .clock(minutes: profile.clockSeconds.map { $0 / 60 }, firstWeekday: calendar.firstWeekday)
        )
    }

    private func streak(_ snapshot: StatsSnapshot, interval: DateInterval, profile: ListenTimeProfile, now: Date) -> InsightCard? {
        let days = profile.daySeconds.filter { $0.value > 0 }.keys.sorted()
        guard !days.isEmpty else { return nil }
        func next(_ day: Date) -> Date? { calendar.date(byAdding: .day, value: 1, to: day) }
        var longest = 0, longestEnd = days[0], run = 0
        var previous: Date?
        for day in days {
            run = previous.flatMap(next) == day ? run + 1 : 1
            if run > longest { longest = run; longestEnd = day }
            previous = day
        }
        // The run that is still going: it ends today or yesterday, in a period that reaches today.
        let today = calendar.startOfDay(for: now)
        var current = 0
        if interval.contains(today) || interval.end == today {
            let yesterday = calendar.date(byAdding: .day, value: -1, to: today)
            if let last = days.last, last == today || last == yesterday { current = run }
        }
        let headline = current > 0
            ? "You are on a \(Self.count(current, "day")) listening streak."
            : "Your longest listening streak was \(Self.count(longest, "day"))."
        var facts = ["Longest in this period: \(Self.count(longest, "day")), ending \(dayName(longestEnd))."]
        facts.append("You listened on \(Self.count(days.count, "day")) in this period.")
        // Listening days in each chart bar.
        let bars = snapshot.buckets
        let points = bars.enumerated().map { index, bar in
            let end = index + 1 < bars.count ? bars[index + 1].start : interval.end
            return InsightPoint(date: bar.start, value: Double(days.filter { $0 >= bar.start && $0 < end }.count))
        }
        return InsightCard(
            kind: .streak, headline: headline,
            number: "\(current > 0 ? current : longest)", numberCaption: current > 0 ? "days in a row" : "days, the longest run",
            facts: facts,
            chart: .series(points: points, unit: snapshot.period.range.barUnit, valueName: "Days listened")
        )
    }

    private func discovery(_ snapshot: StatsSnapshot, interval: DateInterval, source: String?) async throws -> InsightCard? {
        let firsts = try await reader.firstListens(before: interval.end, sourceCompositeKey: source)
        guard let earliest = firsts.values.min(), earliest < interval.start else { return nil }
        var firstByArtist: [String: Date] = [:]
        for (name, date) in firsts {
            let key = EnsembleMergeIdentity.normalizedArtist(name) ?? ""
            firstByArtist[key] = min(firstByArtist[key] ?? date, date)
        }
        let prefix = "\(StatsEntry.Kind.artist.rawValue):"
        let newArtists = snapshot.artists.filter { entry in
            guard let first = firstByArtist[String(entry.id.dropFirst(prefix.count))] else { return false }
            return first >= interval.start
        }
        guard !newArtists.isEmpty else { return nil }
        let newSeconds = newArtists.reduce(0) { $0 + $1.seconds }
        let total = max(snapshot.totalSeconds, 1)
        let fraction = min(newSeconds / total, 1)
        return InsightCard(
            kind: .discovery,
            headline: "You discovered \(Self.count(newArtists.count, "new artist")), \(Self.percent(fraction)) of your listening time.",
            number: "\(newArtists.count.formatted())", numberCaption: "artists first heard in this period",
            facts: [
                "New artists took \(Self.minutes(newSeconds)) of \(Self.minutes(snapshot.totalSeconds)).",
                "A new artist is one you had not played before this period began.",
            ],
            chart: .shares(valueName: "Minutes", [
                InsightShare(label: "New artists", value: newSeconds / 60, fraction: fraction),
                InsightShare(label: "Familiar artists", value: (total - newSeconds) / 60, fraction: 1 - fraction),
            ])
        )
    }

    private func devices(interval: DateInterval, source: String?, total: TimeInterval) async throws -> InsightCard? {
        let groups = try await reader.groups(by: ["devicePlatform", "deviceName"], matching: .all, in: interval, sourceCompositeKey: source)
        var byDevice: [String: TimeInterval] = [:]
        for group in groups {
            guard let label = group.values["deviceName"] ?? group.values["devicePlatform"], !label.isEmpty else { continue }
            byDevice[label, default: 0] += group.seconds
        }
        let known = byDevice.values.reduce(0, +)
        guard known > 0, let top = byDevice.max(by: { $0.value < $1.value }) else { return nil }
        let shares = byDevice.sorted { $0.value > $1.value }.prefix(6).map {
            InsightShare(label: $0.key, value: $0.value / 60, fraction: $0.value / known)
        }
        return InsightCard(
            kind: .devices,
            headline: "\(Self.percent(top.value / known)) of the listening that records a device was on \(top.key).",
            number: "\(byDevice.count)", numberCaption: byDevice.count == 1 ? "device" : "devices",
            facts: [
                "Device information covers \(Self.percent(min(known / max(total, 1), 1))) of your listening time.",
                "Plays imported from a Plex server do not record the device.",
            ],
            chart: .shares(valueName: "Minutes", Array(shares))
        )
    }

    private func genres(interval: DateInterval, source: String?) async throws -> InsightCard? {
        let groups = try await reader.groups(by: ["genreNames"], matching: .all, in: interval, sourceCompositeKey: source)
        var byGenre: [String: TimeInterval] = [:]
        for group in groups {
            let names = (group.values["genreNames"] ?? "").components(separatedBy: ", ").filter { !$0.isEmpty }
            // A listen with several genres splits its time between them.
            for name in names { byGenre[name, default: 0] += group.seconds / Double(names.count) }
        }
        return shareCard(.genres, from: byGenre, noun: "genre", sentence: { "\($0) made up \($1) of your listening time." })
    }

    private func decades(interval: DateInterval, source: String?) async throws -> InsightCard? {
        let groups = try await reader.groups(by: ["year"], matching: .withYear, in: interval, sourceCompositeKey: source)
        var byDecade: [Int: TimeInterval] = [:]
        for group in groups {
            guard let year = group.values["year"].flatMap(Int.init), year > 0 else { continue }
            byDecade[year / 10 * 10, default: 0] += group.seconds
        }
        let labelled = Dictionary(uniqueKeysWithValues: byDecade.map { ("\($0.key)s", $0.value) })
        return shareCard(.decades, from: labelled, noun: "decade", chronological: true,
                         sentence: { "Music from the \($0) made up \($1) of your listening time." })
    }

    private func sources(
        interval: DateInterval,
        source: String?,
        labels: [String: String],
        total: TimeInterval
    ) async throws -> InsightCard? {
        guard source == nil else { return nil }
        let groups = try await reader.groups(by: ["sourceCompositeKey"], matching: .all, in: interval, sourceCompositeKey: nil)
        var bySource: [String: TimeInterval] = [:]
        for group in groups {
            guard let key = group.values["sourceCompositeKey"], group.seconds > 0 else { continue }
            bySource[labels[key] ?? key, default: 0] += group.seconds
        }
        guard bySource.count >= 2 else { return nil }
        return shareCard(.sources, from: bySource, noun: "source", sentence: { "\($0) accounted for \($1) of your listening time." })
    }

    /// A card of horizontal bars: the shares of `values`, the largest named in the sentence.
    private func shareCard(
        _ kind: InsightKind,
        from values: [String: TimeInterval],
        noun: String,
        chronological: Bool = false,
        sentence: (String, String) -> String
    ) -> InsightCard? {
        let total = values.values.reduce(0, +)
        guard total > 0, let top = values.max(by: { $0.value < $1.value }) else { return nil }
        var ranked = values.sorted { $0.value > $1.value }.prefix(6).map { $0 }
        if chronological { ranked.sort { $0.key < $1.key } }
        return InsightCard(
            kind: kind,
            headline: sentence(top.key, Self.percent(top.value / total)),
            number: "\(values.count.formatted())", numberCaption: values.count == 1 ? noun : "\(noun)s",
            facts: ["\(top.key) led with \(Self.minutes(top.value)) of \(Self.minutes(total))."],
            chart: .shares(valueName: "Minutes", ranked.map {
                InsightShare(label: $0.key, value: $0.value / 60, fraction: $0.value / total)
            })
        )
    }

    private func onRepeat(
        _ snapshot: StatsSnapshot,
        interval: DateInterval,
        source: String?,
        hiddenIDs: @Sendable ([StatsEntry]) async -> Set<String>
    ) async throws -> InsightCard? {
        // The songs with the most plays are the only ones that can have a big single day.
        let candidates = snapshot.topSongs(by: .plays, limit: 50).filter { $0.plays >= 2 }
        let hidden = await hiddenIDs(candidates)
        var best: (entry: StatsEntry, day: Date, plays: Int, perDay: [Date: Int])?
        for entry in candidates where !hidden.contains(entry.id) {
            let starts = try await reader.completedStarts(
                sourceCompositeKey: entry.sourceCompositeKey, trackKey: entry.trackKey, in: interval
            )
            let perDay = Dictionary(grouping: starts, by: calendar.startOfDay(for:)).mapValues(\.count)
            guard let top = perDay.max(by: { ($0.value, $1.key) < ($1.value, $0.key) }) else { continue }
            if top.value > (best?.plays ?? 1) { best = (entry, top.key, top.value, perDay) }
        }
        guard let best else { return nil }
        return InsightCard(
            kind: .onRepeat,
            headline: "You played \(best.entry.title) \(best.plays) times on \(dayName(best.day)).",
            number: "\(best.plays)", numberCaption: "plays in one day",
            facts: [
                "\(best.entry.title) by \(best.entry.subtitle ?? StatsService.unknownArtistName).",
                "In all, \(Self.count(best.entry.plays, "play")) in this period.",
            ],
            chart: .series(
                points: best.perDay.sorted { $0.key < $1.key }.map { InsightPoint(date: $0.key, value: Double($0.value)) },
                unit: .day, valueName: "Plays"
            )
        )
    }

    private func topAlbum(
        _ snapshot: StatsSnapshot,
        hiddenIDs: @Sendable ([StatsEntry]) async -> Set<String>
    ) async -> InsightCard? {
        let candidates = snapshot.topAlbums(by: .minutes, limit: 20)
        let hidden = await hiddenIDs(candidates)
        let visible = candidates.filter { !hidden.contains($0.id) }
        guard let top = visible.first else { return nil }
        let shown = visible.prefix(5)
        let total = max(snapshot.totalSeconds, 1)
        return InsightCard(
            kind: .topAlbum,
            headline: "\(top.title) by \(top.subtitle ?? StatsService.unknownArtistName) was your top album.",
            number: "\(Int((top.seconds / 60).rounded()).formatted())", numberCaption: "minutes",
            facts: [
                "\(Self.percent(top.seconds / total)) of your listening time.",
                "\(Self.count(top.plays, "completed play")) across its songs.",
            ],
            chart: .shares(valueName: "Minutes", shown.map {
                InsightShare(label: $0.title, value: $0.seconds / 60, fraction: $0.seconds / total)
            })
        )
    }

    private func mostSkipped(
        interval: DateInterval,
        source: String?,
        hiddenIDs: @Sendable ([StatsEntry]) async -> Set<String>
    ) async throws -> InsightCard? {
        let groups = try await reader.groups(
            by: ["sourceCompositeKey", "trackKey", "title", "artistName"], matching: .skippedOnly,
            in: interval, sourceCompositeKey: source
        )
        // Copies of one song on two sources count together.
        var bySong: [String: (entry: StatsEntry, skips: Int)] = [:]
        for group in groups {
            guard let sourceKey = group.values["sourceCompositeKey"], let trackKey = group.values["trackKey"],
                  let title = group.values["title"], let key = Self.songKey(title: title, artist: group.values["artistName"]) else { continue }
            let entry = StatsEntry(
                kind: .song, id: "song:\(key)", title: title, subtitle: group.values["artistName"],
                seconds: 0, plays: 0, sourceCompositeKey: sourceKey, trackKey: trackKey
            )
            bySong[key] = (bySong[key]?.entry ?? entry, (bySong[key]?.skips ?? 0) + group.listens)
        }
        let ranked = bySong.values.sorted { $0.skips > $1.skips }.prefix(15).map { $0 }
        let hidden = await hiddenIDs(ranked.map(\.entry))
        let visible = ranked.filter { !hidden.contains($0.entry.id) }
        guard let top = visible.first else { return nil }
        let total = Double(visible.prefix(5).reduce(0) { $0 + $1.skips })
        return InsightCard(
            kind: .mostSkipped,
            headline: "\(top.entry.title) is the song you skipped most, \(Self.count(top.skips, "time")).",
            number: "\(top.skips)", numberCaption: top.skips == 1 ? "skip" : "skips",
            facts: [
                "By \(top.entry.subtitle ?? StatsService.unknownArtistName).",
                "A skip is moving on after at least two seconds but before 90% of the song.",
            ],
            chart: .shares(valueName: "Skips", visible.prefix(5).map {
                InsightShare(label: $0.entry.title, value: Double($0.skips), fraction: Double($0.skips) / max(total, 1))
            })
        )
    }
}
